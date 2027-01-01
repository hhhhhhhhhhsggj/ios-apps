import SwiftUI

enum ToolGuide {
    static let titles: [String:String] = [
        "ai_say":"手动插入消息 / AI 进度", "speak":"朗读文字", "ask_user":"询问用户", "github_search":"搜索开源项目", "github_project":"查看项目与版本", "github_file":"浏览仓库源码",
        "dsh_web_list":"查看网页插件", "dsh_web_open":"打开插件页面", "dsh_web_status":"检查插件状态", "dsh_web_close":"关闭插件页面",
        "fs_read":"读取文件", "fs_list":"查看文件夹", "fs_search":"搜索文件内容", "fs_write":"写入文件", "fs_edit":"替换文本", "fs_tree":"查看目录树", "fs_copy":"复制文件", "fs_delete":"删除文件", "fs_move":"移动文件", "fs_mkdir":"新建文件夹",
        "web_search":"搜索网页", "web_read":"阅读网页", "web_to_markdown":"提取网页正文", "browser_navigate":"浏览网页", "http_request":"请求接口", "open_url":"打开链接", "download_file":"下载文件",
        "python_exec":"运行 Python", "js_eval":"执行 JavaScript", "script_run":"运行共享脚本", "linux_status":"Linux 引擎状态", "guestkit_exec":"运行 GuestKit 虚拟机命令", "linux_exec":"运行 Alpine Linux 命令", "console_exec":"执行命令", "spawn_subagent":"分派子任务", "subagent_wait":"等待子任务", "subagent_list":"查看子任务", "memory_get":"查找记忆", "memory_write":"记录记忆", "skill_read":"读取技能", "skill_list":"查看技能", "weather":"查询天气", "json_tool":"处理 JSON", "diff_text":"比较文本", "image_info":"查看图片信息", "csv_preview":"预览表格", "ocr":"识别文字"
    ]
    static func title(_ name: String) -> String { AppleAgentTools.titles[name] ?? titles[name] ?? name }
    static func example(_ name: String) -> [String:String] {
        switch name {
        case "ai_say": return ["text":"开始核对文件，稍后汇总结果。"]
        case "speak": return ["text":"你好，欢迎使用 Lumo。"]
        case "github_search": return ["query":"markdown language:Swift stars:>100", "limit":"3"]
        case "github_project": return ["repo":"OpenMinis/OpenMinis", "section":"overview"]
        case "github_file": return ["repo":"OpenMinis/OpenMinis", "path":"README.md", "offset":"1"]
        case "dsh_web_open", "dsh_web_status": return ["plugin":"dsh-cyberegg"]
        case "fs_list", "fs_tree": return ["path":"work/"]
        case "fs_read": return ["path":"work/README.md", "offset":"1", "lines":"20"]
        case "fs_search": return ["keyword":"TODO", "path":"work/"]
        case "python_exec": return ["code":"print(sum(range(1, 101)))"]
        case "js_eval": return ["code":"[1,2,3].reduce((a,b) => a+b, 0)"]
        case "linux_exec": return ["command":"uname -m; cat /etc/alpine-release; pwd"]
        case "guestkit_exec": return ["cwd":"/root", "command":"pwd && uname -m"]
        case "linux_status": return [:]
        case "console_exec": return ["command":"pwd"]
        case "json_tool": return ["action":"format", "json":"{\"hello\":\"Lumo\"}"]
        case "diff_text": return ["a":"版本 1", "b":"版本 2"]
        case "web_read", "web_to_markdown", "open_url", "browser_navigate": return ["url":"https://github.com/OpenMinis/OpenMinis"]
        case "web_search": return ["query":"OpenMinis iOS GitHub"]
        case "weather": return ["city":"上海"]
        default: return [:]
        }
    }
    static func prompt(_ spec: ToolSpec) -> String {
        switch spec.name {
        case "ai_say": return "先用 ai_say 发一条‘开始核对文件’，然后用 fs_list 列出工作区文件，最后给我总结。"
        case "dsh_web_open": return "用 dsh_web_list 找到已启用的 dsh-cyberegg，再用 dsh_web_open 打开它。如果不能显示，用 dsh_web_status 告诉我原因。"
        case "ask_user": return "用 ask_user 让我选择导出为 Markdown 还是纯文本，等我选好再继续。"
        case "github_search": return "用 github_search 找三个 Swift 的 Markdown 项目，再用 github_project 比较它们的许可证和维护情况。"
        default:
            let examples = example(spec.name)
            let pairs = examples.keys.sorted().map { "\($0)=\(examples[$0] ?? "")" }.joined(separator: "，")
            let need = spec.required.joined(separator: "、")
            let suffix = !pairs.isEmpty ? "，参数：" + pairs : (need.isEmpty ? "" : "，先向我确认参数：" + need)
            return "请使用 \(spec.name)\(suffix)，告诉我实际结果。"
        }
    }
}
