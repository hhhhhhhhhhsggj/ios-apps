// Lumo Python 持续会话运行时（Pyodide，跑在独立的 WKWebView 里）。
// 与 index.html 里给 AI 一次性执行用的 runCode 完全分开，互不影响。
//
// 这个文件不直接碰 window / webkit，所有副作用都从 opts 注入，
// 所以既能在 WKWebView（session.html）里跑，也能在 Node 里做单元测试
// （见 Tests/Python/session.test.mjs）。
//
// 能力：
//   1. 实时输出：stdout / stderr 每 flush 一行就 postMessage；按字符数 + 时间节流，
//      单条消息有上限，避免死循环 print 把 IPC 打爆。
//   2. 交互输入：input() / sys.stdin 走 lumo_session.prompt() → window.prompt()，
//      原生 WKUIDelegate 同步挂起 JS 线程等用户输入（JS 线程阻塞，正好等原生回值）。
//      回 null 表示 EOF（EOFError / readline 返回 ''）。
//   3. 持久解释器：同一个 Pyodide 实例，变量、函数、import 跨次运行保留。
//   4. 中断：Python 在 WebContent 进程里同步执行，页面内没有任何 JS 机会打断死循环，
//      只能由原生丢弃整个 WKWebView（连带结束 WebContent 进程）。

(function (global) {
  'use strict';

  // window.prompt 的消息前缀：原生据此识别「这是 input() 请求」而不是普通 prompt
  var INPUT_MARK = '@@LUMO_INPUT@@';
  var FLUSH_CHARS = 4096;   // 攒够这么多字符就发一条 output
  var FLUSH_MS = 50;        // 或者距上次发送超过这么久
  var MAX_MESSAGE = 65536;  // 单条 output 消息上限

  // 注入 Pyodide 的输入桥（纯标准库实现）。
  // Pyodide 的 batched 输出回调给的是「不含换行的一行」，输入这里也一样按行给。
  var PY_SHIM = [
    'import builtins, io, sys',
    'import lumo_session',
    '',
    'class _LumoStdin(io.TextIOBase):',
    '    encoding = "utf-8"',
    '    name = "<stdin>"',
    '    def __init__(self, *args, **kwargs):',
    '        try:',
    '            super().__init__(*args, **kwargs)',
    '        except Exception:',
    '            pass',
    '        self._buf = ""',
    '    def readable(self):',
    '        return True',
    '    def writable(self):',
    '        return False',
    '    def seekable(self):',
    '        return False',
    '    def isatty(self):',
    '        return False',
    '    def fileno(self):',
    '        raise io.UnsupportedOperation("fileno")',
    '    def _pull(self):',
    '        # 注意：EOF 不做永久锁存。终端里 Ctrl-D 只结束「这一次」读；',
    '        # 原生队列之后仍可能再送来输入，所以缓冲区空了就再问一次。',
    '        v = lumo_session.prompt("")',
    '        if v is None:',
    '            return False',
    '        # 一行 = 用户输入 + 换行；read(n) 剩下的部分留在 _buf 里下次用',
    '        self._buf = str(v) + "\\n"',
    '        return True',
    '    def _fill(self):',
    '        if self._buf:',
    '            return True',
    '        return self._pull()',
    '    def readline(self, size=-1):',
    '        if not self._fill():',
    '            return ""',
    '        i = self._buf.find("\\n")',
    '        if i < 0:',
    '            line = self._buf',
    '            self._buf = ""',
    '        else:',
    '            line = self._buf[:i + 1]',
    '            self._buf = self._buf[i + 1:]',
    '        if size is not None and size >= 0 and len(line) > size:',
    '            rest = line[size:]',
    '            line = line[:size]',
    '            self._buf = rest + self._buf',
    '        return line',
    '    def readlines(self, hint=-1):',
    '        out = []',
    '        while True:',
    '            line = self.readline()',
    '            if not line:',
    '                break',
    '            out.append(line)',
    '        return out',
    '    def read(self, size=-1):',
    '        if size is None or size < 0:',
    '            parts = []',
    '            if self._buf:',
    '                parts.append(self._buf)',
    '                self._buf = ""',
    '            while self._fill():',
    '                parts.append(self._buf)',
    '                self._buf = ""',
    '            return "".join(parts)',
    '        out = []',
    '        total = 0',
    '        while total < size and self._fill():',
    '            take = min(size - total, len(self._buf))',
    '            out.append(self._buf[:take])',
    '            self._buf = self._buf[take:]',
    '            total += take',
    '        return "".join(out)',
    '    def __iter__(self):',
    '        return self',
    '    def __next__(self):',
    '        line = self.readline()',
    '        if not line:',
    '            raise StopIteration',
    '        return line',
    '',
    'def _lumo_input(prompt=""):',
    '    p = "" if prompt is None else str(prompt)',
    '    if p:',
    '        try:',
    '            sys.stdout.write(p)',
    '            sys.stdout.flush()',
    '        except Exception:',
    '            pass',
    '    v = lumo_session.prompt(p)',
    '    if v is None:',
    '        raise EOFError("EOF: 输入已结束（发送了 EOF 或取消了输入）")',
    '    return str(v)',
    '',
    'def _lumo_install():',
    '    sys.stdin = _LumoStdin()',
    '    builtins.input = _lumo_input',
    '',
    '_lumo_install()',
  ].join('\n');

  // 每次运行前都要跑一遍：用户代码可能改过 sys.argv / sys.path / sys.stdin / builtins.input
  var SETUP = [
    'import sys',
    'sys.argv = ["main.py"] + [str(x) for x in __lumo_argv]',
    'try:',
    '    if "/work" not in sys.path:',
    '        sys.path.insert(0, "/work")',
    'except Exception:',
    '    pass',
  ].join('\n');

  // 一轮跑完/出错后把 Python 侧还挂在 sys.stdout 缓冲里的残行刷出来
  // （print(..., end='') 这类没有换行的输出，Pyodide 要到 fsync 才交给我们）
  var FLUSH_PY = [
    'import sys',
    'for _s in (sys.stdout, sys.stderr):',
    '    try:',
    '        _s.flush()',
    '    except Exception:',
    '        pass',
  ].join('\n');

  function errText(e) {
    if (e === null || e === undefined) return 'unknown error';
    try {
      if (typeof e.message === 'string' && e.message) return e.message;
      return String(e);
    } catch (e2) {
      return 'unknown error';
    }
  }

  /**
   * opts:
   *   post(msg)            → 必填，把对象发给原生
   *   prompt(markedText)   → 必填，同步返回 string | null（session.html 里就是 window.prompt）
   *   loadPyodide(cfg)     → 默认取全局 loadPyodide
   *   indexURL             → 默认 './'
   *   now()                → 默认 Date.now
   *   flushChars / flushMs → 覆盖节流参数
   *   log(msg)             → 调试用
   */
  function createSession(opts) {
    opts = opts || {};
    var post = opts.post || function () {};
    var checkNative = opts.checkpoint;
    var askNative = opts.prompt || function () { return null; };
    var log = opts.log || function () {};
    var indexURL = opts.indexURL || './';
    var clock = opts.now || function () { return Date.now(); };
    var flushChars = opts.flushChars || FLUSH_CHARS;
    var flushMs = (opts.flushMs === undefined || opts.flushMs === null) ? FLUSH_MS : opts.flushMs;

    var py = null;
    var state = 'idle';        // idle | booting | ready | failed
    var busy = false;
    var pending = '';
    var lastFlush = 0;
    var bootPromise = null;
    var lastError = '';

    function send(o) {
      try { post(o); } catch (e) { log('post failed: ' + e); }
    }

    function flush() {
      if (!pending) return;
      var chunk = pending;
      pending = '';
      lastFlush = clock();
      for (var i = 0; i < chunk.length; i += MAX_MESSAGE) {
        send({ type: 'output', text: chunk.slice(i, i + MAX_MESSAGE) });
      }
    }

    // Pyodide 的 batched 回调不带换行，这里按「一行」处理
    function writeLine(text) {
      pending += String(text) + '\n';
      if (pending.length >= flushChars || (clock() - lastFlush) >= flushMs) flush();
    }

    // 同步向原生要一行输入；原生返回 null 表示 EOF
    function nextLine(promptText) {
      var p = (promptText === undefined || promptText === null) ? '' : String(promptText);
      flush();
      var reply = askNative(INPUT_MARK + p);
      if (reply === null || reply === undefined) return null;
      return String(reply);
    }

    function boot() {
      if (bootPromise) return bootPromise;
      state = 'booting';
      send({ type: 'stage', text: '正在加载 CPython（Pyodide）…' });
      bootPromise = (async function () {
        try {
          var loader = opts.loadPyodide || global.loadPyodide;
          if (typeof loader !== 'function') throw new Error('loadPyodide 不可用');
          py = await loader({ indexURL: indexURL });
          if (!py) throw new Error('loadPyodide 返回空');
          py.setStdout({ batched: function (s) { writeLine(s); } });
          py.setStderr({ batched: function (s) { writeLine(s); } });
          py.registerJsModule('lumo_session', {
            prompt: function (t) { return nextLine(t); },
            checkpoint: function () {
              flush();
              return checkNative() === true;
            },
          });
          await py.runPythonAsync(PY_SHIM);
          state = 'ready';
          send({ type: 'ready' });
          return true;
        } catch (e) {
          state = 'failed';
          lastError = errText(e);
          send({ type: 'error', text: lastError });
          return false;
        }
      })();
      return bootPromise;
    }

    // 把工作区文本文件写进 Pyodide 虚拟文件系统 /work，让 import 同目录模块可用
    function syncFiles(json) {
      try {
        if (!py) return 'err:not ready';
        var arr = JSON.parse(json || '[]');
        if (!Array.isArray(arr)) return 'err:bad payload';
        try { py.FS.mkdir('/work'); } catch (e) {}
        for (var i = 0; i < arr.length; i++) {
          var f = arr[i] || {};
          if (typeof f.name !== 'string' || !f.name) continue;
          py.FS.writeFile('/work/' + f.name.replace(/^\/+/, ''), String(f.content === undefined ? '' : f.content));
        }
        return 'ok:' + arr.length;
      } catch (e) {
        return 'err:' + errText(e);
      }
    }

    // optsJson：{"name":"hello.py","echo":false}
    //   name — 脚本名：traceback 里的 <exec> 换成它，并顺手把源码写进 /work（方便 import 自己）
    //   echo — 是否把「最后一个表达式的值」当作结果返回（REPL 要，跑文件不要）
    async function run(id, code, argvJson, optsJson) {
      if (state !== 'ready' || !py) {
        send({ type: 'result', id: id, text: 'error: Python 运行时未就绪', status: 'error' });
        return;
      }
      if (busy) {
        send({ type: 'result', id: id, text: 'error: 上一个脚本还在运行，先停止它', status: 'error' });
        return;
      }
      busy = true;
      pending = '';
      var ret = '';
      var status = 'ok';
      var opts = {};
      try { opts = JSON.parse(optsJson || '{}') || {}; } catch (e0) { opts = {}; }
      var displayName = (typeof opts.name === 'string' && opts.name) ? opts.name : '<exec>';
      var echo = opts.echo !== false;
      send({ type: 'started', id: id });
      try {
        var argv = [];
        try { argv = JSON.parse(argvJson || '[]'); } catch (e0) { argv = []; }
        // 源码落到 /work/<文件名>，脚本里 import 同目录模块才找得到
        if (displayName.charAt(0) !== '<') {
          var writeName = displayName.replace(/^.*[\/\\]/, '').replace(/[^A-Za-z0-9_.\-]/g, '_');
          if (writeName) {
            try {
              try { py.FS.mkdir('/work'); } catch (eMk) {}
              py.FS.writeFile('/work/' + writeName, code);
            } catch (eW) {}
          }
        }
        py.globals.set('__lumo_argv', argv);
        await py.runPythonAsync(SETUP);
        // 用户代码可能覆盖过 input / sys.stdin，每次运行前重新装一遍
        try {
          await py.runPythonAsync('_lumo_install()');
        } catch (e1) {
          await py.runPythonAsync(PY_SHIM);
        }
        if (checkNative) {
          await py.runPythonAsync(`import sys, time, lumo_session
_lumo_checked_at = time.monotonic()
_lumo_tick = 0
def _lumo_trace(frame, event, arg):
    global _lumo_checked_at, _lumo_tick
    _lumo_tick += 1
    if _lumo_tick % 4096 == 0 and time.monotonic() - _lumo_checked_at >= 0.25:
        _lumo_checked_at = time.monotonic()
        if not lumo_session.checkpoint():
            raise KeyboardInterrupt('Lumo: stopped')
    return _lumo_trace
sys.settrace(_lumo_trace)`);
        }
        var r;
        try { r = await py.runPythonAsync(code); }
        finally { if (checkNative) await py.runPythonAsync('import sys; sys.settrace(None)'); }
        if (echo && r !== undefined && r !== null) {
          var s = String(r);
          if (s !== '' && s !== 'undefined') ret = s;
        }
      } catch (e) {
        status = 'error';
        writeLine(errText(e).split('<exec>').join(displayName));
      }
      try { await py.runPythonAsync(FLUSH_PY); } catch (eF) {}
      flush();
      busy = false;
      send({ type: 'result', id: id, text: ret, status: status });
    }

    return {
      boot: boot,
      run: run,
      syncFiles: syncFiles,
      isReady: function () { return state === 'ready'; },
      isBusy: function () { return busy; },
      stateOf: function () { return state; },
      lastError: function () { return lastError; },
      pendingLength: function () { return pending.length; },
      flush: flush,
    };
  }

  global.LumoSessionFactory = {
    INPUT_MARK: INPUT_MARK,
    FLUSH_CHARS: FLUSH_CHARS,
    FLUSH_MS: FLUSH_MS,
    MAX_MESSAGE: MAX_MESSAGE,
    PY_SHIM: PY_SHIM,
    SETUP: SETUP,
    FLUSH_PY: FLUSH_PY,
    createSession: createSession,
  };
})(typeof globalThis !== 'undefined' ? globalThis : this);
