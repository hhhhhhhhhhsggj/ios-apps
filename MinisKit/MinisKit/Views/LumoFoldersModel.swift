import SwiftUI
import Foundation

// MARK: - 存储页的数据与动作

/// LumoFoldersView 的模型：所有真正的文件操作都在这里发起，
/// 重活（扫描、哈希、复制、书签探测）都丢到后台任务，主线程只更新界面状态。
/// 所有外部目录访问都「当场开启 security scope → 用完立刻关闭」，不缓存常驻授权。
@MainActor
final class LumoFoldersModel: ObservableObject {

    // MARK: 共用

    let mode: LumoFolderMode

    /// 正在呈现的系统文件选择器
    @Published var picker: LumoPickerRequest?
    /// 一次性的操作反馈
    @Published var banner = ""
    @Published var bannerIsError = false

    // MARK: 共享文件夹

    @Published var sharedEntries: [LumoSharedEntry] = []
    @Published var sharedNote = ""
    @Published var sharedLoading = false
    @Published var sharedOverwrite = false
    @Published var importReport: LumoImportReport?
    @Published var lastExport = ""

    // MARK: 外部挂载

    @Published var mounts: [LumoMountState] = []
    @Published var mountsLoading = false
    @Published var mountsMessage = ""
    @Published var browsingMount: LumoMountState?
    @Published var browseListing = LumoListing()
    @Published var browseLoading = false
    @Published var pendingRemovalID: UUID?

    // MARK: iCloud 同步

    @Published var cloud: LumoMountState?
    @Published var cloudMessage = ""
    @Published var containerAvailable = false
    @Published var policy: LumoConflictPolicy = .keepBoth
    @Published var plan: LumoPlan?
    @Published var selected: Set<String> = []
    @Published var planBusy = false
    @Published var running = false
    @Published var confirming = false
    @Published var confirmDisconnect = false
    @Published var outcome: LumoApplyOutcome?
    @Published var lastSync: Date?
    @Published var syncedCount = 0

    // MARK: 私有

    private var records = LumoFolderRecords()
    private var cloudState = LumoCloudState()

    init(mode: LumoFolderMode) {
        self.mode = mode
        records = LumoFolderRecordsStore.load()
        cloudState = LumoFolderRecordsStore.loadState()
        lastSync = cloudState.lastSyncedAt
        syncedCount = cloudState.entries.count
        switch mode {
        case .shared:
            refreshShared()
        case .mounts:
            refreshMounts()
        case .cloud:
            refreshCloud()
        }
        // 只用来如实说明「有没有 iCloud 容器 entitlement」，不拿它做同步
        Task.detached(priority: .utility) { [weak self] in
            let available = LumoFolderOps.ubiquityContainerAvailable()
            await MainActor.run { self?.containerAvailable = available }
        }
    }

    // MARK: 生命周期

    func onAppear() {
        switch mode {
        case .shared:
            refreshShared()
        case .mounts:
            refreshMounts()
        case .cloud:
            refreshCloud()
        }
    }

    /// 从「文件」App 切回来时刷新列表（不在后台扫描）
    func refreshAll() {
        switch mode {
        case .shared:
            refreshShared()
        case .mounts:
            refreshMounts()
        case .cloud:
            refreshCloud()
        }
    }

    // MARK: 共享文件夹：work/Shared

    func refreshShared() {
        sharedLoading = true
        Task { @MainActor in
            let listing = await Task.detached(priority: .userInitiated) { () -> LumoListing in
                guard let dir = try? LumoSharedFolder.ensure() else {
                    var out = LumoListing()
                    out.note = "无法创建目录 work/Shared"
                    return out
                }
                return LumoFolderListing.list(root: dir, maxDepth: 3)
            }.value
            sharedEntries = listing.entries
            sharedNote = listing.note
            sharedLoading = false
        }
    }

    func beginImport() {
        banner = ""
        bannerIsError = false
        picker = .importFiles
    }

    func beginExport(_ paths: [String]) {
        guard let dir = try? LumoSharedFolder.ensure() else {
            banner = "无法访问 work/Shared"
            bannerIsError = true
            return
        }
        var urls: [URL] = []
        for path in paths.sorted() {
            guard let url = LumoFolderIO.safeURL(root: dir, relativePath: path),
                  (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { continue }
            urls.append(url)
        }
        guard !urls.isEmpty else {
            banner = "请先勾选要导出的文件"
            bannerIsError = true
            return
        }
        lastExport = "请在系统「文件」里为 \(urls.count) 个文件选择导出位置…"
        picker = .exportFiles(urls)
    }

    private func runImport(_ urls: [URL]) {
        let overwrite = sharedOverwrite
        banner = "正在复制到 work/Shared…"
        bannerIsError = false
        Task { @MainActor in
            let report = await Task.detached(priority: .userInitiated) { () -> LumoImportReport in
                LumoFolderImport.run(urls: urls, into: LumoSharedFolder.directory, overwrite: overwrite)
            }.value
            importReport = report
            banner = report.summary
            bannerIsError = !report.failed.isEmpty
            sharedLoading = false
            refreshShared()
        }
    }

    // MARK: 外部挂载

    func beginAddMount() {
        mountsMessage = ""
        picker = .addMount
    }

    func reselect(_ id: UUID) {
        mountsMessage = "请选择要重新授权的文件夹…"
        picker = .reselectMount(id)
    }

    func refreshMounts() {
        let list = records.mounts
        mountsLoading = true
        Task { @MainActor in
            let results = await Task.detached(priority: .userInitiated) { () -> [(state: LumoMountState, renewed: Data?)] in
                list.map { LumoFolderOps.checkMount($0) }
            }.value
            var changed = false
            for (index, result) in results.enumerated() where index < records.mounts.count {
                if let fresh = result.renewed {
                    records.mounts[index].bookmark = fresh
                    changed = true
                }
            }
            if changed { LumoFolderRecordsStore.save(records) }
            mounts = results.map { $0.state }
            mountsLoading = false
        }
    }

    private func runAddMount(_ url: URL) {
        mountsLoading = true
        mountsMessage = "正在向系统申请文件夹授权…"
        Task { @MainActor in
            let result = await Task.detached(priority: .userInitiated) { LumoFolderOps.captureMount(url) }.value
            mountsLoading = false
            guard let bookmark = result.bookmark else {
                mountsMessage = result.message
                return
            }
            let record = LumoBookmarkRecord(name: url.lastPathComponent, bookmark: bookmark)
            records.mounts.append(record)
            let saved = LumoFolderRecordsStore.save(records)
            refreshMounts()
            mountsMessage = saved
                ? "已挂载「\(record.name)」：授权只保存在本机，可随时移除"
                : "已挂载「\(record.name)」，但授权保存失败（离开页面后需要重新添加）"
        }
    }

    private func runReselect(_ id: UUID, _ url: URL) {
        mountsLoading = true
        mountsMessage = "正在更新授权…"
        Task { @MainActor in
            let result = await Task.detached(priority: .userInitiated) { LumoFolderOps.captureMount(url) }.value
            mountsLoading = false
            guard let bookmark = result.bookmark, let index = records.mounts.firstIndex(where: { $0.id == id }) else {
                mountsMessage = result.message
                return
            }
            records.mounts[index].bookmark = bookmark
            records.mounts[index].name = url.lastPathComponent
            records.mounts[index].lastOpenedAt = Date()
            LumoFolderRecordsStore.save(records)
            refreshMounts()
            mountsMessage = "已更新「\(url.lastPathComponent)」的授权"
        }
    }

    func removeMount(_ id: UUID) {
        let name = records.mounts.first(where: { $0.id == id })?.name ?? "挂载"
        records.mounts.removeAll { $0.id == id }
        LumoFolderRecordsStore.save(records)
        if browsingMount?.id == id { browsingMount = nil }
        pendingRemovalID = nil
        mounts = mounts.filter { $0.id != id }
        refreshMounts()
        mountsMessage = "已移除「\(name)」的授权；文件夹本身和里面的文件都没有被删除"
    }

    /// 打开只读浏览（scope 只在后台任务期间持有）
    func openMount(_ mount: LumoMountState) {
        guard let record = records.mounts.first(where: { $0.id == mount.id }) else { return }
        let bookmark = record.bookmark
        browsingMount = mount
        browseListing = LumoListing()
        browseLoading = true
        Task { @MainActor in
            let listing = await Task.detached(priority: .userInitiated) { LumoFolderOps.listMount(bookmark: bookmark) }.value
            browseListing = listing
            browseLoading = false
        }
    }

    /// 把挂载里的一个文件复制到 work/Shared（生成 AI 能管理的副本）
    func importFromMount(_ path: String) {
        guard let mount = browsingMount,
              let record = records.mounts.first(where: { $0.id == mount.id }),
              let localDir = try? LumoSharedFolder.ensure() else { return }
        let bookmark = record.bookmark
        let overwrite = sharedOverwrite
        browseLoading = true
        Task { @MainActor in
            let report = await Task.detached(priority: .userInitiated) { () -> LumoImportReport in
                var out = LumoImportReport()
                let resolved = LumoFolderIO.resolve(bookmark: bookmark)
                guard let root = resolved.url else {
                    out.failed.append("授权已失效，请重新选择该文件夹")
                    return out
                }
                let granted = root.startAccessingSecurityScopedResource()
                defer { if granted { root.stopAccessingSecurityScopedResource() } }
                guard granted else {
                    out.failed.append("系统未授予该文件夹的访问权，请重新选择")
                    return out
                }
                guard let source = LumoFolderIO.safeURL(root: root, relativePath: path) else {
                    out.skipped.append("\(path)：路径越界或经过符号链接，已拒绝")
                    return out
                }
                return LumoFolderImport.run(urls: [source], into: localDir, overwrite: overwrite)
            }.value
            browseLoading = false
            browseListing.note = report.summary
            refreshShared()
        }
    }

    // MARK: iCloud 专用文件夹

    func beginChooseCloud() {
        cloudMessage = ""
        picker = .chooseCloud
    }

    func refreshCloud() {
        guard let record = records.cloud else {
            cloud = nil
            return
        }
        Task { @MainActor in
            let result = await Task.detached(priority: .userInitiated) { LumoFolderOps.checkMount(record) }.value
            if let fresh = result.renewed {
                records.cloud?.bookmark = fresh
                LumoFolderRecordsStore.save(records)
            }
            cloud = result.state
            if !result.state.available {
                cloudMessage = result.state.message
            }
        }
    }

    private func runChooseCloud(_ url: URL) {
        cloudMessage = "正在校验专用文件夹…"
        planBusy = true
        Task { @MainActor in
            let probe = await Task.detached(priority: .userInitiated) { LumoFolderOps.prepareCloudRoot(url) }.value
            planBusy = false
            guard probe.ok, let bookmark = probe.bookmark else {
                cloudMessage = probe.message
                return
            }
            let sameFolder = records.cloud?.name == url.lastPathComponent
            let record = LumoBookmarkRecord(name: url.lastPathComponent, bookmark: bookmark)
            records.cloud = record
            let saved = LumoFolderRecordsStore.save(records)
            if !sameFolder {
                // 换了专用文件夹：旧基线不能沿用，否则会把旧目录的判断套到新目录
                cloudState = LumoCloudState(folderName: record.name)
                LumoFolderRecordsStore.clearState()
                plan = nil
                selected = []
                outcome = nil
                lastSync = nil
                syncedCount = 0
            } else {
                cloudState.folderName = record.name
            }
            refreshCloud()
            cloudMessage = saved ? probe.message : "已选择文件夹，但授权保存失败（离开页面后需要重新选择）"
        }
    }

    func disconnectCloud() {
        records.cloud = nil
        LumoFolderRecordsStore.save(records)
        cloudState = LumoCloudState()
        LumoFolderRecordsStore.clearState()
        cloud = nil
        plan = nil
        selected = []
        outcome = nil
        lastSync = nil
        syncedCount = 0
        cloudMessage = "已断开并清除本机同步基线；专用文件夹和里面的文件原样保留。"
    }

    func setPolicy(_ next: LumoConflictPolicy) {
        guard next != policy else { return }
        policy = next
        // 策略变了就按新策略重新比对，绝不沿用旧预览
        if plan != nil { previewCloud() }
    }

    func toggle(_ path: String) {
        if selected.contains(path) { selected.remove(path) } else { selected.insert(path) }
    }

    /// 第一步：只读比对，生成预览（不写任何文件）
    func previewCloud() {
        guard let record = records.cloud, !planBusy, !running else { return }
        guard let localDir = try? LumoSharedFolder.ensure() else {
            cloudMessage = "无法创建 work/Shared"
            return
        }
        let resolved = LumoFolderIO.resolve(bookmark: record.bookmark)
        guard let remoteURL = resolved.url else {
            cloudMessage = "专用文件夹授权已失效，请重新选择。"
            refreshCloud()
            return
        }
        let base = cloudState.entries
        let currentPolicy = policy
        planBusy = true
        cloudMessage = "正在比对两侧内容…"
        Task { @MainActor in
            let result = await Task.detached(priority: .userInitiated) { () -> (plan: LumoPlan, problem: String) in
                let granted = remoteURL.startAccessingSecurityScopedResource()
                defer { if granted { remoteURL.stopAccessingSecurityScopedResource() } }
                guard granted else {
                    return (LumoPlan(policy: currentPolicy), "系统未授予专用文件夹的访问权，请重新选择。")
                }
                if LumoFolderIO.isSymlink(remoteURL) {
                    return (LumoPlan(policy: currentPolicy), "专用文件夹是符号链接，已拒绝。")
                }
                let localScan = LumoFolderScanner.scanLocalShared(root: localDir)
                let remoteScan = LumoFolderScanner.scanCloud(root: remoteURL)
                let built = LumoFolderSyncEngine.makePlan(local: localScan, remote: remoteScan, base: base, policy: currentPolicy)
                return (built, "")
            }.value
            planBusy = false
            guard result.problem.isEmpty else {
                plan = nil
                selected = []
                cloudMessage = result.problem
                return
            }
            plan = result.plan
            selected = result.plan.pendingIDs
            var text = result.plan.headline
            if result.plan.truncated { text += "（文件较多，只比对了前面一部分）" }
            cloudMessage = text
        }
    }

    /// 第二步：用户显式确认后，才按勾选的条目写入
    func executeCloud() {
        guard let built = plan, let record = records.cloud, !running else { return }
        let chosen = selected
        let pending = built.pendingIDs
        let effective = chosen.intersection(pending)
        guard !effective.isEmpty else {
            cloudMessage = "没有勾选任何待同步项。"
            return
        }
        guard let localDir = try? LumoSharedFolder.ensure() else {
            cloudMessage = "无法创建 work/Shared"
            return
        }
        let resolved = LumoFolderIO.resolve(bookmark: record.bookmark)
        guard let remoteURL = resolved.url else {
            cloudMessage = "专用文件夹授权已失效，请重新选择。"
            return
        }
        let base = cloudState.entries
        running = true
        cloudMessage = "正在同步，请勿离开本页…"
        Task { @MainActor in
            let outcome = await Task.detached(priority: .userInitiated) { () -> LumoApplyOutcome in
                let granted = remoteURL.startAccessingSecurityScopedResource()
                defer { if granted { remoteURL.stopAccessingSecurityScopedResource() } }
                guard granted else {
                    var blocked = LumoApplyOutcome()
                    blocked.log.append("系统未授予专用文件夹的访问权，请重新选择后再同步")
                    return blocked
                }
                return LumoFolderSyncEngine.runCloud(plan: built, selected: effective, localRoot: localDir,
                                                     remoteRoot: remoteURL, base: base)
            }.value
            running = false
            self.outcome = outcome
            let blocked = outcome.log.contains { $0.contains("未授予") }
            if !blocked {
                let now = Date()
                var next: [String: LumoSnapshot] = [:]
                for (path, hash) in outcome.entries {
                    next[path] = LumoSnapshot(hash: hash, syncedAt: now)
                }
                cloudState.entries = next
                cloudState.folderName = record.name
                cloudState.lastSyncedAt = now
                LumoFolderRecordsStore.saveState(cloudState)
                lastSync = now
                syncedCount = next.count
            }
            cloudMessage = blocked ? "系统未授予专用文件夹的访问权，请重新选择后再同步" : outcome.summary
            plan = nil
            selected = []
            refreshShared()
        }
    }

    // MARK: 选择器结果

    func pickerFinished(_ request: LumoPickerRequest, _ urls: [URL]?) {
        picker = nil
        switch request {
        case .importFiles:
            guard let urls, !urls.isEmpty else {
                banner = "已取消导入"
                bannerIsError = false
                return
            }
            runImport(urls)
        case .exportFiles:
            if let urls, !urls.isEmpty {
                lastExport = "已交给「文件」导出 \(urls.count) 个文件；原文件仍在 work/Shared"
            } else {
                lastExport = "已取消导出"
            }
        case .addMount:
            guard let url = urls?.first else {
                mountsMessage = "已取消添加挂载"
                return
            }
            runAddMount(url)
        case .reselectMount(let id):
            guard let url = urls?.first else {
                mountsMessage = "已取消重新选择"
                return
            }
            runReselect(id, url)
        case .chooseCloud:
            guard let url = urls?.first else {
                cloudMessage = "已取消选择"
                return
            }
            runChooseCloud(url)
        }
    }
}
