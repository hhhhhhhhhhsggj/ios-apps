import Foundation
import Darwin

// 本机开发 HTTP 服务的独立行为测试（不依赖 App / SwiftUI / UIKit）。
// 编译运行（macOS，使用系统 Network.framework）：
//   xcrun --sdk macosx swiftc -parse-as-library \
//     MinisKit/Core/DevHTTPServer.swift Tests/DevServer/DevServerCheck.swift -o /tmp/devserver-check
//   /tmp/devserver-check
// 覆盖：默认不启动、仅回环监听、端口可设、MIME、GET/HEAD、大文件分块、目录重定向、
//       路径越界/编码绕过/符号链接/隐藏文件拒绝、Host 校验、方法限制、
//       /api/health 与 /api/files 真实状态、日志脱敏、并发上限、请求头超时、
//       停止/重启、局域网确认与令牌/ Cookie 访问控制、随机令牌轮换。

struct TestFailure: Error, CustomStringConvertible {
    let message: String
    var description: String { message }
}

struct RawResponse {
    let status: Int
    let headers: [String: String]
    let body: Data
    var text: String { String(decoding: body, as: UTF8.self) }
}

@main
struct DevServerCheck {
    static func main() throws {
        do {
            try run()
            print("devserver-check: 全部通过")
        } catch {
            fputs("devserver-check: 失败 - \(error)\n", stderr)
            exit(1)
        }
    }

    // MARK: 断言

    static func expect(_ condition: Bool, _ message: String, line: UInt = #line) throws {
        if !condition {
            throw TestFailure(message: "第 \(line) 行断言失败：\(message)")
        }
    }

    // MARK: 原始 socket 客户端

    static func connectSocket(port: UInt16, timeout: TimeInterval = 3) -> Int32 {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        if fd < 0 { return -1 }
        var tv = timeval(tv_sec: Int(timeout), tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var noSigPipe: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let rc = withUnsafePointer(to: &addr) { pointer -> Int32 in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                connect(fd, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if rc != 0 {
            close(fd)
            return -1
        }
        return fd
    }

    static func rawRequest(port: UInt16, _ raw: String, timeout: TimeInterval = 5) throws -> RawResponse {
        let fd = connectSocket(port: port, timeout: timeout)
        guard fd >= 0 else { throw TestFailure(message: "无法连接 127.0.0.1:\(port)") }
        defer { close(fd) }
        let bytes = Array(raw.utf8)
        var sent = 0
        while sent < bytes.count {
            let n = bytes[sent...].withUnsafeBytes { Darwin.send(fd, $0.baseAddress, $0.count, 0) }
            if n <= 0 { break }
            sent += n
        }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 65536)
        while true {
            let n = buffer.withUnsafeMutableBytes { Darwin.recv(fd, $0.baseAddress, $0.count, 0) }
            if n <= 0 { break }
            data.append(buffer, count: n)
        }
        return try parseResponse(data)
    }

    static func parseResponse(_ data: Data) throws -> RawResponse {
        guard let marker = data.range(of: Data("\r\n\r\n".utf8)) else {
            throw TestFailure(message: "响应缺少头部结束标记：\(String(decoding: data.prefix(200), as: UTF8.self))")
        }
        let head = String(decoding: data[..<marker.lowerBound], as: UTF8.self)
        let lines = head.components(separatedBy: "\r\n")
        guard let first = lines.first else { throw TestFailure(message: "空响应") }
        let parts = first.split(separator: " ")
        guard parts.count >= 2, let status = Int(parts[1]) else {
            throw TestFailure(message: "状态行非法：\(first)")
        }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = String(line[..<colon]).trimmingCharacters(in: .whitespaces).lowercased()
            let value = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            headers[key] = value
        }
        let body = Data(data[marker.upperBound...])
        return RawResponse(status: status, headers: headers, body: body)
    }

    static func request(port: UInt16, method: String = "GET", path: String, host: String? = nil, headers: [String: String] = [:]) throws -> RawResponse {
        var lines = ["\(method) \(path) HTTP/1.1"]
        if let host = host { lines.append("Host: \(host)") }
        lines.append("Connection: close")
        for key in headers.keys.sorted() {
            if let value = headers[key] { lines.append("\(key): \(value)") }
        }
        lines.append("")
        lines.append("")
        return try rawRequest(port: port, lines.joined(separator: "\r\n"))
    }

    static func openStalled(port: UInt16, partial: String = "GET / HTTP/1.1\r\nHost: 127.0.0.1\r\n") -> Int32 {
        let fd = connectSocket(port: port)
        precondition(fd >= 0, "stalled connect")
        let bytes = Array(partial.utf8)
        _ = bytes.withUnsafeBytes { Darwin.send(fd, $0.baseAddress, $0.count, 0) }
        return fd
    }

    static func socketClosed(fd: Int32, timeout: TimeInterval = 2) -> Bool {
        var tv = timeval(tv_sec: Int(timeout), tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var buffer = [UInt8](repeating: 0, count: 256)
        let n = buffer.withUnsafeMutableBytes { Darwin.recv(fd, $0.baseAddress, $0.count, 0) }
        return n <= 0
    }

    // MARK: 主流程

    static func run() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("devserver-check-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: base) }
        let work = base.appendingPathComponent("work", isDirectory: true)
        let sites = work.appendingPathComponent("Sites", isDirectory: true)
        try fm.createDirectory(at: sites.appendingPathComponent("assets"), withIntermediateDirectories: true)

        let indexHTML = Data("<h1>hello dev server</h1>".utf8)
        try indexHTML.write(to: sites.appendingPathComponent("index.html"))
        try Data("body{color:red}".utf8).write(to: sites.appendingPathComponent("style.css"))
        try Data("console.log('hi')".utf8).write(to: sites.appendingPathComponent("app.js"))
        try Data("{\"ok\":true}".utf8).write(to: sites.appendingPathComponent("data.json"))
        try Data("plain".utf8).write(to: sites.appendingPathComponent("file.unknownext"))
        try Data("<p>assets index</p>".utf8).write(to: sites.appendingPathComponent("assets/index.html"))
        try Data("hidden".utf8).write(to: sites.appendingPathComponent(".env"))
        try Data("secret-outside".utf8).write(to: work.appendingPathComponent("secret.txt"))
        try fm.createSymbolicLink(at: sites.appendingPathComponent("leak.txt"), withDestinationURL: work.appendingPathComponent("secret.txt"))
        try fm.createSymbolicLink(at: sites.appendingPathComponent("leakdir"), withDestinationURL: work)
        try fm.createSymbolicLink(at: sites.appendingPathComponent("inside-link.html"), withDestinationURL: sites.appendingPathComponent("index.html"))

        let largeSize = 1024 * 1024 + 123
        var large = Data(count: largeSize)
        large.withUnsafeMutableBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            for i in 0..<bytes.count { bytes[i] = UInt8((i * 31 + 7) % 251) }
        }
        try large.write(to: sites.appendingPathComponent("large.bin"))

        // 0) 单例默认不启动，stop 幂等
        let sharedSnap = DevHTTPServer.shared.snapshot()
        try expect(!sharedSnap.isRunning, "shared 默认不应在运行")
        try expect(sharedSnap.port == 0 && sharedSnap.token == nil, "shared 默认不应有端口/令牌")
        DevHTTPServer.shared.stop()
        try expect(!DevHTTPServer.shared.snapshot().isRunning, "shared.stop 后仍不应运行")

        // 1) 缺失 Sites 时启动只创建 work/Sites；站点根为符号链接时拒绝启动
        let freshWork = base.appendingPathComponent("fresh/work", isDirectory: true)
        let fresh = DevHTTPServer(workRoot: freshWork)
        let freshPort = try fresh.start(port: 0, exposure: .loopbackOnly)
        try expect(freshPort > 0, "应自动分配端口")
        var isDir: ObjCBool = false
        try expect(fm.fileExists(atPath: freshWork.appendingPathComponent("Sites").path, isDirectory: &isDir) && isDir.boolValue, "启动时只创建 work/Sites")
        try expect(!fm.fileExists(atPath: freshWork.appendingPathComponent("other").path), "不应创建其它目录")
        let freshResp = try request(port: freshPort, path: "/", host: "127.0.0.1:\(freshPort)")
        try expect(freshResp.status == 404, "空 Sites 访问根应 404")
        let emptyFiles = try request(port: freshPort, path: "/api/files", host: "127.0.0.1:\(freshPort)")
        let emptyObj = try JSONSerialization.jsonObject(with: emptyFiles.body) as? [String: Any]
        try expect((emptyObj?["count"] as? Int) == 0, "空 Sites 清单应为 0")
        fresh.stop()

        let outside = base.appendingPathComponent("outside", isDirectory: true)
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
        try Data("outside".utf8).write(to: outside.appendingPathComponent("index.html"))
        let symlinkWork = base.appendingPathComponent("symwork", isDirectory: true)
        try fm.createDirectory(at: symlinkWork, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: symlinkWork.appendingPathComponent("Sites"), withDestinationURL: outside)
        let symServer = DevHTTPServer(workRoot: symlinkWork)
        var symlinkRejected = false
        do {
            _ = try symServer.start(port: 0, exposure: .loopbackOnly)
        } catch {
            symlinkRejected = true
        }
        try expect(symlinkRejected, "work/Sites 为符号链接时必须拒绝启动")
        try expect(!symServer.snapshot().isRunning, "拒绝启动后不应运行")

        // 2) 本机服务器
        let server = DevHTTPServer(workRoot: work, maxConcurrency: 2, headerTimeout: 0.4, sendTimeout: 5, chunkSize: 64 * 1024, maxLogs: 100)
        let port = try server.start(port: 0, exposure: .loopbackOnly)
        try expect(port >= 1024, "自动分配端口应有效")
        let running = server.snapshot()
        try expect(running.isRunning && running.port == port, "快照应显示运行中")
        try expect(running.localURL == "http://127.0.0.1:\(port)", "本机地址应明确")
        try expect(running.lanURLs.isEmpty && running.token == nil && !running.lanEnabled, "默认应仅本机")
        try expect(running.siteRootLabel == "work/Sites" && running.siteRootReady, "站点根应就绪")
        try expect(running.maxConcurrency == 2 && running.chunkBytes == 64 * 1024, "限制/分块应反映真实配置")

        // 3) 首页与正确 MIME
        let home = try request(port: port, path: "/", host: "127.0.0.1:\(port)")
        try expect(home.status == 200 && home.body == indexHTML, "根路径应返回 index.html")
        try expect(home.headers["content-type"] == "text/html; charset=utf-8", "HTML MIME 错误：\(home.headers["content-type"] ?? "nil")")
        try expect(home.headers["content-length"] == "\(indexHTML.count)", "Content-Length 应正确")
        try expect(home.headers["x-content-type-options"] == "nosniff", "应带 nosniff")
        try expect(home.headers["access-control-allow-origin"] == nil, "不应发送 CORS 头")
        let css = try request(port: port, path: "/style.css", host: "127.0.0.1:\(port)")
        try expect(css.status == 200 && css.headers["content-type"]?.hasPrefix("text/css") == true, "CSS MIME 错误")
        let js = try request(port: port, path: "/app.js", host: "127.0.0.1:\(port)")
        try expect(js.status == 200 && js.headers["content-type"]?.hasPrefix("text/javascript") == true, "JS MIME 错误")
        let json = try request(port: port, path: "/data.json", host: "127.0.0.1:\(port)")
        try expect(json.status == 200 && json.headers["content-type"]?.hasPrefix("application/json") == true, "JSON MIME 错误")
        let unknown = try request(port: port, path: "/file.unknownext", host: "127.0.0.1:\(port)")
        try expect(unknown.status == 200 && unknown.headers["content-type"] == "application/octet-stream", "未知扩展名应为 octet-stream")

        // 4) 目录补斜杠与 index，不列目录
        let noSlash = try request(port: port, path: "/assets", host: "127.0.0.1:\(port)")
        try expect(noSlash.status == 301 && noSlash.headers["location"] == "/assets/", "目录应 301 补斜杠")
        let assetsIndex = try request(port: port, path: "/assets/", host: "127.0.0.1:\(port)")
        try expect(assetsIndex.status == 200 && assetsIndex.text.contains("assets index"), "目录应返回 index.html")
        try expect(!assetsIndex.text.contains("style.css") && !assetsIndex.text.contains("index.html</a>"), "不应列目录")

        // 5) HEAD 与大文件流式分块
        let headLarge = try request(port: port, method: "HEAD", path: "/large.bin", host: "127.0.0.1:\(port)")
        try expect(headLarge.status == 200 && headLarge.body.isEmpty, "HEAD 不应有响应体")
        try expect(headLarge.headers["content-length"] == "\(largeSize)", "HEAD Content-Length 应为完整文件大小")
        try expect(headLarge.headers["content-type"] == "application/octet-stream", "大文件 MIME 错误")
        let getLarge = try request(port: port, method: "GET", path: "/large.bin", host: "127.0.0.1:\(port)", timeout: 15)
        try expect(getLarge.status == 200 && getLarge.body == large, "大文件内容应逐字节一致")
        try expect(getLarge.headers["content-length"] == "\(largeSize)", "GET 大文件 Content-Length 应正确")
        let afterLarge = server.snapshot()
        try expect(afterLarge.streamedFiles >= 1 && afterLarge.chunkedFiles >= 1, "大文件应走分块流式传输")
        try expect(afterLarge.bytesSent >= largeSize, "流量统计应为真实值")
        let headIndex = try request(port: port, method: "HEAD", path: "/index.html", host: "127.0.0.1:\(port)")
        try expect(headIndex.status == 200 && headIndex.body.isEmpty && headIndex.headers["content-length"] == "\(indexHTML.count)", "HEAD 静态文件错误")

        // 6) 路径越界 / 编码绕过 / 符号链接 / 隐藏文件
        let badPaths = [
            "/../secret.txt",
            "/%2e%2e/secret.txt",
            "/assets/../../secret.txt",
            "/..%2fsecret.txt",
            "/%2e%2e%2fsecret.txt",
            "/..%5csecret.txt",
            "/index.html%00.txt",
            "/....//secret.txt"
        ]
        for path in badPaths {
            let resp = try request(port: port, path: path, host: "127.0.0.1:\(port)")
            try expect([400, 403, 404].contains(resp.status), "越界路径 \(path) 应被拒绝，实际 \(resp.status)")
            try expect(!resp.text.contains("secret-outside"), "越界路径 \(path) 泄露了外部文件")
        }
        let doubleEncoded = try request(port: port, path: "/%252e%252e/secret.txt", host: "127.0.0.1:\(port)")
        try expect(doubleEncoded.status == 404 || doubleEncoded.status == 403, "双重编码不应逃逸")
        try expect(!doubleEncoded.text.contains("secret-outside"), "双重编码泄露了外部文件")
        for path in ["/leak.txt", "/leakdir/secret.txt", "/inside-link.html", "/.env"] {
            let resp = try request(port: port, path: path, host: "127.0.0.1:\(port)")
            try expect(resp.status == 403, "\(path) 应返回 403，实际 \(resp.status)")
            try expect(!resp.text.contains("secret-outside"), "\(path) 泄露了符号链接目标")
        }

        // 7) Host 校验
        let evilHost = try request(port: port, path: "/", host: "evil.example")
        try expect(evilHost.status == 403, "未知 Host 应 403")
        let missingHost = try rawRequest(port: port, "GET / HTTP/1.1\r\nConnection: close\r\n\r\n")
        try expect(missingHost.status == 400, "缺少 Host 应 400")
        let localhostHost = try request(port: port, path: "/", host: "localhost:\(port)")
        try expect(localhostHost.status == 200, "localhost Host 应允许")
        let dupHost = try rawRequest(port: port, "GET / HTTP/1.1\r\nHost: 127.0.0.1\r\nHost: evil.example\r\nConnection: close\r\n\r\n")
        try expect(dupHost.status == 400, "重复 Host 应 400")

        // 8) 方法限制与不接受请求体
        let post = try request(port: port, method: "POST", path: "/", host: "127.0.0.1:\(port)")
        try expect(post.status == 405 && post.headers["allow"] == "GET, HEAD", "POST 应 405 且 Allow 正确")
        try expect(post.headers["access-control-allow-origin"] == nil, "405 不应带 CORS 头")
        let deleteAPI = try request(port: port, method: "DELETE", path: "/api/health", host: "127.0.0.1:\(port)")
        try expect(deleteAPI.status == 405, "DELETE 应 405")
        let options = try request(port: port, method: "OPTIONS", path: "/", host: "127.0.0.1:\(port)")
        try expect(options.status == 405, "OPTIONS 应 405")
        let withBody = try rawRequest(port: port, "GET / HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Length: 3\r\nConnection: close\r\n\r\nabc")
        try expect(withBody.status == 400, "带请求体应 400")
        let absolute = try rawRequest(port: port, "GET http://127.0.0.1/index.html HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n")
        try expect(absolute.status == 400, "绝对形式请求目标应 400")

        // 9) /api/health 真实状态
        let health = try request(port: port, path: "/api/health", host: "127.0.0.1:\(port)")
        try expect(health.status == 200 && health.headers["content-type"]?.hasPrefix("application/json") == true, "health 应为 JSON")
        guard let healthObj = try JSONSerialization.jsonObject(with: health.body) as? [String: Any] else {
            throw TestFailure(message: "health 不是 JSON 对象")
        }
        try expect((healthObj["ok"] as? Bool) == true, "health.ok 应为 true")
        try expect((healthObj["port"] as? Int) == Int(port), "health.port 应为真实端口")
        try expect((healthObj["bind"] as? String) == "loopback", "health.bind 应为 loopback")
        try expect((healthObj["lanEnabled"] as? Bool) == false, "health.lanEnabled 应为 false")
        try expect((healthObj["siteRoot"] as? String) == "work/Sites", "health.siteRoot 应为 work/Sites")
        try expect((healthObj["siteReady"] as? Bool) == true, "health.siteReady 应为 true")
        try expect((healthObj["activeConnections"] as? Int) == 1, "health.activeConnections 应反映当前连接")
        try expect((healthObj["maxConcurrency"] as? Int) == 2, "health.maxConcurrency 应为真实限制")
        try expect((healthObj["chunkBytes"] as? Int) == 64 * 1024, "health.chunkBytes 应真实")
        try expect((healthObj["totalRequests"] as? Int ?? 0) > 0, "health.totalRequests 应累计")
        try expect(healthObj["token"] == nil && healthObj["pairingToken"] == nil, "health 不应暴露令牌")
        let healthText = String(decoding: health.body, as: UTF8.self)
        try expect(!healthText.contains(base.path), "health 不应暴露绝对路径")
        try expect(!healthText.lowercased().contains("access-control"), "health 不应含 CORS")
        let headHealth = try request(port: port, method: "HEAD", path: "/api/health", host: "127.0.0.1:\(port)")
        try expect(headHealth.status == 200 && headHealth.body.isEmpty, "HEAD health 不应有响应体")
        try expect(headHealth.headers["content-length"] == "\(health.body.count)", "HEAD health Content-Length 应等于 GET 长度")

        // 10) /api/files 真实状态（增删后立即变化，跳过隐藏与符号链接）
        let files1 = try request(port: port, path: "/api/files", host: "127.0.0.1:\(port)")
        guard let files1Obj = try JSONSerialization.jsonObject(with: files1.body) as? [String: Any],
              let entries1 = files1Obj["entries"] as? [[String: Any]] else {
            throw TestFailure(message: "files 不是预期 JSON")
        }
        let paths1 = entries1.compactMap { $0["path"] as? String }
        try expect(paths1.contains("index.html") && paths1.contains("large.bin") && paths1.contains("assets"), "files 应包含真实文件/目录")
        try expect(paths1.contains("assets/index.html"), "files 应递归列出 Sites 内文件")
        try expect(!paths1.contains(".env") && !paths1.contains("leak.txt") && !paths1.contains("leakdir") && !paths1.contains("inside-link.html"), "files 不应列出隐藏或符号链接")
        let largeEntry = entries1.first { ($0["path"] as? String) == "large.bin" }
        try expect((largeEntry?["size"] as? Int) == largeSize && (largeEntry?["type"] as? String) == "file", "files 中 large.bin 元数据应真实")
        try expect((files1Obj["ok"] as? Bool) == true && (files1Obj["truncated"] as? Bool) == false && (files1Obj["count"] as? Int) == entries1.count, "files 统计应真实")
        let newFile = sites.appendingPathComponent("new.txt")
        try Data("new file".utf8).write(to: newFile)
        let files2 = try request(port: port, path: "/api/files", host: "127.0.0.1:\(port)")
        let files2Obj = try JSONSerialization.jsonObject(with: files2.body) as? [String: Any]
        let entries2 = files2Obj?["entries"] as? [[String: Any]] ?? []
        let newEntry = entries2.first { ($0["path"] as? String) == "new.txt" }
        try expect((newEntry?["size"] as? Int) == 8, "新增文件应立即出现在 /api/files")
        try fm.removeItem(at: newFile)
        let files3 = try request(port: port, path: "/api/files", host: "127.0.0.1:\(port)")
        let files3Obj = try JSONSerialization.jsonObject(with: files3.body) as? [String: Any]
        let entries3 = files3Obj?["entries"] as? [[String: Any]] ?? []
        try expect(!entries3.contains { ($0["path"] as? String) == "new.txt" }, "删除文件后 /api/files 应不再包含")
        let unknownAPI = try request(port: port, path: "/api/nope", host: "127.0.0.1:\(port)")
        try expect(unknownAPI.status == 404, "未知 API 应 404 JSON")
        let unknownObj = try JSONSerialization.jsonObject(with: unknownAPI.body) as? [String: Any]
        try expect((unknownObj?["ok"] as? Bool) == false, "未知 API 应返回 ok=false")

        // 11) 日志脱敏：不含查询参数 / 请求头 / 令牌
        let secretQuery = "super-secret-param-value"
        let secretHeader = "header-secret-token-value"
        _ = try request(port: port, path: "/index.html?token=\(secretQuery)&x=1", host: "127.0.0.1:\(port)", headers: ["X-DevServer-Token": secretHeader, "Cookie": "devsrv_session=cookie-secret-value"])
        let logsAfterSecret = server.snapshot().logs
        try expect(logsAfterSecret.contains { $0.path == "/index.html" }, "日志应记录脱敏后的路径")
        let logJSON = String(decoding: try JSONEncoder().encode(logsAfterSecret), as: UTF8.self)
        try expect(!logJSON.contains(secretQuery), "日志泄露了查询参数")
        try expect(!logJSON.contains(secretHeader), "日志泄露了请求头")
        try expect(!logJSON.contains("cookie-secret-value"), "日志泄露了 Cookie")
        try expect(!logJSON.contains("?"), "日志路径不应包含查询串")
        try expect(!logJSON.contains(base.path), "日志不应包含绝对路径")

        // 12) 并发上限 / 请求头超时 / 请求头过大
        let idleBefore = awaitIdle(server, timeout: 2.0)
        try expect(idleBefore, "并发测试前连接未归零")
        let stalled1 = openStalled(port: port)
        let stalled2 = openStalled(port: port)
        Thread.sleep(forTimeInterval: 0.12)
        let busy = try request(port: port, path: "/api/health", host: "127.0.0.1:\(port)")
        try expect(busy.status == 503, "超过并发上限应返回 503，实际 \(busy.status)")
        try expect(!busy.text.contains("token"), "503 不应含敏感信息")
        try expect(socketClosed(fd: stalled1, timeout: 3), "请求头超时后连接应关闭")
        try expect(socketClosed(fd: stalled2, timeout: 3), "请求头超时后连接应关闭")
        close(stalled1)
        close(stalled2)
        let idleAfter = awaitIdle(server, timeout: 3.0)
        try expect(idleAfter, "超时/关闭后活动连接应归零")
        let timeoutLogs = server.snapshot().logs
        try expect(timeoutLogs.contains { $0.note.contains("超时") }, "日志应记录请求头超时")
        let hugeHeader = String(repeating: "A", count: DevRequestParser.maxHeaderBytes + 1024)
        let huge = try rawRequest(port: port, "GET / HTTP/1.1\r\nHost: 127.0.0.1\r\nX-Pad: \(hugeHeader)\r\n\r\n")
        try expect(huge.status == 431, "超大请求头应 431，实际 \(huge.status)")

        // 13) 停止 / 重启 / 幂等 / 停止后不可连接
        let stoppedPort = port
        server.stop()
        let stopped = server.snapshot()
        try expect(!stopped.isRunning && stopped.port == 0 && stopped.localURL == nil && stopped.token == nil && stopped.activeConnections == 0, "stop 后状态应清空")
        try expect(connectSocket(port: stoppedPort) < 0, "stop 后不应再接受连接")
        server.stop()
        try expect(!server.snapshot().isRunning, "重复 stop 应幂等")
        let port2 = try server.start(port: 0, exposure: .loopbackOnly)
        try expect(port2 > 0, "停止后应可重新启动")
        let restarted = try request(port: port2, path: "/api/health", host: "127.0.0.1:\(port2)")
        try expect(restarted.status == 200, "重启后应正常响应")
        // 端口可设：占用同一端口再次启动应失败或得到明确错误，不崩溃
        let p3 = try server.start(port: 0, exposure: .loopbackOnly)
        try expect(p3 > 0, "再次重启应成功")
        server.stop()
        // 非法端口
        var invalidPortRejected = false
        do {
            _ = try server.start(port: 80, exposure: .loopbackOnly)
        } catch {
            invalidPortRejected = true
        }
        try expect(invalidPortRejected, "特权/非法端口应被拒绝")
        try expect(!server.snapshot().isRunning, "非法端口后不应运行")

        // 13b) 重启竞态与端口冲突：同端口重启要等旧 listener 释放；端口被占用必须明确报错
        let fixedPort = try server.start(port: 0, exposure: .loopbackOnly)
        server.stop()
        let rebound = try server.start(port: Int(fixedPort), exposure: .loopbackOnly)
        try expect(rebound == fixedPort, "同一端口重启应能复用固定端口（需等旧 listener 释放）")
        let localSite = try server.siteURL(relativePath: "/index.html")
        try expect(localSite.absoluteString == "http://127.0.0.1:\(rebound)/index.html", "work/Sites 应通过正在运行的回环端口访问：\(localSite.absoluteString)")
        let localHome = try server.siteURL(relativePath: "")
        try expect(localHome.absoluteString == "http://127.0.0.1:\(rebound)/", "空相对路径应指向站点根：\(localHome.absoluteString)")
        let servedSite = try request(port: rebound, path: "/index.html", host: "127.0.0.1:\(rebound)")
        try expect(servedSite.status == 200 && servedSite.body == indexHTML, "持久回环端口应能读到站点文件")
        server.stop()

        let blocker = socket(AF_INET, SOCK_STREAM, 0)
        try expect(blocker >= 0, "应能创建占位 socket")
        var blockAddr = sockaddr_in()
        blockAddr.sin_family = sa_family_t(AF_INET)
        blockAddr.sin_port = 0
        blockAddr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bindRC = withUnsafePointer(to: &blockAddr) { pointer -> Int32 in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                bind(blocker, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        try expect(bindRC == 0, "占位 socket 应绑定成功")
        _ = listen(blocker, 1)
        var boundAddr = sockaddr_in()
        var boundLen = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &boundAddr) { pointer -> Int32 in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                getsockname(blocker, sa, &boundLen)
            }
        }
        let busyPort = UInt16(bigEndian: boundAddr.sin_port)
        var conflictMessage = ""
        do {
            _ = try server.start(port: Int(busyPort), exposure: .loopbackOnly)
        } catch {
            conflictMessage = error.localizedDescription
        }
        close(blocker)
        try expect(conflictMessage.contains("已被占用"), "端口冲突必须明确提示，实际：\(conflictMessage)")
        try expect(server.snapshot().portConflict, "快照应标记端口冲突")
        try expect(!server.snapshot().isRunning, "端口冲突后不应处于运行状态")
        server.stop()

        // 14) 局域网：必须显式确认；令牌 + Cookie + 私有来源校验；令牌轮换
        let lanServer = DevHTTPServer(workRoot: work, maxConcurrency: 3, headerTimeout: 2, sendTimeout: 5)
        var lanRejected = false
        do {
            _ = try lanServer.start(port: 0, exposure: .lan(confirmed: false))
        } catch {
            lanRejected = true
        }
        try expect(lanRejected, "未确认的局域网启动必须抛错")
        try expect(!lanServer.snapshot().isRunning && lanServer.snapshot().token == nil, "未确认时不应运行或生成令牌")

        let lanPort = try lanServer.start(port: 0, exposure: .lan(confirmed: true))
        let lanSnap = lanServer.snapshot()
        try expect(lanSnap.isRunning && lanSnap.lanEnabled && lanSnap.port == lanPort, "局域网模式应运行")
        guard let token = lanSnap.token else { throw TestFailure(message: "局域网模式应生成令牌") }
        try expect(token.count == 32 && token.allSatisfy { $0.isHexDigit }, "令牌应为 128 位十六进制")
        try expect(lanSnap.localURL == "http://127.0.0.1:\(lanPort)", "局域网模式仍应有本机地址")
        try expect(lanSnap.lanURLs.allSatisfy { $0.hasPrefix("http://") && !$0.contains(token) }, "局域网地址不应内嵌令牌")
        let host = "127.0.0.1:\(lanPort)"

        let noToken = try request(port: lanPort, path: "/api/health", host: host)
        try expect(noToken.status == 401, "局域网无令牌应 401")
        try expect(noToken.headers["www-authenticate"]?.contains("Bearer") == true, "401 应提示 Bearer")
        try expect(!noToken.text.contains("siteRoot") && !noToken.text.contains("MinisKit"), "401 不应泄露状态")
        let wrongHeader = try request(port: lanPort, path: "/api/health", host: host, headers: ["X-DevServer-Token": "deadbeef"])
        try expect(wrongHeader.status == 401, "错误令牌应 401")
        let wrongLength = try request(port: lanPort, path: "/api/health", host: host, headers: ["X-DevServer-Token": token + "00"])
        try expect(wrongLength.status == 401, "长度不同的令牌应 401")
        let noTokenStatic = try request(port: lanPort, path: "/style.css", host: host)
        try expect(noTokenStatic.status == 401, "局域网静态资源同样需要令牌")
        let withHeader = try request(port: lanPort, path: "/api/health", host: host, headers: ["X-DevServer-Token": token])
        try expect(withHeader.status == 200, "正确令牌应 200")
        let withBearer = try request(port: lanPort, path: "/api/health", host: host, headers: ["Authorization": "Bearer \(token)"])
        try expect(withBearer.status == 200, "Bearer 应 200")
        let queryAPI = try request(port: lanPort, path: "/api/health?token=\(token)", host: host)
        try expect(queryAPI.status == 200, "API 查询令牌应 200")
        try expect(queryAPI.headers["set-cookie"]?.contains("HttpOnly") == true && queryAPI.headers["set-cookie"]?.contains("SameSite=Strict") == true, "API 查询令牌应写入安全 Cookie")
        let queryPage = try request(port: lanPort, path: "/index.html?token=\(token)&keep=1", host: host)
        try expect(queryPage.status == 303, "页面查询令牌应 303 跳转清理")
        try expect(queryPage.headers["location"] == "/index.html?keep=1", "跳转地址应移除令牌：\(queryPage.headers["location"] ?? "nil")")
        guard let setCookie = queryPage.headers["set-cookie"] else { throw TestFailure(message: "跳转应写 Cookie") }
        try expect(setCookie.contains("devsrv_session=\(token)") && setCookie.contains("HttpOnly") && setCookie.contains("SameSite=Strict"), "Cookie 属性应安全")
        let withCookie = try request(port: lanPort, path: "/index.html", host: host, headers: ["Cookie": "devsrv_session=\(token)"])
        try expect(withCookie.status == 200 && withCookie.body == indexHTML, "Cookie 应可访问静态站点")
        let badCookie = try request(port: lanPort, path: "/index.html", host: host, headers: ["Cookie": "devsrv_session=bad"])
        try expect(badCookie.status == 401, "错误 Cookie 应 401")
        let badQuery = try request(port: lanPort, path: "/index.html?token=bad", host: host)
        try expect(badQuery.status == 401, "错误查询令牌应 401")
        let evilHostWithToken = try request(port: lanPort, path: "/api/health", host: "evil.example", headers: ["X-DevServer-Token": token])
        try expect(evilHostWithToken.status == 403, "即使带令牌，未知 Host 也应 403")
        let lanHealth = try request(port: lanPort, path: "/api/health", host: host, headers: ["X-DevServer-Token": token])
        let lanHealthObj = try JSONSerialization.jsonObject(with: lanHealth.body) as? [String: Any]
        try expect((lanHealthObj?["bind"] as? String) == "lan" && (lanHealthObj?["lanEnabled"] as? Bool) == true, "health 应反映局域网真实状态")
        try expect((lanHealthObj?["token"] as? String) == nil, "health 不得返回令牌")
        let lanLogJSON = String(decoding: try JSONEncoder().encode(lanServer.snapshot().logs), as: UTF8.self)
        try expect(!lanLogJSON.contains(token), "局域网日志不得包含令牌")
        try expect(!lanLogJSON.contains("token="), "局域网日志不得包含查询参数")
        lanServer.stop()
        try expect(lanServer.snapshot().token == nil && !lanServer.snapshot().lanEnabled, "停止后令牌应清空")
        let lanPort2 = try lanServer.start(port: 0, exposure: .lan(confirmed: true))
        guard let token2 = lanServer.snapshot().token else { throw TestFailure(message: "第二次局域网启动应有令牌") }
        try expect(token2 != token && token2.count == 32, "每次启动应重新生成令牌")
        let oldTokenAttempt = try request(port: lanPort2, path: "/api/health", host: "127.0.0.1:\(lanPort2)", headers: ["X-DevServer-Token": token])
        try expect(oldTokenAttempt.status == 401, "旧令牌不应可用")
        let newTokenAttempt = try request(port: lanPort2, path: "/api/health", host: "127.0.0.1:\(lanPort2)", headers: ["X-DevServer-Token": token2])
        try expect(newTokenAttempt.status == 200, "新令牌应可用")
        lanServer.stop()
        try expect(!lanServer.snapshot().isRunning, "局域网停止后不应运行")

        // 15) 与共享单例互不干扰
        let sharedAfter = DevHTTPServer.shared.snapshot()
        try expect(!sharedAfter.isRunning, "测试过程不应启动 shared 单例")
        DevHTTPServer.shared.stop()
        print("已覆盖：\(port) 本机、\(lanPort) 局域网")
    }

    static func awaitIdle(_ server: DevHTTPServer, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if server.snapshot().activeConnections == 0 { return true }
            Thread.sleep(forTimeInterval: 0.05)
        }
        return server.snapshot().activeConnections == 0
    }
}
