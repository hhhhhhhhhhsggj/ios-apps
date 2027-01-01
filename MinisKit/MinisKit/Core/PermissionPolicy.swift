import Foundation

enum PermissionPromptPolicy: Int, CaseIterable, Identifiable {
    case always = 0
    case dangerousOnly = 1
    case never = 2
    var id: Int { rawValue }
    var title: String {
        switch self { case .always: return "每次询问"; case .dangerousOnly: return "仅危险操作询问"; case .never: return "常规操作不询问" }
    }
    var detail: String {
        switch self { case .always: return "需要确认的工具每次弹出选择"; case .dangerousOnly: return "普通完全权限直接执行，删除、安装、Linux、局域网等仍询问"; case .never: return "不影响工作台的敏感操作保护与独立授权；保留路径、超时、取消和越界保护" }
    }
    static var current: Self { Self(rawValue: UserDefaults.standard.object(forKey:"pref.permissionPromptPolicy") as? Int ?? 0) ?? .always }
    static func allowsWithoutPrompt(_ name: String) -> Bool {
        guard current == .never else { return false }
        // 完全权限 + 完全不询问：跳过工具层确认；路径越界、权限不足、系统 API 授权和用户主动 ask_user 仍不可绕过。
        return ToolAccess.level == 2 && name != "ask_user"
    }
}
