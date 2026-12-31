#!/usr/bin/env node
// GuestKit 一次性命令脚本协议自检（不需要 Swift 工具链，iSH / macOS / Linux 都能跑）
//
// 覆盖两件事：
//  1. 静态一致：Swift 侧的模板常量（`Tests/GuestKit/CommandCheck.swift` 覆盖的同一份代码）
//     必须和这里的 JS 镜像一模一样，防止镜像漂移。
//  2. 真实 /bin/sh：按模板拼脚本丢给系统 shell 跑，再用同样的「尾部 2 KiB 找 marker」算法读退出码，
//     验证 cd 守卫 / 子 shell 退出码 / DIRFAIL / 引号目录 / 大输出截断后的退出码。
//
// 跑法：node Tests/GuestKit/command_script_check.mjs
import { spawnSync } from 'node:child_process';
import { readFileSync, mkdtempSync, rmSync, mkdirSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, dirname } from 'node:path';
import { fileURLToPath } from 'node:url';

const HERE = dirname(fileURLToPath(import.meta.url));
const SESSION = join(HERE, '..', '..', 'MinisKit', 'Core', 'GuestKitSession.swift');

let checks = 0;
let failures = 0;
function check(ok, label, detail = '') {
  checks++;
  if (ok) {
    console.log(`  ok   ${label}${detail ? ' — ' + detail : ''}`);
  } else {
    failures++;
    console.log(`FAIL   ${label}${detail ? ' — ' + detail : ''}`);
  }
}

// ── JS 镜像（与 Core/GuestKitSession.swift 的 GuestKitCommand* 一一对应）────────────────
const SCAN_LIMIT = 2048;
const HEAD_LIMIT = 32 * 1024;
const TAIL_CAPACITY = 64 * 1024;
const DIRFAIL = 'DIRFAIL';
const DIRFAIL_EXIT = 126;

const shellQuote = (value) => "'" + value.replace(/'/g, "'\\''") + "'";

function buildScript(command, workingDirectory, marker) {
  const quotedDirectory = shellQuote(workingDirectory);
  const quotedMarker = shellQuote(marker);
  const guard = `printf '\\n%s${DIRFAIL}\\n' ${quotedMarker}`;
  return `set +e; cd ${quotedDirectory} 2>/dev/null || { ${guard}; exit ${DIRFAIL_EXIT}; }; (\n${command}\n); __lumo_rc=$?; printf '\\n%s%s\\n' ${quotedMarker} "$__lumo_rc"`;
}

function resolveDirectory(raw) {
  const trimmed = raw.replace(/^[\s\u00a0]+|[\s\u00a0]+$/g, '');
  if (!trimmed) return { ok: true, value: '/root' };
  if (Buffer.byteLength(trimmed, 'utf8') > 1024) return { ok: false, reason: 'too long' };
  if (!trimmed.startsWith('/')) return { ok: false, reason: 'not absolute' };
  const parts = trimmed.split('/').filter((part) => part.length > 0);
  if (parts.includes('..')) return { ok: false, reason: 'contains ..' };
  const cleaned = parts.filter((part) => part !== '.');
  return { ok: true, value: cleaned.length ? '/' + cleaned.join('/') : '/' };
}

class Scanner {
  constructor(marker) {
    this.marker = Buffer.from(marker, 'utf8');
    this.tail = Buffer.alloc(0);
    this.scanned = 0;
  }

  feed(chunk) {
    if (!chunk || chunk.length === 0) return null;
    this.scanned += chunk.length;
    if (chunk.length >= SCAN_LIMIT) {
      this.tail = Buffer.from(chunk.subarray(chunk.length - SCAN_LIMIT));
    } else {
      this.tail = Buffer.concat([this.tail, chunk]);
      if (this.tail.length > SCAN_LIMIT) this.tail = Buffer.from(this.tail.subarray(this.tail.length - SCAN_LIMIT));
    }
    return this.detect();
  }

  detect() {
    const tail = this.tail;
    const marker = this.marker;
    if (tail.length < marker.length + 2) return null;
    if (!tail.includes(0x0a) && !tail.includes(0x0d)) return null;
    for (let index = tail.length - marker.length - 1; index >= 0; index--) {
      if (tail[index] !== marker[0]) continue;
      if (!tail.subarray(index, index + marker.length).equals(marker)) continue;
      const hit = this.payload(index + marker.length);
      if (hit) return hit;
    }
    return null;
  }

  payload(start) {
    const tail = this.tail;
    if (start >= tail.length) return null;
    let end = start;
    while (end < tail.length && tail[end] !== 0x0a && tail[end] !== 0x0d && end - start <= 16) end++;
    if (end >= tail.length || end === start || end - start > 16) return null;
    const text = tail.subarray(start, end).toString('utf8');
    if (text === DIRFAIL) return { kind: 'directoryFailure' };
    if (/^\d{1,3}$/.test(text) && Number(text) <= 255) return { kind: 'exitCode', code: Number(text) };
    return null;
  }
}

class OutputBuffer {
  constructor() {
    this.head = [];
    this.tail = [];
    this.totalBytes = 0;
  }

  append(chunk) {
    this.totalBytes += chunk.length;
    for (const byte of chunk) {
      if (this.head.length < HEAD_LIMIT) {
        this.head.push(byte);
      } else {
        this.tail.push(byte);
        if (this.tail.length > TAIL_CAPACITY) this.tail.shift();
      }
    }
  }

  get keptBytes() {
    return this.head.length + this.tail.length;
  }

  get omittedBytes() {
    return Math.max(0, this.totalBytes - this.keptBytes);
  }

  get isTruncated() {
    return this.totalBytes > this.keptBytes;
  }
}

// ── 1. 静态一致 ────────────────────────────────────────────────────────────────
console.log('== 0. 静态一致（Swift 模板 ↔ JS 镜像）');
const swift = readFileSync(SESSION, 'utf8');
for (const fragment of [
  'static let directoryFailureToken = "DIRFAIL"',
  'static let directoryFailureExitCode = 126',
  'static let scanLimit = 2048',
  'static let defaultHeadLimit = 32 * 1024',
  'static let defaultTailCapacity = 64 * 1024',
  '"set +e; cd \\(quotedDirectory) 2>/dev/null || { \\(directoryGuard); exit \\(directoryFailureExitCode); }; (\\n\\(command)\\n); __lumo_rc=$?; printf \'\\\\n%s%s\\\\n\' \\(quotedMarker) \\"$__lumo_rc\\""',
  'let directoryGuard = "printf \'\\\\n%s\\(directoryFailureToken)\\\\n\' \\(quotedMarker)"',
  'workingDirectory: String = "/root"',
]) {
  check(swift.includes(fragment), `GuestKitSession.swift 含模板片段：${fragment.slice(0, 60)}`);
}
check(swift.split('func executeCommand(_ command: String, timeout: TimeInterval = 60, workingDirectory: String = "/root") async -> String').length - 1 === 2,
  '真实版与空壳版 executeCommand 签名一致（含 workingDirectory 默认值）');

// ── 2. 真实 /bin/sh 跑模板 ──────────────────────────────────────────────────────
console.log('\n== 1. 真实 /bin/sh 跑脚本模板');
const marker = '__LUMO_GUESTKIT_0123456789ABCDEF0123456789ABCDEF__';
const scratch = mkdtempSync(join(tmpdir(), 'lumo-guestcmd-'));

function run(command, workingDirectory = '/root') {
  const resolved = resolveDirectory(workingDirectory);
  if (!resolved.ok) return { resolutionFailed: resolved.reason };
  const script = buildScript(command, resolved.value, marker);
  const done = spawnSync('/bin/sh', ['-c', script], {
    encoding: 'utf8',
    timeout: 60000,
    maxBuffer: 64 * 1024 * 1024,
  });
  const stdout = Buffer.from(done.stdout ?? '', 'utf8');
  const scanner = new Scanner(marker);
  let hit = null;
  const chunkSize = 8192;
  for (let offset = 0; offset < stdout.length && hit === null; offset += chunkSize) {
    hit = scanner.feed(stdout.subarray(offset, Math.min(offset + chunkSize, stdout.length)));
  }
  return { hit, stdout, stderr: done.stderr ?? '', status: done.status, script };
}

// /root 在容器里通常存在；不存在就退到 /tmp 做默认目录用例。
const defaultDirectory = resolveDirectory('/root').value;
const hasRoot = spawnSync('/bin/sh', ['-c', 'test -d /root']).status === 0;
const base = hasRoot ? '/root' : '/tmp';

let result = run('echo hello', base);
check(result.hit?.kind === 'exitCode' && result.hit.code === 0, 'echo hello → exit_code=0', JSON.stringify(result.hit));
check(result.stdout.toString('utf8').includes('hello'), '输出里能看到 hello');

result = run('exit 7', base);
check(result.hit?.kind === 'exitCode' && result.hit.code === 7, '子 shell 里 exit 7 → exit_code=7', JSON.stringify(result.hit));
check(result.status === 0, '外层 shell 自己仍然正常退出（退出码由 marker 带出）', String(result.status));

result = run('false', base);
check(result.hit?.kind === 'exitCode' && result.hit.code === 1, 'false → exit_code=1', JSON.stringify(result.hit));

result = run('printf "line\\n"; exit 255', base);
check(result.hit?.kind === 'exitCode' && result.hit.code === 255, 'exit 255 → exit_code=255', JSON.stringify(result.hit));

result = run('echo err 1>&2; exit 2', base);
check(result.hit?.kind === 'exitCode' && result.hit.code === 2, 'stderr 不影响退出码检测');
check(result.stderr.includes('err'), 'stderr 仍然留在 stderr 通道');

result = run('pwd\nexit 0', base);
check(result.hit?.code === 0 && result.stdout.toString('utf8').split('\n')[0].trim() === base, `pwd 在工作目录 ${base}`, result.stdout.toString('utf8').split('\n')[0]);

const quotedDirectory = join(scratch, "带 空格 '单引号' $HOME;dir");
mkdirSync(quotedDirectory, { recursive: true });
result = run('pwd; exit 0', quotedDirectory);
check(result.hit?.kind === 'exitCode' && result.hit.code === 0, '带空格 / 单引号 / $ 的目录能进入');
check(result.stdout.toString('utf8').includes(quotedDirectory), 'pwd 输出正是那个特殊目录', result.stdout.toString('utf8').split('\n')[0]);
result = run('echo ok; exit 0', '/tmp/./sub/..');
check(result.resolutionFailed === 'contains ..', '/tmp/./sub/.. 被目录校验拒绝（.. 组件）', String(result.resolutionFailed));
result = run('echo ok; exit 0', 'relative/dir');
check(result.resolutionFailed === 'not absolute', '相对路径被目录校验拒绝', String(result.resolutionFailed));

const missing = join(scratch, 'not-there');
result = run('echo should-not-run', missing);
check(result.hit?.kind === 'directoryFailure', '不存在的目录 → DIRFAIL', JSON.stringify(result.hit));
check(result.status === DIRFAIL_EXIT, '不存在的目录 → 外层 exit 126', String(result.status));
check(!result.stdout.toString('utf8').includes('should-not-run'), '目录进不去时不会执行用户命令');

result = run(`echo ${marker}0; exit 4`, base);
// 伪造行是「marker+0」，真实行在最后；扫描器从后往前找，应命中真实退出码 4。
check(result.hit?.kind === 'exitCode' && result.hit.code === 4, '正文里伪造 marker 不覆盖真实 exit_code=4', JSON.stringify(result.hit));

console.log('\n== 2. 大输出（超过 96 KiB 上限）之后的退出码');
const bigCommand = 'i=0; while [ $i -lt 2600 ]; do echo "line-$i-0123456789012345678901234567890123456789"; i=$((i+1)); done; exit 9';
result = run(bigCommand, base);
const buffer = new OutputBuffer();
const bytes = result.stdout;
for (let offset = 0; offset < bytes.length; offset += 8192) buffer.append(bytes.subarray(offset, Math.min(offset + 8192, bytes.length)));
check(bytes.length > HEAD_LIMIT + TAIL_CAPACITY, `输出确实超过上限（${bytes.length} 字节）`);
check(result.hit?.kind === 'exitCode' && result.hit.code === 9, `约 ${bytes.length} 字节之后仍读到 exit_code=9`, JSON.stringify(result.hit));
check(buffer.isTruncated && buffer.omittedBytes > 0, `输出缓冲记账截断（省略 ${buffer.omittedBytes} 字节）`);
check(buffer.omittedBytes === bytes.length - HEAD_LIMIT - TAIL_CAPACITY, '省略字节数 = 总量 - 32 KiB - 64 KiB');
check(Buffer.from(buffer.tail).toString('utf8').includes(marker), '结尾 64 KiB 里能看到 marker 行');

rmSync(scratch, { recursive: true, force: true });

console.log(`\n共 ${checks} 项检查，${failures} 项失败`);
process.exit(failures === 0 ? 0 : 1);
