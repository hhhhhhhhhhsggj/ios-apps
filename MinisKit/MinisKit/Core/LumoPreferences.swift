import SwiftUI
import LocalAuthentication
import Security

enum LumoToolToggles {
    static let key="lumo.tools.disabled.v1"
    static var disabled:Set<String> {Set(UserDefaults.standard.stringArray(forKey:key) ?? [])}
}

struct LumoEvent:Identifiable {
    var id=UUID()
    var time=Date()
    let tool:String
    let ms:Int
    let success:Bool
}
@MainActor final class LumoAudit:ObservableObject {
    static let shared = LumoAudit()
    @Published private(set) var entries:[LumoEvent]=[]
    func record(tool:String,ms:Int,ok:Bool){
        let safe=tool.range(of:"^[a-zA-Z0-9_.-]{1,96}$",options:.regularExpression) != nil ? tool : "other"
        entries.insert(LumoEvent(tool:safe,ms:ms,success:ok),at:0)
        if entries.count>200 {entries.removeLast(entries.count-200)}
    }
    func clear(){entries=[]}
}

/// Values never enter chat, prompt templates, logs, exports or UserDefaults.
enum LumoVariable {
    static let key="lumo.vars.names"
    static var names:[String] {UserDefaults.standard.stringArray(forKey:key) ?? []}
    static func valid(_ n:String)->Bool { n.range(of:"^[A-Z_][A-Z0-9_]{0,62}$", options:.regularExpression) != nil }
    static func read(_ n:String)->String? {
        guard valid(n),names.contains(n) else {return nil}
        return Keychain.get("lumo.var."+n)
    }
    static func save(_ n:String,_ value:String)->Bool {
        guard valid(n),!value.isEmpty,value.utf8.count<=4096 else {return false}
        let q:[String:Any]=[kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:"com.minislite.keys",kSecAttrAccount as String:"lumo.var."+n]
        let u:[String:Any]=[kSecValueData as String:Data(value.utf8),kSecAttrAccessible as String:kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        let result=SecItemUpdate(q as CFDictionary,u as CFDictionary)
        if result==errSecItemNotFound {
            let add=q.merging(u){_,v in v};guard SecItemAdd(add as CFDictionary,nil)==errSecSuccess else {return false}
        } else if result != errSecSuccess {return false}
        UserDefaults.standard.set(Array(Set(names+[n])).sorted(),forKey:key);return true
    }
    static func drop(_ n:String)->Bool {
        guard valid(n) else {return false}
        let q:[String:Any]=[kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:"com.minislite.keys",kSecAttrAccount as String:"lumo.var."+n]
        let status=SecItemDelete(q as CFDictionary)
        guard status==errSecSuccess || status==errSecItemNotFound else {return false}
        UserDefaults.standard.set(names.filter{$0 != n},forKey:key);return true
    }
}

@MainActor final class LumoShield:ObservableObject {
    static let shared=LumoShield()
    private let key="lumo.screen.lock"
    private var activeContext:LAContext?
    @Published private(set) var locked=false
    @Published private(set) var enabled=false
    @Published private(set) var verifying=false
    @Published private(set) var hint=""
    @Published private(set) var masking=false
    private init(){enabled=UserDefaults.standard.bool(forKey:key);locked=enabled}
    private var covers = [String:UIWindow]()
    private func presentIfNeeded(){
        if !locked && !masking {
            for cover in covers.values {cover.isHidden=true;cover.rootViewController=nil}
            covers.removeAll();return
        }
        for scene in UIApplication.shared.connectedScenes.compactMap({$0 as? UIWindowScene}) {
            let key=scene.session.persistentIdentifier
            guard covers[key]==nil else { continue }
            let window=UIWindow(windowScene:scene)
            window.windowLevel=UIWindow.Level(rawValue:UIWindow.Level.alert.rawValue+100)
            window.backgroundColor = .systemBackground
            window.rootViewController=UIHostingController(rootView:LumoLockCover())
            window.isHidden=false;covers[key]=window
        }
    }
    func phase(_ phase:ScenePhase){
        defer {presentIfNeeded()}
        masking=enabled && phase != .active
        if phase == .background {
            activeContext?.invalidate();activeContext=nil;verifying=false;locked=enabled
        }
    }
    func request(_ setting:Bool?=nil){
        guard !verifying else {return}
        let context=LAContext();var e:NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication,error:&e) else {hint=e?.localizedDescription ?? "请先启用设备密码或生物识别";return}
        activeContext=context;verifying=true;hint=""
        Task {
            do {
                let ok=try await context.evaluatePolicy(.deviceOwnerAuthentication,localizedReason:"验证身份以访问 Lumo")
                guard context===activeContext else{return}
                guard ok else {throw CocoaError(.userCancelled)}
                if let setting {enabled=setting;UserDefaults.standard.set(setting,forKey:key)}
                locked=false;hint="";presentIfNeeded()
            } catch { if context===activeContext {hint="未通过验证，可以重试。"} }
            if context===activeContext {verifying=false;activeContext=nil}
        }
    }
}

struct LumoModelTeam:Codable,Identifiable {
    var id=UUID()
    var name:String
    var members:[UUID]
}
@MainActor final class LumoTeams:ObservableObject {
    static let shared=LumoTeams()
    static let key="lumo.provider.teams"
    @Published var groups:[LumoModelTeam]=[] {didSet{if let bytes=try? JSONEncoder().encode(groups){UserDefaults.standard.set(bytes,forKey:Self.key)}}}
    private init(){if let d=UserDefaults.standard.data(forKey:Self.key),let g=try? JSONDecoder().decode([LumoModelTeam].self,from:d){groups=g}}
    func next(_ team:LumoModelTeam,state:AppState)->Provider? {
        let members=team.members.compactMap{id in state.providers.first{$0.id==id}}
        guard !members.isEmpty,!state.isRunningContext else {return nil}
        let k="lumo.team.index."+team.id.uuidString
        let i=max(0,UserDefaults.standard.integer(forKey:k))%members.count
        UserDefaults.standard.set((i+1)%members.count,forKey:k)
        state.currentProviderID=members[i].id;state.save();return members[i]
    }
}
