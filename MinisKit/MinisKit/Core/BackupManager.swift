import Foundation
import CryptoKit

/// 加密备份：把密钥、配置、对话等打成一个 .lumo 文件（AES-GCM，密钥内置）
@MainActor
enum BackupManager {

    private static let keySeed = "lumo-backup-v1-2026"
    private static var key: SymmetricKey {
        let hash = SHA256.hash(data: Data(keySeed.utf8))
        return SymmetricKey(data: hash)
    }

    // MARK: 导出

    static func export() -> URL? {
        let st = AppState.shared
        st.saveCurrentMessages()

        var dump: [String: Any] = [:]
        dump["version"] = 1
        dump["exportedAt"] = ISO8601DateFormatter().string(from: Date())

        if let d = try? JSONEncoder().encode(st.conversations) {
            dump["conversations"] = String(data: d, encoding: .utf8)
        }

        var prov: [[String: Any]] = []
        var keys: [String: String] = [:]
        for p in st.providers {
            let enc = JSONEncoder()
            if let d = try? enc.encode(p),
               let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
                prov.append(obj)
            }
            let k = st.apiKey(for: p)
            if !k.isEmpty { keys[p.keyRef] = k }
        }
        dump["providers"] = prov
        dump["keys"] = keys

        let ud = UserDefaults.standard
        var prefs: [String: Any] = [:]
        for k in ["pref.theme", "pref.chatFont", "pref.streaming", "pref.ctxTokens",
                  "pref.liveStyle", "pref.wallpaperOn", "pref.appearance"] {
            if let v = ud.object(forKey: k) { prefs[k] = v }
        }
        dump["prefs"] = prefs

        for (k, keyName) in [
            ("personas", "personas.v1"),
            ("phrases", "personal.phrases.v1"),
            ("bookmarks", "personal.bookmarks.v1"),
            ("journal", "personal.journal.v1"),
            ("habits", "personal.habits.v1")
        ] {
            if let d = ud.data(forKey: keyName) {
                dump[k] = String(data: d, encoding: .utf8)
            }
        }

        guard let plain = try? JSONSerialization.data(withJSONObject: dump) else {
            return nil
        }

        guard let sealed = try? AES.GCM.seal(plain, using: key),
              let combined = sealed.combined else { return nil }

        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmm"
        let url = ChatArchiveStore.folder
            .appendingPathComponent("Lumo-Backup-\(f.string(from: Date())).lumo")
        do {
            try combined.write(to: url, options: .atomic)
            return url
        } catch {
            return nil
        }
    }

    // MARK: 导入

    static func restore(from url: URL) -> String {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }

        guard let data = try? Data(contentsOf: url) else {
            return "读不到这个文件"
        }
        guard let box = try? AES.GCM.SealedBox(combined: data),
              let plain = try? AES.GCM.open(box, using: key) else {
            return "不是 Lumo 的加密备份，或者文件损坏"
        }
        guard let dump = try? JSONSerialization.jsonObject(with: plain) as? [String: Any] else {
            return "备份内容解析失败"
        }

        let st = AppState.shared
        let ud = UserDefaults.standard
        var msgs: [String] = []

        if let s = dump["conversations"] as? String,
           let d = s.data(using: .utf8),
           let list = try? JSONDecoder().decode([Conversation].self, from: d) {
            st.conversations = list
            st.saveConversations()
            msgs.append("\(list.count) 个对话")
        }

        // 先恢复密钥（按 keyRef 直接写 Keychain）
        var keyCount = 0
        if let keys = dump["keys"] as? [String: String] {
            for (keyRef, key) in keys where !key.isEmpty {
                Keychain.set(key, for: keyRef)
                keyCount += 1
            }
        }
        // 兼容旧备份：apiKey 嵌在 provider 里
        if let arr = dump["providers"] as? [[String: Any]] {
            var list: [Provider] = []
            for obj in arr {
                var copy = obj
                let legacy = copy.removeValue(forKey: "apiKey") as? String ?? ""
                if let d = try? JSONSerialization.data(withJSONObject: copy),
                   let p = try? JSONDecoder().decode(Provider.self, from: d) {
                    list.append(p)
                    if !legacy.isEmpty { Keychain.set(legacy, for: p.keyRef) }
                }
            }
            if !list.isEmpty {
                st.providers = list
                st.save()
                msgs.append("\(list.count) 个模型")
            }
        }
        if keyCount > 0 { msgs.append("\(keyCount) 个密钥") }

        if let prefs = dump["prefs"] as? [String: Any] {
            let presentation: Set<String> = ["pref.theme", "pref.chatFont", "pref.streaming", "pref.ctxTokens", "pref.liveStyle", "pref.wallpaperOn", "pref.appearance"]
            for (k, v) in prefs where presentation.contains(k) { ud.set(v, forKey:k) }
        }

        for (k, keyName) in [
            ("personas", "personas.v1"),
            ("phrases", "personal.phrases.v1"),
            ("bookmarks", "personal.bookmarks.v1"),
            ("journal", "personal.journal.v1"),
            ("habits", "personal.habits.v1")
        ] {
            if let s = dump[k] as? String, let d = s.data(using: .utf8) {
                ud.set(d, forKey: keyName)
            }
        }

        PersonaStore.shared.load()
        PersonalStore.shared.loadAll()

        return msgs.isEmpty ? "已恢复（没找到可识别的数据）"
            : "已恢复：" + msgs.joined(separator: "、")
    }
}
