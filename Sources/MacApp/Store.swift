import AppKit
import CoreServices
import IPodCore
import IPodImport
import IPodLibrary

/// A folder the user picked. The bookmark keeps working when the folder is moved or renamed.
struct FolderReference: Codable, Hashable {
    let bookmark: Data
    var path: String

    init?(_ url: URL) {
        guard let b = try? url.bookmarkData(options: .suitableForBookmarkFile) else { return nil }
        bookmark = b; path = url.path
    }
    var url: URL {
        var stale = false
        return (try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting], bookmarkDataIsStale: &stale)) ?? URL(fileURLWithPath: path)
    }
    var name: String { url.lastPathComponent }
    var isThere: Bool { (try? url.checkResourceIsReachable()) == true }
}

struct IPodRecord: Codable, Identifiable, Equatable {
    struct Sync: Codable, Equatable {
        var date = Date(), songs = 0, added = 0, removed = 0, converted = 0
        var games: [Game] = [], skipped: [Syncer.Skipped] = [], problem: String?
        var movies: Int?, photos: Int? // absent before the app could copy them
    }
    var id = UUID(), name: String, model: Model, capacity: Int, identity = Machine.Identity.random()
    init(name: String, model: Model, capacity: Int) {
        self.name = name
        self.model = model
        self.capacity = capacity
    }
    var created = Date(), lastUsed: Date?
    var music: [FolderReference] = [], games: [FolderReference] = []
    private var movieFolders: [FolderReference]?, photoFolders: [FolderReference]? // absent on iPods saved before the app could copy them
    var movies: [FolderReference] { get { movieFolders ?? [] } set { movieFolders = newValue } }
    var photos: [FolderReference] { get { photoFolders ?? [] } set { photoFolders = newValue } }
    /// Everything that a sync reads.
    var folders: [FolderReference] { music + movies + photos + games }
    /// The games that came from setup, which keeps no folder for them. Syncs leave them alone.
    var keptGames: [Game]? = [] // absent on iPods saved before this was recorded
    var syncsByItself = false, sync: Sync?
    var usedBytes = 0, totalBytes = 0
    var scale = 2, volume = 1.0, sound = true
    var shape: BodyShape?, finish: Finish?
    var swipes = true, scrollSpeed = 1.0, reversed = false
}

/// The saved iPods, each in a folder of its own.
@MainActor @Observable
final class Store {
    static let shared = Store()

    private(set) var iPods: [IPodRecord] = []
    private(set) var sessions: [UUID: Session] = [:]
    private(set) var syncs: [UUID: SyncJob] = [:]
    /// iPods whose folders changed while they were in use.
    private(set) var waiting: Set<UUID> = []
    /// Whether each iPod's disk has a keybag, for those looked at so far.
    private(set) var keybags: [UUID: Bool] = [:]
    /// Counts the keybags added to each iPod.
    private var keybagsAdded: [UUID: Int] = [:]
    var problem: String?

    let home: URL
    let shelf: SoftwareShelf
    private var folders: [UUID: URL] = [:]
    private var watcher: FolderWatcher?
    private var pendingWrites: [UUID: DispatchWorkItem] = [:]

    /// `IPODSIM_HOME` points a test run at a folder of its own.
    init() {
        home = ProcessInfo.processInfo.environment["IPODSIM_HOME"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("iPodSim")
        shelf = SoftwareShelf(folder: home.appendingPathComponent("Firmware"))
        load()
        watch()
    }

    // MARK: Files

    private var shelfFolder: URL { home.appendingPathComponent("iPods") }
    /// A view can still ask about an iPod while it is being removed.
    func folder(_ id: UUID) -> URL { folders[id] ?? shelfFolder.appendingPathComponent(id.uuidString) }
    func disk(_ id: UUID) -> URL { folder(id).appendingPathComponent("Disk.img") }
    func state(_ id: UUID) -> URL { folder(id).appendingPathComponent("Saved State") }
    /// Whether the iPod continues from a saved state at its next start. Adding a keybag removes that state, so views look again then.
    func isPutAway(_ id: UUID) -> Bool { _ = keybagsAdded[id]; return FileManager.default.fileExists(atPath: state(id).path) }
    func picture(_ id: UUID) -> URL { folder(id).appendingPathComponent("Screen.png") }

    private func load() {
        let all = (try? FileManager.default.contentsOfDirectory(at: shelfFolder, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
        for f in all {
            guard let d = try? Data(contentsOf: f.appendingPathComponent("iPod.json")), var r = try? JSONDecoder().decode(IPodRecord.self, from: d) else { continue }
            if folders[r.id] != nil { r.id = UUID() } // a copy made in Finder
            if r.keptGames == nil { r.keptGames = Game.fromSetup(r.sync?.games ?? [], folders: r.games.map(\.path)) }
            folders[r.id] = f
            iPods.append(r)
        }
        sort()
    }
    private func sort() { iPods.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending } }

    private func write(_ id: UUID) {
        pendingWrites[id]?.cancel(); pendingWrites[id] = nil
        guard let r = self[id], let f = folders[id] else { return }
        do { try JSONEncoder().encode(r).write(to: f.appendingPathComponent("iPod.json"), options: .atomic) } catch { problem = error.localizedDescription }
    }
    func flush() { for id in pendingWrites.keys { write(id) } }

    subscript(id: UUID) -> IPodRecord? { iPods.first { $0.id == id } }

    /// Changes a saved iPod and writes it soon after, so that sliders do not write each step.
    func edit(_ id: UUID, _ change: (inout IPodRecord) -> Void) {
        guard let i = iPods.firstIndex(where: { $0.id == id }) else { return }
        let old = iPods[i]
        change(&iPods[i])
        guard iPods[i] != old else { return }
        sessions[id]?.apply(iPods[i])
        if old.folders != iPods[i].folders || old.syncsByItself != iPods[i].syncsByItself { watch() }
        pendingWrites[id]?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.write(id) }
        pendingWrites[id] = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: w)
    }

    /// A folder name in Finder that matches the iPod's own name.
    private func place(_ name: String, except old: URL? = nil) -> URL {
        let clean = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-").trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        let base = clean.isEmpty ? "iPod" : String(clean.prefix(80))
        var n = 1
        while true {
            let u = shelfFolder.appendingPathComponent(n == 1 ? base : "\(base) \(n)")
            if u == old || !FileManager.default.fileExists(atPath: u.path) { return u }
            n += 1
        }
    }
    func freeName(_ base: String) -> String {
        var n = 1
        while iPods.contains(where: { $0.name == (n == 1 ? base : "\(base) \(n)") }) { n += 1 }
        return n == 1 ? base : "\(base) \(n)"
    }

    @discardableResult
    func create(_ r: IPodRecord) throws -> UUID {
        let firmware = try shelf.image(r.model), f = place(r.name)
        try FileManager.default.createDirectory(at: f, withIntermediateDirectories: true)
        do {
            try DiskImage.create(path: f.appendingPathComponent("Disk.img").path, firmware: firmware.data, bytes: r.capacity * 1_000_000_000, blockSize: r.model.sectorSize)
            folders[r.id] = f
            iPods.append(r)
            sort()
            write(r.id)
        } catch { try? FileManager.default.removeItem(at: f); throw error }
        measure(r.id)
        watch()
        return r.id
    }

    func rename(_ id: UUID, _ name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != self[id]?.name, let old = folders[id] else { return }
        edit(id) { $0.name = name }
        let new = place(name, except: old)
        // An open disk follows its file, so this is safe while the iPod runs.
        if syncs[id] == nil, new != old, (try? FileManager.default.moveItem(at: old, to: new)) != nil { folders[id] = new }
        sort()
    }

    func duplicate(_ id: UUID) {
        guard var r = self[id], !isBusy(id) else { return }
        let from = folder(id)
        r.id = UUID(); r.name = freeName(r.name.replacing(#/ \d+$/#, with: "")); r.created = Date(); r.lastUsed = nil
        // A second device, so it gets a serial number of its own and starts from off.
        r.identity = .random()
        let to = place(r.name)
        do {
            try FileManager.default.copyItem(at: from, to: to)
            try? FileManager.default.removeItem(at: to.appendingPathComponent("Saved State"))
            folders[r.id] = to
            iPods.append(r); sort(); write(r.id)
        } catch { try? FileManager.default.removeItem(at: to); problem = error.localizedDescription }
    }

    func delete(_ id: UUID) {
        guard !isBusy(id) else { return }
        do {
            try FileManager.default.trashItem(at: folder(id), resultingItemURL: nil)
            iPods.removeAll { $0.id == id }
            folders[id] = nil; sessions[id] = nil; waiting.remove(id)
            watch()
        } catch { problem = error.localizedDescription }
    }

    /// Gives the iPod a new, empty disk. The old one goes to the Trash.
    func erase(_ id: UUID) {
        guard let r = self[id] else { return }
        // A sync can begin by itself while the question is up, and it would go on writing to the old disk.
        guard syncs[id]?.isRunning != true else { problem = "\u{201C}\(r.name)\u{201D} is syncing. Erase it when the sync is done."; return }
        let again = sessions[id]?.isOn == true
        sessions[id]?.turnOff()
        do {
            let firmware = try shelf.image(r.model)
            try? FileManager.default.removeItem(at: state(id))
            if FileManager.default.fileExists(atPath: disk(id).path) { try FileManager.default.trashItem(at: disk(id), resultingItemURL: nil) }
            try DiskImage.create(path: disk(id).path, firmware: firmware.data, bytes: r.capacity * 1_000_000_000, blockSize: r.model.sectorSize)
            try? FileManager.default.removeItem(at: picture(id))
            edit(id) { $0.sync = nil; $0.keptGames = [] }
            keybags[id] = nil
            measure(id)
            if again { sessions[id]?.start() }
        } catch { problem = error.localizedDescription }
    }

    private func measure(_ id: UUID) {
        let path = disk(id).path
        Task.detached {
            guard let v = try? FATVolume(DiskImage(path: path)) else { return }
            let free = v.freeBytes, total = v.totalBytes
            await MainActor.run { self.edit(id) { $0.totalBytes = total; $0.usedBytes = total - free } }
        }
    }

    // MARK: Running

    func session(_ id: UUID) -> Session {
        if let s = sessions[id] { return s }
        let s = Session(id, self)
        sessions[id] = s
        return s
    }
    func isBusy(_ id: UUID) -> Bool { sessions[id]?.isOn == true || sessions[id]?.isSaving == true || syncs[id]?.isRunning == true }

    func plan(_ id: UUID) throws -> Emulator.Plan {
        guard let r = self[id] else { throw CocoaError(.fileNoSuchFile) }
        return Emulator.Plan(configuration: r.model.configuration(capacity: r.capacity, identity: r.identity),
                             firmware: try shelf.image(r.model), disk: try DiskImage(path: disk(id).path), saved: state(id))
    }

    /// Puts every running iPod away, then calls back.
    func suspendAll(_ done: @escaping () -> Void) {
        flush()
        let group = DispatchGroup()
        for s in sessions.values where s.isOn || s.isSaving { group.enter(); s.suspend { group.leave() } }
        for j in syncs.values where j.isRunning { group.enter(); j.cancel(); j.whenDone { group.leave() } }
        if let j = RealIPods.shared.job, j.isRunning { group.enter(); j.cancel(); j.whenDone { group.leave() } }
        group.notify(queue: .main) { self.flush(); done() }
    }

    // MARK: Syncing

    func sync(_ id: UUID) {
        guard let r = self[id], syncs[id]?.isRunning != true, !r.folders.isEmpty else { return }
        waiting.remove(id)
        let s = sessions[id], again = s?.isOn == true
        let job = SyncJob()
        syncs[id] = job
        let begin = { [self] in
            job.start(disk: disk(id), state: state(id), record: r) { result in
                switch result {
                case .success(let o):
                    self.edit(id) {
                        $0.sync = .init(songs: o.songs, added: o.added, removed: o.removed, converted: o.converted,
                                        games: o.games ?? r.sync?.games ?? [], skipped: o.skipped,
                                        problem: o.cancelled ? "The last sync was stopped before it finished." : nil,
                                        movies: o.movies, photos: r.photos.isEmpty ? 0 : o.photos)
                        $0.totalBytes = o.totalBytes; $0.usedBytes = o.totalBytes - o.freeBytes
                    }
                case .failure(let e):
                    self.edit(id) { var s = $0.sync ?? .init(); s.date = Date(); s.problem = e.localizedDescription; $0.sync = s }
                }
                if again { s?.start() }
            }
        }
        // The disk belongs to one side at a time, so a running iPod is put away first.
        if let s, s.isOn || s.isSaving { s.suspend(begin) } else { begin() }
    }

    private func watch() {
        let wanted = iPods.filter(\.syncsByItself)
        watcher = wanted.isEmpty ? nil : FolderWatcher(wanted.flatMap { $0.folders.map(\.url.path) }) { [weak self] changed in
            guard let self else { return }
            for r in self.iPods where r.syncsByItself {
                guard r.folders.contains(where: { f in changed.contains { $0.hasPrefix(f.url.path) } }) else { continue }
                // Never interrupt someone using the iPod.
                if self.isBusy(r.id) { self.waiting.insert(r.id) } else { self.sync(r.id) }
            }
        }
    }
    func syncAtLaunch() { for r in iPods where r.syncsByItself { sync(r.id) } }

    /// Looks on the disk itself, because a keybag can also get there without the app.
    func checkKeybag(_ id: UUID) async {
        guard self[id] != nil, syncs[id]?.isRunning != true else { return }
        let path = disk(id).path, added = keybagsAdded[id]
        let found = await Task.detached { try? FATVolume(DiskImage(path: path)).hasKeybag }.value
        // One added meanwhile may have been missed.
        if keybagsAdded[id] == added { keybags[id] = found }
    }

    /// Waits for a sync to end and puts a running iPod away, so that the disk has no other writer. Tells whether the iPod was on.
    /// The caller has to write before it waits for anything else.
    private func freeDisk(_ id: UUID) async -> Bool {
        var wasOn = false
        while true { // one can begin while the other is waited for
            if let job = syncs[id], job.isRunning { await withCheckedContinuation { c in job.whenDone { c.resume() } } }
            else if let s = sessions[id], s.isOn || s.isSaving {
                wasOn = wasOn || s.isOn
                await withCheckedContinuation { c in s.suspend { c.resume() } }
            } else { return wasOn }
        }
    }

    /// Copies IC-Info.sidb from the Clickwheel Games archive onto this iPod's disk,
    /// so that games bought from the iTunes Store open without iTunes authorizing them.
    /// The keybag was written for an iPod whose identity matches a fresh simulator iPod
    /// (serial SIM0000PV9K, GUID 0x000A_2700_0000_0001). If it came from a different
    /// iPod, set this iPod's `identity` to match before copying.
    func installPreservedKeybag(_ id: UUID, archiveDir: URL) async throws {
        guard self[id] != nil else { throw CocoaError(.fileNoSuchFile) }
        let ic = archiveDir.appendingPathComponent("IC-Info.sidb")
        guard FileManager.default.fileExists(atPath: ic.path),
              let d = try? Data(contentsOf: ic) else {
            throw NSError(domain: NSCocoaErrorDomain, code: NSFileReadNoSuchFileError,
                          userInfo: [NSLocalizedDescriptionKey: "IC-Info.sidb not found in \(archiveDir.path)"])
        }
        let again = await freeDisk(id)
        defer { if again { sessions[id]?.start() } }
        guard self[id] != nil else { throw CocoaError(.fileNoSuchFile) } // removed while waiting
        let disk = try DiskImage(path: disk(id).path), state = state(id)
        disk.beforeFirstWrite = { try? FileManager.default.removeItem(at: state) }
        let volume = try FATVolume(disk)
        try volume.write(FATVolume.keybag, d)
        volume.flush()
        keybags[id] = volume.hasKeybag
        keybagsAdded[id, default: 0] += 1
    }
}

@MainActor @Observable
final class SyncJob {
    private(set) var progress = Syncer.Progress() { didSet { if progress.phase != oldValue.phase || progress.wait != oldValue.wait { time() } } }
    private(set) var isRunning = false
    @ObservationIgnored private var stop = Flag()
    @ObservationIgnored private var after: [() -> Void] = []
    final class Flag: @unchecked Sendable {
        private let lock = NSLock(); private var on = false
        var isSet: Bool { lock.lock(); defer { lock.unlock() }; return on }
        func set() { lock.lock(); on = true; lock.unlock() }
    }

    var fraction: Double? { progress.total > 0 && progress.phase != .finishing && (progress.wait == nil || progress.done > 0) ? Double(progress.done) / Double(progress.total) : nil }
    var title: String {
        if stop.isSet { return "Stopping" }
        switch progress.phase {
        // Whether a folder is already allowed cannot be checked, so the hint waits until opening one takes long.
        case .looking: return progress.wait == .permission && isSlow ? "If the Mac asks, click Allow" : "Looking through the folders"
        case .covers:
            switch progress.wait {
            case .permission: return "If the Mac asks, click Allow"
            case .musicLibrary: return "Waiting for the Music library"
            case .musicApp: return "Waiting for the Music app"
            case nil: return "Finding album covers"
            }
        case .music: return progress.total == 0 ? "Checking music" : "Copying music, \(progress.done) of \(progress.total)"
        case .movies: return progress.total == 0 ? "Checking movies" : "Copying movies, \(progress.done) of \(progress.total)"
        case .photos: return "Copying photos, \(progress.done) of \(progress.total)"
        case .games: return "Copying games, \(progress.done) of \(progress.total)"
        case .finishing: return "Updating the library"
        }
    }

    /// The line under the title: the song or game at hand, or why nothing seems to happen.
    var detail: String {
        if progress.wait == .musicLibrary, isSlow, !stop.isSet { return "This can take a few minutes" }
        return progress.current.isEmpty ? " " : progress.current
    }

    /// The same step has gone on for more than a few seconds.
    private var isSlow = false
    @ObservationIgnored private var step = 0
    init() {
        isRunning = true
        time()
    }
    private func time() {
        isSlow = false
        step += 1
        let now = step
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in if self?.step == now { self?.isSlow = true } }
    }
    func cancel() { stop.set(); progress.current = "" }
    func whenDone(_ f: @escaping () -> Void) { if isRunning { after.append(f) } else { f() } }

    fileprivate func start(disk: URL, state: URL, record r: IPodRecord, done: @escaping (Result<Syncer.Outcome, Error>) -> Void) {
        let music = r.music.map(\.url), movies = r.movies.map(\.url), photos = r.photos.map(\.url), games = r.games.map(\.url), kept = r.keptGames ?? [], known = r.sync?.skipped ?? [], stop = stop
        let hadMusic = !r.music.isEmpty || (r.sync?.songs ?? 0) > 0, hadGames = !r.games.isEmpty || (r.sync?.games ?? []).contains { g in !kept.contains { $0.id == g.id } }
        let hadMovies = !r.movies.isEmpty || (r.sync?.movies ?? 0) > 0, hadPhotos = !r.photos.isEmpty || (r.sync?.photos ?? 0) > 0
        let box = Latest { [weak self] p in self?.progress = p }
        Task.detached(priority: .userInitiated) {
            let result: Result<Syncer.Outcome, Error>
            do {
                let image = try DiskImage(path: disk.path)
                // A saved state remembers the old disk, so it goes as soon as the disk changes.
                image.beforeFirstWrite = { try? FileManager.default.removeItem(at: state) }
                let storage = try IPodStorage(image)
                storage.name = r.name
                let o = try await Syncer(storage).run(music: hadMusic ? music : nil, movies: hadMovies ? movies : nil, photos: hadPhotos ? photos : nil,
                                                      games: hadGames ? games : nil, kept: kept, skipped: known,
                                                      cancelled: { stop.isSet }, report: { box.send($0) })
                result = .success(o)
            } catch { result = .failure(error) }
            await MainActor.run {
                self.isRunning = false
                done(result)
                self.after.forEach { $0() }; self.after = []
            }
        }
    }

    /// Passes on only the newest value, a few times a second.
    private final class Latest: @unchecked Sendable {
        private let lock = NSLock(), to: @MainActor (Syncer.Progress) -> Void
        private var next: Syncer.Progress?
        init(_ f: @escaping @MainActor (Syncer.Progress) -> Void) { to = f }
        func send(_ p: Syncer.Progress) {
            lock.lock(); let idle = next == nil; next = p; lock.unlock()
            guard idle else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [self] in
                lock.lock(); let v = next; next = nil; lock.unlock()
                if let v { MainActor.assumeIsolated { to(v) } }
            }
        }
    }
}

/// Reports changes inside folders, once things have been quiet for a while.
@MainActor
final class FolderWatcher {
    private var stream: FSEventStreamRef?
    private let changed: ([String]) -> Void
    init(_ paths: [String], _ f: @escaping ([String]) -> Void) {
        changed = f
        guard !paths.isEmpty else { return }
        var c = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        stream = FSEventStreamCreate(nil, { _, info, _, paths, _, _ in
            let p = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as? [String] ?? []
            let me = Unmanaged<FolderWatcher>.fromOpaque(info!).takeUnretainedValue()
            MainActor.assumeIsolated { me.changed(p) }
        }, &c, paths as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 5, UInt32(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagWatchRoot))
        if let stream { FSEventStreamSetDispatchQueue(stream, .main); FSEventStreamStart(stream) }
    }
    isolated deinit { if let stream { FSEventStreamStop(stream); FSEventStreamInvalidate(stream); FSEventStreamRelease(stream) } }
}
