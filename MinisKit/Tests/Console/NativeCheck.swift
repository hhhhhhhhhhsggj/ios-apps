import Foundation

// Run the shipping file interpreter with no access to the app's network or Python bridge.
struct ToolRunner {
    static let shared = ToolRunner()
    func run(name: String, arguments: String) async -> String { fatalError("unexpected bridge \(name)") }
}
struct PythonRunner {
    static let shared = PythonRunner()
    func run(_ code: String) async -> String { fatalError("unexpected Python") }
}
@main struct NativeCheck {
    @MainActor static func main() async throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: dir) }
        let engine = ConsoleInterpreter(root: dir)
        let report = await engine.selfTest()
        print(report)
        guard report.hasPrefix("selftest: 全部通过") else { exit(1) }
        _ = await engine.run("echo test > probe.txt")
        let data = try String(contentsOf: dir.appendingPathComponent("probe.txt"), encoding: .utf8)
        precondition(data.trimmingCharacters(in: .whitespacesAndNewlines) == "test")
    }
}
