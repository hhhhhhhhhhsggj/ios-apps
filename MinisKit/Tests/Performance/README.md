# Tests/Performance — 本地引擎与终端性能策略的契约测试

这里只验证**策略与结构**，不产生任何性能数字。原因：本地 iSH 环境没有 Swift/Xcode 工具链，
既不能编译 app，也不能测真机帧率/内存；因此本目录不做基准测试，也不写“提速 X%”这类无法当场证实的结论。

| 文件 | 作用 | 需要什么 |
| --- | --- | --- |
| `performance-contract.test.mjs` | 源码契约 + 纯逻辑校验（UTF-8 切分算法逐行等价移植到 JS 后用真实字节验证） | 只要 `node` |

```bash
# 在 MinisKit/ 工程目录
node --test Tests/Performance/*.test.mjs
```

## 覆盖的策略（全部是源码里可核对的结构性事实）

1. **低内存设备收紧**：`GGUFBudget.isLowMemoryDevice`（< 3.5 GiB）→ 上下文 1024 / 新 token 192 / 线程上限 2；
   低电量与 `serious`/`critical` 热状态在 `adaptive()` 里直接降档；`capturedByteLimit` 低内存 48 KiB、其它 96 KiB。
2. **输出缓存有界**：`generate` 到字节上限就请求停止，并按字符边界截断单条超限增量；
   提示行也走 `onToken`，保持“返回值 = 片段拼接”的既有契约。
3. **流式 UI 50–100ms 节流**：引擎把增量合并成 60/90ms 一批再回调；`AlpineOutput` 80ms；`LocalModelHub` 80ms。
4. **避免主线程 I/O**：模型可读性检查移进 `runWorker`，模型体积检查移进 `Task.detached`，
   交互写入 `AlpineSession.send` 改为 `async` 并排在 worker 队列；结束输出在 worker 上解码后才回到主线程。
5. **模型切换 / 预算变化先卸载**：会话槽按（路径, 加载指纹 `GGUFLoadKey`）复用，指纹变化或换模型都会
   先在同一串行队列上 `close()` 旧会话；`LocalModelHub` 也显式 `unload()`；`unloadEpoch` 防止收尾中的
   `generate` 把已卸载的模型标回“已驻留”。
6. **内存警告 / 热状态释放**：`BackgroundProtection.relieve` 在内存警告与 `critical` 时释放模型 + Alpine 转录缓存，
   `serious` 时只裁缓存并在引擎空闲时释放；全部只动可再生内存，不删用户文件。
7. **Linux 输出有界、不丢字、停止及时**：`AlpineLimits` 给出两档硬上限；待发缓冲攒满立即交付（不丢尾部）；
   节流边界只交付完整 UTF-8 前缀，裁剪末尾时丢掉无主续字节；`stop()` 仍走原子取消。

## 明确的边界（没有验证的部分）

- 未在本机编译：`swiftc`/`xcodebuild` 不在 iSH 里，Swift 语法与类型检查以 CI（codemagic / Xcode）为准。
- 未测真机耗时、帧率、内存峰值或 jetsam 行为；文件里也没有任何这类数字。
- 真推理、真 Linux 会话的能力与错误路径由既有测试各自覆盖（`Tests/GGUF`、`Tests/Alpine`、`Tests/Terminal`）。
