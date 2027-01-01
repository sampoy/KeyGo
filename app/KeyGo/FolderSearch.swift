import Foundation

nonisolated struct FolderResult: Sendable, Equatable {
    let url: URL
    let name: String
    let fsName: String
    let parentLocation: String
    let rank: Int
    let depth: Int
}

nonisolated enum FolderScope {
    static let home = FileManager.default.homeDirectoryForCurrentUser.path
    static let cloud = home + "/Library/Mobile Documents/com~apple~CloudDocs"

    static func paths(_ values: [String]) -> Set<String> {
        Set(values.compactMap { value in
            let path = (value as NSString).expandingTildeInPath
            guard path.hasPrefix("/") else { return nil }
            return URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL.path
        })
    }

    // mdfind -0 may split a UTF-8 path across reads.
    static func readMatches(_ input: FileHandle, roots: [String], limit: Int = .max,
                            visit: (String) -> Void) -> Int {
        defer { try? input.close() }
        var pending = Data()
        var count = 0
        while true {
            let chunk = input.availableData
            if chunk.isEmpty { return count }
            pending.append(chunk)
            while let end = pending.firstIndex(of: 0) {
                let path = String(data: pending[..<end], encoding: .utf8)
                pending.removeSubrange(...end)
                guard let path, roots.contains(where: {
                    !FolderSearch.shouldExclude(path: path, homePath: $0)
                }) else { continue }
                visit(path)
                count += 1
                if count == limit { return count }
            }
        }
    }

    static func merged(_ paths: Set<String>) -> Set<String> {
        paths.filter { path in
            !paths.contains { !FolderSearch.shouldExclude(path: path, homePath: $0) }
        }
    }
}

final class FolderSearch {
    var onUpdate: (() -> Void)?

    private(set) var activeQuery = ""
    private(set) var isSearching = false
    private(set) var results: [FolderResult] = []

    private var debounceTask: Task<Void, Never>?
    private var process: Process?

    private static let maxRawInspectCount = 2_000
    private static let maxResults = 15
    private static let debounceDelay: Duration = .milliseconds(90)

    private nonisolated static let excludedExtensions: Set<String> = [
        "app", "appex", "bundle", "dsym", "framework", "iconset", "kext",
        "lproj", "mdimporter", "pkg", "playground", "plugin", "prefpane",
        "qlgenerator", "rtfd", "saver", "swiftmodule", "xcassets",
        "xcodeproj", "xcworkspace", "xpc"
    ]

    private nonisolated static let excludedAncestors: Set<String> = [
        "node_modules", "DerivedData", "Pods", "Carthage",
        "__pycache__", "xcuserdata", "site-packages"
    ]

    private nonisolated static let buildSubdirectories: Set<String> = [
        "Build", "generated", "intermediates", "outputs", "tmp"
    ]

    static func shouldSearch(_ rawQuery: String) -> Bool {
        let trimmed = rawQuery.trimmed
        guard !trimmed.isEmpty else { return false }
        if trimmed.count >= 2 { return true }
        return trimmed.unicodeScalars.contains { !$0.isASCII }
    }

    private var roots: [String] = []
    private var timeout: Task<Void, Never>?

    func search(_ rawQuery: String, roots: [String]) {
        let trimmed = rawQuery.trimmed
        guard trimmed != activeQuery || self.roots != roots else { return }

        stopActiveQuery()
        self.roots = roots
        activeQuery = trimmed
        results = []

        guard !roots.isEmpty, Self.shouldSearch(trimmed) else {
            isSearching = false
            return
        }

        isSearching = true
        debounceTask = Task { [weak self] in
            do {
                try await Task.sleep(for: Self.debounceDelay)
            } catch {
                return
            }
            guard let self, !Task.isCancelled, self.activeQuery == trimmed else { return }
            self.startMetadataQuery(for: trimmed)
        }
    }

    func reset() {
        stopActiveQuery()
        activeQuery = ""
        results = []
        isSearching = false
    }

    private func stopActiveQuery() {
        timeout?.cancel()
        timeout = nil
        debounceTask?.cancel()
        debounceTask = nil
        if let process, process.isRunning { process.terminate() }
        process = nil
    }

    private func startMetadataQuery(for term: String) {
        let pattern = "*" + Self.escapeWildcards(term) + "*"
        let predicate = #"kMDItemContentType == "public.folder" && (kMDItemFSName == "\#(pattern)"cd || kMDItemDisplayName == "\#(pattern)"cd)"#
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/mdfind")
        task.arguments = ["-0"] + roots.flatMap { ["-onlyin", $0] } + [predicate]
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        do { try task.run() } catch {
            isSearching = false
            onUpdate?()
            return
        }
        process = task
        timeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(8)) } catch { return }
            guard let self, self.process === task else { return }
            self.stopActiveQuery()
            self.isSearching = false
            self.onUpdate?()
        }
        let limit = Self.maxRawInspectCount
        let scopes = roots
        Task { [weak self] in
            let paths = await Task.detached(priority: .userInitiated) {
                var matches: [String] = []
                _ = FolderScope.readMatches(pipe.fileHandleForReading, roots: scopes, limit: limit) {
                    matches.append($0)
                }
                return matches
            }.value
            guard let self, self.process === task else { return }
            self.finishGathering(for: term, paths: paths)
        }
    }

    private func finishGathering(for term: String, paths: [String]) {
        let homePath = FileManager.default.homeDirectoryForCurrentUser.path
        let searchKey = term.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
        let count = paths.count

        struct Candidate {
            let path: String
            let name: String
            let fsName: String
            let rank: Int
            let depth: Int
        }

        var candidates: [Candidate] = []
        candidates.reserveCapacity(min(count, 128))
        var seenPaths = Set<String>()

        for path in paths {
            guard seenPaths.insert(path).inserted,
                  let root = roots.first(where: { !Self.shouldExclude(path: path, homePath: $0) }) else { continue }

            let url = URL(fileURLWithPath: path)
            let fsName = url.lastPathComponent
            let displayName = FileManager.default.displayName(atPath: path)
            guard let rank = Self.rank(names: [fsName, displayName], searchKey: searchKey) else { continue }
            let depth = Self.relativeDepth(of: path, homePath: root)
            candidates.append(Candidate(path: path, name: displayName, fsName: fsName, rank: rank, depth: depth))
        }

        stopActiveQuery()

        candidates.sort {
            if $0.rank != $1.rank { return $0.rank < $1.rank }
            if $0.depth != $1.depth { return $0.depth < $1.depth }
            let order = $0.name.localizedStandardCompare($1.name)
            if order != .orderedSame { return order == .orderedAscending }
            return $0.path < $1.path
        }

        let manager = FileManager.default
        var verified: [FolderResult] = []
        verified.reserveCapacity(min(candidates.count, Self.maxResults))
        for candidate in candidates {
            guard verified.count < Self.maxResults else { break }
            var isDirectory: ObjCBool = false
            guard manager.fileExists(atPath: candidate.path, isDirectory: &isDirectory),
                  isDirectory.boolValue else { continue }
            let url = URL(fileURLWithPath: candidate.path)
            let parent = Self.displayParentLocation(of: url, homePath: homePath)
            verified.append(FolderResult(
                url: url,
                name: candidate.name,
                fsName: candidate.fsName,
                parentLocation: parent,
                rank: candidate.rank,
                depth: candidate.depth
            ))
        }

        results = verified
        isSearching = false
        onUpdate?()
    }

    nonisolated static func escapeWildcards(_ input: String) -> String {
        var escaped = ""
        escaped.reserveCapacity(input.count)
        for character in input {
            if character == "\"" || character == "\\" || character == "*" || character == "?" {
                escaped.append("\\")
            }
            escaped.append(character)
        }
        return escaped
    }

    nonisolated static func shouldExclude(path: String, homePath: String) -> Bool {
        let normalizedHome = homePath.hasSuffix("/") ? String(homePath.dropLast()) : homePath
        guard path != normalizedHome, path.hasPrefix(normalizedHome + "/") else { return true }

        let relative = String(path.dropFirst(normalizedHome.count + 1))
        let components = relative.split(separator: "/").map(String.init)
        guard !components.isEmpty else { return true }

        if normalizedHome == FolderScope.home, components.first == "Library" { return true }
        // iCloud is opt-in even when a broader ancestor is selected.
        let cloud = FolderScope.cloud
        if path == cloud || path.hasPrefix(cloud + "/") {
            guard normalizedHome == cloud || normalizedHome.hasPrefix(cloud + "/") else { return true }
        }

        if components.contains(where: { $0.hasPrefix(".") }) {
            return true
        }

        for index in components.indices {
            let component = components[index]
            if excludedAncestors.contains(component) { return true }
            if component == "build", index + 1 < components.count,
               buildSubdirectories.contains(components[index + 1]) {
                return true
            }
            let ext = URL(fileURLWithPath: component).pathExtension.lowercased()
            if !ext.isEmpty, excludedExtensions.contains(ext) {
                return true
            }
        }

        return false
    }

    nonisolated static func displayParentLocation(of url: URL, homePath: String) -> String {
        let parentPath = url.deletingLastPathComponent().path
        let normalizedHome = homePath.hasSuffix("/") ? String(homePath.dropLast()) : homePath
        let cloudRoot = normalizedHome + "/Library/Mobile Documents/com~apple~CloudDocs"
        if parentPath == cloudRoot {
            return "iCloud 云盘"
        }
        if parentPath.hasPrefix(cloudRoot + "/") {
            return "iCloud 云盘/" + parentPath.dropFirst(cloudRoot.count + 1)
        }
        return (parentPath as NSString).abbreviatingWithTildeInPath
    }

    nonisolated static func relativeDepth(of path: String, homePath: String) -> Int {
        let normalizedHome = homePath.hasSuffix("/") ? String(homePath.dropLast()) : homePath
        guard path.hasPrefix(normalizedHome + "/") else { return Int.max }
        let relative = String(path.dropFirst(normalizedHome.count + 1))
        let components = relative.split(separator: "/")
        if components.count >= 4,
           components[0] == "Library",
           components[1] == "Mobile Documents",
           components[2] == "com~apple~CloudDocs" {
            return components.count - 2
        }
        return components.count
    }

    nonisolated static func rank(names: [String], searchKey: String) -> Int? {
        names.compactMap { name -> Int? in
            let key = name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            if key == searchKey { return 0 }
            if key.hasPrefix(searchKey) { return 1 }
            return key.contains(searchKey) ? 2 : nil
        }.min()
    }
}
