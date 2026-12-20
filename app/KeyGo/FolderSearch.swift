import Foundation

nonisolated struct FolderResult: Sendable, Equatable {
    let url: URL
    let name: String
    let fsName: String
    let parentLocation: String
    let rank: Int
    let depth: Int
}

final class FolderSearch {
    var onUpdate: (() -> Void)?

    private(set) var activeQuery = ""
    private(set) var isSearching = false
    private(set) var results: [FolderResult] = []

    private var debounceTask: Task<Void, Never>?
    private var query: NSMetadataQuery?
    private var gatherObserver: NSObjectProtocol?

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

    func search(_ rawQuery: String) {
        let trimmed = rawQuery.trimmed
        guard trimmed != activeQuery else { return }

        stopActiveQuery()
        activeQuery = trimmed
        results = []

        guard Self.shouldSearch(trimmed) else {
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
        debounceTask?.cancel()
        debounceTask = nil
        if let gatherObserver {
            NotificationCenter.default.removeObserver(gatherObserver)
            self.gatherObserver = nil
        }
        if let query {
            query.disableUpdates()
            query.stop()
            self.query = nil
        }
    }

    private func startMetadataQuery(for term: String) {
        let metadataQuery = NSMetadataQuery()
        let pattern = "*" + Self.escapeWildcards(term) + "*"
        let typePredicate = NSPredicate(format: "%K == %@", NSMetadataItemContentTypeKey, "public.folder")
        let fsNamePredicate = NSPredicate(format: "%K LIKE[cd] %@", NSMetadataItemFSNameKey, pattern)
        let displayNamePredicate = NSPredicate(format: "%K LIKE[cd] %@", NSMetadataItemDisplayNameKey, pattern)
        let namePredicate = NSCompoundPredicate(orPredicateWithSubpredicates: [fsNamePredicate, displayNamePredicate])
        metadataQuery.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [typePredicate, namePredicate])
        metadataQuery.searchScopes = [NSMetadataQueryUserHomeScope]

        query = metadataQuery
        gatherObserver = NotificationCenter.default.addObserver(
            forName: .NSMetadataQueryDidFinishGathering,
            object: metadataQuery,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.finishGathering(for: term)
            }
        }

        if !metadataQuery.start() {
            stopActiveQuery()
            isSearching = false
            onUpdate?()
        }
    }

    private func finishGathering(for term: String) {
        guard activeQuery == term, let metadataQuery = query else { return }
        metadataQuery.disableUpdates()

        let homePath = FileManager.default.homeDirectoryForCurrentUser.path
        let searchKey = term.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
        let count = min(metadataQuery.resultCount, Self.maxRawInspectCount)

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

        for index in 0 ..< count {
            guard let item = metadataQuery.result(at: index) as? NSMetadataItem,
                  let path = item.value(forAttribute: NSMetadataItemPathKey) as? String,
                  seenPaths.insert(path).inserted,
                  !Self.shouldExclude(path: path, homePath: homePath) else { continue }

            let url = URL(fileURLWithPath: path)
            let fsName = url.lastPathComponent
            let displayName = (item.value(forAttribute: NSMetadataItemDisplayNameKey) as? String)
                .flatMap { $0.trimmed.isEmpty ? nil : $0 } ?? fsName
            guard let rank = Self.rank(names: [fsName, displayName], searchKey: searchKey) else { continue }
            let depth = Self.relativeDepth(of: path, homePath: homePath)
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
            if character == "\\" || character == "*" || character == "?" {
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

        if components.first == "Library" {
            let isCloudDocs = components.count >= 4
                && components[1] == "Mobile Documents"
                && components[2] == "com~apple~CloudDocs"
            if !isCloudDocs { return true }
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
