import Foundation

/// Up to v1.0.1 the app had another bundle identifier (`com.<something else>.ai-desk-pet`), and macOS files settings
/// under that name. This carries the seats, the menu choices and Launch at Login over on the first start.
enum Migration {
    private static let suffix = ".ai-desk-pet"
    private static let keyPrefix = "aiDeskPet."
    private static let doneKey = "aiDeskPet.migrated"

    /// Call before anything reads the preferences. Returns true when an old login item was removed, so that the
    /// caller can install the current one.
    static func run(
        currentID: String = Bundle.main.bundleIdentifier ?? "",
        library: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library")
    ) -> Bool {
        let defaults = UserDefaults.standard
        guard currentID.hasSuffix(suffix), !defaults.bool(forKey: doneKey) else { return false }
        defaults.set(true, forKey: doneKey)

        for id in oldIdentifiers(in: library.appendingPathComponent("Preferences"), currentID: currentID) {
            for (key, value) in defaults.persistentDomain(forName: id) ?? [:]
            where key.hasPrefix(keyPrefix) && defaults.object(forKey: key) == nil {
                defaults.set(value, forKey: key)
            }
        }

        var hadLoginItem = false
        let agents = library.appendingPathComponent("LaunchAgents")
        for id in oldIdentifiers(in: agents, currentID: currentID) {
            do {
                try FileManager.default.removeItem(at: agents.appendingPathComponent("\(id).plist"))
                hadLoginItem = true
            } catch {}
        }
        return hadLoginItem
    }

    private static func oldIdentifiers(in folder: URL, currentID: String) -> [String] {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return files
            .filter { $0.hasPrefix("com.") && $0.hasSuffix(suffix + ".plist") }
            .map { String($0.dropLast(".plist".count)) }
            .filter { $0 != currentID }
            .sorted()
    }
}
