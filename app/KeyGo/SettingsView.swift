import AppKit
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

private enum KeyGoPalette {
    static let accent = Color(red: 0.31, green: 0.24, blue: 0.67)
    static let lavender = Color(red: 0.94, green: 0.92, blue: 0.99)
    static let paper = Color(red: 0.99, green: 0.98, blue: 0.97)
    static let list = Color(red: 0.97, green: 0.96, blue: 0.98)
    static let line = accent.opacity(0.12)
}

struct SettingsView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hoveredCategory: String?

    let controller: KeyGoController
    @State private var category: Category = .commands
    @State private var selection: UUID?
    @AppStorage("smartRanking") private var smartRanking = true
    @State private var confirmClearRanking = false
    @State private var kindFilter: ActionKind?
    @State private var aliasFilter = ""
    @State private var selectionBeforeAdd: UUID?
    @State private var editor: Editor?
    @State private var editorRevision = 0
    @State private var generalPage: GeneralPage = .launcher
    @State private var editFolders = false
    @State private var editLauncher = false
    @State private var dirty = false
    @State private var pendingNavigation: (() -> Void)?
    @State private var confirmDiscard = false
    @State private var deletion: Editor?
    @State private var confirmDelete = false
    @State private var error: String?
    @State private var confirmReset = false
    @State private var importCandidate: Configuration?
    @State private var confirmImport = false
    @State private var transferStatus: String?
    @State private var importBackup: URL?

    private var config: Configuration { controller.store.configuration }

    var body: some View {
        VStack(spacing: 0) {
            header
            recovery
            HStack(spacing: 0) {
                sidebar
                KeyGoPalette.line.frame(width: 1)
                HStack(spacing: 0) {
                    itemList
                    KeyGoPalette.line.frame(width: 1)
                    detail
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .disabled(controller.store.loadError != nil)
            }
        }
        .frame(minWidth: 820, minHeight: 510)
        .background(KeyGoPalette.paper)
        .font(.system(size: 15))
        .tint(KeyGoPalette.accent)
        .preferredColorScheme(.light)
        .onAppear {
            if editorRevision == 0 {
                selectCategory(controller.launcherError == nil ? .commands : .general)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            controller.refreshLoginStatus()
        }
        .sheet(isPresented: $editFolders) {
            FolderPreferences(selected: Set(config.searchRoots), saved: FolderScope.paths(config.savedFolderPaths ?? [])
                .union(config.configuredRoots.subtracting(config.searchRoots))) { paths, saved in
                try controller.save {
                    $0.folderPaths = paths.map { ($0 as NSString).abbreviatingWithTildeInPath }
                    $0.savedFolderPaths = saved
                }
            }
        }
        .sheet(isPresented: $editLauncher) {
            LauncherShortcutEditor(controller: controller, close: { editLauncher = false })
                .frame(width: 475, height: 250)
        }
        .alert("无法完成操作", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("好") { error = nil }
        } message: {
            Text(error ?? "")
        }
        .alert("放弃未保存的更改？", isPresented: $confirmDiscard) {
            Button("继续编辑", role: .cancel) { pendingNavigation = nil }
            Button("放弃更改", role: .destructive) {
                let navigate = pendingNavigation
                pendingNavigation = nil
                dirty = false
                navigate?()
            }
        }
        .alert("删除「\(deletion?.title ?? "")」？", isPresented: $confirmDelete) {
            Button("取消", role: .cancel) { deletion = nil }
            Button("删除", role: .destructive) {
                if let deletion { attempt { try delete(deletion) } }
                deletion = nil
            }
        } message: {
            if let deletion, config.hotkeys.contains(where: { $0.targetAliasID == deletion.item.id }) {
                Text("绑定到此指令的全局快捷键也会删除。")
            }
        }
        .alert("替换本机 KeyGo 配置？", isPresented: $confirmImport) {
            Button("取消", role: .cancel) { importCandidate = nil }
            Button("导入并替换", role: .destructive, action: applyImport)
        } message: {
            if let candidate = importCandidate {
                Text("将导入 \(candidate.aliases.count) 个指令和 \(candidate.hotkeys.count) 条全局快捷键，并替换本机配置。现有配置会先备份。")
            }
        }
        .confirmationDialog("备份当前文件并恢复默认设置？", isPresented: $confirmReset) {
            Button("备份并重置", role: .destructive) { recover(reset: true) }
        }
    }

    @ViewBuilder private var recovery: some View {
        if let error = controller.launchError {
            Label(error, systemImage: "exclamationmark.triangle")
                .foregroundStyle(.red).padding()
        }
        if let loadError = controller.store.loadError {
            VStack(alignment: .leading, spacing: 8) {
                Label(loadError, systemImage: "exclamationmark.triangle")
                HStack {
                    Button("在 Finder 中查看") {
                        NSWorkspace.shared.activateFileViewerSelecting([controller.store.location])
                    }
                    Button("重新读取") { recover(reset: false) }
                    Button("导入配置…", action: chooseImport)
                    Button("备份并重置…") { confirmReset = true }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
            Divider()
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(width: 43, height: 43)
                .accessibilityHidden(true)
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Text("KeyGo")
                    .font(.system(size: 23, weight: .bold, design: .rounded))
                if let shortVersionBadge {
                    Button {
                        navigate {
                            selectCategory(.general)
                            generalPage = .about
                        }
                    } label: {
                        Text(shortVersionBadge)
                            .font(.system(size: 12, weight: .semibold, design: .rounded))
                            .foregroundStyle(KeyGoPalette.accent)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(KeyGoPalette.accent.opacity(0.11), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .help(versionLabel)
                    .accessibilityLabel("版本 \(shortVersionBadge)，点击查看关于与更新")
                }
            }
            Spacer()
            Button {
                navigate {
                    if category == .general {
                        selectCategory(.commands)
                    } else {
                        generalPage = .launcher
                        selectCategory(.general)
                    }
                }
            } label: {
                Image(systemName: category == .general ? "arrow.backward" : "gearshape")
                    .font(.system(size: 16, weight: .medium))
                    .frame(width: 22, height: 22)
            }
            .controlSize(.large)
            .help(category == .general ? "返回指令列表" : "通用设置")
            .accessibilityLabel(category == .general ? "返回指令列表" : "通用设置")
            Button {
                navigate { NSApp.terminate(nil) }
            } label: {
                Label("退出 KeyGo", systemImage: "power")
                    .font(.system(size: 14, weight: .semibold))
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
        }
        .padding(.horizontal, 20)
        .frame(height: 65)
        .background(
            LinearGradient(colors: [KeyGoPalette.lavender, KeyGoPalette.paper],
                           startPoint: .leading, endPoint: .trailing)
        )
        .overlay(alignment: .bottom) { KeyGoPalette.line.frame(height: 1) }
    }

    private var sidebar: some View {
        VStack(spacing: 8) {
            navigationButton(nil)
            ForEach(ActionKind.allCases) { kind in
                navigationButton(kind)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 12)
        .frame(width: 94)
        .background(
            LinearGradient(colors: [KeyGoPalette.lavender, KeyGoPalette.paper],
                           startPoint: .top, endPoint: .bottom)
        )
    }

    private func navigationButton(_ kind: ActionKind?) -> some View {
        let selected = category == .commands && kindFilter == kind
        let title = kind?.title ?? "全部"
        return Button {
            guard !selected else { return }
            navigate {
                kindFilter = kind
                selectCategory(.commands)
            }
        } label: {
            VStack(spacing: 5) {
                Image(systemName: kind?.icon ?? "square.grid.2x2.fill").font(.system(size: 20, weight: .medium))
                Text(title).font(.system(size: 13, weight: .semibold))
            }
            .frame(width: 72, height: 62)
            .foregroundStyle(selected ? KeyGoPalette.accent : Color.secondary)
            .background {
                RoundedRectangle(cornerRadius: 13)
                    .fill(selected ? Color.white : KeyGoPalette.accent.opacity(hoveredCategory == title ? 0.08 : 0))
                    .shadow(color: KeyGoPalette.accent.opacity(selected ? 0.14 : 0), radius: 5, y: 2)
            }
            .contentShape(RoundedRectangle(cornerRadius: 13))
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: selected)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: hoveredCategory)
        }
        .buttonStyle(.plain)
        .onHover { hoveredCategory = $0 ? title : nil }
        .help(title)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var itemList: some View {
        VStack(spacing: 0) {
            HStack {
                Text(category == .general ? category.title : (kindFilter?.title ?? "全部指令")).font(.system(size: 17, weight: .semibold)).accessibilityAddTraits(.isHeader)
                Spacer()
                if category != .general {
                    Button { navigate(addItem) } label: {
                        Label("新增", systemImage: "plus").fixedSize()
                    }
                    .help(category.addTitle)
                    .accessibilityLabel(category.addTitle)
                }
            }
            .padding(.horizontal, 14)
            .frame(height: 56)
            KeyGoPalette.line.frame(height: 1)
            if category == .general {
                List(selection: $generalPage.optional) {
                    ForEach(GeneralPage.allCases, id: \.self) { page in
                        Label(page.title, systemImage: page.icon)
                            .padding(.vertical, 6)
                            .tag(page)
                    }
                }
                .listStyle(.sidebar)
                .scrollContentBackground(.hidden)
                .accessibilityLabel("通用设置分类")
            } else {
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    TextField("筛选名称或指令", text: $aliasFilter)
                        .textFieldStyle(.plain)
                        .font(.system(size: 13))
                    if !aliasFilter.isEmpty {
                        Button { aliasFilter = "" } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("清除筛选")
                    }
                }
                .padding(8)
                .background(.white, in: RoundedRectangle(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(KeyGoPalette.line))
                .padding(.horizontal, 14)
                .padding(.vertical, 9)

                let aliases = filteredAliases
                let bindings = Dictionary(grouping: config.hotkeys.filter(\.enabled), by: \.targetAliasID)
                List(selection: Binding(get: { selection }, set: selectRow)) {
                    ForEach(aliases) { item in
                        let shortcuts = bindings[item.id] ?? []
                        row(item, shortcut: shortcuts.first?.shortcut.label,
                            problem: shortcuts.compactMap { controller.hotkeyErrors[$0.id] }.first)
                            .tag(item.id)
                    }
                }
                .listStyle(.inset)
                .environment(\.defaultMinListRowHeight, 0)
                .scrollContentBackground(.hidden)
                .accessibilityLabel(category.title)
                .overlay {
                    if aliases.isEmpty, !aliasFilter.trimmed.isEmpty {
                        Text("没有匹配的指令").foregroundStyle(.secondary)
                            .allowsHitTesting(false)
                    }
                }
            }
        }
        .frame(width: 250)
        .background(KeyGoPalette.list)
    }

    private func row(_ item: AliasItem, shortcut: String?, problem: String?) -> some View {
        HStack(spacing: 8) {
            Image(systemName: item.kind.icon)
                .foregroundStyle(KeyGoPalette.accent)
                .frame(width: 18)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.name).font(.system(size: 14, weight: .medium)).lineLimit(1)
                HStack(spacing: 6) {
                    Text(item.alias).font(.system(size: 12, design: .monospaced))
                    if let shortcut { Text(shortcut).font(.system(size: 12)).fixedSize() }
                    if !item.enabled { Text("已停用").font(.system(size: 12)).fixedSize() }
                }
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
            Spacer(minLength: 0)
            if let problem {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                    .help(problem)
                    .accessibilityLabel(problem)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var detail: some View {
        if category == .general {
            VStack(spacing: 0) {
                detailHeading(generalPage.title)
                general
            }
        } else if let editor {
            AliasEditor(controller: controller, value: editor.item, isNew: editor.isNew,
                        onDirty: { dirty = $0 }, cancel: cancelEditing,
                        delete: editor.isNew ? nil : { requestDeletion(editor) }, save: saveAlias)
                .id(editorRevision)
        } else {
            ContentUnavailableView {
                Label(category.emptyTitle, systemImage: kindFilter?.icon ?? category.icon)
            } description: {
                Text("点列表上方的「新增」添加第一项。")
                    .font(.system(size: 15))
            }
        }
    }

    private var visibleAliases: [AliasItem] {
        config.aliases.filter { kindFilter == nil || $0.kind == kindFilter }
    }

    private var filteredAliases: [AliasItem] {
        let filter = aliasFilter.trimmed
        guard !filter.isEmpty else { return visibleAliases }
        return visibleAliases.filter {
            $0.name.localizedStandardContains(filter) || $0.alias.localizedStandardContains(filter)
        }
    }

    private var selectedEditor: Editor? {
        guard let selection else { return nil }
        return visibleAliases.first(where: { $0.id == selection }).map { Editor(item: $0, isNew: false) }
    }

    private func selectCategory(_ next: Category) {
        category = next
        aliasFilter = ""
        selectionBeforeAdd = nil
        selectRowImmediately(next == .general ? nil : firstID)
    }

    private var firstID: UUID? {
        visibleAliases.first?.id
    }

    private func selectRow(_ id: UUID?) {
        guard let id, id != selection || selectedEditor?.id != editor?.id else { return }
        navigate { selectRowImmediately(id) }
    }

    private func selectRowImmediately(_ id: UUID?) {
        selection = id
        setEditor(selectedEditor)
    }

    private func setEditor(_ value: Editor?) {
        editor = value
        editorRevision += 1
        dirty = false
    }

    private func navigate(_ action: @escaping () -> Void) {
        if dirty {
            pendingNavigation = action
            confirmDiscard = true
        } else {
            action()
        }
    }

    private func addItem() {
        if let selection { selectionBeforeAdd = selection }
        let kind: ActionKind = kindFilter ?? .app
        selectRowImmediately(nil)
        setEditor(Editor(item: AliasItem(kind: kind), isNew: true))
    }

    private func cancelEditing() {
        if selection == nil {
            selectRowImmediately(selectionBeforeAdd ?? firstID)
        } else {
            setEditor(selectedEditor)
        }
    }

    private func saveAlias(_ saved: AliasItem, bindings: [HotkeyItem]) throws {
        let previous = config.hotkeys.filter { $0.targetAliasID == saved.id }
        for binding in bindings where binding.enabled {
            let changed = !previous.contains {
                $0.id == binding.id && $0.enabled && $0.shortcut == binding.shortcut
            }
            guard changed else { continue }
            guard binding.shortcut != config.launcherHotkey,
                  !config.hotkeys.contains(where: {
                      $0.targetAliasID != saved.id && $0.enabled && $0.shortcut == binding.shortcut
                  }),
                  !bindings.contains(where: {
                      $0.id != binding.id && $0.enabled && $0.shortcut == binding.shortcut
                  }) else {
                throw KeyGoError("组合键 \(binding.shortcut.label) 与 KeyGo 中的另一个快捷键重复。")
            }
        }

        try controller.save { config in
            var remaining = Dictionary(uniqueKeysWithValues: bindings.map { ($0.id, $0) })
            config.hotkeys = config.hotkeys.compactMap { binding in
                guard binding.targetAliasID == saved.id else { return binding }
                return remaining.removeValue(forKey: binding.id)
            }
            config.hotkeys.append(contentsOf: bindings.filter { remaining[$0.id] != nil })
            if let index = config.aliases.firstIndex(where: { $0.id == saved.id }) {
                config.aliases[index] = saved
            } else {
                config.aliases.append(saved)
            }

        }
        if kindFilter != saved.kind { kindFilter = nil }
        if !filteredAliases.contains(where: { $0.id == saved.id }) { aliasFilter = "" }
        selectRowImmediately(saved.id)
    }

    private func requestDeletion(_ item: Editor) {
        deletion = item
        confirmDelete = true
    }

    private func delete(_ item: Editor) throws {
        try controller.save { config in
            config.aliases.removeAll { $0.id == item.item.id }
            config.hotkeys.removeAll { $0.targetAliasID == item.item.id }
        }
        selectRowImmediately(firstID)
    }

    private func recover(reset: Bool) {
        attempt {
            try controller.recover(reset: reset)
            selectCategory(category)
        }
    }

    private var general: some View {
        Form {
            if generalPage == .launcher {
                Section {
                    LabeledContent("唤醒快捷键") {
                        Text(config.launcherHotkey.label).monospaced()
                        Button("更改…") { editLauncher = true }
                    }
                    if let problem = controller.launcherError {
                        Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                    }
                    if config.launcherHotkey == .launcher || controller.launcherError != nil {
                        Text("若 ⌘ 空格仍打开 Spotlight，可更改 KeyGo 快捷键，或在系统设置 → 键盘 → 键盘快捷键 → Spotlight 中调整。")
                            .font(.system(size: 13)).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Picker("唤醒时的输入语言", selection: Binding(get: {
                        config.effectiveLauncherInputLanguage
                    }, set: { language in
                        attempt { try controller.save { $0.launcherInputLanguage = language } }
                    })) {
                        ForEach(LauncherInputLanguage.allCases, id: \.self) { language in
                            Text(language.title).tag(language)
                        }
                    }
                    Text("每次唤醒时切换。选择中文前，请在 macOS 键盘设置中添加中文输入法。")
                        .font(.system(size: 13)).foregroundStyle(.secondary)
                    Picker("默认搜索", selection: Binding(get: { config.effectiveSearchProvider }, set: { selected in
                        attempt { try controller.save { $0.defaultSearchProvider = selected } }
                    })) {
                        ForEach(SearchProvider.defaultOptions) { provider in
                            Text(provider.preset.name).tag(provider)
                        }
                    }
                    Text(config.effectiveSearchFolders ? "找不到指令、应用或文件夹时，使用此网站搜索。" : "找不到指令或本机应用时，使用此网站搜索。")
                        .font(.system(size: 13)).foregroundStyle(.secondary)
                }
                Section("智能排序") {
                    Toggle("记住使用习惯", isOn: $smartRanking)
                    Text("优先显示精确匹配，再按相同输入下的使用频率和最近选择排序。记录仅保存在本机。")
                    Button("清除排序记忆") { confirmClearRanking = true }
                        .alert("清除本机排序记忆？", isPresented: $confirmClearRanking) {
                            Button("取消", role: .cancel) {}
                            Button("清除", role: .destructive) { controller.clearRanking() }
                        }
                }
            } else if generalPage == .scope {
                Section {
                    Toggle("搜索本机文件夹", isOn: Binding(get: {
                        config.effectiveSearchFolders
                    }, set: { enabled in
                        attempt { try controller.save { $0.searchFolders = enabled } }
                    }))
                    LabeledContent("Spotlight 索引与搜索范围") {
                        Text(config.searchRoots.isEmpty ? "未选择目录" : "已选 \(config.searchRoots.count) 个目录")
                            .foregroundStyle(.secondary)
                        Button("检测与设置…") { editFolders = true }
                    }
                }
            } else if generalPage == .system {
                Section {
                    Toggle("显示菜单栏图标", isOn: preference(\.showMenuBarIcon))
                    Toggle("显示 Dock 图标", isOn: preference(\.showDockIcon))
                    Toggle("登录时启动", isOn: Binding(get: {
                        controller.loginStatus == .enabled || controller.loginStatus == .requiresApproval
                    }, set: { value in attempt { try controller.setLoginItem(value) } }))
                    if controller.loginStatus == .requiresApproval {
                        Button("在系统设置中允许登录时启动") { SMAppService.openSystemSettingsLoginItems() }
                    }
                }
            } else if generalPage == .transfer {
                Section {
                    Text("将指令、全局快捷键、默认搜索和显示偏好保存为 JSON，再导入到另一台 Mac。登录时启动由各台 Mac 单独设置。")
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 12) {
                        Button(action: chooseImport) {
                            Label("导入配置…", systemImage: "square.and.arrow.down")
                        }
                        Button(action: chooseExport) {
                            Label("导出配置…", systemImage: "square.and.arrow.up")
                        }
                    }
                    .controlSize(.large)
                    if let transferStatus {
                        Label(transferStatus, systemImage: "checkmark.circle")
                            .foregroundStyle(KeyGoPalette.accent)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityAddTraits(.updatesFrequently)
                    }
                    if let importBackup {
                        Button("在 Finder 中查看备份") {
                            NSWorkspace.shared.activateFileViewerSelecting([importBackup])
                        }
                    }
                }
            } else {
                Section {
                    HStack(spacing: 12) {
                        Image(nsImage: NSApp.applicationIconImage)
                            .resizable()
                            .scaledToFit()
                            .frame(width: 48, height: 48)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("KeyGo").font(.system(size: 20, weight: .semibold))
                            Text(versionLabel).foregroundStyle(.secondary)
                        }
                    }
                    Text("用自定义指令或全局快捷键打开应用、文件夹和网页，也可以把关键词传给你配置的网站。")
                    LabeledContent("软件更新") {
                        Button("检查更新…", action: controller.checkForUpdates)
                            .disabled(!controller.canCheckForUpdates)
                    }
                    Text("KeyGo 运行时每 3 天自动检查。发现新版后，由你确认安装。")
                        .font(.system(size: 13)).foregroundStyle(.secondary)
                }
                Section {
                    Link(destination: URL(string: "https://sampoy.cn/")!) {
                        Label("作者主页", systemImage: "arrow.up.right")
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private var shortVersionBadge: String? {
        let version = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "").trimmed
        return version.isEmpty ? nil : "v\(version)"
    }

    private var versionLabel: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        return "版本 \(version)（构建 \(build)）"
    }

    private func chooseImport() {
        let panel = NSOpenPanel()
        panel.title = "导入 KeyGo 配置"
        panel.prompt = "读取配置"
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        attempt {
            importCandidate = try SettingsStore.readConfiguration(from: url)
            confirmImport = true
        }
    }

    private func applyImport() {
        guard let candidate = importCandidate else { return }
        importCandidate = nil
        attempt {
            importBackup = try controller.importConfiguration(candidate)
            selectCategory(.general)
            generalPage = .transfer
            let hasConflicts = controller.launcherError != nil || !controller.hotkeyErrors.isEmpty
            transferStatus = hasConflicts ? "配置已导入。请查看启动器或对应条目的快捷键提示。" : "配置已导入并生效。"
        }
    }

    private func chooseExport() {
        let panel = NSSavePanel()
        panel.title = "导出 KeyGo 配置"
        panel.prompt = "导出"
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "KeyGo-配置.json"
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        attempt {
            try controller.store.exportConfiguration(to: url)
            transferStatus = "已导出 \(url.lastPathComponent)"
        }
    }

    private func preference(_ path: WritableKeyPath<Configuration, Bool>) -> Binding<Bool> {
        Binding(get: { config[keyPath: path] }, set: { value in
            attempt { try controller.save { $0[keyPath: path] = value } }
        })
    }

    private func attempt(_ operation: () throws -> Void) {
        do { try operation() } catch { self.error = error.localizedDescription }
    }

    private enum Category: Hashable {
        case commands, general
        var title: String { self == .commands ? "自定义指令" : "通用设置" }
        var icon: String { self == .commands ? "command" : "gearshape" }
        var addTitle: String { "新增指令" }
        var emptyTitle: String { "暂无指令" }
    }

    private enum GeneralPage: CaseIterable, Hashable {
        case launcher, scope, system, transfer, about

        var title: String {
            switch self {
            case .launcher: "启动器"
            case .scope: "搜索范围"
            case .system: "系统与外观"
            case .transfer: "配置迁移"
            case .about: "关于"
            }
        }

        var icon: String {
            switch self {
            case .launcher: "bolt"
            case .scope: "folder"
            case .system: "macwindow"
            case .transfer: "arrow.left.arrow.right"
            case .about: "info.circle"
            }
        }

        var optional: Self? {
            get { self }
            set { if let newValue { self = newValue } }
        }
    }

    private struct Editor {
        let item: AliasItem
        let isNew: Bool

        var id: UUID { item.id }
        var title: String { item.name }
    }
}

private func detailHeading(_ title: String) -> some View {
    VStack(spacing: 0) {
        Text(title)
            .font(.system(size: 18, weight: .semibold))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .accessibilityAddTraits(.isHeader)
        Divider()
    }
    .frame(height: 56)
}

private struct EditorFooter: View {
    let error: String?
    let delete: (() -> Void)?
    let cancel: () -> Void
    let save: () -> Void
    var canSave = true
    var canCancel = true

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let error {
                Label(error, systemImage: "exclamationmark.circle")
                    .font(.callout).foregroundStyle(.red)
                    .padding(.horizontal, 20).padding(.bottom, 10)
            }
            Divider()
            HStack {
                if let delete {
                    Button(role: .destructive, action: delete) {
                        Label("删除", systemImage: "trash")
                    }
                }
                Spacer()
                Button("取消", action: cancel).keyboardShortcut(.cancelAction)
                    .disabled(!canCancel)
                Button("保存", action: save).keyboardShortcut(.defaultAction)
                    .disabled(!canSave)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
    }
}

private struct AliasEditor: View {
    private let initial: AliasItem
    private let initialBindings: [HotkeyItem]
    let controller: KeyGoController
    let isNew: Bool
    let onDirty: (Bool) -> Void
    let cancel: () -> Void
    let delete: (() -> Void)?
    let save: (AliasItem, [HotkeyItem]) throws -> Void
    @State private var value: AliasItem
    @State private var error: String?
    @State private var webAddress: String
    @State private var searchTemplate: String
    @State private var searchPreset: SearchProvider?
    @State private var bindings: [HotkeyItem]
    @State private var recordingID: UUID?

    init(controller: KeyGoController, value: AliasItem, isNew: Bool, onDirty: @escaping (Bool) -> Void,
         cancel: @escaping () -> Void, delete: (() -> Void)?,
         save: @escaping (AliasItem, [HotkeyItem]) throws -> Void) {
        self.controller = controller
        initial = value
        let existing = controller.store.configuration.hotkeys.filter { $0.targetAliasID == value.id }
        initialBindings = existing
        _bindings = State(initialValue: existing)
        self.isNew = isNew
        self.onDirty = onDirty
        self.cancel = cancel
        self.delete = delete
        self.save = save
        _value = State(initialValue: value)
        _webAddress = State(initialValue: value.kind == .web ? value.target : "")
        _searchTemplate = State(initialValue: value.kind == .search ? value.target : "")
        _searchPreset = State(initialValue: value.kind == .search ? SearchProvider.allCases.first {
            $0.preset.template == value.target && $0.preset.home == value.homeURL
        } : nil)
    }

    var body: some View {
        VStack(spacing: 0) {
            detailHeading(isNew ? "新增指令" : "编辑指令")
            Form {
                Section("基本信息") {
                    Picker("类型", selection: $value.kind) {
                        ForEach(ActionKind.allCases) { Text($0.title).tag($0) }
                    }.pickerStyle(.segmented)
                    .onChange(of: value.kind) {
                        value.target = value.kind == initial.kind ? initial.target : ""
                        if value.kind == .search && initial.kind != .search {
                            for index in bindings.indices { bindings[index].prefill = true }
                        }
                    }
                    TextField("名称", text: $value.name)
                    TextField("指令", text: $value.alias)
                    if let other = controller.store.configuration.aliases.first(where: {
                        $0.id != value.id && $0.enabled && $0.normalizedAlias == value.normalizedAlias
                    }), value.enabled {
                        Text("「\(other.name)」也使用此指令。保留后会同时显示，按使用习惯排序。")
                            .foregroundStyle(.orange)
                    }
                    Toggle("启用", isOn: $value.enabled)
                }
                Section(value.kind == .app ? "目标应用" : "打开方式") {
                    if value.kind == .app {
                        LabeledContent("应用") {
                            Text(applicationName).lineLimit(1)
                            Button("选择…") { chooseApp() }
                        }
                    } else if value.kind == .folder {
                        LabeledContent("文件夹") {
                            Text(value.target.isEmpty ? "未选择" : value.target)
                                .lineLimit(1).truncationMode(.middle).help(value.target)
                            Button("选择…") { chooseFolder() }
                        }
                        Text("直接在访达打开此目录，无需 Spotlight 索引。").foregroundStyle(.secondary)
                    } else {
                        if value.kind == .web {
                            TextField("网页地址", text: $webAddress)
                        } else {
                            keywordFields
                        }
                        Picker("浏览器", selection: $value.browserID) {
                            Text("系统默认").tag(nil as String?)
                            ForEach(browserOptions, id: \.id) { option in
                                Text(option.title).tag(Optional(option.id))
                            }
                        }
                    }
                }
                shortcutFields
            }
            .formStyle(.grouped)
            EditorFooter(error: error, delete: delete, cancel: cancel, save: saveDraft,
                         canSave: recordingID == nil && (isNew || hasChanges), canCancel: recordingID == nil && (isNew || hasChanges))
        }
        .onChange(of: hasChanges) { _, changed in onDirty(changed) }
        .onDisappear(perform: stopRecording)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            stopRecording()
        }
    }

    private var keywordFields: some View {
        Group {
            Picker("搜索网站", selection: Binding(get: { searchPreset }, set: selectSearchPreset)) {
                ForEach(SearchProvider.allCases) { provider in
                    Text(provider.preset.name).tag(Optional(provider))
                }
                Text("自定义").tag(nil as SearchProvider?)
            }
            if searchPreset == nil {
                TextField("搜索网址", text: $searchTemplate, prompt: Text("https://example.com/search?q={query}"))
                TextField("无关键词时打开（可选）", text: $value.homeURL, prompt: Text("默认打开网站首页"))
                Text("用 {query} 代表要搜索的关键词。")
                    .font(.system(size: 13)).foregroundStyle(.secondary)
            }
            let alias = value.alias.trimmed.isEmpty ? "指令" : value.alias.trimmed
            Text("输入「\(alias) 关键词」即可搜索。单独输入「\(alias)」会打开设定的网站入口。")
                .font(.system(size: 13)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func selectSearchPreset(_ provider: SearchProvider?) {
        let previous = searchPreset?.preset
        searchPreset = provider
        guard let preset = provider?.preset else { return }
        searchTemplate = preset.template
        value.homeURL = preset.home
        if value.name.trimmed.isEmpty || (isNew && value.name == previous?.name) {
            value.name = preset.name
        }
        if value.alias.trimmed.isEmpty || (isNew && value.alias == previous?.alias) {
            value.alias = preset.alias
        }
    }

    private var shortcutFields: some View {
        Section("全局快捷键") {
            ForEach($bindings) { $binding in
                let id = binding.id
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Toggle(isOn: $binding.enabled) {
                            Text(recordingID == id ? "请按下组合键" : binding.shortcut.label)
                        }
                        .accessibilityLabel("启用 \(binding.shortcut.label)")
                        Spacer()
                        Button("重新录制") { recordShortcut(id) }
                        Button("移除", role: .destructive) { bindings.removeAll { $0.id == id } }
                    }
                    if value.kind == .search {
                        Toggle("打开启动框并等待输入关键词", isOn: $binding.prefill)
                    }
                    if initialBindings.contains(binding), let problem = controller.hotkeyErrors[id] {
                        Label(problem, systemImage: "exclamationmark.circle")
                            .font(.system(size: 13)).foregroundStyle(.red)
                    }
                }
                .disabled(recordingID != nil)
            }
            if recordingID != nil {
                Button("停止录制（Esc）", action: stopRecording)
            } else {
                Button { recordShortcut(nil) } label: {
                    Label("录制新组合键", systemImage: "keyboard")
                }
            }
        }
    }

    private func recordShortcut(_ id: UUID?) {
        recordingID = id ?? UUID()
        error = nil
        controller.beginRecording { captured in
            stopRecording()
            guard let captured else { return }
            guard !captured.isReserved else {
                error = "请使用包含 ⌘、⌥ 或 ⌃ 的组合键，并避开系统保留键。"
                return
            }
            if let id, let index = bindings.firstIndex(where: { $0.id == id }) {
                bindings[index].shortcut = captured
            } else {
                bindings.append(HotkeyItem(shortcut: captured, targetAliasID: value.id, prefill: value.kind == .search))
            }
        }
    }

    private func stopRecording() {
        guard recordingID != nil else { return }
        recordingID = nil
        controller.endRecording()
    }

    private var draft: AliasItem {
        var draft = value
        switch draft.kind {
        case .app, .folder: break
        case .web: draft.target = webAddress
        case .search: draft.target = searchTemplate.trimmed
        }
        return draft
    }

    private var hasChanges: Bool {
        draft != initial || bindings != initialBindings ||
            webAddress != (initial.kind == .web ? initial.target : "") ||
            searchTemplate != (initial.kind == .search ? initial.target : "")
    }

    private func saveDraft() {
        do {
            var item = draft
            item.alias = item.alias.trimmed
            item.name = item.name.trimmed
            if item.kind == .search, item.homeURL.trimmed.isEmpty {
                let url = try item.searchURL("KeyGo")
                var components = URLComponents()
                components.scheme = url.scheme
                components.host = url.host()
                components.port = url.port
                item.homeURL = components.url?.absoluteString ?? ""
            }
            let savedBindings = bindings.map { binding in
                var result = binding
                if item.kind != .search { result.prefill = false }
                return result
            }
            try save(item, savedBindings)
        } catch {
            self.error = error.localizedDescription
        }
    }

    private var applicationName: String {
        if value.target.isEmpty { return "未选择" }
        let url = value.target.hasPrefix("/") ? URL(fileURLWithPath: value.target) :
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: value.target)
        return url?.deletingPathExtension().lastPathComponent ?? value.target
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        value.target = url.path
        if value.name.trimmed.isEmpty { value.name = url.lastPathComponent }
    }

    private func chooseApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = FileManager.default.urls(for: .applicationDirectory, in: .localDomainMask).first
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if let id = Bundle(url: url)?.bundleIdentifier,
           let registeredURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id),
           registeredURL.resolvingSymlinksInPath() == url.resolvingSymlinksInPath() {
            value.target = id
        } else {
            value.target = url.path
        }
        if value.name.trimmed.isEmpty { value.name = url.deletingPathExtension().lastPathComponent }
        if value.alias.trimmed.isEmpty {
            let base = value.name.lowercased().filter { $0.isLetter || $0.isNumber }
            let stem = base.isEmpty ? "app" : base
            let existing = Set(controller.store.configuration.aliases.filter { $0.id != value.id }.map(\.normalizedAlias))
            var suggestion = stem
            var suffix = 2
            while existing.contains(suggestion) {
                suggestion = stem + String(suffix)
                suffix += 1
            }
            value.alias = suggestion
        }
    }

    private var browserOptions: [BrowserOption] {
        let workspace = NSWorkspace.shared
        // This URL is used only to ask Launch Services which apps handle HTTPS.
        let https = URL(string: "https://example.com")!
        var ids: Set<String> = []
        var options: [BrowserOption] = []
        for (id, name) in [("com.apple.Safari", "Safari"), ("com.google.Chrome", "Google Chrome")] {
            ids.insert(id)
            let title = workspace.urlForApplication(withBundleIdentifier: id) == nil ? "\(name)（未安装）" : name
            options.append(BrowserOption(id: id, title: title))
        }
        for url in workspace.urlsForApplications(toOpen: https) {
            guard let id = Bundle(url: url)?.bundleIdentifier, ids.insert(id).inserted else { continue }
            options.append(BrowserOption(id: id, title: url.deletingPathExtension().lastPathComponent))
        }
        if let id = value.browserID, ids.insert(id).inserted {
            options.append(BrowserOption(id: id, title: "\(id)（未找到）"))
        }
        return options
    }

    private struct BrowserOption {
        let id: String
        let title: String
    }
}

private struct LauncherShortcutEditor: View {
    let controller: KeyGoController
    let close: () -> Void
    @State private var shortcut: Shortcut
    @State private var recording = false
    @State private var error: String?

    init(controller: KeyGoController, close: @escaping () -> Void) {
        self.controller = controller
        self.close = close
        _shortcut = State(initialValue: controller.store.configuration.launcherHotkey)
    }

    var body: some View {
        VStack(spacing: 0) {
            detailHeading("唤醒快捷键")
            Form {
                LabeledContent("组合键") {
                    Text(recording ? "请按下组合键" : shortcut.label).monospaced()
                    Button(recording ? "停止" : "录制…") {
                        if recording { stopRecording() } else { startRecording() }
                    }
                    if shortcut != .launcher, !recording {
                        Button("恢复默认") {
                            shortcut = .launcher
                            error = nil
                        }
                    }
                }
            }
            .formStyle(.grouped)
            EditorFooter(error: error, delete: nil, cancel: {
                stopRecording()
                close()
            }, save: save, canSave: !recording)
        }
        .onDisappear(perform: stopRecording)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            stopRecording()
        }
    }

    private func startRecording() {
        recording = true
        error = nil
        controller.beginRecording { captured in
            stopRecording()
            guard let captured else { return }
            guard !captured.isReserved else {
                error = "请使用包含 ⌘、⌥ 或 ⌃ 的组合键，并避开系统保留键。"
                return
            }
            shortcut = captured
        }
    }

    private func stopRecording() {
        guard recording else { return }
        controller.endRecording()
        recording = false
    }

    private func save() {
        if controller.store.configuration.hotkeys.contains(where: { $0.enabled && $0.shortcut == shortcut }) {
            error = "与 KeyGo 中的另一个快捷键重复。"
            return
        }
        do {
            try controller.save { $0.launcherHotkey = shortcut }
            close()
        } catch { self.error = error.localizedDescription }
    }
}

private struct FolderPreferences: View {
    @Environment(\.dismiss) private var dismiss
    @State var selected: Set<String>
    @State var saved: Set<String>
    let save: ([String], [String]) throws -> Void
    @State private var statuses: [String: String] = [:]
    @State private var revision = 0
    @State private var error: String?
    @State private var volumes: [String] = []
    @State private var notice: String?
    private let home = FolderScope.home
    private var presets: [String] { [home, FolderScope.cloud] }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("文件夹搜索").font(.title2.bold())
                Spacer()
                Button("重新检测") { refresh() }
            }
            Text("用户主目录包含桌面、下载、文稿和自建文件夹。iCloud 云盘需单独选择。若只想搜索指定目录，请先取消勾选用户主目录，再添加目录。")
                .foregroundStyle(.secondary)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    row(home, "用户主目录")
                    row(FolderScope.cloud, "iCloud 云盘")
                    Divider()
                    Text("外接卷与自定义目录").font(.headline)
                    ForEach(saved.union(selected).union(volumes).subtracting(presets).sorted(), id: \.self) { path in
                        row(path, (path as NSString).abbreviatingWithTildeInPath)
                    }
                    Button("添加目录…") { choose() }
                    if selected.isEmpty { Text("未选择目录，快捷输入将不显示文件夹。").foregroundStyle(.orange) }
                    Divider()
                    Text("如何恢复索引？").font(.headline)
                    Text("在系统设置 → 聚焦 → 搜索隐私中，移除要搜索的磁盘或目录。若索引异常，可先添加再移除目标目录，等待系统重建。若桌面或文稿不可访问，请检查隐私与安全性 → 文件与文件夹。")
                    Text("如果系统盘明确显示索引已关闭，可在终端执行 sudo mdutil -i on /，输入管理员密码后等待索引完成。此命令仅针对系统盘。")
                        .textSelection(.enabled)
                    Button("打开聚焦设置") { openPane("com.apple.Spotlight-Settings.extension") }
                    Text("将 ⌘ 空格留给 KeyGo").font(.headline)
                    Text("打开键盘 → 键盘快捷键 → 聚焦，取消勾选「显示聚焦搜索」或更改其快捷键。保留索引开启即可。")
                    Button("打开键盘设置") { openPane("com.apple.Keyboard-Settings.extension") }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(8)
            }
            if let notice { Text(notice).foregroundStyle(.secondary).lineLimit(3) }
            if let error { Text(error).foregroundStyle(.red) }
            HStack {
                Button("恢复默认范围") { selected = [home]; notice = nil }
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存") {
                    do { try save(selected.sorted(), saved.sorted()); dismiss() }
                    catch { self.error = error.localizedDescription }
                }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(22).frame(width: 560, height: 550)
        .onAppear { refresh() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { _ in refresh() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { _ in refresh() }
        .onChange(of: selected) { revision += 1 }
        .task(id: revision) {
            statuses = [:]
            for path in selected.sorted() {
                guard !Task.isCancelled else { return }
                let result = await Task.detached(priority: .utility) { diagnoseFolder(path) }.value
                guard !Task.isCancelled else { return }
                statuses[path] = result
            }
        }
    }

    private func row(_ path: String, _ title: String) -> some View {
        HStack {
            Toggle(title, isOn: Binding(get: { selected.contains(path) }, set: { enabled in
                if enabled { include([path]) } else { selected.remove(path); notice = nil }
            })).toggleStyle(.checkbox).help(path)
            Spacer()
            if selected.contains(path) {
                Text(statuses[path] ?? "检测中…").font(.callout).foregroundStyle(.secondary)
            }
            if saved.contains(path) {
                Button("移除") { selected.remove(path); saved.remove(path) }.buttonStyle(.link)
            }
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        include(FolderScope.paths(panel.urls.map(\.path)))
    }

    private func include(_ paths: Set<String>) {
        let merged = FolderScope.merged(selected.union(paths))
        let covered = paths.subtracting(merged).union(paths.intersection(selected))
        let removed = selected.subtracting(merged)
        let custom = merged.union(removed).subtracting(presets).subtracting(volumes)
        saved.formUnion(custom)
        selected = merged
        var messages: [String] = []
        if let first = covered.sorted().first {
            messages.append("搜索范围已包含「\(first)」" + (covered.count > 1 ? "等 \(covered.count) 个目录。" : "。"))
        }
        if !removed.isEmpty { messages.append("已将 \(removed.count) 个子目录合并到父目录。") }
        notice = messages.isEmpty ? nil : messages.joined()
    }

    private func refresh() {
        let keys: Set<URLResourceKey> = [.volumeIsInternalKey, .volumeIsLocalKey]
        let mounted = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: Array(keys),
                                                            options: .skipHiddenVolumes) ?? []
        volumes = mounted.flatMap { url -> [String] in
            guard let info = try? url.resourceValues(forKeys: keys),
                  info.volumeIsInternal == false, info.volumeIsLocal == true else { return [] }
            let apps = url.appendingPathComponent("Applications").path
            var directory: ObjCBool = false
            let hasApps = FileManager.default.fileExists(atPath: apps, isDirectory: &directory) && directory.boolValue
            return hasApps ? [url.path, apps] : [url.path]
        }
        revision += 1
    }

    private func openPane(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:" + pane), !NSWorkspace.shared.open(url) {
            error = "请从苹果菜单手动打开系统设置。"
        }
    }
}

private nonisolated func diagnoseFolder(_ path: String) -> String {
    func output(_ executable: String, _ arguments: [String]) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/" + executable)
        process.arguments = arguments
        process.environment = ["LC_ALL": "C", "PATH": "/usr/bin:/bin"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        DispatchQueue.global().asyncAfter(deadline: .now() + 15) {
            if process.isRunning { process.terminate() }
        }
        if executable == "mdfind" {
            let count = FolderScope.readMatches(pipe.fileHandleForReading, roots: [path]) { _ in }
            process.waitUntilExit()
            return process.terminationStatus == 0 ? String(count) : nil
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    guard FileManager.default.isReadableFile(atPath: path) else { return "未连接、不存在或无权限" }
    let url = URL(fileURLWithPath: path, isDirectory: true)
    let volume = try? url.resourceValues(forKeys: [.volumeURLKey]).volume?.path
    let state = volume.flatMap { output("mdutil", ["-s", $0]) } ?? ""
    if state.contains("Indexing disabled") || state.contains("Indexing and searching disabled") {
        return "所在磁盘索引已关闭"
    }
    guard let raw = output("mdfind", ["-0", "-onlyin", path, "kMDItemContentType == 'public.folder'"]),
          let count = Int(raw) else { return "查询失败或超时" }
    if count > 0 { return "索引可用 · 找到 \(count) 个文件夹" }
    return state.contains("Indexing enabled") ? "索引已开 · 未查到子文件夹" : "未查到子文件夹 · 索引状态未知"
}
