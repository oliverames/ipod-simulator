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
        public enum Phase: Sendable { case looking, music, covers, games, finishing }
        /// What holds the work up: an answer to the Mac's question, or something that is slow to open.
        public enum Wait: Sendable { case permission, musicLibrary, musicApp }
        public var phase = Phase.looking, done = 0, total = 0, current = "", freeBytes = 0, wait: Wait?
        public init(phase: Phase = .looking, done: Int = 0, total: Int = 0, current: String = "", freeBytes: Int = 0) {
            self.phase = phase; self.done = done; self.total = total; self.current = current; self.freeBytes = freeBytes
        }
    }
    public struct Skipped: Codable, Equatable, Hashable, Sendable {
        public let path: String, reason: String
        /// The file as it was, so that it is not checked again until it changes.
        public var source = ""
        public var name: String { (path as NSString).lastPathComponent }
    }
    public struct Outcome: Sendable {
        /// False when the iPod already matched, in which case nothing was written.
        public var changed = false
        public var songs = 0, added = 0, removed = 0, converted = 0, games: [Game] = [], freeBytes = 0, totalBytes = 0, skipped: [Skipped] = [], cancelled = false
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

    private struct Found: Sendable { let url: URL, source: String }

    /// A file counts as the same one while its place, size and date stay the same.
    private static func look(_ folder: URL, each: () -> Void) -> [Found] {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
        let walk = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles, .skipsPackageDescendants])
        var out: [Found] = []
        while let f = walk?.nextObject() as? URL {
            each()
            guard playable.union(other).contains(f.pathExtension.lowercased()), let v = try? f.resourceValues(forKeys: keys) else { continue }
            out.append(Found(url: f, source: "\(f.path)|\(v.fileSize ?? 0)|\(Int(v.contentModificationDate?.timeIntervalSince1970 ?? 0))"))
        }
        return out.sorted { $0.url.path.localizedStandardCompare($1.url.path) == .orderedAscending }
    }

    private final class Look: @unchecked Sendable {
        let lock = NSLock()
        var seen = 0, result: Result<[Found], Error>?
    }

    /// Opens a folder, and goes through its music if asked to. The Mac holds this up until someone answers its question,
    /// so it has its own thread and Stop still works. Returns nil if the person stopped waiting.
    /// `waiting` hears ten times a second whether anything new was seen.
    private static func open(_ folder: URL, forMusic: Bool, cancelled: () -> Bool, waiting: (Bool) -> Void) async throws -> [Found]? {
        let l = Look()
        Thread.detachNewThread {
            // A missing folder must not read as an empty one, which would clear the iPod.
            let isReadable = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) != nil
            let found = isReadable && forMusic ? look(folder) { l.lock.withLock { l.seen += 1 } } : []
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

    /// How many audio files a folder holds, and their size.
    public static func count(_ folder: URL) -> (files: Int, bytes: Int) {
        let walk = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.fileSizeKey], options: [.skipsHiddenFiles, .skipsPackageDescendants])
        var n = 0, bytes = 0
        while let f = walk?.nextObject() as? URL {
            guard playable.union(other).contains(f.pathExtension.lowercased()) else { continue }
            n += 1; bytes += (try? f.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        }
        return (n, bytes)
    }

    /// `music` or `games` left out means that part stays as it is.
    public func run(music: [URL]?, games: [URL]?, skipped known: [Skipped] = [], limit: Int? = nil, cancelled: @escaping @Sendable () -> Bool = { false },
                    report: @escaping @Sendable (Progress) -> Void) async throws -> Outcome {
        var result = Outcome(), p = Progress(freeBytes: storage.volume.freeBytes)
        report(p)
        func stopped() -> Outcome {
            result.cancelled = true
            result.skipped = known
            result.songs = storage.tracks.count
            result.freeBytes = storage.volume.freeBytes
            result.totalBytes = storage.volume.totalBytes
            return result
        }
        func wait(_ isWaiting: Bool) {
            let w: Progress.Wait? = isWaiting ? .permission : nil
            if p.wait != w { p.wait = w; report(p) }
        }
        var found: [Found] = []
        for f in music ?? [] {
            guard let some = try await Self.open(f, forMusic: true, cancelled: cancelled, waiting: wait) else { return stopped() }
            found += some
        }
        if let limit { found = Array(found.prefix(limit)) }
        for g in games ?? [] {
            guard try await Self.open(g, forMusic: false, cancelled: cancelled, waiting: wait) != nil else { return stopped() }
        }
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("iPodSim-sync-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: scratch) }

        if let music {
            let wanted = Set(found.map(\.source))
            let gone = Set(storage.tracks.filter { !wanted.contains($0.source) }.map(\.id))
            try storage.remove(gone)
            result.removed = gone.count
            let have = Set(storage.tracks.map(\.source))
            var songs = Set(storage.tracks.map(Self.identity))
            let rejected = Dictionary(known.filter { !$0.source.isEmpty }.map { ($0.source, $0) }, uniquingKeysWith: { a, _ in a })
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
                        result.skipped.append(Skipped(path: f.url.path, reason: why, source: remember ? f.source : ""))
                    }
                    switch r {
                    case .failure(let why): skip(why.text, remember: true)
                    case .success(let s):
                        defer { if s.file != f.url { try? FileManager.default.removeItem(at: s.file) } }
                        // Leave room for the databases and what the iPod writes itself.
                        if songs.contains(Self.identity(s.track)) { skip("The same song is already on the iPod") }
                        else if storage.volume.freeBytes < s.track.bytes + min(200_000_000, storage.volume.totalBytes / 50) { skip("The iPod is full") }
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
            if found.isEmpty, let first = music.first { result.skipped.append(Skipped(path: first.path, reason: "No music in this folder")) }
        }

        if let games, !result.cancelled {
            let found = games.flatMap(Game.find), have = Set(storage.gamesOnIPod()), usable = found.filter(\.runsOnVideo)
            p = Progress(phase: .games, total: found.count, freeBytes: storage.volume.freeBytes)
            for id in have.subtracting(usable.map(\.id)) { try storage.removeGame(id); result.changed = true }
            for g in found {
                if cancelled() { result.cancelled = true; break }
                p.current = g.name
                report(p)
                func skip(_ why: String) { result.skipped.append(Skipped(path: g.folder!.path, reason: why)) }
                if !g.runsOnVideo { skip("Not made for this iPod") }
                else if have.contains(g.id) { result.games.append(g) }
                else if storage.volume.freeBytes < g.bytes + 50_000_000 { skip("The iPod is full") }
                else { try storage.add(g); result.games.append(g); result.changed = true }
                p.done += 1
                p.freeBytes = storage.volume.freeBytes
                report(p)
            }
        }
        result.changed = result.changed || result.added + result.removed > 0
        p.phase = .finishing
        report(p)
        if result.changed { try storage.save() }
        result.songs = storage.tracks.count
        result.freeBytes = storage.volume.freeBytes
        result.totalBytes = storage.volume.totalBytes
        return result
    }

    /// Looks for the covers of songs that have none. Images beside the songs are looked for on every sync. The Music library and app are slow to open,
    /// so they are asked only when there is a song they were not asked about before, and then about all of them.
    private func findCovers(_ p: inout Progress, _ result: inout Outcome, _ cancelled: () -> Bool, _ report: (Progress) -> Void) async throws {
        let bare = storage.tracks.filter { $0.artwork == nil }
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
    public func add(_ file: URL, _ details: (inout Track) -> Void) async throws {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("iPodSim-add-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: scratch) }
        var s = try await Self.prepare(Found(url: file, source: file.path), scratch).get()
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

            var t = Track()
            t.title = file.deletingPathExtension().lastPathComponent
            var picture: Data?
            for f in try await asset.load(.availableMetadataFormats) {
                for i in try await asset.loadMetadata(for: f) { try await tag(i, &t, &picture) }
            }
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
            if source.pathExtension.lowercased() != "mp3", let better = MP4.indexFirst(try Data(contentsOf: source, options: .mappedIfSafe)) {
                let copy = scratch.appendingPathComponent(UUID().uuidString + "." + source.pathExtension)
                try better.write(to: copy)
                if source != file { try? FileManager.default.removeItem(at: source) }
                source = copy
            }
            t.kind = source.pathExtension == "mp3" ? "MPEG audio file" : format.mFormatID == kAudioFormatAppleLossless && playable ? "Apple Lossless audio file" : "AAC audio file"
            t.bytes = (try source.resourceValues(forKeys: [.fileSizeKey])).fileSize ?? 0
            let seconds = try await asset.load(.duration).seconds
            t.milliseconds = Int(seconds * 1000)
            t.sampleRate = min(48000, Int(format.mSampleRate))
            t.bitrate = seconds > 0 ? Int((Double(t.bytes) * 8 / seconds / 1000).rounded()) : 0
            t.source = found.source
            var cover: (String, [Data])?
            if let picture, let image = decode(picture) { cover = (Covers.key(picture), Thumbnails.covers.map { pixels(image, $0, fill: false) }) }
            return .success(Prepared(track: t, file: source, converted: !playable, cover: cover))
        } catch let r as Reason { return .failure(r) } catch { return .failure(Reason(text: error.localizedDescription)) }
    }

    /// Decodes the first few seconds, which fails for protected or broken audio.
    /// The reader blocks its thread and needs others to finish, so it stays off Swift's shared threads.
    private static func decodes(_ asset: AVAsset, _ track: AVAssetTrack) async -> Bool {
        nonisolated(unsafe) let a = asset, t = track
        return await withCheckedContinuation { c in reading.async { c.resume(returning: decodesNow(a, t)) } }
    }
    private static let reading = DispatchQueue(label: "Reading audio", attributes: .concurrent)

    private static func decodesNow(_ asset: AVAsset, _ track: AVAssetTrack) -> Bool {
        guard let reader = try? AVAssetReader(asset: asset) else { return false }
        reader.timeRange = CMTimeRange(start: .zero, duration: CMTime(seconds: 5, preferredTimescale: 600))
        let out = AVAssetReaderTrackOutput(track: track, outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM])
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
        guard let s = CGImageSourceCreateWithData(d as CFData, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(s, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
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
