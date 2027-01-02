import Foundation
import IPodCore
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// A real iPod, mounted as a volume. Only games and a keybag that the user supplies are ever added to it. Its music database, photos,
/// saved games and settings are left alone, a game that is already there is never replaced, and its own keybag only after a copy is kept.
public struct ConnectedIPod: Equatable, Sendable, Identifiable {
    /// What both iPods with video, the 5G and the 5.5G, call themselves over USB.
    public static let usbProduct = 0x1209

    public let volume: URL
    /// Nil when the iPod's own notes don't say. Games are the same for both models.
    public let model: Model?
    /// The version of the iPod's software, if its notes give it. Games came with 1.2.
    public let software: String?
    public private(set) var hasKeybag = false, isReadOnly = false, freeBytes = 0
    /// The names of the folders in the games folder. A name here is taken, whatever is inside.
    public private(set) var gameIDs: Set<String> = []
    private let control: URL, device: UInt64

    public var id: String { volume.path }
    public var name: String { volume.lastPathComponent }
    public var isTooOldForGames: Bool { software.map { $0.compare("1.2", options: .numeric) == .orderedAscending } ?? false }

    public enum Problem: LocalizedError, Equatable {
        case disconnected, readOnly, hasKeybag, badCopy(String), noLongerThere(String)
        public var errorDescription: String? {
            switch self {
            case .disconnected: "The iPod was disconnected"
            case .readOnly: "This Mac can only read this iPod, not write to it"
            case .hasKeybag: "This iPod already has a keybag, and it was not replaced"
            case .badCopy(let n): "\(n) did not arrive on the iPod intact"
            case .noLongerThere(let n): "\(n) can no longer be found on this Mac"
            }
        }
    }

    /// Returns nil for anything other than a 5G or 5.5G. `usbProduct` is what the hardware says, and nil when that is unknown,
    /// as for a disk image. The iPod's own notes then have to name one of those models.
    public init?(volume: URL, usbProduct: Int?) {
        guard let control = Self.child("iPod_Control", of: volume), let device = Self.device(volume) else { return nil }
        var notes: [String: String] = [:]
        if let f = Self.child("Device", of: control).flatMap({ Self.child("SysInfo", of: $0) }), let d = try? Data(contentsOf: f) {
            for line in String(decoding: d, as: UTF8.self).split(whereSeparator: \.isNewline) {
                let p = line.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                if p.count == 2 { notes[p[0]] = p[1] }
            }
        }
        model = notes["ModelNumStr"].flatMap(Self.model)
        guard usbProduct == Self.usbProduct || (usbProduct == nil && model != nil) else { return nil }
        // Written as 0x01308000 (1.3).
        software = notes["visibleBuildID"].flatMap { s in s.firstIndex(of: "(").map { s[s.index(after: $0)...].prefix { $0 != ")" } } }.map(String.init)
        self.volume = volume; self.control = control; self.device = device
        refresh()
    }

    /// The first letter says how the iPod was sold, and letters after the number say where.
    private static func model(_ number: String) -> Model? {
        switch number.dropFirst().prefix(4) {
        case "A002", "A003", "A146", "A147", "A452": .video5G
        case "A444", "A446", "A448", "A450", "A664": .video5_5G
        default: nil
        }
    }

    /// Looks at the iPod again.
    public mutating func refresh() {
        gameIDs = Set(Self.child(Self.games, of: control).map(Self.names) ?? [])
        let a = keybagFile.flatMap { try? FileManager.default.attributesOfItem(atPath: $0.path) }
        hasKeybag = a?[.type] as? FileAttributeType == .typeRegular && (a?[.size] as? NSNumber)?.intValue ?? 0 > 0
        isReadOnly = access(control.path, W_OK) != 0
        freeBytes = ((try? FileManager.default.attributesOfFileSystem(forPath: volume.path))?[.systemFreeSize] as? NSNumber)?.intValue ?? 0
    }
    public func has(_ g: Game) -> Bool { gameIDs.contains { $0.caseInsensitiveCompare(g.id) == .orderedSame } }

    // MARK: Adding games

    public struct Progress: Sendable {
        public var done = 0, total = 0, doneBytes = 0, totalBytes = 0, current = ""
        public init(total: Int = 0, totalBytes: Int = 0) { self.total = total; self.totalBytes = totalBytes }
    }
    public struct Outcome: Sendable {
        public var added: [Game] = [], alreadyThere: [Game] = [], didNotFit: [Game] = []
        public var keybag: KeybagResult?
        /// What ended the work early. The games in `added` are complete all the same.
        public var problem: String?, cancelled = false
    }

    public enum KeybagResult: Equatable, Sendable { case added, alreadyThere, replaced(backup: URL) }
    /// A keybag file as the user supplied it. `backup` is an empty place on the Mac for the one it replaces. Without it, none is replaced.
    public struct Keybag: Sendable {
        let data: Data, backup: URL?
        public init(_ data: Data, replacingInto backup: URL? = nil) { self.data = data; self.backup = backup }
    }

    private static let games = "Games_RO", incoming = "iPod Simulator Incoming"
    /// Left free for what the iPod itself writes: settings, play counts and saved games.
    private static let reserve = 50_000_000

    /// Room for a game with each file rounded up, because the iPod's disk hands out space in pieces.
    static func room(_ g: Game) -> Int { g.files.reduce(0) { $0 + (((try? FileManager.default.attributesOfItem(atPath: $1.url.path))?[.size] as? NSNumber)?.intValue ?? 0) / 65536 * 65536 + 65536 } }

    /// Copies games as they are. Each one is written to a folder the iPod doesn't look in, read back, and only then moved into place
    /// in one step, so that pulling the cable never leaves half a game in the Games menu.
    public mutating func add(_ offers: [GameOffer], keybag: Keybag? = nil, cancelled: () -> Bool = { false }, report: (Progress) -> Void = { _ in }) -> Outcome {
        var out = Outcome(), p = Progress(total: offers.count, totalBytes: offers.reduce(0) { $0 + $1.game.bytes })
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("iPodGames-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: scratch) }
        do {
            try check()
            try clear()
            defer { if Self.device(volume) == device { try? clear() }; refresh() }
            for o in offers {
                if cancelled() { out.cancelled = true; break }
                p.current = o.game.name
                report(p)
                let start = p.doneBytes
                refresh()
                if has(o.game) { out.alreadyThere.append(o.game) } else {
                    let g = try o.open(scratch)
                    if freeBytes < Self.room(g) + Self.reserve { out.didNotFit.append(o.game) }
                    else if try copy(g, cancelled: cancelled, { p.doneBytes += $0; report(p) }) { out.added.append(o.game) }
                    else { out.cancelled = true; break }
                    try? FileManager.default.removeItem(at: scratch)
                }
                p.done += 1
                p.doneBytes = start + o.game.bytes
                report(p)
            }
            if let keybag, !out.cancelled { out.keybag = try add(keybag) }
        } catch { out.problem = (Self.device(volume) == device ? error : Problem.disconnected).localizedDescription }
        return out
    }

    /// Something else can be mounted in the same place, or nothing, in which case the path would lead to the Mac's own disk.
    private func check() throws {
        guard Self.device(volume) == device, Self.device(control) == device else { throw Problem.disconnected }
        if access(control.path, W_OK) != 0 { throw Problem.readOnly }
    }
    /// Removes what an interrupted copy left behind. Only this app uses this folder.
    private func clear() throws {
        if let left = Self.child(Self.incoming, of: control) { try FileManager.default.removeItem(at: left) }
    }

    private var keybagFile: URL? { Self.child("iTunes", of: control).flatMap { Self.child("IC-Info.sidb", of: $0) } }
    public func hasSameKeybag(as d: Data) -> Bool { keybagFile.flatMap { try? Data(contentsOf: $0) } == d }

    private func add(_ k: Keybag) throws -> KeybagResult {
        try check()
        let fm = FileManager.default
        if hasSameKeybag(as: k.data) { return .alreadyThere }
        var kept: URL?
        if hasKeybag, let old = keybagFile {
            guard let backup = k.backup else { throw Problem.hasKeybag }
            let to = backup.appendingPathComponent("IC-Info.sidb")
            try fm.createDirectory(at: backup, withIntermediateDirectories: true)
            guard try Self.copy(old, to, { false }, { _ in }), try Self.same(old, to) else { throw Problem.badCopy("The copy of the old keybag") }
            kept = backup
        }
        let staging = control.appendingPathComponent(Self.incoming), staged = staging.appendingPathComponent("IC-Info.sidb")
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        try k.data.write(to: staged)
        try Self.settle(file: staged)
        guard try Data(contentsOf: staged) == k.data else { throw Problem.badCopy("The keybag") }
        try Self.removeSideFile(of: staged)
        let folder = try made("iTunes")
        // One step, so the iPod has either the old keybag or the new one. A locked file is refused here.
        guard rename(staged.path, (keybagFile ?? folder.appendingPathComponent("IC-Info.sidb")).path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        try Self.settle(folder)
        return kept.map { .replaced(backup: $0) } ?? .added
    }

    /// Returns false if it was cancelled.
    private func copy(_ g: Game, cancelled: () -> Bool, _ wrote: (Int) -> Void) throws -> Bool {
        try check()
        let fm = FileManager.default, staged = control.appendingPathComponent(Self.incoming).appendingPathComponent(g.id)
        var folders: Set<URL> = [staged]
        try fm.createDirectory(at: staged, withIntermediateDirectories: true)
        for f in g.files {
            let to = staged.appendingPathComponent(f.path), parent = to.deletingLastPathComponent()
            if folders.insert(parent).inserted { try fm.createDirectory(at: parent, withIntermediateDirectories: true) }
            guard try Self.copy(f.url, to, cancelled, wrote) else { return false }
            guard try Self.same(f.url, to) else { throw Problem.badCopy(g.name) }
        }
        for f in g.files {
            var made = staged
            for part in f.path.split(separator: "/") { made.appendPathComponent(String(part)); try Self.removeSideFile(of: made) }
        }
        try Self.removeSideFile(of: staged)
        for f in folders { try Self.settle(f) }
        try check()
        let place = try made(Self.games)
        try fm.moveItem(at: staged, to: place.appendingPathComponent(g.id)) // fails if the name is taken
        try Self.settle(place)
        return true
    }

    /// Copies only the contents. A Finder-style copy would add hidden files to an iPod formatted for Windows.
    private static func copy(_ from: URL, _ to: URL, _ cancelled: () -> Bool, _ wrote: (Int) -> Void) throws -> Bool {
        let r = try FileHandle(forReadingFrom: from)
        defer { try? r.close() }
        let fd = open(to.path, O_WRONLY | O_CREAT | O_EXCL, 0o644)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let w = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? w.close() }
        while let d = try r.read(upToCount: 1 << 20), !d.isEmpty {
            if cancelled() { return false }
            try w.write(contentsOf: d)
            wrote(d.count)
        }
        try settle(fd)
        return true
    }
    private static func same(_ a: URL, _ b: URL) throws -> Bool {
        let x = try FileHandle(forReadingFrom: a), y = try FileHandle(forReadingFrom: b)
        defer { try? x.close(); try? y.close() }
        #if canImport(Darwin)
        _ = fcntl(y.fileDescriptor, F_NOCACHE, 1) // ask the iPod, not the Mac's memory
        #endif
        while true {
            let p = try x.read(upToCount: 1 << 20) ?? Data(), q = try y.read(upToCount: 1 << 20) ?? Data()
            if p != q { return false }
            if p.isEmpty { return true }
        }
    }
    /// A folder in iPod_Control, made if it isn't there.
    private func made(_ name: String) throws -> URL {
        if let there = Self.child(name, of: control) { return there }
        let new = control.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: new, withIntermediateDirectories: false)
        try Self.removeSideFile(of: new)
        return new
    }
    /// macOS marks what an app writes with an attribute. An iPod formatted for Windows can't hold those, so each one becomes a hidden
    /// "._" file, which FileManager leaves out of its lists. Used only on what this app made.
    private static func removeSideFile(of item: URL) throws {
        let side = item.deletingLastPathComponent().appendingPathComponent("._" + item.lastPathComponent)
        guard unlink(side.path) == 0 || errno == ENOENT else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }
    /// Waits until the iPod has it on its disk.
    private static func settle(_ fd: Int32) throws {
        #if canImport(Darwin)
        if fcntl(fd, F_FULLFSYNC) == 0 { return }
        #endif
        guard fsync(fd) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }
    private static func settle(file: URL) throws {
        let h = try FileHandle(forUpdating: file)
        defer { try? h.close() }
        try settle(h.fileDescriptor)
    }
    private static func settle(_ folder: URL) throws {
        let fd = open(folder.path, O_RDONLY)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(fd) }
        // Not every file system can do this for a folder. Ejecting writes it in any case.
        do { try settle(fd) } catch let e as POSIXError where [EINVAL, ENOTSUP].contains(e.code.rawValue) {}
    }

    // MARK: Looking

    private static func names(_ folder: URL) -> [String] { (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] }
    /// Finds a name as the iPod would, whatever its capitals.
    private static func child(_ name: String, of folder: URL) -> URL? {
        names(folder).first { $0.caseInsensitiveCompare(name) == .orderedSame }.map { folder.appendingPathComponent($0) }
    }
    private static func device(_ u: URL) -> UInt64? {
        var s = stat()
        return stat(u.path, &s) == 0 ? UInt64(truncatingIfNeeded: s.st_dev) : nil
    }
}

/// A game that could go onto a real iPod, from a folder on the Mac or from a simulated iPod's disk.
public struct GameOffer: Identifiable, Sendable {
    public let game: Game
    private let disk: String?
    public var id: String { game.id }

    public init(_ game: Game) { self.game = game; disk = nil }
    /// Games from setup have no folder of their own, only a place on a simulated iPod's disk.
    public init(_ game: Game, disk: String) { self.game = game; self.disk = disk }

    func open(_ scratch: URL) throws -> Game {
        guard let disk else {
            guard let g = game.folder.flatMap(Game.init(folder:)) else { throw ConnectedIPod.Problem.noLongerThere(game.name) }
            return g
        }
        let to = scratch.appendingPathComponent(game.id)
        do { try FATVolume(DiskImage(path: disk)).copyOut(IPodStorage.games + "/" + game.id, to: to) } catch StorageError.notFound { throw ConnectedIPod.Problem.noLongerThere(game.name) }
        guard let g = Game(folder: to) else { throw ConnectedIPod.Problem.noLongerThere(game.name) }
        return g
    }
}
