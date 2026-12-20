import Foundation

nonisolated struct InstalledApplication: Sendable {
    let url: URL
    let name: String
    let names: [String]

    static func scan() -> [Self] {
        let manager = FileManager.default
        let roots = [
            manager.homeDirectoryForCurrentUser.appending(path: "Applications"),
            URL(fileURLWithPath: "/Applications"),
            URL(fileURLWithPath: "/System/Applications"),
            URL(fileURLWithPath: "/System/Library/CoreServices/Applications")
        ]
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isPackageKey, .localizedNameKey]
        var seen = Set<URL>()
        var applications: [Self] = []
        for root in roots {
            guard let entries = manager.enumerator(at: root, includingPropertiesForKeys: Array(keys),
                                                   options: [.skipsHiddenFiles, .skipsPackageDescendants],
                                                   errorHandler: { _, _ in true }) else { continue }
            for case let url as URL in entries where url.pathExtension.lowercased() == "app" {
                entries.skipDescendants()
                guard let values = try? url.resourceValues(forKeys: keys), values.isDirectory == true,
                      let bundle = Bundle(url: url), bundle.executableURL != nil,
                      seen.insert(url.resolvingSymlinksInPath()).inserted else { continue }
                let fileName = url.deletingPathExtension().lastPathComponent
                let names = [bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String,
                             values.localizedName,
                             bundle.object(forInfoDictionaryKey: "CFBundleName") as? String,
                             fileName].compactMap { $0 }.filter { !$0.isEmpty }.map {
                    $0.lowercased().hasSuffix(".app") ? String($0.dropLast(4)) : $0
                }
                let localizedNames = bundle.localizations.flatMap { localization -> [String] in
                    guard let stringsURL = bundle.url(forResource: "InfoPlist", withExtension: "strings",
                                                      subdirectory: nil, localization: localization),
                          let data = try? Data(contentsOf: stringsURL),
                          let strings = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
                    else { return [] }
                    return ["CFBundleDisplayName", "CFBundleName"].compactMap { strings[$0] as? String }
                }
                applications.append(Self(url: url, name: names.first ?? fileName, names: names + localizedNames))
            }
        }
        return applications
    }

    func rank(for query: String) -> Int? {
        let ranks = names.compactMap { name -> Int? in
            let key = name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            if key == query { return 0 }
            if key.hasPrefix(query) { return 1 }
            return key.contains(query) ? 2 : nil
        }
        return ranks.min()
    }
}
