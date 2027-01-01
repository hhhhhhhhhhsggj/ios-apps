# Lumo · 原生 Apple Agent 工具（AppleAgentTools）

本文件对应新增的 12 个本机原生工具：PDF、图片、二维码 / 条码、ZIP 清单、文件夹对比。按未越狱 iPhone 的 App 沙盒设计，尚无真机运行结果，只用 iOS 17 自带的系统框架（PDFKit、Vision、CoreImage、ImageIO、CoreGraphics、CryptoKit），不联网、不调用模型、不打包上传、不引入任何第三方或私有 API。下面的参数都可以直接复制给 Lumo 亲测。

源码位置（相对仓库的 `MinisKit/` 子目录）：

- `MinisKit/Core/AppleAgentTools.swift`：`specs` / `readOnly` / `titles` / `run` 入口，路径边界、写文件闸门、ZIP 清单与文件夹对比
- `MinisKit/Core/AppleAgentToolsMedia.swift`：PDF、图片、二维码 / 条码的 10 个实现
- `Tests/PrivateDev/apple-agent-tools.test.mjs`：契约测试（规格、参数、权限、上限、文档引用）
- `APPLE-TOOLS.md`：本文件

接线由父任务在 `ToolRunner.specs` / `dispatch` / `ToolAccess` / `AgentAudit` / `ToolGuide` 完成，见文末「接线清单」。

## 一、调研参考（公开 GitHub 项目与 Apple 文档）

先读了仓库里已有的工具目录（`Tools.swift`、`ExtraTools.swift`、`SystemTools.swift`、`UtilTools.swift`、`MiniUtilities.swift`、`PublicProjects`），确认已有 `fs_*`、`image_info`、`csv_preview`、`diff_text`、`text_transform`、`ocr`、`hash_text`、`web_to_markdown` 等；缺口集中在「本地二进制文档 / 图片 / 归档」这条线上。再对照 4 个公开开源 Agent：

| 参考项目 | 它有什么 | 对我们的启发 |
| --- | --- | --- |
| [kellyvv/PhoneClaw](https://github.com/kellyvv/PhoneClaw) | 本地 iPhone Agent，内置 Calendar、Reminders、Contacts、Clipboard、Health、图像理解等原生 Skills | 原生 Skill 才是手机 Agent 的差异点；日历 / 提醒 / 剪贴板 / OCR 已被本仓库覆盖，缺的是 PDF、图片变换、二维码、归档这些「文件型」原生能力 |
| [JiangNanGenius/floe-agent](https://github.com/JiangNanGenius/floe-agent) | iPad / iPhone 开源工作区 Agent，官方练习就包含读 PDF、改预算表、处理 zip 数据包（依赖机内 Linux 与 pypdf） | PDF / ZIP 是真实高频需求，但不该为了读一份 PDF 起 Linux：`pdf_text`、`zip_list` 用系统框架直接读，`pdf_merge` / `pdf_extract` 做轻量编辑 |
| [drawthingsai/local-code-community](https://github.com/drawthingsai/local-code-community) | 纯 Swift 的 Mac / iPad / iPhone 本地 Agent，沙盒内自带 shell、Python、Pillow、pypdf、openpyxl | 图片缩放、取色、EXIF、二维码在那边要靠 Pillow 等运行时；这里用 ImageIO / CoreImage / Vision 原生实现，体积和启动成本都低得多 |
| [christopherkarani/Swarm](https://github.com/christopherkarani/Swarm) | Swift 原生 Agent 运行时，用 `@Tool` 宏从类型生成工具 Schema | 印证了「描述 + JSON Schema + 必填」的工具声明方式；本仓库的 `ToolSpec(name:description:parameters:required:)` 与之同构，所以直接沿用 |

Apple API 依据：[PDFKit](https://developer.apple.com/documentation/pdfkit)、[`VNDetectBarcodesRequest`](https://developer.apple.com/documentation/vision/vndetectbarcodesrequest)、[`VNGenerateImageFeaturePrintRequest`](https://developer.apple.com/documentation/vision/vngenerateimagefeatureprintrequest)、[`CIQRCodeGenerator`](https://developer.apple.com/documentation/coreimage/ciqrcodegenerator)、[ImageIO](https://developer.apple.com/documentation/imageio)、[CryptoKit](https://developer.apple.com/documentation/cryptokit)。这些 API 在未越狱设备上无需任何特殊权限或私有 entitlement。

## 二、工具总览

| 工具 | 展示名 | 类型 | 一句话 |
| --- | --- | --- | --- |
| `pdf_text` | PDF 文本提取 | 只读 | 按页读出本地 PDF 的文字层 |
| `pdf_merge` | PDF 合并 | 生成新文件 | 2–8 个 PDF 按顺序合并 |
| `pdf_extract` | PDF 拆页 | 生成新文件 | 按页范围抽出若干页另存 |
| `pdf_render` | PDF 转图片 | 生成新文件 | 把某一页渲染成 PNG / JPEG |
| `image_resize` | 图片缩放与格式转换 | 生成新文件 | 改宽高或只换格式（JPEG / PNG） |
| `image_exif` | 照片 EXIF 信息 | 只读 | 相机、镜头、曝光、方向、DPI、GPS |
| `image_palette` | 提取图片调色板 | 只读 | 主色 HEX / RGB / 占比 |
| `image_similarity` | 图片相似度（Vision） | 只读 | 2–4 张图两两特征距离 |
| `barcode_scan` | 二维码 / 条码识别 | 只读 | Vision 识别图片里的码 |
| `qr_create` | 生成二维码 | 生成新文件 | 文字生成二维码 PNG（可设纠错等级） |
| `zip_list` | 压缩包清单（ZIP） | 只读 | 读中央目录列出条目，不解压 |
| `dir_compare` | 文件夹对比 | 只读 | 两个文件夹的新增 / 缺失 / 改动清单 |

`readOnly` 集合 = 上表 7 个只读工具；另外 5 个会生成文件，必须走确认闸门。`titles` 提供上表中文名，供 ToolGuide / AgentAudit 直接取用。实现入口：[`run(_:_:)`](`AppleAgentTools.swift:146` [`run`](minis://workspace/ios-apps/MinisKit/MinisKit/Core/AppleAgentTools.swift))。

## 三、安全模型与硬上限

1. **输入只认 `work/`**：所有路径都先交给 `ToolPath`，要求 `area == "work"`、不含 `..`、不含隐藏文件（`.` 开头）、控制字符；`ToolPath.url` 会逐段检查符号链接；再用 `resourceValues` 确认是**普通文件**（`isRegularFile`，排除目录、符号链接、FIFO、设备），并校验大小上限。实现：[`workFile`](`AppleAgentTools.swift:246` [`workFile`](minis://workspace/ios-apps/MinisKit/MinisKit/Core/AppleAgentTools.swift))。
2. **上限（硬编码常量，超限直接 `error:`）**：
   - 输入文件：图片 / PDF / ZIP 各 ≤ 40 MB；
   - 图片：单边 ≤ 12000 px 且 ≤ 6000 万像素（防解压炸弹）；缩放输出单边 ≤ 4096 px 且 ≤ 1600 万像素；PDF 渲染 ≤ 800 万像素、高 ≤ 4096；
   - PDF：整本 ≤ 400 页；单次提取 / 渲染 ≤ 30 页，拆页 ≤ 60 页，合并 2–8 个文件；
   - 文本：`pdf_text` 返回 400–20000 字（默认 6000）；二维码内容 ≤ 1200 字节；相似度一次 2–4 张图；
   - ZIP：只读尾部 64 KB + 中央目录（目录 ≤ 8 MB、最多扫描 20000 条），不解压、不落盘；
   - 文件夹对比：每侧最多 4000 个条目，差异最多列 500 条；
   - 生成文件：单次结果 ≤ 32 MB。
3. **生成文件四道闸**（[`commitNewFile`](`AppleAgentTools.swift:329` [`commitNewFile`](minis://workspace/ios-apps/MinisKit/MinisKit/Core/AppleAgentTools.swift))）：
   - 只允许**主任务**（`RunScope.child == nil`，子 Agent 不能写文件）；
   - 只允许 **`ToolAccess.level >= 1`**（只读模式下直接拒绝）；
   - **必须经 `AskBus` 弹「允许写入 / 取消」**：用户点取消、任务被取消、或确认期间权限变化，都返回 `error: 用户未批准，未写入任何文件`；
   - **并发 + 不覆盖**：`NSLock` 保护的 `WriteGate` 按标准化路径占位（等待确认期间也占位），确认前、确认后各查一次「文件是否已存在」，写入用 `Data.write(options: .withoutOverwriting)`，写完核对字节数。输出只能是 `work/` 下的**新**文件，扩展名白名单（PDF / PNG / JPG）。
4. **不联网、不读他人数据**：源码里没有 `URLSession` / `URLRequest` / 上传 / 模型调用，只读 `work/` 内用户指定的单个文件；EXIF 里的 GPS 只在本机回显并明确提示。
5. **非主线程**：图片与 PDF 全部用 CoreGraphics / ImageIO / PDFKit / Vision 的线程安全路径，不需要 `UIKit`，也不抢占主线程；只有 `AskBus` 的确认框由框架切到 MainActor。

## 四、逐项说明与亲测参数

> 说明：`work/` 是 Lumo 的工作区。所有路径都相对 App 沙盒的 `Documents/work/`；`work/xxx` 与 `xxx` 等价，但建议写全 `work/`。生成类工具的输出文件名**必须不存在**，否则会直接报错，不会覆盖。

### pdf_text · PDF 文本提取

- 作用：按页读出本地 PDF 的文字层，返回页数、标题和每页文字；不联网、不写文件。
- 权限：只读（`ToolAccess` 0 级即可）。
- 限制：只接受 `.pdf`；文件 ≤ 40 MB、整本 ≤ 400 页；单次最多读 30 页；默认前 5 页；返回 400–20000 字（默认 6000，超出会注明已截断）；加密 PDF 直接拒绝。
- 实现：`AppleAgentToolsMedia.swift:13` [`pdfText`](minis://workspace/ios-apps/MinisKit/MinisKit/Core/AppleAgentToolsMedia.swift)
- 亲测参数：

```json
{"path": "work/demo.pdf", "pages": "1-2", "max_chars": 4000}
```

- 预期：首行 `PDF：work/demo.pdf · 共 N 页 · …`，随后 `--- 第 1 页 ---` 及正文；扫描件会提示「本页没有可选中的文字…用 pdf_render 转图后交给 ocr」。

### pdf_merge · PDF 合并

- 作用：把 2–8 个 PDF 按给定顺序合并成一个新 PDF，写入 `work/` 下的新文件。
- 权限：生成文件 → 主任务 + 标准及以上权限 + 弹窗确认。
- 限制：仅 `.pdf`；每个 ≤ 40 MB；合计 ≤ 400 页；合并后重新打开核对页数，核对失败不写盘；输出 ≤ 32 MB；不覆盖已有文件。
- 实现：`AppleAgentToolsMedia.swift:62` [`pdfMerge`](minis://workspace/ios-apps/MinisKit/MinisKit/Core/AppleAgentToolsMedia.swift)
- 亲测参数：

```json
{"paths": "work/a.pdf\nwork/b.pdf", "output": "work/merged.pdf"}
```

- 预期：弹出「生成新文件 work/merged.pdf？合并 PDF …」→ 点「允许写入」后返回 `已生成 work/merged.pdf · …（新文件，未覆盖任何已有内容）`，并追加 `a.pdf（…） + b.pdf（…） → 共 N 页`。之后用 `pdf_text {"path":"work/merged.pdf"}` 可读回合并结果做闭环验证。

### pdf_extract · PDF 拆页

- 作用：按页范围从本地 PDF 抽出若干页，另存为新 PDF（先整本插入再删掉不要的页，保留页序与注释）。
- 权限：生成文件 → 主任务 + 标准及以上权限 + 弹窗确认。
- 限制：仅 `.pdf`、≤ 40 MB、整本 ≤ 400 页；单次最多 60 页；`pages` 必填（如 `1-2,8`）；输出扩展名只能是 `.pdf`；不覆盖。
- 实现：`AppleAgentToolsMedia.swift:101` [`pdfExtract`](minis://workspace/ios-apps/MinisKit/MinisKit/Core/AppleAgentToolsMedia.swift)
- 亲测参数：

```json
{"path": "work/demo.pdf", "pages": "1", "output": "work/demo-p1.pdf"}
```

- 预期：确认后返回 `已生成 work/demo-p1.pdf · …`，追加 `demo.pdf 第 1 页 → 1 页`。

### pdf_render · PDF 转图片

- 作用：把 PDF 的某一页用 CoreGraphics 渲染成 PNG / JPEG（白底），可配合已有 `ocr` 读扫描件。
- 权限：生成文件 → 主任务 + 标准及以上权限 + 弹窗确认。
- 限制：仅 `.pdf`、≤ 40 MB；`page` 从 1 开始并自动夹在页数内；`width` 320–2048（默认 1200，高度按比例）；输出 ≤ 800 万像素、高 ≤ 4096；`output` 只能是 `.png` / `.jpg` / `.jpeg` 且不能已存在。
- 实现：`AppleAgentToolsMedia.swift:134` [`pdfRender`](minis://workspace/ios-apps/MinisKit/MinisKit/Core/AppleAgentToolsMedia.swift)
- 亲测参数：

```json
{"path": "work/demo.pdf", "page": 1, "width": 1200, "output": "work/demo-p1.png"}
```

- 预期：确认后返回 `已生成 work/demo-p1.png · …`，追加 `PDF 第 1/5 页 · 1200×1697 像素 · 白底`；随后 `{"path":"work/demo-p1.png"}` 交给 `ocr` 可识别文字。

### image_resize · 图片缩放与格式转换

- 作用：按 `width` / `height` 缩放，或只给 `output` 换格式（JPEG ↔ PNG）；JPEG 用白底避免透明变黑。
- 权限：生成文件 → 主任务 + 标准及以上权限 + 弹窗确认。
- 限制：输入图片 ≤ 40 MB、单边 ≤ 12000 px 且 ≤ 6000 万像素（JPEG / PNG / HEIC / GIF 等系统格式）；只给 `width` 或只给 `height` 时按比例；同时给两个值时按该尺寸拉伸；输出单边 ≤ 4096 px、≤ 1600 万像素；`quality` 0.2–1.0（默认 0.85，仅 JPEG）；`output` 只能是 `.png` / `.jpg` / `.jpeg`，不能已存在。
- 实现：`AppleAgentToolsMedia.swift:179` [`imageResize`](minis://workspace/ios-apps/MinisKit/MinisKit/Core/AppleAgentToolsMedia.swift)
- 亲测参数：

```json
{"path": "work/photo.jpg", "width": 1280, "quality": 0.82, "output": "work/photo-1280.jpg"}
```

- 预期：确认后返回 `已生成 work/photo-1280.jpg · …`，追加 `4032×3024 → 1280×960 · JPG · …`。

### image_exif · 照片 EXIF 信息

- 作用：只读解析 EXIF / TIFF / GPS：相机、镜头、拍摄时间、曝光（快门 / 光圈 / ISO / 焦距 / 等效焦距 / 闪光灯）、方向、色彩模型与配置文件、DPI、软件、GPS 坐标。
- 权限：只读。
- 限制：仅 `work/` 内图片，≤ 40 MB；只读第 0 帧（GIF / Live Photo 只看首帧）；没有任何 EXIF 时给出说明而不是报错；GPS 只在本机回显，绝不上传。
- 实现：`AppleAgentToolsMedia.swift:216` [`imageEXIF`](minis://workspace/ios-apps/MinisKit/MinisKit/Core/AppleAgentToolsMedia.swift)
- 亲测参数：

```json
{"path": "work/photo.jpg"}
```

- 预期：`图片：work/photo.jpg · 4032×3024 · JPEG · …`、`相机：Apple iPhone 15 Pro`、`曝光：1/120 s · f/1.78 · ISO 64 · 6.86 mm`、`方向：6（顺时针 90°）`，有定位信息时还有 `GPS：31.230400, 121.473700（…只在本机读取，不会上传）`。

### image_palette · 提取图片调色板

- 作用：把图片缩到 96 px 内采样，按 4 bit/通道分桶求平均色，去掉相近色后给出主色 HEX、RGB 和像素占比。
- 权限：只读。
- 限制：仅 `work/` 内图片，≤ 40 MB、6000 万像素；`count` 2–8（默认 5）；透明像素（alpha ≤ 24）跳过，全透明图片报错；采样步长固定，结果是「主色参考」而不是逐像素精确统计。
- 实现：`AppleAgentToolsMedia.swift:303` [`imagePalette`](minis://workspace/ios-apps/MinisKit/MinisKit/Core/AppleAgentToolsMedia.swift)
- 亲测参数：

```json
{"path": "work/photo.jpg", "count": 5}
```

- 预期：`1. #F2F2F2 · 41% · rgb(242, 242, 242)` 这样的多行输出，每行一色。

### image_similarity · 图片相似度（Vision）

- 作用：用 Vision 的 `VNGenerateImageFeaturePrintRequest` 给每张图算特征，再两两算距离，用于找重复图、挑近似素材。
- 权限：只读。
- 限制：`paths` 2–4 张图（每行一个），每张 ≤ 40 MB；内部按 1024 px 缩略图算特征；距离是特征空间数值（同一张图约 0，越小越相似），**不是百分比**，不同内容之间没有绝对阈值；不联网。
- 实现：`AppleAgentToolsMedia.swift:379` [`imageSimilarity`](minis://workspace/ios-apps/MinisKit/MinisKit/Core/AppleAgentToolsMedia.swift)
- 亲测参数：

```json
{"paths": "work/photo-a.jpg\nwork/photo-b.jpg"}
```

- 预期：`photo-a.jpg ↔ photo-b.jpg：0.412`（数字随图片变化）。

### barcode_scan · 二维码 / 条码识别

- 作用：用 Vision `VNDetectBarcodesRequest` 识别图片里的二维码与一维码，给出类型、内容、归一化位置和置信度。
- 权限：只读。
- 限制：仅 `work/` 内图片，≤ 40 MB、6000 万像素；按 4096 px 缩略图识别；最多列 20 个码，内容截断到 600 字；支持 QR、EAN-8/13、UPC-E、Code 39/93/128、ITF、PDF417、Aztec、DataMatrix，太小 / 反光 / 模糊会识别失败。
- 实现：`AppleAgentToolsMedia.swift:422` [`barcodeScan`](minis://workspace/ios-apps/MinisKit/MinisKit/Core/AppleAgentToolsMedia.swift)
- 亲测参数：

```json
{"path": "work/qr.png"}
```

- 预期：`1. QR：https://example.com` + `位置：左上角约 x=32%、y=41%…，置信度 1.00`；识别不到时明确列出支持的类型。可先用 `qr_create` 生成 `work/qr.png` 再跑这条，验证闭环。

### qr_create · 生成二维码

- 作用：用 CoreImage `CIQRCodeGenerator` 生成二维码，白底、4 模块静区、整数倍放大保证边缘锐利，输出 PNG。
- 权限：生成文件 → 主任务 + 标准及以上权限 + 弹窗确认。
- 限制：`text` 必填且 ≤ 1200 字节（超出滤波器的容量会报错）；`size` 128–1024（默认 360，实际像素是「模块数 + 8 静区」的整数倍，可能略小于 `size`）；`level` 为 `L` / `M` / `Q` / `H`（默认 `M`）；`output` 只能是 `.png` 且不能已存在；输出 ≤ 2048 px。
- 实现：`AppleAgentToolsMedia.swift:454` [`qrCreate`](minis://workspace/ios-apps/MinisKit/MinisKit/Core/AppleAgentToolsMedia.swift)
- 亲测参数：

```json
{"text": "https://example.com", "size": 360, "level": "M", "output": "work/qr.png"}
```

- 预期：确认后返回 `已生成 work/qr.png · …`，追加 `333×333 PNG · 纠错 M · 编码 19 字节`。再用 `barcode_scan {"path":"work/qr.png"}` 应读回 `https://example.com`。

### zip_list · 压缩包清单（ZIP）

- 作用：只读 ZIP 的 End of Central Directory 和中央目录，列出条目名、原始大小、压缩方式（存储 / deflate）、是否加密，并汇总压缩率；不解压、不写文件。
- 权限：只读。
- 限制：只接受 ZIP 容器：`.zip` / `.docx` / `.xlsx` / `.pptx` / `.epub`；文件 ≤ 40 MB；ZIP64 不支持（会明确提示）；中央目录 ≤ 8 MB、最多扫描 20000 条；`limit` 1–200（默认 40）；条目名含 `..` 或以 `/` 开头会标 `⚠ 路径可疑`。
- 实现：`AppleAgentTools.swift:568` [`zipList`](minis://workspace/ios-apps/MinisKit/MinisKit/Core/AppleAgentTools.swift)
- 亲测参数：

```json
{"path": "work/sample.zip", "limit": 40}
```

- 预期：`压缩包：work/sample.zip · … · 声明 N 个条目，解析到 N 个`、`原始大小合计 … · 压缩后 … · 压缩率 …%`，然后逐条 `1. 3.2 KB · deflate  docs/report.txt`。文件不是 ZIP 时返回 `error: … 不是标准 ZIP…`。

### dir_compare · 文件夹对比

- 作用：把 `work/` 下两个文件夹按相对路径对齐，列出「仅 A」「仅 B」「内容不同」；内容差异用大小 + SHA256 判断。
- 权限：只读。
- 限制：两侧都必须是 `work/` 下的文件夹（经 `ToolPath`，拒绝符号链接与隐藏文件）；每侧最多 4000 个条目；只比普通文件，跳过隐藏文件与符号链接；≤ 2 MB 的文件比整文件 SHA256，更大的比「大小 + 首 2 MB 的 SHA256」；`max` 20–500（默认 200）。
- 实现：`AppleAgentTools.swift:679` [`dirCompare`](minis://workspace/ios-apps/MinisKit/MinisKit/Core/AppleAgentTools.swift)
- 亲测参数：

```json
{"a": "work/folder-a", "b": "work/folder-b", "max": 200}
```

- 预期：`目录对比：work/folder-a ↔ work/folder-b`、`A 有 … 个文件 · B 有 … 个文件 · 相同 … · 内容不同 … · 仅 A … · 仅 B …`，随后 `· [仅 B] new.txt — 120 B`、`· [不同] notes.md — 1.2 KB → 2.4 KB`；完全一致时输出「两边文件清单与内容完全一致，没有差异。」

## 五、亲测流程（真机，无需越狱）

1. **准备样例**：把 1 个有文字层的 PDF（可先用「文件」App 导出）、1 张手机照片（HEIC / JPEG）、1 个 ZIP、1 张二维码截图放进 Lumo 的 `work/`（工作区文件页导入，或已有 `download_file` 工具下载到 `work/`）。没有 PDF 时，可先 `pdf_text` → 报错「work/ 里找不到 demo.pdf」，再换真实文件名。
2. **先跑只读工具**（只读权限即可）：`zip_list` → `pdf_text` → `image_exif` → `image_palette` → `barcode_scan`。这些不会弹窗、不会产生文件。
3. **再跑生成类工具**（先在工具箱切到「标准」或「完全」权限）：`qr_create` → `pdf_render` → `image_resize` → `pdf_extract` → `pdf_merge`。每次都会弹「允许写入 / 取消」。
4. **闭环验证**：
   - `qr_create` 生成 `work/qr.png` → `barcode_scan {"path": "work/qr.png"}` 读回同一段文字；
   - `pdf_render` 生成 `work/demo-p1.png` → 已有 `ocr {"path": "work/demo-p1.png"}` 识别页面文字；
   - `pdf_merge` 生成 `work/merged.pdf` → `pdf_text {"path": "work/merged.pdf"}` 核对页数与内容；
   - 把同一批文件分别复制到 `work/folder-a`、`work/folder-b`，改其中一份并新增一个文件 → `dir_compare` 应报「仅 B」和「内容不同」。
5. **负例（都应被拒绝，且不产生任何文件）**：
   - 越界 / 链接：`pdf_text` 传 `{"path":"../secret.pdf"}`、`{"path":"work/../../etc/hosts"}`、`{"path":"work/link.pdf"}`（`link.pdf` 是指向别处的软链）、`{"path":"work/.hidden.pdf"}`、`{"path":"other/dir"}`；
   - 覆盖：`output` 传一个已经存在的文件名 → `error: … 已存在；本工具只新增文件、不覆盖…`；
   - 取消：弹窗点「取消」或上滑关掉 → `error: 用户未批准，未写入任何文件`，`work/` 里不应出现新文件；
   - 权限：切到「只读」后调用任意生成类工具 → `error: 生成文件需要「标准」或「完全」权限…`；
   - 上限：给 `pdf_render` 传 `"width": 99999`（被夹到 2048）、`image_resize` 传 `"width": 5000`（报超 4096）、`zip_list` 传一个 50 MB 的 zip（报超 40 MB）、`image_similarity` 传 5 个路径（报需要 2–4 张）；
   - 并发：两个会话同时对同一 `output` 弹窗，第二个会得到 `error: 另一个任务正在写入 …` 或确认后 `error: 确认期间 … 已被创建…`。
6. **子任务隔离**：用 `spawn_subagent` 里调用任意生成类工具，应返回 `error: 生成文件需要主任务；子任务不能写文件`。

## 六、接线与限制

已接 `ToolRunner`、`ToolAccess`、`ToolGuide`、工具列表、工具日志和调用分发。写操作交互确认、默认不覆盖。子任务执行层拒绝这组工具。只读操作不等于任意文件都能访问，需先将文件复制到 work/，上线前仍需实机核对中文 PDF、方向旋转、超限拒绝和错误提示。

## 七、验证

在 `MinisKit/` 目录运行：

```sh
node /tmp/swiftcheck/parse.mjs MinisKit/Core/AppleAgentTools.swift MinisKit/Core/AppleAgentToolsMedia.swift
node --test --test-concurrency=1 Tests/PrivateDev/apple-agent-tools.test.mjs
```

测试覆盖：12 个规格与参数 / 必填契约、`readOnly` 与 `titles` 全覆盖、`run` 的 case 数与 `default: return nil`、只读工具零写盘、写工具必须 `await commitNewFile`、`commitNewFile` 的主任务 + 权限 + 取消 + 确认 + 并发 + 不覆盖顺序、`workFile` 的 `work/` 边界与普通文件校验、禁用网络 / 上传 / 私有 API / 第三方 import、全部上限常量及引用、以及**文档里每个工具的「文件:行号」引用是否真的落在实现函数定义行**、JSON 测试参数是否为声明过的参数并包含必填项。
