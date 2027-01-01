import Foundation
import Observation

enum ActionKind: String, Codable, CaseIterable, Identifiable {
    case app, web, search, folder
    var id: Self { self }
    var icon: String {
        switch self {
        case .app: "square.grid.2x2"
        case .folder: "folder"
        case .web: "globe"
        case .search: "magnifyingglass"
        }
    }
    var title: String {
        switch self {
        case .app: "应用"
        case .web: "网页"
        case .search: "搜索"
        case .folder: "文件夹"
        }
    }
}

struct AliasItem: Codable, Identifiable, Equatable {
    var id = UUID()
    var name = ""
    var alias = ""
    var kind: ActionKind = .web
    var target = ""
    var homeURL = ""
    var browserID: String?
    var enabled = true

    var normalizedAlias: String { alias.trimmed.lowercased() }

    func validate() throws {
        guard !name.trimmed.isEmpty, !normalizedAlias.isEmpty,
              !normalizedAlias.contains(where: { $0.isWhitespace }) else {
            throw KeyGoError("请输入名称和不含空格的指令。")
        }
        switch kind {
        case .app:
            guard !target.trimmed.isEmpty else { throw KeyGoError("请选择一个应用。") }
        case .web:
            _ = try webURL(target)
        case .search:
            _ = try searchURL("测试")
            _ = try webURL(homeURL)
        case .folder:
            guard target.hasPrefix("/") else { throw KeyGoError("请选择一个文件夹。") }
        }
    }

    func searchURL(_ query: String) throws -> URL {
        let placeholder = "{query}"
        let marker = "KeyGoQuery" + UUID().uuidString
        let parts = target.trimmed.components(separatedBy: placeholder)
        guard parts.count == 2,
              var components = URLComponents(string: parts.joined(separator: marker), encodingInvalidCharacters: false),
              components.queryItems?.contains(where: { $0.value?.contains(marker) == true }) == true,
              let rawQuery = components.percentEncodedQuery,
              let encoded = query.addingPercentEncoding(withAllowedCharacters: Self.unreserved) else {
            throw KeyGoError("搜索模板需要在查询参数值中包含一次 {query}，例如 https://www.google.com/search?q={query}。")
        }
        components.percentEncodedQuery = rawQuery.replacingOccurrences(of: marker, with: encoded)
        guard let url = components.url else { throw KeyGoError("无法生成搜索地址。") }
        return try webURL(url.absoluteString)
    }

    private static let unreserved = CharacterSet(charactersIn:
        "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
}

struct Shortcut: Codable, Hashable {
    var keyCode: UInt32
    var modifiers: UInt32
    var keyLabel: String

    static let launcher = Shortcut(keyCode: 49, modifiers: 256, keyLabel: "空格")
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.keyCode == rhs.keyCode && lhs.modifiers == rhs.modifiers
    }
    func hash(into hasher: inout Hasher) {
        hasher.combine(keyCode)
        hasher.combine(modifiers)
    }

    var label: String {
        [(4096, "⌃"), (2048, "⌥"), (512, "⇧"), (256, "⌘")]
            .filter { modifiers & UInt32($0.0) != 0 }.map(\.1).joined() + keyLabel
    }
}

struct HotkeyItem: Codable, Identifiable, Equatable {
    var id = UUID()
    var shortcut: Shortcut
    var targetAliasID: UUID
    var prefill = false
    var enabled = true
}

enum SearchProvider: String, Codable, CaseIterable, Identifiable {
    case baidu, jd, taobao, google, github, pinduoduo

    static let defaultOptions: [Self] = [.baidu, .jd, .taobao, .google]
    var id: Self { self }

    var preset: (name: String, alias: String, template: String, home: String) {
        switch self {
        case .baidu: ("百度", "b", "https://www.baidu.com/s?wd={query}", "https://www.baidu.com/")
        case .jd: ("京东", "j", "https://search.jd.com/Search?keyword={query}", "https://www.jd.com/")
        case .taobao: ("淘宝", "tb", "https://s.taobao.com/search?q={query}", "https://www.taobao.com/")
        case .google: ("Google", "g", "https://www.google.com/search?q={query}", "https://www.google.com/")
        case .github: ("GitHub", "gh", "https://github.com/search?q={query}", "https://github.com/")
        case .pinduoduo: ("拼多多", "pdd", "https://mobile.yangkeduo.com/search_result.html?search_key={query}", "https://mobile.yangkeduo.com/")
        }
    }
}

enum LauncherInputLanguage: String, Codable, CaseIterable {
    case english = "en"
    case chinese = "zh"

    var title: String { self == .english ? "英文" : "中文" }
}

struct Configuration: Codable {
    static let currentVersion = 1

    var schemaVersion: Int? = Self.currentVersion
    var aliases: [AliasItem]
    var hotkeys: [HotkeyItem] = []
    var launcherHotkey = Shortcut.launcher
    var launcherInputLanguage: LauncherInputLanguage?
    var effectiveLauncherInputLanguage: LauncherInputLanguage { launcherInputLanguage ?? .english }
    var defaultSearchProvider: SearchProvider?
    var effectiveSearchProvider: SearchProvider {
        guard let defaultSearchProvider, SearchProvider.defaultOptions.contains(defaultSearchProvider) else { return .baidu }
        return defaultSearchProvider
    }
    var folderPaths: [String]?
    var savedFolderPaths: [String]?
    var configuredRoots: Set<String> { FolderScope.paths(folderPaths ?? ["~"]) }
    var searchRoots: [String] { FolderScope.merged(configuredRoots).sorted() }
    var searchFolders: Bool?
    var effectiveSearchFolders: Bool { searchFolders ?? true }
    var launchAtLogin = false
    var showMenuBarIcon = true
    var showDockIcon = false

    static func defaults() -> Self {
        func search(_ provider: SearchProvider, alias: String? = nil) -> AliasItem {
            let preset = provider.preset
            return AliasItem(name: preset.name, alias: alias ?? preset.alias,
                             kind: .search, target: preset.template, homeURL: preset.home)
        }
        let commands = [
            search(.baidu), search(.google), search(.github), search(.jd),
            search(.taobao), search(.taobao, alias: "t"),
            AliasItem(name: "Google Chrome", alias: "c", kind: .app, target: "com.google.Chrome")
        ]
        return Configuration(aliases: commands, defaultSearchProvider: .baidu)
    }

    struct Match {
        let item: AliasItem
        let query: String?
        var location: String? = nil
    }

    func matches(_ input: String, recent: [UUID] = [], preferred: UUID? = nil) -> [Match] {
        let words = input.trimmed.split(maxSplits: 1, whereSeparator: \.isWhitespace)
        guard let first = words.first else { return [] }
        let key = first.lowercased()
        let query = words.count == 2 ? String(words[1]).trimmed : nil
        let active = aliases.filter(\.enabled)
        let matches = active.filter {
            $0.normalizedAlias == key && (query == nil || $0.kind == .search)
        }
        if !matches.isEmpty {
            var rank: [UUID: Int] = [:]
            for id in [preferred].compactMap({ $0 }) + recent where rank[id] == nil {
                rank[id] = rank.count
            }
            return matches.sorted {
                rank[$0.id, default: .max] < rank[$1.id, default: .max]
            }.map { Match(item: $0, query: query) }
        }
        return []
    }

    private static let fallbackSearchID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!

    func fallbackSearch(_ input: String) -> Match {
        let preset = effectiveSearchProvider.preset
        return Match(item: AliasItem(id: Self.fallbackSearchID, name: preset.name, alias: preset.alias, kind: .search,
                                     target: preset.template, homeURL: preset.home), query: input.trimmed)
    }

    func validate() throws {
        // Early V1 configurations did not include a schema version.
        guard (schemaVersion ?? 1) == Self.currentVersion else {
            throw KeyGoError("当前 KeyGo 版本无法读取这份配置。请使用创建该配置的版本。")
        }
        try aliases.forEach { try $0.validate() }
        guard Set(aliases.map(\.id)).count == aliases.count, Set(hotkeys.map(\.id)).count == hotkeys.count else {
            throw KeyGoError("配置中存在重复的条目标识。")
        }
    }
}

struct KeyGoError: LocalizedError {
    var errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

func webURL(_ raw: String) throws -> URL {
    guard let url = URL(string: raw.trimmed, encodingInvalidCharacters: false),
          let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
          let host = url.host(), !host.isEmpty else {
        throw KeyGoError("请输入有效的 http:// 或 https:// 地址。")
    }
    return url
}

@Observable final class SettingsStore {
    private(set) var configuration = Configuration.defaults()
    private(set) var loadError: String?
    let location: URL

    init(location: URL = URL.applicationSupportDirectory.appending(path: "KeyGo/Settings.json")) {
        self.location = location
        reload()
    }

    func reload() {
        do {
            let candidate = try Self.readConfiguration(from: location)
            configuration = candidate
            loadError = nil
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            configuration = .defaults()
            loadError = nil
        } catch {
            configuration = .defaults()
            loadError = "无法读取配置。当前使用临时默认值。\n" + error.localizedDescription
        }
    }

    func save(_ value: Configuration) throws {
        guard loadError == nil else { throw KeyGoError("请先恢复配置或备份并重置。") }
        try write(value)
    }

    static func readConfiguration(from source: URL) throws -> Configuration {
        let data = try Data(contentsOf: source)
        let candidate: Configuration
        do {
            candidate = try JSONDecoder().decode(Configuration.self, from: data)
        } catch {
            throw KeyGoError("文件格式无效。请选择 KeyGo 导出的 JSON 配置文件。")
        }
        try candidate.validate()
        return candidate
    }

    func exportConfiguration(to destination: URL) throws {
        guard loadError == nil else { throw KeyGoError("请先恢复配置，再导出。") }
        guard destination.resolvingSymlinksInPath() != location.resolvingSymlinksInPath() else {
            throw KeyGoError("请选择其他位置保存导出的配置。")
        }
        try encoded(configuration).write(to: destination, options: .atomic)
    }

    @discardableResult
    func replaceConfiguration(with value: Configuration) throws -> URL? {
        try value.validate()
        let backup = try backUpConfiguration(prefix: "Settings-before-import")
        try write(value)
        loadError = nil
        return backup
    }

    func reset() throws {
        try backUpConfiguration(prefix: "Settings-damaged")
        try write(.defaults())
        loadError = nil
    }

    @discardableResult
    private func backUpConfiguration(prefix: String) throws -> URL? {
        let backup = location.deletingLastPathComponent().appending(path: "\(prefix)-\(UUID()).json")
        do {
            try FileManager.default.copyItem(at: location, to: backup)
            return backup
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile ||
                error.code == .fileNoSuchFile {
            return nil
        }
    }

    private func encoded(_ value: Configuration) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        var current = value
        current.schemaVersion = Configuration.currentVersion
        return try encoder.encode(current)
    }

    private func write(_ value: Configuration) throws {
        try value.validate()
        let data = try encoded(value)
        try FileManager.default.createDirectory(at: location.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: location, options: .atomic)
        var current = value
        current.schemaVersion = Configuration.currentVersion
        configuration = current
    }
}

/// Only successful choices are kept. Search commands use the alias alone.
struct LaunchHistory {
    private struct Choice: Codable {
        let input: String
        let target: String
        let date: Date
    }
    private let defaults: UserDefaults
    private let key = "launchChoices"
    private var choices: [Choice]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        choices = defaults.data(forKey: key).flatMap {
            try? JSONDecoder().decode([Choice].self, from: $0)
        } ?? []
    }

    mutating func record(_ input: String, target: String) {
        choices.append(Choice(input: input.trimmed.lowercased(), target: target, date: Date()))
        choices = Array(choices.suffix(500))
        defaults.set(try? JSONEncoder().encode(choices), forKey: key)
    }

    func scores(for input: String) -> [String: Double] {
        let query = input.trimmed.lowercased()
        let now = Date()
        var scores: [String: Double] = [:]
        for choice in choices where choice.input == query {
            let days = max(0, now.timeIntervalSince(choice.date)) / 86400
            scores[choice.target, default: 0] += pow(0.5, days / 14)
        }
        return scores
    }

    mutating func clear() {
        choices.removeAll()
        defaults.removeObject(forKey: key)
    }
}
