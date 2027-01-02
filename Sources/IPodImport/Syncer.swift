import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import OSLog
import IPodCore
import IPodLibrary

/// Brings an iPod's disk in line with folders on the Mac. The folders are only ever read.
public final class Syncer {
    public struct Progress: Equatable, Sendable {
        public enum Phase: Sendable { case looking, music, covers, movies, photos, games, finishing }
        /// What holds the work up: an answer to the Mac's question, or something that is slow to open.
        public enum Wait: Sendable { case permission, musicLibrary, musicApp }
        public var phase = Phase.looking, done = 0, total = 0, current = "", freeBytes = 0, wait: Wait?
        public init(phase: Phase = .looking, done: Int = 0, total: Int = 0, current: String = "", freeBytes: Int = 0) {
            self.phase = phase; self.done = done; self.total = total; self.current = current; self.freeBytes = freeBytes
        }
    }
    public enum Kind: String, Codable, Sendable { case music, movies, photos, games }
    public struct Skipped: Codable, Equatable, Hashable, Sendable {
        public let path: String, reason: String
        /// The file as it was, so that it is not checked again until it changes.
        public var source = ""
        public var kind: Kind? // absent in syncs from before movies and photos
        public var name: String { (path as NSString).lastPathComponent }
    }
    public struct Outcome: Sendable {
        /// False when the iPod already matched, in which case nothing was written.
        public var changed = false
        public var songs = 0, movies = 0, photos = 0, added = 0, removed = 0, converted = 0, freeBytes = 0, totalBytes = 0, skipped: [Skipped] = [], cancelled = false
        /// Nil when the sync did not get to the games, so the iPod has the same ones as before.
        public var games: [Game]?
    }
    public enum Failure: LocalizedError {
        case unreadable(String)
        public var errorDescription: String? {
            switch self { case .unreadable(let name): "The folder \u{201C}\(name)\u{201D} cannot be read. Nothing on the iPod was changed." }
        }
    }

    private let storage: IPodStorage
    public init(_ storage: IPodStorage) { self.storage = storage }

    static let playable: Set<String> = ["m4a", "m4b", "mp3", "aac", "wav", "aif", "aiff", "flac", "caf"]
    static let other: Set<String> = ["m4p", "wma", "ogg", "opus", "ape", "dsf"]
    /// What a folder is searched for. Files the Mac turns out not to read are skipped with a reason.
    private static func extensions(_ k: Kind) -> Set<String> {
        switch k {
        case .music: playable.union(other)
        case .movies: ["m4v", "mp4", "mov", "qt", "3gp", "3g2", "mpg", "mpeg", "m2v", "avi", "divx", "mkv", "webm", "wmv", "asf", "flv", "ogv", "vob"]
        case .photos: ["jpg", "jpeg", "png", "heic", "heif", "avif", "tif", "tiff", "gif", "bmp", "webp", "psd", "dng", "cr2", "cr3", "nef", "arw", "orf", "raf", "rw2"]
        case .games: []
        }
    }

    private struct Found: Sendable { let url: URL, source: String }

    /// A file counts as the same one while its place, size and date stay the same.
    private static func look(_ folder: URL, _ kind: Kind, each: () -> Void) -> [Found] {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
        let walk = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles, .skipsPackageDescendants])
        var out: [Found] = []
        let wanted = extensions(kind)
        while let f = walk?.nextObject() as? URL {
            each()
            guard wanted.contains(f.pathExtension.lowercased()), let v = try? f.resourceValues(forKeys: keys) else { continue }
            out.append(Found(url: f, source: "\(f.path)|\(v.fileSize ?? 0)|\(Int(v.contentModificationDate?.timeIntervalSince1970 ?? 0))"))
        }
        return out.sorted { $0.url.path.localizedStandardCompare($1.url.path) == .orderedAscending }
    }

    private final class Look: @unchecked Sendable {
        let lock = NSLock()
        var seen = 0, result: Result<[Found], Error>?
    }

    /// Opens a folder, and looks through it for files of a kind. The Mac holds this up until someone answers its question,
    /// so it has its own thread and Stop still works. Returns nil if the person stopped waiting.
    /// `waiting` hears ten times a second whether anything new was seen.
    private static func open(_ folder: URL, _ kind: Kind, cancelled: () -> Bool, waiting: (Bool) -> Void) async throws -> [Found]? {
        let l = Look()
        Thread.detachNewThread {
            // A missing folder must not read as an empty one, which would clear the iPod.
            let isReadable = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) != nil
            let found = isReadable && kind != .games ? look(folder, kind) { l.lock.withLock { l.seen += 1 } } : []
            l.lock.withLock { l.result = isReadable ? .success(found) : .failure(Failure.unreadable(folder.lastPathComponent)) }
        }
        var before = 0
        guard await Covers.wait(cancelled, until: {
            let (seen, isReady) = l.lock.withLock { (l.seen, l.result != nil) }
            waiting(!isReady && seen == before)
            before = seen
            return isReady
        }) else { return nil }
        return try l.lock.withLock { l.result }?.get()
    }

    /// How many files of a kind a folder holds, and their size. Photos count with the size they get on the iPod.
    public static func count(_ folder: URL, _ kind: Kind) -> (files: Int, bytes: Int) {
        let wanted = extensions(kind)
        let walk = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.fileSizeKey], options: [.skipsHiddenFiles, .skipsPackageDescendants])
        var n = 0, bytes = 0
        while let f = walk?.nextObject() as? URL {
            guard wanted.contains(f.pathExtension.lowercased()) else { continue }
            n += 1; bytes += kind == .photos ? Thumbnails.bytesPerPhoto : (try? f.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        }
        return (n, bytes)
    }

    /// Leave something out to keep that part as it is. `kept` are games that stay although no folder has them.
    public func run(music: [URL]? = nil, movies: [URL]? = nil, photos: [URL]? = nil, games: [URL]? = nil, kept: [Game] = [], skipped known: [Skipped] = [], limit: Int? = nil, cancelled: @escaping @Sendable () -> Bool = { false },
                    report: @escaping @Sendable (Progress) -> Void) async throws -> Outcome {
        var result = Outcome(), p = Progress(freeBytes: storage.volume.freeBytes)
        report(p)
        func count() {
            result.songs = storage.tracks.count { !$0.media.isVideo }
            result.movies = storage.tracks.count { $0.media.isVideo }
            result.photos = storage.photoAlbums.reduce(0) { $0 + $1.photos.count }
            result.freeBytes = storage.volume.freeBytes
            result.totalBytes = storage.volume.totalBytes
        }
        func wait(_ isWaiting: Bool) {
            let w: Progress.Wait? = isWaiting ? .permission : nil
            if p.wait != w { p.wait = w; report(p) }
        }
        var all: [Kind: [Found]] = [:]
        let places: [(Kind, [URL]?)] = [(.music, music), (.movies, movies), (.photos, photos), (.games, games)]
        for (kind, folders) in places {
            for f in folders ?? [] {
                guard let found = try await Self.open(f, kind, cancelled: cancelled, waiting: wait) else {
                    result.cancelled = true
                    result.skipped = known
                    count()
                    return result
                }
                all[kind, default: []] += found
            }
        }
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("iPodSim-sync-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: scratch) }

        let rejected = Dictionary(known.filter { !$0.source.isEmpty }.map { ($0.source, $0) }, uniquingKeysWith: { a, _ in a })
        if let music {
            let found = (all[.music] ?? []).prefix(limit ?? .max)
            let gone = storage.outdated(.song, keeping: Set(found.map(\.source)))
            try storage.remove(gone)
            result.removed = gone.count
            let have = Set(storage.tracks.map(\.source))
            var songs = Set(storage.tracks.map(Self.identity))
            result.skipped = found.compactMap { rejected[$0.source] }
            let new = found.filter { !have.contains($0.source) && rejected[$0.source] == nil }
            p.phase = .music; p.total = new.count
            report(p)
            let width = max(4, ProcessInfo.processInfo.activeProcessorCount)
            adding: for from in stride(from: 0, to: new.count, by: width) {
                if cancelled() { result.cancelled = true; break }
                let part = Array(new[from..<min(new.count, from + width)])
                let ready = await withTaskGroup(of: (Int, Result<Prepared, Reason>).self) { group in
                    for (i, f) in part.enumerated() { group.addTask { (i, await Self.prepare(f, scratch)) } }
                    var r = [Result<Prepared, Reason>?](repeating: nil, count: part.count)
                    for await (i, x) in group { r[i] = x }
                    return r.compactMap { $0 }
                }
                for (f, r) in zip(part, ready) {
                    if cancelled() { result.cancelled = true; break adding }
                    p.current = f.url.deletingPathExtension().lastPathComponent
                    func skip(_ why: String, remember: Bool = false) {
                        result.skipped.append(Skipped(path: f.url.path, reason: why, source: remember ? f.source : "", kind: .music))
                    }
                    switch r {
                    case .failure(let why): skip(why.text, remember: true)
                    case .success(let s):
                        defer { if s.file != f.url { try? FileManager.default.removeItem(at: s.file) } }
                        if songs.contains(Self.identity(s.track)) { skip("The same song is already on the iPod") }
                        else if !hasRoom(s.track.bytes) { skip("The iPod is full") }
                        else {
                            do { try storage.add(s.track, from: s.file, cover: s.cover) } catch {
                                try? storage.save() // the songs already copied and removed must still match the index
                                throw error
                            }
                            songs.insert(Self.identity(s.track))
                            if s.converted { result.converted += 1 }
                            result.added += 1
                        }
                    }
                    p.done += 1
                    p.freeBytes = storage.volume.freeBytes
                    report(p)
                }
            }
            // Looking for covers can take long, and the app can be closed meanwhile.
            if result.added + result.removed > 0 { try storage.save() }
            if !result.cancelled { try await findCovers(&p, &result, cancelled, report) }
            if found.isEmpty, let first = music.first { result.skipped.append(Skipped(path: first.path, reason: "No music in this folder", kind: .music)) }
        }

        if let movies, !result.cancelled {
            let found = all[.movies] ?? []
            try await copyMovies(found, rejected, scratch, &p, &result, cancelled, report)
            if found.isEmpty, let first = movies.first { result.skipped.append(Skipped(path: first.path, reason: "No movies in this folder", kind: .movies)) }
        }
        if let photos, !result.cancelled {
            let found = all[.photos] ?? []
            try await copyPhotos(found, rejected, scratch, &p, &result, cancelled, report)
            if found.isEmpty, let first = photos.first { result.skipped.append(Skipped(path: first.path, reason: "No photos in this folder", kind: .photos)) }
        }

        if let games, !result.cancelled {
            let found = games.flatMap(Game.find), have = Set(storage.gamesOnIPod()), usable = found.filter(\.runsOnVideo)
            p = Progress(phase: .games, total: found.count, freeBytes: storage.volume.freeBytes)
            for id in storage.outdatedGames(wanted: Set(usable.map(\.id)), kept: Set(kept.map(\.id))) { try storage.removeGame(id); result.changed = true }
            var there = kept.filter { k in have.contains(k.id) && !usable.contains { $0.id == k.id } }
            for g in found {
                if cancelled() { result.cancelled = true }
                if result.cancelled {
                    if g.runsOnVideo, have.contains(g.id) { there.append(g) }
                    continue
                }
                p.current = g.name
                report(p)
                func skip(_ why: String) { result.skipped.append(Skipped(path: g.folder!.path, reason: why, kind: .games)) }
                if !g.runsOnVideo { skip("Not made for this iPod") }
                else if have.contains(g.id) { there.append(g) }
                else if storage.volume.freeBytes < g.bytes + 50_000_000 { skip("The iPod is full") }
                else { try storage.add(g); there.append(g); result.changed = true }
                p.done += 1
                p.freeBytes = storage.volume.freeBytes
                report(p)
            }
            result.games = there
        }
        result.changed = result.changed || result.added + result.removed > 0
        p.phase = .finishing
        report(p)
        if result.changed { try storage.save() }
        count()
        return result
    }

    /// Leaves room for the databases and what the iPod writes itself.
    private var spare: Int { min(200_000_000, storage.volume.totalBytes / 50) }
    private func hasRoom(_ bytes: Int) -> Bool { storage.volume.freeBytes >= bytes + spare }

    private func copyMovies(_ found: [Found], _ rejected: [String: Skipped], _ scratch: URL, _ p: inout Progress, _ result: inout Outcome,
                            _ cancelled: @escaping @Sendable () -> Bool, _ report: @escaping @Sendable (Progress) -> Void) async throws {
        let gone = storage.outdated(.video, keeping: Set(found.map(\.source)))
        try storage.remove(gone)
        let have = Set(storage.tracks.map(\.source))
        var movies = Set(storage.tracks.filter(\.media.isVideo).map(Self.identity)), added = 0
        result.removed += gone.count
        result.skipped += found.compactMap { rejected[$0.source] }
        let new = found.filter { !have.contains($0.source) && rejected[$0.source] == nil }
        p = Progress(phase: .movies, total: new.count, freeBytes: storage.volume.freeBytes)
        // One at a time, because converting a movie already keeps the Mac's encoder busy.
        for f in new {
            if cancelled() { result.cancelled = true; break }
            let name = f.url.deletingPathExtension().lastPathComponent
            p.current = name
            report(p)
            func skip(_ why: String, remember: Bool = false) {
                result.skipped.append(Skipped(path: f.url.path, reason: why, source: remember ? f.source : "", kind: .movies))
            }
            do {
                let movie = try await Self.inspect(f)
                if movies.contains(Self.identity(movie.track)) { skip("The same movie is already on the iPod") }
                else if !hasRoom(movie.expectedBytes) { skip("The iPod is full") }
                else {
                    let now = p
                    let s = try await Self.prepare(movie, scratch, cancelled) { part in
                        var p = now
                        p.current = "\(name), \(part.formatted(.percent.precision(.fractionLength(0)))) converted"
                        report(p)
                    }
                    defer { if s.file != f.url { try? FileManager.default.removeItem(at: s.file) } }
                    if !hasRoom(s.track.bytes) { skip("The iPod is full") }
                    else {
                        do { try storage.add(s.track, from: s.file, cover: s.cover) } catch {
                            try? storage.save() // what was already copied and removed must still match the index
                            throw error
                        }
                        movies.insert(Self.identity(s.track))
                        if s.converted { result.converted += 1 }
                        added += 1
                    }
                }
            } catch let why as Reason { skip(why.text, remember: true) } catch is CancellationError { result.cancelled = true; break }
            p.done += 1
            p.freeBytes = storage.volume.freeBytes
            report(p)
        }
        result.added += added
        // Photos and games can take long, and the app can be closed meanwhile.
        if added + gone.count > 0 { try storage.save() }
    }

    /// Makes the photo library anew when the photos in the folders changed. Every folder that holds photos becomes an album.
    /// The iPod keeps its old photos until all the new ones are ready.
    private func copyPhotos(_ found: [Found], _ rejected: [String: Skipped], _ scratch: URL, _ p: inout Progress, _ result: inout Outcome,
                            _ cancelled: () -> Bool, _ report: (Progress) -> Void) async throws {
        let old = storage.photoAlbums, before = old.reduce(0) { $0 + $1.photos.count }, each = Thumbnails.bytesPerPhoto
        // Photos that are already on the iPod have their place, even if it has become full since.
        let fits = max(before, (storage.volume.freeBytes + before * each - spare) / each), most = min(fits, Thumbnails.mostPhotos)
        var wanted: [(folder: URL, files: [Found])] = [], place: [URL: Int] = [:], seen: Set<String> = [], count = 0
        for f in found where seen.insert(f.source).inserted {
            if let r = rejected[f.source] { result.skipped.append(r); continue }
            guard count < most else {
                result.skipped.append(Skipped(path: f.url.path, reason: fits > most ? "An iPod takes at most \(most.formatted()) photos" : "The iPod is full", kind: .photos))
                continue
            }
            let folder = f.url.deletingLastPathComponent()
            if place[folder] == nil { place[folder] = wanted.count; wanted.append((folder, [])) }
            wanted[place[folder]!].files.append(f)
            count += 1
        }
        func albums(_ keep: (Found) -> Bool) -> [PhotoAlbum] {
            wanted.map { PhotoAlbum(name: $0.folder.lastPathComponent, photos: $0.files.filter(keep).map(\.source)) }.filter { !$0.photos.isEmpty }
        }
        guard albums({ _ in true }) != old else { return }

        p = Progress(phase: .photos, total: count, freeBytes: storage.volume.freeBytes)
        report(p)
        // Too much to hold in memory, so each size is gathered in a file.
        let pictures = Thumbnails.photos.map { scratch.appendingPathComponent("F\($0.id)") }
        let handles = try pictures.map { u in
            try Data().write(to: u)
            return try FileHandle(forWritingTo: u)
        }
        defer { for h in handles { try? h.close() } }
        let all = wanted.flatMap(\.files), width = max(4, ProcessInfo.processInfo.activeProcessorCount)
        var bad: Set<String> = []
        for from in stride(from: 0, to: all.count, by: width) {
            if cancelled() { result.cancelled = true; return }
            let part = Array(all[from..<min(all.count, from + width)])
            let ready = await withTaskGroup(of: (Int, [Data]?).self) { group in
                for (i, f) in part.enumerated() { group.addTask { (i, autoreleasepool { Self.photo(f.url) }) } }
                var r = [[Data]?](repeating: nil, count: part.count)
                for await (i, x) in group { r[i] = x }
                return r
            }
            for (f, sizes) in zip(part, ready) {
                if let sizes { for (h, d) in zip(handles, sizes) { try h.write(contentsOf: d) } }
                else {
                    bad.insert(f.source)
                    result.skipped.append(Skipped(path: f.url.path, reason: "The picture cannot be read", source: f.source, kind: .photos))
                }
            }
            p.done += part.count; p.current = part.last?.url.lastPathComponent ?? ""
            report(p)
        }
        let new = albums { !bad.contains($0.source) }
        guard new != old else { return }
        try storage.setPhotos(new, pictures: pictures)
        result.changed = true
    }
    private static func photo(_ file: URL) -> [Data]? {
        guard let s = CGImageSourceCreateWithURL(file as CFURL, nil), let image = decode(s) else { return nil }
        return Thumbnails.photos.map { pixels(image, $0, fill: $0.width < 200) }
    }

    /// Looks for the covers of songs that have none. Images beside the songs are looked for on every sync. The Music library and app are slow to open,
    /// so they are asked only when there is a song they were not asked about before, and then about all of them.
    private func findCovers(_ p: inout Progress, _ result: inout Outcome, _ cancelled: () -> Bool, _ report: (Progress) -> Void) async throws {
        let bare = storage.tracks.filter { $0.artwork == nil && $0.media == .song }
        guard !bare.isEmpty else { return }
        p = Progress(phase: .covers, total: bare.count, freeBytes: storage.volume.freeBytes)
        report(p)
        let covers = Covers()
        var searchesMusic = bare.contains { !storage.askedForCover.contains($0.source) }
        func wait(_ w: Progress.Wait?) { if p.wait != w { p.wait = w; report(p) } }
        if searchesMusic { searchesMusic = await covers.openLibrary(cancelled: cancelled, waiting: wait) }
        var ask: [String: Track] = [:]
        for t in bare {
            if cancelled() { result.cancelled = true; return }
            autoreleasepool {
                // The source is the file's path, size and date.
                let path = t.source.split(separator: "|", omittingEmptySubsequences: false).dropLast(2).joined(separator: "|")
                guard !path.isEmpty else { return }
                let file = URL(fileURLWithPath: path)
                if let picture = covers.pictureBeside(file) ?? (searchesMusic ? covers.pictureInLibrary(file) : nil), set(picture, of: t) { result.changed = true }
                else if searchesMusic, let id = covers.musicID(for: file) { ask[id] = t; return }
                p.done += 1
            }
            report(p)
        }
        guard searchesMusic else { return }
        covers.summarize()
        result.changed = true
        var given = 0, open = Set(ask.values.map(\.source))
        let answer = ask.isEmpty ? .complete : await Covers.askMusic(ask.keys.sorted(), cancelled: cancelled, waiting: wait, found: { id, picture in
            if let t = ask[id], set(picture, of: t) { given += 1 }
        }, done: { ids in
            for id in ids { if let t = ask[id] { open.remove(t.source) } }
            p.done += ids.count
            report(p)
        })
        Covers.log.info("Music app: \(String(describing: answer), privacy: .public), \(given) of \(ask.count) covers")
        // A refusal is final until there are new songs. After a failure the rest are asked about again next time.
        if answer == .refused { open = [] }
        storage.askedForCover = Set(bare.map(\.source)).subtracting(open)
        if answer == .cancelled { result.cancelled = true }
    }
    private func set(_ picture: Data, of t: Track) -> Bool {
        let key = Covers.key(picture)
        if !storage.hasCover(key) {
            guard let image = Self.decode(picture) else { return false }
            storage.addCover(key, Thumbnails.covers.map { Self.pixels(image, $0, fill: false) })
        }
        storage.setCover(key, of: t.id)
        return true
    }

    /// Adds one file, with details that its tags cannot give.
    public func add(_ file: URL, as media: Track.Media = .song, _ details: (inout Track) -> Void) async throws {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("iPodSim-add-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let found = Found(url: file, source: file.path)
        var s = media.isVideo ? try await Self.prepare(Self.inspect(found), scratch) : try await Self.prepare(found, scratch).get()
        s.track.media = media
        details(&s.track)
        try storage.add(s.track, from: s.file, cover: s.cover)
    }

    private static func identity(_ t: Track) -> String {
        [t.title, t.artist, t.album, "\(t.disc)", "\(t.number)", "\((t.milliseconds + 1000) / 2000)"].joined(separator: "|").lowercased()
    }

    struct Reason: LocalizedError { let text: String; var errorDescription: String? { text } }
    private struct Prepared: @unchecked Sendable { var track: Track; let file: URL, converted: Bool, cover: (key: String, pictures: [Data])? }

    private static func prepare(_ found: Found, _ scratch: URL) async -> Result<Prepared, Reason> {
        let file = found.url
        do {
            if file.pathExtension.lowercased() == "m4p" { throw Reason(text: "Protected by the store it came from") }
            if other.contains(file.pathExtension.lowercased()) { throw Reason(text: "This format is not supported") }
            let asset = AVURLAsset(url: file)
            guard let audio = try await asset.loadTracks(withMediaType: .audio).first else { throw Reason(text: "No audio in the file") }
            if try await asset.load(.hasProtectedContent) { throw Reason(text: "Protected by the store it came from") }
            guard let d = try await audio.load(.formatDescriptions).first, let format = CMAudioFormatDescriptionGetStreamBasicDescription(d)?.pointee else {
                throw Reason(text: "Unknown audio format")
            }
            guard await decodes(asset, audio) else { throw Reason(text: "The audio cannot be read. It may be protected or damaged") }

            var (t, picture) = try await tags(asset, file)
            var source = file
            let ext = file.pathExtension.lowercased()
            let playable = format.mSampleRate <= 48000 && format.mChannelsPerFrame <= 2
                && (format.mFormatID == kAudioFormatMPEG4AAC && ["m4a", "m4b", "m4v"].contains(ext) || format.mFormatID == kAudioFormatMPEGLayer3 && ext == "mp3"
                    || format.mFormatID == kAudioFormatAppleLossless && ext == "m4a" && format.mFormatFlags != kAppleLosslessFormatFlag_24BitSourceData)
            if !playable {
                source = scratch.appendingPathComponent(UUID().uuidString + ".m4a")
                guard let export = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else { throw Reason(text: "Cannot be converted") }
                do { try await export.export(to: source, as: .m4a) } catch { throw Reason(text: "Cannot be converted") }
            }
            if source.pathExtension.lowercased() != "mp3" { source = try indexFirst(source, scratch, original: file) }
            t.kind = source.pathExtension == "mp3" ? "MPEG audio file" : format.mFormatID == kAudioFormatAppleLossless && playable ? "Apple Lossless audio file" : "AAC audio file"
            t.bytes = (try source.resourceValues(forKeys: [.fileSizeKey])).fileSize ?? 0
            let seconds = try await asset.load(.duration).seconds
            t.milliseconds = Int(seconds * 1000)
            t.sampleRate = min(48000, Int(format.mSampleRate))
            t.bitrate = seconds > 0 ? Int((Double(t.bytes) * 8 / seconds / 1000).rounded()) : 0
            t.source = found.source
            return .success(Prepared(track: t, file: source, converted: !playable, cover: cover(picture)))
        } catch let r as Reason { return .failure(r) } catch { return .failure(Reason(text: error.localizedDescription)) }
    }

    private static func tags(_ asset: AVAsset, _ file: URL) async throws -> (Track, picture: Data?) {
        var t = Track(), picture: Data?
        t.title = file.deletingPathExtension().lastPathComponent
        for f in try await asset.load(.availableMetadataFormats) {
            for i in try await asset.loadMetadata(for: f) { try await tag(i, &t, &picture) }
        }
        return (t, picture)
    }
    private static func cover(_ picture: Data?) -> (String, [Data])? {
        guard let picture, let image = decode(picture) else { return nil }
        return (Covers.key(picture), Thumbnails.covers.map { pixels(image, $0, fill: false) })
    }
    /// Gives a copy with its index first if the file needs that. An earlier copy makes way for it.
    private static func indexFirst(_ source: URL, _ scratch: URL, original: URL) throws -> URL {
        let copy = scratch.appendingPathComponent(UUID().uuidString + "." + source.pathExtension)
        guard try MP4.indexFirst(source, to: copy) else { return source }
        if source != original { try? FileManager.default.removeItem(at: source) }
        return copy
    }

    private struct Movie: @unchecked Sendable {
        var track: Track
        let file: URL, asset: AVURLAsset, playable: Bool, picture: Data?
        /// The Mac's setting for iPods makes about 1.7 Mbit a second.
        var expectedBytes: Int { playable ? track.bytes : track.milliseconds * 212 }
    }

    /// Reads what a movie is, and whether the iPod plays it as it is.
    private static func inspect(_ found: Found) async throws -> Movie {
        let file = found.url, asset = AVURLAsset(url: file)
        let pictures: [AVAssetTrack], sounds: [AVAssetTrack]
        do {
            if try await asset.load(.hasProtectedContent) { throw Reason(text: "Protected by the store it came from") }
            pictures = try await asset.loadTracks(withMediaType: .video)
            sounds = try await asset.loadTracks(withMediaType: .audio)
        } catch let r as Reason { throw r } catch { throw Reason(text: "This format is not supported") }
        guard let video = pictures.first else { throw Reason(text: "No picture in the file") }
        guard await decodes(asset, video) else { throw Reason(text: "The picture cannot be read. It may be protected or damaged") }
        do {
            var (t, picture) = try await tags(asset, file)
            let sound = try await sounds.first?.load(.formatDescriptions).first.flatMap { CMAudioFormatDescriptionGetStreamBasicDescription($0)?.pointee }
            let (size, turn, rate, formats) = try await video.load(.naturalSize, .preferredTransform, .nominalFrameRate, .formatDescriptions)
            t.media = .video
            t.kind = "MPEG-4 video file"
            t.bytes = (try file.resourceValues(forKeys: [.fileSizeKey])).fileSize ?? 0
            t.milliseconds = Int(try await asset.load(.duration).seconds * 1000)
            t.sampleRate = min(48000, Int(sound?.mSampleRate ?? 44100))
            t.source = found.source
            // What Apple gave as the limits of an iPod with video: 640 x 480, 30 pictures a second, H.264 Baseline up to level 3 or MPEG-4, and AAC in stereo.
            let plain = formats.count == 1 && formats.first.map(isPlain) == true && size.width <= 640 && size.height <= 480 && rate < 30.5 && turn.isIdentity
            let heard = sounds.isEmpty || sounds.count == 1 && sound.map { $0.mFormatID == kAudioFormatMPEG4AAC && $0.mSampleRate <= 48000 && $0.mChannelsPerFrame <= 2 } == true
            let playable = ["m4v", "mp4"].contains(file.pathExtension.lowercased()) && pictures.count == 1 && plain && heard && t.bytes < 0xFFFF_0000
            return Movie(track: t, file: file, asset: asset, playable: playable, picture: picture)
        } catch { throw Reason(text: error.localizedDescription) }
    }
    private static func isPlain(_ d: CMFormatDescription) -> Bool {
        switch d.mediaSubType {
        case .mpeg4Video: return true
        case .h264:
            let atoms = CMFormatDescriptionGetExtension(d, extensionKey: kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms) as? [String: Any]
            guard let c = (atoms?["avcC"] as? Data).map([UInt8].init), c.count > 3 else { return false }
            return c[1] == 66 && c[3] <= 30 // the profile and the level
        default: return false
        }
    }

    /// Leaves a movie as it is if the iPod plays it, and otherwise converts it.
    private static func prepare(_ movie: Movie, _ scratch: URL, _ cancelled: @escaping @Sendable () -> Bool = { false },
                                _ converted: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> Prepared {
        var source = movie.file, t = movie.track
        if !movie.playable {
            source = scratch.appendingPathComponent(UUID().uuidString + ".m4v")
            guard let export = AVAssetExportSession(asset: movie.asset, presetName: AVAssetExportPresetAppleM4ViPod) else { throw Reason(text: "Cannot be converted") }
            nonisolated(unsafe) let session = export, to = source
            let work = Task { try await session.export(to: to, as: .m4v) }
            let progress = Task { for await s in session.states(updateInterval: 0.5) { if case .exporting(let p) = s { converted(p.fractionCompleted) } } }
            let stop = Task { while !Task.isCancelled { if cancelled() { work.cancel(); return }; try? await Task.sleep(for: .milliseconds(200)) } }
            defer { progress.cancel(); stop.cancel() }
            do { try await work.value } catch {
                try? FileManager.default.removeItem(at: source)
                if cancelled() { throw CancellationError() }
                throw Reason(text: "Cannot be converted")
            }
        }
        do {
            source = try indexFirst(source, scratch, original: movie.file)
            t.bytes = (try source.resourceValues(forKeys: [.fileSizeKey])).fileSize ?? 0
        } catch { throw Reason(text: error.localizedDescription) }
        guard t.bytes <= 0xFFFF_FFFF else { throw Reason(text: "Too large for the iPod") }
        t.bitrate = t.milliseconds > 0 ? t.bytes * 8 / t.milliseconds : 0
        return Prepared(track: t, file: source, converted: !movie.playable, cover: cover(movie.picture))
    }

    /// Decodes the first few seconds, which fails for protected or broken files.
    /// The reader blocks its thread and needs others to finish, so it stays off Swift's shared threads.
    private static func decodes(_ asset: AVAsset, _ track: AVAssetTrack) async -> Bool {
        nonisolated(unsafe) let a = asset, t = track
        return await withCheckedContinuation { c in reading.async { c.resume(returning: decodesNow(a, t)) } }
    }
    private static let reading = DispatchQueue(label: "Reading audio", attributes: .concurrent)

    private static func decodesNow(_ asset: AVAsset, _ track: AVAssetTrack) -> Bool {
        guard let reader = try? AVAssetReader(asset: asset) else { return false }
        reader.timeRange = CMTimeRange(start: .zero, duration: CMTime(seconds: 5, preferredTimescale: 600))
        let settings: [String: Any] = track.mediaType == .video ? [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange] : [AVFormatIDKey: kAudioFormatLinearPCM]
        let out = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        guard reader.canAdd(out) else { return false }
        reader.add(out)
        guard reader.startReading() else { return false }
        var samples = 0
        while let b = out.copyNextSampleBuffer() { samples += CMSampleBufferGetNumSamples(b) }
        return reader.status == .completed && samples > 0
    }

    private static func tag(_ i: AVMetadataItem, _ t: inout Track, _ picture: inout Data?) async throws {
        guard let id = i.identifier else { return }
        func string() async throws -> String? { try await i.load(.stringValue)?.trimmingCharacters(in: .whitespacesAndNewlines) }
        func pair() async throws -> (Int, Int) {
            if let s = try await i.load(.stringValue), s.contains("/") || Int(s) != nil {
                let n = s.split(separator: "/").map { Int($0) ?? 0 }
                return (n.first ?? 0, n.count > 1 ? n[1] : 0)
            }
            guard let d = try await i.load(.dataValue).map([UInt8].init), d.count >= 6 else { return (0, 0) }
            return (Int(d[2]) << 8 | Int(d[3]), Int(d[4]) << 8 | Int(d[5]))
        }
        switch id {
        case .commonIdentifierTitle, .iTunesMetadataSongName, .id3MetadataTitleDescription: if let s = try await string(), !s.isEmpty { t.title = s }
        case .commonIdentifierArtist, .iTunesMetadataArtist, .id3MetadataLeadPerformer: t.artist = try await string() ?? t.artist
        case .commonIdentifierAlbumName, .iTunesMetadataAlbum, .id3MetadataAlbumTitle: t.album = try await string() ?? t.album
        case .iTunesMetadataAlbumArtist, .id3MetadataBand: t.albumArtist = try await string() ?? ""
        case .iTunesMetadataComposer, .id3MetadataComposer: t.composer = try await string() ?? ""
        case .iTunesMetadataUserGenre, .id3MetadataContentType: t.genre = try await string() ?? ""
        case .iTunesMetadataReleaseDate, .id3MetadataRecordingTime, .id3MetadataYear: t.year = Int((try await string() ?? "").prefix(4)) ?? t.year
        case .iTunesMetadataTrackNumber, .id3MetadataTrackNumber: (t.number, t.numbers) = try await pair()
        case .iTunesMetadataDiscNumber, .id3MetadataPartOfASet: (t.disc, t.discs) = try await pair()
        case .iTunesMetadataDiscCompilation: t.compilation = try await i.load(.numberValue)?.boolValue ?? false
        case .iTunesMetadataLyrics, .id3MetadataUnsynchronizedLyric: t.hasLyrics = try await string()?.isEmpty == false
        case .commonIdentifierArtwork, .iTunesMetadataCoverArt, .id3MetadataAttachedPicture: if picture == nil { picture = try await i.load(.dataValue) }
        default: break
        }
    }

    public static func decode(_ d: Data) -> CGImage? {
        CGImageSourceCreateWithData(d as CFData, nil).flatMap(decode)
    }
    private static func decode(_ s: CGImageSource) -> CGImage? {
        CGImageSourceCreateThumbnailAtIndex(s, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                                          kCGImageSourceThumbnailMaxPixelSize: 1440] as CFDictionary)
    }

    /// Scales a picture into one of the iPod's formats.
    public static func pixels(_ image: CGImage, _ f: Thumbnails.Format, fill: Bool) -> Data {
        var raw = [UInt8](repeating: 0, count: f.width * f.height * 4)
        let c = CGContext(data: &raw, width: f.width, height: f.height, bitsPerComponent: 8, bytesPerRow: f.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        c.interpolationQuality = .high
        let sx = Double(f.width) / Double(image.width), sy = Double(f.height) / Double(image.height), k = fill ? max(sx, sy) : min(sx, sy)
        let w = Double(image.width) * k, h = Double(image.height) * k
        c.draw(image, in: CGRect(x: (Double(f.width) - w) / 2, y: (Double(f.height) - h) / 2, width: w, height: h))
        var out = Data(capacity: f.bytes)
        if !f.interlaced {
            for i in 0..<f.width * f.height {
                let v = UInt16(raw[i * 4] >> 3) << 11 | UInt16(raw[i * 4 + 1] >> 2) << 5 | UInt16(raw[i * 4 + 2] >> 3)
                out.append(UInt8(truncatingIfNeeded: v)); out.append(UInt8(v >> 8))
            }
            return out
        }
        for field in 0..<2 {
            for y in stride(from: field, to: f.height, by: 2) {
                for x in stride(from: 0, to: f.width, by: 2) {
                    let p = (y * f.width + x) * 4
                    func luma(_ p: Int) -> Double { 16 + (65.7 * Double(raw[p]) + 129.1 * Double(raw[p + 1]) + 25.1 * Double(raw[p + 2])) / 256 }
                    let r = Double(raw[p]), g = Double(raw[p + 1]), b = Double(raw[p + 2])
                    let u = 128 + (-37.9 * r - 74.5 * g + 112.4 * b) / 256, v = 128 + (112.4 * r - 94.2 * g - 18.3 * b) / 256
                    for z in [u, luma(p), v, luma(p + 4)] { out.append(UInt8(max(0, min(255, z)))) }
                }
            }
        }
        return out
    }
}
