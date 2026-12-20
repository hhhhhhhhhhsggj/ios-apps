# Lumo 1.3.0 · iPhone

[下载此版 IPA](https://github.com/hhhhhhhhhhsggj/ios-apps/releases/download/v1.3.0/Lumo-unsigned.ipa) · [版本说明及 SHA-256](https://github.com/hhhhhhhhhhsggj/ios-apps/releases/tag/v1.3.0) · [所有版本](https://github.com/hhhhhhhhhhsggj/ios-apps/releases)

## 安装

iOS 17 或以上。先导出备份，再用自己的证书签名（包括嵌入框架），或通过兼容侧载工具安装。构建产物带临时签名，不是 App Store 安装链接。保留相同签名标识和数据容器，以免丢失历史记录。

## 这版怎么用

- 外观与壁纸：简洁 / 光感、主题色、回复长度。输入时隐藏快捷短语，长文可展开收起。
- 工作区 → 任务撤销与文件交换：按任务倒序撤销有记录的文件写入；遇到文件后来被改动或快照过期就停止。不是事务回滚，不能撤销网络、脚本或系统事件。
- 任务 → 子 Agent：默认只读，主动申请写入权限仅限工作区的允许操作。详情可核对工具、耗时和交付记录。记忆支持逐项隐藏和删除。
- 用量统计 → 预算与路由：配置子任务服务商、每百万 token 费率及检查阈值。仅按已返回的用量估算，不能保证服务商账单上限。
- 在系统「文件」中启用 iSH 提供的位置后，可手动导入脚本或分享文件到 iSH。Lumo 未内置完整 iSH，不自动执行导入内容。参考 [iSH](https://github.com/ish-app/ish) 的文件互操作方式。

第三方模型和联网工具可能向外发送数据；请自行审核授权与插件来源。锁屏时 iOS 可能挂起任务，恢复后检查进度，再使用 `/resume`。
