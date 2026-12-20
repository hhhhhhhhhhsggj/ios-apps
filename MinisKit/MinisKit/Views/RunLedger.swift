import SwiftUI

struct RunCharge: Codable, Identifiable {
    var id = UUID()
    var run: UUID
    var model: String
    var task: String
    var date = Date()
    var elapsed: Double
    var input: Int
    var output: Int
    var estimated: Double?
}

@MainActor final class RunLedger: ObservableObject {
    static let shared = RunLedger()
    @Published var rows: [RunCharge] = []
    private let d = UserDefaults.standard
    init() {
        if let data = d.data(forKey:"lumo.cost.rows"), let items = try? JSONDecoder().decode([RunCharge].self,from:data) { rows = items }
    }
    nonisolated static func rateKey(_ p: Provider) -> String { "rate." + p.id.uuidString + "." + p.model }
    func record(_ run: UUID, _ p: Provider, _ usage: Usage, from: Date, task: String) {
        let key = Self.rateKey(p)
        let i = d.double(forKey:key+".in"), o = d.double(forKey:key+".out")
        let cost: Double? = i > 0 && o > 0 && !usage.isEmpty ? (i * Double(usage.prompt) + o * Double(usage.completion))/1_000_000 : nil
        let e = RunCharge(run:run,model:p.name + " / " + p.model,task:task,elapsed:max(0,Date().timeIntervalSince(from)),input:usage.prompt,output:usage.completion,estimated:cost)
        rows.insert(e,at:0); rows = Array(rows.prefix(600))
        if let data = try? JSONEncoder().encode(rows) { d.set(data,forKey:"lumo.cost.rows") }
    }
    func summary(_ run: UUID) -> String {
        let r = rows.filter { $0.run == run }
        guard !r.isEmpty else { return "等待用量回执" }
        let tokens = r.reduce(0) { $0 + $1.input + $1.output }
        let price = r.compactMap { $0.estimated }
        let label = price.count == r.count ? String(format:"约 ¥%.5f",price.reduce(0,+)) : "未计价"
        return "\(r.count) 次请求 · \(tokens) token · \(label)"
    }
    func over(_ run: UUID) -> Bool {
        let cap = d.integer(forKey:"lumo.tokenCap")
        return cap > 0 && rows.filter { $0.run == run }.reduce(0) { $0 + $1.input + $1.output } >= cap
    }
}

@MainActor struct RunLedgerView: View {
    @ObservedObject private var st = AppState.shared
    @ObservedObject private var ledger = RunLedger.shared
    @AppStorage("lumo.tokenCap") private var cap = 0
    @AppStorage("lumo.routeChild") private var child = ""
    var body: some View {
        Form {
            Section("任务预算") {
                Picker("累计 token 上限",selection:$cap) {
                    ForEach([0,5000,20000,50000,100000,200000],id:\.self) { n in Text(n == 0 ? "不限" : "\(n)").tag(n) }
                }
                Text("每次请求前检查已返回的用量，超额时暂停。并发中的请求仍可能产生费用，服务商未返回的用量无法计入。这不是账户硬限额。")
                    .font(.footnote).foregroundStyle(.secondary)
                Picker("子任务使用",selection:$child) {
                    Text("跟随主任务").tag("")
                    ForEach(st.providers) { p in Text(p.name + " · " + p.model).tag(p.id.uuidString) }
                }
            }
            Section("估算单价 · 元 / 百万 token") {
                ForEach(st.providers) { p in ModelRateRow(provider:p).id(RunLedger.rateKey(p)) }
                Text("按输入和输出分别计算，0 表示未知。未折算缓存优惠，以实际账单为准。只对新请求生效。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section("近期任务 · 最多 600 次请求") {
                if ledger.rows.isEmpty { Text("暂无调用记录") }
                ForEach(ledger.rows.filter { row in ledger.rows.first(where: { $0.run == row.run })?.id == row.id }) { row in
                    DisclosureGroup {
                        ForEach(ledger.rows.filter { $0.run == row.run }) { r in
                            VStack(alignment:.leading) {
                                Text(r.task + " · " + r.model)
                                Text("输入 \(r.input) · 输出 \(r.output) · \(String(format:"%.1fs",r.elapsed)) · " + (r.estimated.map { String(format:"¥%.5f",$0) } ?? "未计价"))
                            }.font(.caption)
                        }
                    } label: {
                        VStack(alignment:.leading) {
                            Text(row.date,style:.date) + Text("  ") + Text(row.date,style:.time)
                            Text(ledger.summary(row.run)).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }.navigationTitle("预算与路由")
    }
}

private struct ModelRateRow: View {
    let provider: Provider
    @State private var input = 0.0
    @State private var output = 0.0
    private var key:String { RunLedger.rateKey(provider) }
    var body: some View {
        VStack(alignment:.leading) {
            Text(provider.name + " / " + provider.model).font(.caption)
            HStack {
                Text("输入"); TextField("输入",value:$input,format:.number).keyboardType(.decimalPad)
                Text("输出"); TextField("输出",value:$output,format:.number).keyboardType(.decimalPad)
            }
        }.onAppear { input = UserDefaults.standard.double(forKey:key+".in"); output = UserDefaults.standard.double(forKey:key+".out") }
        .onChange(of:input) { _,n in UserDefaults.standard.set(max(0,n),forKey:key+".in") }
        .onChange(of:output) { _,n in UserDefaults.standard.set(max(0,n),forKey:key+".out") }
    }
}
