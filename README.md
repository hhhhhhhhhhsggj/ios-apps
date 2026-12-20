# Lumo

**一个跑在 iPhone 上的 AI Agent。能对话、能写文件、能跑 Python、能开子 Agent——全部在本地沙盒里完成，不需要服务器。**

<p>
<img alt="platform" src="https://img.shields.io/badge/platform-iOS%2017%2B-black">
<img alt="lang" src="https://img.shields.io/badge/Swift-5.9-orange">
</p>

## 下载 Lumo

[1.3.0 使用与下载说明](DOWNLOAD.md) · 最新安装包请以正式发布页为准。

[**下载最新版 IPA**](https://github.com/hhhhhhhhhhsggj/ios-apps/releases/latest/download/Lumo-unsigned.ipa) · [版本说明与校验值](https://github.com/hhhhhhhhhhsggj/ios-apps/releases/latest) · [历史版本](https://github.com/hhhhhhhhhhsggj/ios-apps/releases)

适用于 iOS 17 及以上。请先备份数据，然后使用自己的有效证书重新签名（包括内嵌框架），再通过 SideStore、AltStore 或兼容签名工具安装。源码分支的更新不会自动进入已发布的 IPA，具体功能以发布页所列提交为准。

---

## 这是什么

Lumo 不是一个套壳聊天 App。它把一整套 Agent 工具链塞进了 iOS 沙盒：

- 模型能**调用工具**（读写文件、执行命令、跑 Python、开浏览器、查日历）
- 能**自己派子 Agent** 并行干活
- 能**看见自己的思考过程**
- 有**控制台**和**代码编辑器**，能直接跑工作区里的脚本

没有服务器中转，API Key 只存在系统钥匙串里。

## 功能

### 对话

| 能力 | 说明 |
|---|---|
| 流式输出 | OpenAI 兼容走 SSE，逐字出字；思考内容同步流式 |
| 思考过程 | DeepSeek `reasoning_content` / Claude `thinking` / Gemini `thought` 全部解析，气泡内折叠 |
| 多模型 | OpenAI 兼容（DeepSeek / Moonshot / 硅基流动 / Ollama…）、Anthropic、Gemini |
| 上下文压缩 | 快到上限时**由模型自己写摘要**，原始消息一条不删 |
| 多会话 | 搜索、复制、批量删除、导出 Markdown、单条导出 |
| 语音输入 | 设备端识别，边说边出字 |
| 批量处理 | 一次喂多条任务，并发跑完，结果一键复制 |

### 工具（37 个）

```
文件    fs_read  fs_write  fs_edit  fs_search  fs_list
执行    console_exec  python_exec  js_eval
联网    web_search  web_read  http_request  browser_*
系统    clipboard  speak  device_info  location  ocr
时间    calendar_*  reminder_*  notify
扩展    spawn_subagent  subagent_wait  skill_write  plugin_write  ask_user
```

模型可以**自己建技能**（`skill_write`）、**自己写插件**（`plugin_write`），装完立刻能用。

### 开发工具

- **控制台**：真 bash（washm WASM）+ 内置解释器双路回退
- **代码编辑器**：跑 `.py` / `.js` / `.sh`，带参数、标准输入、超时保护
- **Python**：CPython 3.12（Pyodide），`sys.argv` 和 `input()` 都可用
- **编码工具箱**：Base64 / URL / Hex / JWT / 时间戳 / MD5 / SHA256
- **正则测试 / Mock 服务 / 响应式预览 / API 调试**

### 其他

- 灵动岛实时状态（正在思考 / 调用工具中）
- 壁纸 + 自动取色主题
- Apple Watch 伴侣（同步密钥后手机不在也能直连）
- 备份与恢复（JSON 导出导入，不含密钥）
- 存储管理（一键重置工作区）

## 技术栈

```
SwiftUI + async/await，无第三方依赖
├─ Core/     LLM 协议、工具执行、Python 运行时、插件系统
├─ Views/    对话、设置、编辑器、控制台、批量、技能
├─ Watch/    watchOS 伴侣（WCSession 同步配置）
└─ Widget/   Live Activity
```

**几个有意思的实现：**

- **Python 运行时**：Pyodide 跑在隐藏的 `WKWebView` 里，通过自定义 URL scheme（`lumo-bundle://`）绕过 `file://` 无法 `fetch` wasm 的限制；结果走 `postMessage` 回传，因为 `evaluateJavaScript` 桥接不了 async Promise
- **bash**：washm 编成 WASM，自写 WASI 实现（内存文件系统 + 完整 fd 表），每条命令重新实例化（WASI 的 `_start` 只能调一次）
- **上下文压缩**：超阈值时先让模型把旧消息压成 300 字摘要，再拼上最近的消息发出去；UI 里历史完整保留

## 构建

不需要 Mac。用 [Codemagic](https://codemagic.io) 云编译：

```bash
# 1. 用 XcodeGen 生成工程
cd MinisKit && xcodegen generate

# 2. 云端构建（见仓库根 codemagic.yaml）
xcodebuild -project MinisKit.xcodeproj -scheme MinisKit \
  -sdk iphoneos -configuration Release \
  CODE_SIGNING_ALLOWED=NO build
```

产物是**未签名 IPA**，用 AltStore / SideStore / 自备证书签后安装。

## 安装

| 方式 | 说明 |
|---|---|
| SideStore | 7 天自动续签，免费 Apple ID，**支持 Watch** |
| 自备证书 | 一次签好，但便宜的共享证书通常没有 watchOS 权限 |
| 开发者账号 | $99/年，不用反复续签 |

## 相关项目

- **[dsh-ios](dsh-ios/)** — DeepSeek Harness 插件运行时（WebView 加载插件市场里的浏览器端插件）

## 说明

- 本项目仅供学习交流，不含任何破解或绕过系统限制的功能
- 侧载 App 的签名、续签、掉签问题与项目无关
- 使用时请遵守各模型服务商的条款

## License

MIT
