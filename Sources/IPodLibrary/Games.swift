import Foundation

/// A click wheel game as iTunes stored it: a folder named after its number,
/// with a signed manifest and one executable for each kind of iPod.
public struct Game: Identifiable, Equatable, Codable, Sendable {
    public let id: String, name: String, version: String
    public var bytes = 0
    /// The store's licence belongs to one account, and the iPod needs a key for it from iTunes.
    public var licensed = false
    /// Whether an executable for the iPod with video is included.
    public var runsOnVideo = false
    public var folder: URL?

    /// What can be said about a game from the iPod's disk. Whether a keybag matches
    /// the iPod and its games only shows when a game starts, so no case promises that.
    public enum Access: Equatable, Sendable { case ready, needsKeybag, keybagInstalled, unknown }

    /// `keybag` tells whether the iPod has one, or nil when its disk could not be read.
    public func access(keybag: Bool?) -> Access {
        guard licensed else { return .ready }
        return switch keybag { case true?: .keybagInstalled; case false?: .needsKeybag; case nil: .unknown }
    }

    /// Which of the games on an iPod came from setup, for iPods saved before that was recorded: those that are in none of the
    /// chosen folders. This also keeps games whose folder was just taken off the list, because deleting the wrong ones cannot be undone.
    public static func fromSetup(_ games: [Game], folders: [String]) -> [Game] {
        games.filter { g in !folders.contains { f in g.folder.map { $0.path == f || $0.path.hasPrefix(f + "/") } ?? false } }
    }

    private struct Manifest: Decodable {
        struct Platform: Decodable { let PlatformID: Int?, ExecutablePath: String? }
        let GUID: String?, Name: String?, Version: String?, Platforms: [Platform]?
    }

    public init?(folder: URL) {
        guard let d = try? Data(contentsOf: folder.appendingPathComponent("Manifest.plist")),
              let m = try? PropertyListDecoder().decode(Manifest.self, from: d), let platforms = m.Platforms else { return nil }
        id = folder.lastPathComponent
        name = m.Name ?? id
        version = m.Version ?? ""
        self.folder = folder
        runsOnVideo = platforms.contains { $0.PlatformID == 1 }
        licensed = platforms.contains { p in
            p.ExecutablePath.map { FileManager.default.fileExists(atPath: folder.appendingPathComponent($0 + ".sinf").path) } ?? false
        }
        bytes = files.reduce(0) { $0 + ((try? $1.url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) }
    }

    /// Finds games in a folder and the folders inside it.
    public static func find(in folder: URL) -> [Game] {
        var out: [Game] = []
        func look(_ u: URL, _ depth: Int) {
            if let g = Game(folder: u) { out.append(g); return }
            guard depth > 0 else { return }
            for c in (try? FileManager.default.contentsOfDirectory(at: u, includingPropertiesForKeys: [.isDirectoryKey], options: .skipsHiddenFiles)) ?? []
            where (try? c.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true { look(c, depth - 1) }
        }
        look(folder, 6)
        return out.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    var files: [(path: String, url: URL)] {
        guard let folder, let walk = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey]) else { return [] }
        var out: [(String, URL)] = []
        let depth = folder.standardizedFileURL.pathComponents.count
        while let f = walk.nextObject() as? URL {
            guard (try? f.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true, f.lastPathComponent != ".DS_Store", !f.lastPathComponent.hasPrefix("._") else { continue }
            out.append((f.standardizedFileURL.pathComponents.dropFirst(depth).joined(separator: "/"), f))
        }
        return out
    }
}
