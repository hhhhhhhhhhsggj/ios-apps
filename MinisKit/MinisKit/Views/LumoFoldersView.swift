import SwiftUI

// MARK: - Lumo 存储：共享文件夹 / 挂载外部文件夹 / iCloud 同步
//
// 导航由外部接管，这里只提供页面本身：
//     LumoFoldersView(mode: .shared / .mounts / .cloud)
// 真实的文件读写都在 Core/LumoFolderSync.swift，页面只负责展示与点按。

@MainActor
struct LumoFoldersView: View {
    @StateObject private var model: LumoFoldersModel
    @Environment(\.scenePhase) private var scenePhase

    init(mode: LumoFolderMode) {
        _model = StateObject(wrappedValue: LumoFoldersModel(mode: mode))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                LumoSummaryCard(
                    symbol: model.mode.symbol,
                    colors: [LumoTheme.blue, LumoTheme.violet],
                    title: model.mode.title,
                    subtitle: model.mode.tagline
                )

                switch model.mode {
                case .shared:
                    LumoSharedPanel(model: model)
                case .mounts:
                    LumoMountsPanel(model: model)
                case .cloud:
                    LumoCloudPanel(model: model)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 30)
        }
        .background(LumoAuraBackground(intensity: 0.75).ignoresSafeArea())
        .navigationTitle(model.mode.title)
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $model.picker) { request in
            LumoSystemPicker(kind: request.kind) { urls in
                model.pickerFinished(request, urls)
            }
            .ignoresSafeArea()
        }
        .onAppear { model.onAppear() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { model.refreshAll() }
        }
    }
}

// MARK: - 小工具

private func lumoFileTime(_ date: Date) -> String {
    if date == Date.distantPast { return "—" }
    return date.formatted(date: .numeric, time: .shortened)
}

private extension View {
    /// 页面里的说明卡片：与 LumoKit 的卡片一致
    func lumoPanelCard(elevated: Bool = false) -> some View {
        self.padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .lumoCard(radius: 20, elevated: elevated)
    }
}

// MARK: - 共享文件夹 work/Shared

@MainActor
private struct LumoSharedPanel: View {
    @ObservedObject var model: LumoFoldersModel
    @State private var selection: Set<String> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            LumoSectionTitle(title: "交换区 · Documents/work/Shared")

            VStack(alignment: .leading, spacing: 10) {
                Text("所有会话共用这一个文件夹：用系统「文件」选择器导入文件，或把这里的文件导出到其它位置。AI 的 fs_* 工具只能管理 work 下的副本，包括这里的文件。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                LumoGradientButton(title: "导入文件…", icon: "square.and.arrow.down.on.square",
                                   enabled: !model.sharedLoading) {
                    model.beginImport()
                }

                Toggle(isOn: $model.sharedOverwrite) {
                    Text("重名时替换已有文件").font(.footnote)
                }
                .toggleStyle(.switch)

                Text("默认不覆盖：重名的导入自动加序号（名称 2.ext）。只接受普通文件，跳过符号链接与隐藏文件；单次最多 \(LumoFolderLimits.maxImportFiles) 个，单文件 \(LumoFolderIO.humanSize(LumoFolderLimits.maxImportFileSize))，合计 \(LumoFolderIO.humanSize(LumoFolderLimits.maxImportTotal))。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                if !model.banner.isEmpty {
                    Text(model.banner)
                        .font(.footnote)
                        .foregroundStyle(model.bannerIsError ? Color.orange : Color.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let report = model.importReport, !report.details.isEmpty {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(report.details.indices, id: \.self) { i in
                            Text("· " + report.details[i])
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            .lumoPanelCard(elevated: true)

            LumoSectionTitle(title: "文件 · \(model.sharedEntries.count)")

            if model.sharedLoading && model.sharedEntries.isEmpty {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在读取 work/Shared…").font(.caption).foregroundStyle(.secondary)
                }
                .lumoPanelCard()
            } else if model.sharedEntries.isEmpty {
                LumoEmptyState(icon: "tray",
                               title: "还没有共享文件",
                               message: "点「导入文件…」在系统「文件」里选文件，系统会复制到 work/Shared，之后每次对话都能用 fs_* 工具读取或整理这些副本。")
            } else {
                VStack(spacing: 0) {
                    ForEach(model.sharedEntries) { entry in
                        fileRow(entry)
                        if entry.id != model.sharedEntries.last?.id { LumoRowDivider() }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .lumoCard(radius: 20, elevated: false)
                if !model.sharedNote.isEmpty {
                    Text(model.sharedNote).font(.caption2).foregroundStyle(.secondary)
                }
            }

            LumoGradientButton(title: selection.isEmpty ? "勾选要导出的文件" : "导出所选 \(selection.count) 个…",
                               icon: "square.and.arrow.up",
                               enabled: !selection.isEmpty && !model.sharedLoading) {
                model.beginExport(Array(selection))
            }
            Text("导出交给系统「文件」选择目标位置，原文件不会被移动或删除；同名冲突由系统处理。")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if !model.lastExport.isEmpty {
                Text(model.lastExport)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onChange(of: model.sharedEntries) { _, next in
            let alive = Set(next.map { $0.path })
            selection = selection.filter { alive.contains($0) }
        }
    }

    private func fileRow(_ entry: LumoSharedEntry) -> some View {
        HStack(spacing: 10) {
            Button {
                if selection.contains(entry.path) { selection.remove(entry.path) }
                else { selection.insert(entry.path) }
            } label: {
                Image(systemName: selection.contains(entry.path) ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 18))
                    .foregroundStyle(selection.contains(entry.path) ? LumoTheme.violet : Color.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(selection.contains(entry.path) ? "取消勾选 \(entry.path)" : "勾选 \(entry.path)")

            VStack(alignment: .leading, spacing: 2) {
                Text(entry.name)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(entry.path == entry.name ? LumoFolderIO.humanSize(entry.size) : "\(entry.path) · \(LumoFolderIO.humanSize(entry.size))")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.head)
            }
            Spacer(minLength: 0)
            Text(lumoFileTime(entry.modified))
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 9)
        .contentShape(Rectangle())
    }
}

// MARK: - 挂载外部文件夹

@MainActor
private struct LumoMountsPanel: View {
    @ObservedObject var model: LumoFoldersModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 10) {
                Text("用系统「文件」选择器添加 iCloud 云盘、下载项或其它 App 暴露的文件夹。授权以安全作用域书签保存在本机（不进 iCloud 备份），每次使用当场开启、用完立刻收回，不在后台扫描。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                LumoGradientButton(title: "添加外部文件夹…", icon: "folder.badge.plus",
                                   enabled: !model.mountsLoading) {
                    model.beginAddMount()
                }

                if model.mountsLoading {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("正在处理授权…").font(.caption).foregroundStyle(.secondary)
                    }
                }
                if !model.mountsMessage.isEmpty {
                    Text(model.mountsMessage)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .lumoPanelCard(elevated: true)

            LumoSectionTitle(title: "已挂载 · \(model.mounts.count)")

            if model.mounts.isEmpty {
                LumoEmptyState(icon: "externaldrive",
                               title: "还没有挂载外部文件夹",
                               message: "点上面的按钮在系统「文件」里选一个文件夹。授权失效或被移动时会提示「重新选择…」，随时可以移除。")
            } else {
                VStack(spacing: 0) {
                    ForEach(model.mounts) { mount in
                        mountRow(mount)
                        if mount.id != model.mounts.last?.id { LumoRowDivider() }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .lumoCard(radius: 20, elevated: false)
            }

            Text("挂载目录只读浏览，不会被 Lumo 修改。AI 的 fs_* 工具碰不到挂载目录：要先把文件「导入」到 work/Shared，生成 work 下的副本。移除挂载只会删掉授权书签，不会删除文件夹或其中的文件。")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .sheet(item: $model.browsingMount) { mount in
            LumoMountBrowser(model: model, mount: mount)
        }
    }

    private func mountRow(_ mount: LumoMountState) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: mount.available ? "folder.fill" : "exclamationmark.triangle.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(mount.available ? LumoTheme.blue : Color.orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text(mount.name)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(mount.message)
                        .font(.caption2)
                        .foregroundStyle(mount.available ? Color.secondary : Color.orange)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                if mount.available {
                    LumoPill(text: "\(mount.entryCount) 项", icon: "doc.on.doc", tint: LumoTheme.blue)
                }
            }
            HStack(spacing: 8) {
                Button {
                    model.openMount(mount)
                } label: {
                    Label("浏览", systemImage: "eye")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(!mount.available)

                Button {
                    model.reselect(mount.id)
                } label: {
                    Label(mount.needsReselect ? "重新选择…" : "重新授权…", systemImage: "arrow.triangle.2.circlepath")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Spacer(minLength: 0)

                Button(role: .destructive) {
                    model.pendingRemovalID = mount.id
                } label: {
                    Label("移除", systemImage: "trash")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(.vertical, 10)
        .alert("移除这个挂载？",
               isPresented: Binding(get: { model.pendingRemovalID == mount.id },
                                    set: { on in if !on { model.pendingRemovalID = nil } })) {
            Button("移除", role: .destructive) { model.removeMount(mount.id) }
            Button("取消", role: .cancel) { model.pendingRemovalID = nil }
        } message: {
            Text("只会删除 Lumo 保存的授权书签；「\(mount.name)」这个文件夹和里面的文件都不会被删除。")
        }
    }
}

// MARK: - 挂载浏览（只读）

@MainActor
private struct LumoMountBrowser: View {
    @ObservedObject var model: LumoFoldersModel
    let mount: LumoMountState
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    LumoSectionTitle(title: "只读浏览 · \(mount.name)")

                    if model.browseListing.entries.isEmpty && !model.browseLoading {
                        LumoEmptyState(icon: "folder",
                                       title: "这里没有可读的文件",
                                       message: model.browseListing.note.isEmpty
                                        ? "所选文件夹里没有普通文件（最多浏览 3 层子目录，隐藏文件与资源包不显示）。"
                                        : model.browseListing.note)
                    } else {
                        VStack(spacing: 0) {
                            ForEach(model.browseListing.entries) { entry in
                                HStack(spacing: 10) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(entry.name)
                                            .font(.subheadline.weight(.medium))
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                        Text(entry.path == entry.name
                                             ? LumoFolderIO.humanSize(entry.size)
                                             : "\(entry.path) · \(LumoFolderIO.humanSize(entry.size))")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                            .truncationMode(.head)
                                    }
                                    Spacer(minLength: 0)
                                    Button("导入") {
                                        model.importFromMount(entry.path)
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                    .disabled(model.browseLoading)
                                }
                                .padding(.vertical, 9)
                                if entry.id != model.browseListing.entries.last?.id { LumoRowDivider() }
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 4)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .lumoCard(radius: 20, elevated: false)
                    }

                    if model.browseLoading {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("处理中…").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if !model.browseListing.note.isEmpty {
                        Text(model.browseListing.note)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Text("这里只读：不会修改外部文件夹。「导入」会把该文件复制一份到 work/Shared（默认不覆盖同名文件），之后 AI 只能操作这份 work 下的副本。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 24)
            }
            .background(LumoAuraBackground(intensity: 0.75).ignoresSafeArea())
            .navigationTitle(mount.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}

// MARK: - iCloud 同步（受限双向）

@MainActor
private struct LumoCloudPanel: View {
    @ObservedObject var model: LumoFoldersModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            channelCard
            if let cloud = model.cloud {
                connectedCard(cloud)
                policyCard
                previewCard
                if let plan = model.plan {
                    planCard(plan)
                    runCard(plan)
                }
            } else {
                chooseCard
            }
            if let outcome = model.outcome { outcomeCard(outcome) }
            boundaryCard
        }
    }

    // MARK: 通道说明（如实说明没有 iCloud 容器 entitlement）

    private var channelCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "info.circle.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(LumoTheme.blue)
                Text("同步通道").font(.footnote.weight(.semibold))
            }
            Text(model.containerAvailable
                 ? "本机检测到 iCloud 容器可用，但本页仍只通过系统「文件」提供者访问你亲自选择的 iCloud 云盘文件夹：不读写 App 私有的 iCloud 容器，也不做后台同步。"
                 : "当前构建没有 iCloud 容器 entitlement：Lumo 不访问 App 私有的 iCloud 容器，也不会把这里叫作「系统云同步」。本页只通过系统「文件」提供者（UIDocumentPicker）访问你在 iCloud 云盘里明确选择的专用文件夹 \(LumoFolderGuard.cloudFolderName)，只同步它里面的内容。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .lumoPanelCard()
    }

    // MARK: 尚未选择专用文件夹

    private var chooseCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            LumoGradientButton(title: "选择 iCloud 云盘专用文件夹…",
                               icon: "icloud.and.arrow.up",
                               enabled: !model.planBusy && !model.running) {
                model.beginChooseCloud()
            }
            Text("先打开系统「文件」App，在 iCloud 云盘顶层新建一个名为 \(LumoFolderGuard.cloudFolderName) 的文件夹（保持为空），再回到这里选择它。名字不符合会被拒绝，避免误同步 iCloud 里的其它内容。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if !model.cloudMessage.isEmpty {
                Text(model.cloudMessage)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .lumoPanelCard(elevated: true)
    }

    // MARK: 已连接

    private func connectedCard(_ cloud: LumoMountState) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "checkmark.icloud.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(cloud.available ? LumoTheme.blue : Color.orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text(cloud.name)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text("iCloud 云盘/\(cloud.name) ↔ work/Shared")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                LumoPill(text: cloud.available ? "已连接" : "需重新选择",
                         icon: cloud.available ? "checkmark" : "exclamationmark.triangle",
                         tint: cloud.available ? LumoTheme.blue : Color.orange)
            }
            Text(cloud.message)
                .font(.caption2)
                .foregroundStyle(cloud.available ? Color.secondary : Color.orange)
                .fixedSize(horizontal: false, vertical: true)
            if let last = model.lastSync {
                HStack(spacing: 6) {
                    Text("上次同步").font(.caption2).foregroundStyle(.secondary)
                    Text(last, style: .relative).font(.caption2).foregroundStyle(.secondary)
                    Text("· 基线 \(model.syncedCount) 项").font(.caption2).foregroundStyle(.secondary)
                }
            }
            HStack(spacing: 8) {
                Button {
                    model.beginChooseCloud()
                } label: {
                    Label(cloud.needsReselect ? "重新选择…" : "更换文件夹…", systemImage: "folder.badge.gearshape")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(model.running || model.planBusy)

                Spacer(minLength: 0)

                Button(role: .destructive) {
                    model.confirmDisconnect = true
                } label: {
                    Label("断开", systemImage: "xmark.circle")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(model.running)
            }
        }
        .lumoPanelCard(elevated: true)
        .alert("断开 iCloud 专用文件夹？", isPresented: $model.confirmDisconnect) {
            Button("断开", role: .destructive) { model.disconnectCloud() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("只删除 Lumo 在本机保存的授权与同步基线；专用文件夹、里面的文件以及 work/Shared 都不会被删除。")
        }
    }

    // MARK: 冲突策略

    private var policyCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("冲突策略（两侧都改过同一个文件时）")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
            Picker("冲突策略", selection: Binding(get: { model.policy }, set: { model.setPolicy($0) })) {
                ForEach(LumoConflictPolicy.allCases) { option in
                    Text(option.title).tag(option)
                }
            }
            .pickerStyle(.menu)
            .disabled(model.running || model.planBusy)
            Text(model.policy.detail)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .lumoPanelCard()
    }

    // MARK: 第一步：预览

    private var previewCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            LumoGradientButton(title: model.plan == nil ? "预览同步内容" : "重新预览",
                               icon: "doc.text.magnifyingglass",
                               enabled: !model.planBusy && !model.running && (model.cloud?.available ?? false)) {
                model.previewCloud()
            }
            if model.planBusy {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在比对两侧内容…").font(.caption).foregroundStyle(.secondary)
                }
            }
            if !model.cloudMessage.isEmpty {
                Text(model.cloudMessage)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("同步范围：work/Shared ↔ 专用文件夹里的普通文件（最多 \(LumoFolderLimits.maxDepth) 层子目录、\(LumoFolderLimits.maxFiles) 个文件、单文件 \(LumoFolderIO.humanSize(LumoFolderLimits.maxFileSize))、合计 \(LumoFolderIO.humanSize(LumoFolderLimits.maxTotalSize))）。只处理常见文档、图像、音视频与源码扩展名；隐藏文件、符号链接、疑似凭据文件一律跳过。预览只读，不写入任何文件。")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .lumoPanelCard()
    }

    // MARK: 预览列表

    private func planCard(_ plan: LumoPlan) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text("同步预览").font(.footnote.weight(.semibold))
                Spacer(minLength: 0)
                Text("待同步 \(plan.pendingCount) · 已一致 \(plan.upToDateCount) · 冲突 \(plan.conflictCount)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            if plan.items.isEmpty {
                Text("两侧都为空，没有可比对的内容。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                VStack(spacing: 0) {
                    ForEach(plan.items) { item in
                        planRow(item)
                        if item.id != plan.items.last?.id { LumoRowDivider() }
                    }
                }
            }
            if !plan.rejected.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    Text("按规则跳过 · \(plan.rejected.count)")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    let shown = Array(plan.rejected.prefix(10))
                    ForEach(shown.indices, id: \.self) { index in
                        Text("· " + shown[index])
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if plan.rejected.count > 10 {
                        Text("……还有 \(plan.rejected.count - 10) 条被跳过")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }
            }
        }
        .lumoPanelCard()
    }

    private func planRow(_ item: LumoPlanItem) -> some View {
        HStack(alignment: .top, spacing: 10) {
            if item.action.isPending {
                Button {
                    model.toggle(item.path)
                } label: {
                    Image(systemName: model.selected.contains(item.path) ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 18))
                        .foregroundStyle(model.selected.contains(item.path) ? LumoTheme.violet : Color.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(model.selected.contains(item.path) ? "取消勾选 \(item.path)" : "勾选 \(item.path)")
            } else {
                Image(systemName: item.action.symbol)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(item.action == .upToDate ? Color.secondary : Color.orange)
                    .frame(width: 20, height: 20)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(item.path)
                    .font(.footnote.weight(.medium))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .truncationMode(.middle)
                Text("\(item.action.title) · \(item.sizeText)")
                    .font(.caption2)
                    .foregroundStyle(item.isConflict ? Color.orange : Color.secondary)
                Text(item.note)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 8)
    }

    // MARK: 第二步：勾选后显式确认

    private func runCard(_ plan: LumoPlan) -> some View {
        let chosen = model.selected.intersection(plan.pendingIDs).count
        return VStack(alignment: .leading, spacing: 8) {
            LumoGradientButton(title: chosen == 0 ? "没有勾选待同步项" : "执行已选 \(chosen) 项…",
                               icon: "checkmark.seal.fill",
                               enabled: chosen > 0 && !model.running && !model.planBusy) {
                model.confirming = true
            }
            if model.running {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在同步，请勿离开本页…").font(.caption).foregroundStyle(.secondary)
                }
            }
            Text("执行前会再校验一次每个文件的内容哈希：预览之后有改动的文件会被跳过。只写入你勾选的条目，从不删除任何一侧的文件。")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .lumoPanelCard(elevated: true)
        .alert("确认同步到 iCloud 云盘？", isPresented: $model.confirming) {
            Button("确认同步") { model.executeCloud() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将按预览写入 \(model.selected.count) 项到 work/Shared 与 iCloud 云盘/\(model.cloud?.name ?? LumoFolderGuard.cloudFolderName)。云端内容由系统「文件」提供者上传，可能产生 iCloud 流量；请确认预览里没有你不想同步的文件。")
        }
    }

    // MARK: 执行结果

    private func outcomeCard(_ outcome: LumoApplyOutcome) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("上次执行结果").font(.footnote.weight(.semibold))
            Text(outcome.summary)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            let lines = outcome.previewLog
            if !lines.isEmpty {
                ForEach(lines.indices, id: \.self) { index in
                    Text("· " + lines[index])
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .lumoPanelCard()
    }

    // MARK: 边界与承诺

    private var boundaryCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            LumoSectionTitle(title: "边界与承诺")
            Text("· 不会自动同步：每次都要你点「预览同步」，逐项看清后再点确认。\n· 不自动上传任何数据，不上传凭据：token、密钥、.env、keychain 一类文件名会被直接跳过。\n· 没有后台任务，也没有用于同步的网络请求代码；App 不在前台时不会传输。\n· AI 的 fs_* 工具只能管理 work 下的副本（含 work/Shared），碰不到 iCloud 云盘上的专用文件夹。\n· 删除不传播：任一侧删掉的文件，下次同步会从另一侧补回；两边都删才会真正消失。\n· 同步基线只存本机（Application Support/LumoFolderSync，不进 iCloud 备份），断开连接即清除。")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .lumoPanelCard()
    }
}
