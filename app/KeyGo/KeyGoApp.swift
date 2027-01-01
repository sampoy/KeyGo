import AppKit
import ServiceManagement
import Sparkle
import SwiftUI

@main struct KeyGoApp: App {
    @NSApplicationDelegateAdaptor(KeyGoController.self) private var controller

    var body: some Scene {
        Settings {
            SettingsView(controller: controller)
        }
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button("设置…") { controller.showSettings() }.keyboardShortcut(",")
            }
            CommandMenu("启动器") {
                Button("显示 KeyGo") { controller.toggleLauncher() }
            }
        }
    }
}

@Observable final class KeyGoController: NSObject, NSApplicationDelegate {
    let store = SettingsStore()
    private let hotkeys = HotkeyManager()
    private let folderSearch = FolderSearch()
    private var folderIDs: [String: UUID] = [:]
    private let updater = SPUStandardUpdaterController(
        startingUpdater: false, updaterDelegate: nil, userDriverDelegate: nil
    )
    private var updateAvailability: NSKeyValueObservation?
    private var panel: LauncherPanel?
    private var statusItem: NSStatusItem?
    private var settingsWindow: NSWindow?
    private var recordingMonitor: Any?
    private var opening = false
    private var installedApps: [(application: InstalledApplication, item: AliasItem)]?
    private var refreshingApps = false
    private var recentAliases = (UserDefaults.standard.stringArray(forKey: "recentAliases") ?? [])
        .compactMap { UUID(uuidString: $0) }

    private var history = LaunchHistory()
    private var smartRanking: Bool { UserDefaults.standard.object(forKey: "smartRanking") as? Bool ?? true }

    func clearRanking() {
        history.clear()
        recentAliases.removeAll()
        UserDefaults.standard.removeObject(forKey: "recentAliases")
    }

    private func recordLaunch(_ item: AliasItem, input: String?) {
        guard smartRanking else { return }
        let id = item.id
        if store.configuration.aliases.contains(where: { $0.id == id }) {
            history.record(item.normalizedAlias, target: id.uuidString)
        } else if let input, item.kind == .app || item.kind == .folder {
            history.record(input, target: item.target)
        }
        let existingIDs = Set(store.configuration.aliases.map(\.id))
        guard existingIDs.contains(id) else { return }
        recentAliases.removeAll { $0 == id || !existingIDs.contains($0) }
        recentAliases.insert(id, at: 0)
        UserDefaults.standard.set(recentAliases.map(\.uuidString), forKey: "recentAliases")
    }

    private(set) var canCheckForUpdates = false

    func checkForUpdates() {
        guard updater.updater.canCheckForUpdates else { return }
        updater.checkForUpdates(nil)
    }

    private(set) var launchError: String?
    private(set) var launcherError: String?
    private(set) var hotkeyErrors: [UUID: String] = [:]
    private(set) var loginStatus = SMAppService.mainApp.status

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.appearance = NSAppearance(named: .aqua)
        let firstLaunch = !FileManager.default.fileExists(atPath: store.location.path)
        if firstLaunch, store.loadError == nil {
            do {
                try store.save(store.configuration)
            } catch {
                launchError = "无法保存初始配置：" + error.localizedDescription
            }
        }
        applyConfiguration()
        updater.startUpdater()
        updateAvailability = updater.updater.observe(\.canCheckForUpdates, options: [.initial, .new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.canCheckForUpdates = self.updater.updater.canCheckForUpdates
            }
        }
        if firstLaunch || launcherError != nil || store.loadError != nil { showSettings() }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showSettings()
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let recordingMonitor { NSEvent.removeMonitor(recordingMonitor) }
        folderSearch.reset()
        panel?.dismiss()
        hotkeys.shutdown()
    }

    func save(_ edit: (inout Configuration) -> Void) throws {
        var candidate = store.configuration
        edit(&candidate)
        try store.save(candidate)
        launchError = nil
        applyConfiguration()
    }

    func importConfiguration(_ configuration: Configuration) throws -> URL? {
        refreshLoginStatus()
        var candidate = configuration
        candidate.launchAtLogin = loginStatus == .enabled || loginStatus == .requiresApproval
        let backup = try store.replaceConfiguration(with: candidate)
        launchError = nil
        applyConfiguration()
        return backup
    }

    func recover(reset: Bool) throws {
        if reset { try store.reset() } else { store.reload() }
        applyConfiguration()
    }

    func setLoginItem(_ enabled: Bool) throws {
        let service = SMAppService.mainApp
        let previous = service.status
        defer { loginStatus = service.status }
        guard enabled != (previous == .enabled || previous == .requiresApproval) else { return }
        if enabled { try service.register() } else { try service.unregister() }
        do {
            try save { $0.launchAtLogin = enabled }
        } catch {
            if enabled { try? service.unregister() } else { try? service.register() }
            throw error
        }
    }

    func refreshLoginStatus() { loginStatus = SMAppService.mainApp.status }

    func beginRecording(receive: @escaping (Shortcut?) -> Void) {
        guard recordingMonitor == nil else { return }
        hotkeys.clear()
        recordingMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            MainActor.assumeIsolated {
                guard !event.isARepeat else { return }
                let shortcut = Shortcut(event: event)
                if event.keyCode == 53, shortcut.modifiers == 0 {
                    receive(nil)
                } else {
                    receive(shortcut)
                }
            }
            return nil
        }
        if recordingMonitor == nil { refreshHotkeys() }
    }

    func endRecording() {
        guard let recordingMonitor else { return }
        NSEvent.removeMonitor(recordingMonitor)
        self.recordingMonitor = nil
        refreshHotkeys()
    }

    private func applyConfiguration() {
        refreshHotkeys()
        let config = store.configuration
        NSApp.setActivationPolicy(config.showDockIcon ? .regular : .accessory)
        let needsMenu = config.showMenuBarIcon || (launcherError != nil && !config.showDockIcon)
        if needsMenu, statusItem == nil {
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            item.isVisible = true
            if let button = item.button {
                if let icon = NSImage(systemSymbolName: "bolt.fill", accessibilityDescription: "KeyGo") {
                    icon.isTemplate = true
                    button.image = icon
                } else {
                    button.title = "K"
                }
                button.toolTip = "KeyGo"
                button.setAccessibilityLabel("KeyGo")
            }
            let menu = NSMenu()
            menu.addItem(withTitle: "显示启动器", action: #selector(toggleLauncher), keyEquivalent: "").target = self
            menu.addItem(withTitle: "设置…", action: #selector(showSettings), keyEquivalent: ",").target = self
            menu.addItem(.separator())
            menu.addItem(withTitle: "退出 KeyGo", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q").target = NSApp
            item.menu = menu
            statusItem = item
        } else if !needsMenu, let statusItem {
            NSStatusBar.system.removeStatusItem(statusItem)
            self.statusItem = nil
        }
    }

    private func refreshHotkeys() {
        guard recordingMonitor == nil else { return }
        hotkeys.clear()
        let config = store.configuration
        launcherError = hotkeys.register(config.launcherHotkey) { [weak self] in self?.toggleLauncher() }
        hotkeyErrors = [:]
        for binding in config.hotkeys where binding.enabled {
            guard let alias = config.aliases.first(where: { $0.id == binding.targetAliasID && $0.enabled }) else {
                hotkeyErrors[binding.id] = "对应的指令已停用或删除。"
                continue
            }
            hotkeyErrors[binding.id] = hotkeys.register(binding.shortcut) { [weak self] in
                if binding.prefill, alias.kind == .search {
                    self?.presentLauncher(prefill: alias.normalizedAlias + " ", preferred: alias.id)
                } else {
                    self?.execute(alias, query: nil, fromPanel: false)
                }
            }
        }
    }

    @objc func showSettings() {
        panel?.dismiss()
        refreshLoginStatus()
        if settingsWindow == nil {
            let window = NSWindow(contentViewController: NSHostingController(rootView: SettingsView(controller: self)))
            window.title = "KeyGo 设置"
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            window.contentMinSize = NSSize(width: 820, height: 510)
            window.setContentSize(NSSize(width: 940, height: 600))
            window.isReleasedWhenClosed = false
            window.center()
            settingsWindow = window
        }
        NSApp.activate()
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    @objc func toggleLauncher() {
        let panel = launcher()
        if panel.isVisible { panel.dismiss() } else { presentLauncher() }
    }

    private func presentLauncher(prefill: String = "", preferred: UUID? = nil) {
        launcher().present(language: store.configuration.effectiveLauncherInputLanguage,
                           prefill: prefill, preferred: preferred)
    }

    private func refreshInstalledApps() {
        guard !refreshingApps else { return }
        refreshingApps = true
        Task {
            let applications = await Task.detached(priority: .userInitiated) {
                InstalledApplication.scan()
            }.value
            let oldIDs = Dictionary(uniqueKeysWithValues: (installedApps ?? []).map { ($0.item.target, $0.item.id) })
            installedApps = applications.map { application in
                let path = application.url.path
                let item = AliasItem(id: oldIDs[path] ?? UUID(), name: application.name,
                                     kind: .app, target: path)
                return (application, item)
            }
            refreshingApps = false
            panel?.refreshResults()
        }
    }

    private func launcherMatches(_ input: String, preferred: UUID?) -> LauncherSearchOutcome {
        let query = input.trimmed
        guard !query.isEmpty else {
            folderSearch.reset()
            return LauncherSearchOutcome(matches: [], searchingFolders: false)
        }
        let config = store.configuration
        let aliases = config.matches(query, recent: smartRanking ? recentAliases : [], preferred: preferred)
        if !aliases.isEmpty {
            folderSearch.reset()
            let scores = smartRanking ? history.scores(for: aliases[0].item.normalizedAlias) : [:]
            let ordered = aliases.sorted {
                if $0.item.id == preferred || $1.item.id == preferred { return $1.item.id != preferred }
                return scores[$0.item.id.uuidString, default: 0] > scores[$1.item.id.uuidString, default: 0]
            }
            return LauncherSearchOutcome(matches: ordered, searchingFolders: false)
        }

        let foldersEnabled = config.effectiveSearchFolders
        if foldersEnabled {
            folderSearch.search(query, roots: config.searchRoots)
        } else {
            folderSearch.reset()
        }
        let searchingFolders = foldersEnabled && folderSearch.isSearching && folderSearch.activeQuery == query

        guard let installedApps else {
            return LauncherSearchOutcome(matches: nil, searchingFolders: searchingFolders)
        }

        let searchKey = query.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)

        struct RankedMatch {
            let rank: Int
            let kindPriority: Int
            let depth: Int
            let match: Configuration.Match
        }

        var combined: [RankedMatch] = installedApps.compactMap { entry in
            guard let rank = entry.application.rank(for: searchKey) else { return nil }
            let folder = URL(fileURLWithPath: entry.item.target).deletingLastPathComponent().path
            let match = Configuration.Match(item: entry.item, query: nil,
                                            location: (folder as NSString).abbreviatingWithTildeInPath)
            return RankedMatch(rank: rank, kindPriority: 0, depth: 0, match: match)
        }

        let folderResults = (foldersEnabled && folderSearch.activeQuery == query) ? folderSearch.results : []
        for folder in folderResults {
            let path = folder.url.path
            let id = folderIDs[path] ?? {
                let created = UUID()
                folderIDs[path] = created
                return created
            }()
            let item = AliasItem(id: id, name: folder.name, kind: .folder, target: path)
            let match = Configuration.Match(item: item, query: nil, location: folder.parentLocation)
            combined.append(RankedMatch(rank: folder.rank, kindPriority: 1, depth: folder.depth, match: match))
        }

        let scores = smartRanking ? history.scores(for: query) : [:]
        combined.sort {
            if $0.rank != $1.rank { return $0.rank < $1.rank }
            let left = scores[$0.match.item.target, default: 0]
            let right = scores[$1.match.item.target, default: 0]
            if left != right { return left > right }
            if $0.kindPriority != $1.kindPriority { return $0.kindPriority < $1.kindPriority }
            if $0.depth != $1.depth { return $0.depth < $1.depth }
            let order = $0.match.item.name.localizedStandardCompare($1.match.item.name)
            if order != .orderedSame { return order == .orderedAscending }
            return $0.match.item.target < $1.match.item.target
        }

        if combined.isEmpty {
            return LauncherSearchOutcome(matches: [config.fallbackSearch(query)], searchingFolders: searchingFolders)
        }

        var matches = combined.map(\.match)
        if !folderResults.isEmpty {
            matches.append(config.fallbackSearch(query))
        }
        return LauncherSearchOutcome(matches: matches, searchingFolders: searchingFolders)
    }

    private func launcher() -> LauncherPanel {
        if let panel { return panel }
        let panel = LauncherPanel()
        folderSearch.onUpdate = { [weak self] in self?.panel?.refreshResults() }
        panel.onPresent = { [weak self] in self?.refreshInstalledApps() }
        panel.onDismiss = { [weak self] in
            self?.folderSearch.reset()
            self?.folderIDs.removeAll()
        }
        panel.matches = { [weak self] input, preferred in
            self?.launcherMatches(input, preferred: preferred)
                ?? LauncherSearchOutcome(matches: [], searchingFolders: false)
        }
        panel.onSettings = { [weak self] in self?.showSettings() }
        panel.onSubmit = { [weak self] match, input in
            self?.execute(match.item, query: match.query, fromPanel: true, input: input)
        }
        self.panel = panel
        return panel
    }

    private func execute(_ alias: AliasItem, query: String?, fromPanel: Bool, input: String? = nil) {
        guard !opening else { return }
        opening = true
        Task {
            defer { opening = false }
            do {
                let workspace = NSWorkspace.shared
                if alias.kind == .app {
                    let application = alias.target.hasPrefix("/") ? URL(fileURLWithPath: alias.target) :
                        workspace.urlForApplication(withBundleIdentifier: alias.target)
                    guard let application, FileManager.default.fileExists(atPath: application.path) else {
                        throw KeyGoError("找不到「\(alias.name)」。请在设置中重新选择应用。")
                    }
                    if fromPanel { panel?.dismiss() }
                    _ = try await workspace.openApplication(at: application, configuration: .init())
                    recordLaunch(alias, input: input)
                    return
                }

                if alias.kind == .folder {
                    let folder = URL(fileURLWithPath: alias.target)
                    var isDirectory: ObjCBool = false
                    guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory),
                          isDirectory.boolValue else {
                        throw KeyGoError("找不到文件夹「\(alias.name)」。可能已被移动或删除。")
                    }
                    if fromPanel { panel?.dismiss() }
                    _ = try await workspace.open(folder, configuration: .init())
                    recordLaunch(alias, input: input)
                    return
                }

                let url = switch alias.kind {
                case .search:
                    if let query { try alias.searchURL(query) } else { try webURL(alias.homeURL) }
                case .web, .app, .folder:
                    try webURL(alias.target)
                }
                if fromPanel { panel?.dismiss() }
                if let browserID = alias.browserID {
                    if let browser = workspace.urlForApplication(withBundleIdentifier: browserID),
                       FileManager.default.fileExists(atPath: browser.path) {
                        _ = try await workspace.open([url], withApplicationAt: browser, configuration: .init())
                    } else {
                        guard confirmBrowserFallback(browserID) else { return }
                        _ = try await workspace.open(url, configuration: .init())
                    }
                } else {
                    _ = try await workspace.open(url, configuration: .init())
                }
                recordLaunch(alias, input: input)
            } catch {
                if fromPanel, panel?.isVisible == true {
                    panel?.showError(error.localizedDescription)
                } else {
                    let alert = NSAlert()
                    alert.messageText = "无法执行「\(alias.name)」"
                    alert.informativeText = error.localizedDescription
                    NSApp.activate()
                    alert.runModal()
                }
            }
        }
    }

    private func confirmBrowserFallback(_ browserID: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = "找不到指定的浏览器"
        alert.informativeText = "「\(browserID)」可能未安装。是否仅本次使用系统默认浏览器？"
        alert.addButton(withTitle: "使用系统默认")
        alert.addButton(withTitle: "取消")
        NSApp.activate()
        return alert.runModal() == .alertFirstButtonReturn
    }
}
