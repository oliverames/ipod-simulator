import Foundation
import IPodCore

/// Photos from one folder on the Mac, each named by its original's path, size and date.
public struct PhotoAlbum: Codable, Equatable, Sendable {
    public var name: String, photos: [String]
    public init(name: String, photos: [String]) { self.name = name; self.photos = photos }
}

/// The music, pictures and notes on one iPod disk.
public final class IPodStorage {
    private struct Contents: Codable {
        var name = "iPod", tracks: [Track] = [], playlists: [Playlist] = [], covers: [String: Int] = [:], next = 1
        var askedForCover: Set<String>? // absent on iPods made before this was kept
    }
    public let volume: FATVolume
    private var contents = Contents()
    private var newCovers: [[Data]] = []
    private static let control = "iPod_Control/iTunes", index = control + "/iPodSim.json"

    public var tracks: [Track] { contents.tracks }
    public var playlists: [Playlist] { get { contents.playlists } set { contents.playlists = newValue } }
    public var name: String { get { contents.name } set { contents.name = newValue } }

    public init(_ disk: BlockStorage) throws {
        volume = try FATVolume(disk)
        if let d = try? volume.read(Self.index) { contents = try JSONDecoder().decode(Contents.self, from: d) }
        merge()
    }

    /// Adds a song. `covers` holds its picture in each cover format, or nothing.
    public func add(_ track: Track, from file: URL, cover: (key: String, pictures: [Data])?) throws {
        var t = track
        t.id = contents.next
        t.key = UInt64.random(in: 1...UInt64.max)
        t.file = String(format: "iPod_Control/Music/F%02d/S%03d.%@", t.id % 50, t.id / 50, file.pathExtension.lowercased())
        try volume.copy(from: file, to: t.file)
        if let cover, !cover.pictures.isEmpty {
            if !hasCover(cover.key) { addCover(cover.key, cover.pictures) }
            t.artwork = contents.covers[cover.key]
        }
        contents.next += 1
        contents.tracks.append(t)
    }

    /// The songs whose cover the Music app was asked for.
    public var askedForCover: Set<String> { get { contents.askedForCover ?? [] } set { contents.askedForCover = newValue } }
    public func hasCover(_ key: String) -> Bool { contents.covers[key] != nil }
    /// Takes a picture in each cover format.
    public func addCover(_ key: String, _ pictures: [Data]) {
        contents.covers[key] = contents.covers.count
        newCovers.append(pictures)
    }
    public func setCover(_ key: String, of id: Int) {
        guard let i = contents.tracks.firstIndex(where: { $0.id == id }) else { return }
        contents.tracks[i].artwork = contents.covers[key]
    }

    /// What a folder sync has to take off: songs or movies whose original is gone. The other kinds stay, and so do movies that were added one by one.
    public func outdated(_ media: Track.Media, keeping wanted: Set<String>) -> Set<Int> {
        Set(tracks.filter { $0.media == media && !wanted.contains($0.source) && (media == .song || $0.isFromFolder) }.map(\.id))
    }

    public func remove(_ ids: Set<Int>) throws {
        for t in contents.tracks where ids.contains(t.id) { try volume.remove(t.file) }
        contents.tracks.removeAll { ids.contains($0.id) }
        for i in contents.playlists.indices { contents.playlists[i].tracks.removeAll { ids.contains($0) } }
    }

    public func removeAll() throws {
        try volume.remove("iPod_Control/Music")
        try volume.remove("iPod_Control/Artwork")
        contents.tracks = []; contents.playlists = []; contents.covers = [:]; newCovers = []
    }

    /// Writes the databases. The iPod sees nothing new before this.
    public func save() throws {
        if !newCovers.isEmpty {
            for (i, f) in Thumbnails.covers.enumerated() {
                let path = "iPod_Control/Artwork/F\(f.id)_1.ithmb"
                var d = (try? volume.read(path)) ?? Data()
                for c in newCovers { d.append(c[i]) }
                try volume.write(path, d)
            }
            newCovers = []
        }
        let images = contents.tracks.compactMap { t in t.artwork.map { Thumbnails.Image(id: 100 + t.id, key: t.key, position: $0, date: t.added) } }
        try volume.write("iPod_Control/Artwork/ArtworkDB", Thumbnails.encode(images, Thumbnails.covers))
        try volume.write(Self.control + "/iTunesDB", MusicDatabase.encode(name: contents.name, tracks: contents.tracks, playlists: contents.playlists))
        for stale in ["Play Counts", "OTGPlaylistInfo"] + (1...20).map({ "OTGPlaylistInfo_\($0)" }) { try volume.remove(Self.control + "/" + stale) }
        try volume.write(Self.index, JSONEncoder().encode(contents))
        volume.flush()
    }

    public static let games = "iPod_Control/games_RO"

    /// Copies a game just as it is. Nothing about its licence is changed.
    public func add(_ game: Game) throws {
        try volume.remove(Self.games + "/" + game.id)
        for f in game.files { try volume.copy(from: f.url, to: Self.games + "/" + game.id + "/" + f.path) }
        volume.flush()
    }

    public func gamesOnIPod() -> [String] { ((try? volume.list(Self.games)) ?? []).filter(\.isDirectory).map(\.name) }
    /// What a folder sync has to take off: games that are no longer in the folders. `kept` are the ones from setup, which has no folder to compare with.
    public func outdatedGames(wanted: Set<String>, kept: Set<String>) -> Set<String> { Set(gamesOnIPod()).subtracting(wanted).subtracting(kept) }
    public func removeGame(_ id: String) throws { try volume.remove(Self.games + "/" + id); volume.flush() }

    private static let photoIndex = control + "/iPodSimPhotos.json"

    /// The albums that `setPhotos` last wrote.
    public var photoAlbums: [PhotoAlbum] { (try? volume.read(Self.photoIndex)).flatMap { try? JSONDecoder().decode([PhotoAlbum].self, from: $0) } ?? [] }

    /// Replaces the photo library. There is one file for each of `Thumbnails.photos`, which holds that size of every photo, album after album.
    public func setPhotos(_ albums: [PhotoAlbum], pictures: [URL]) throws {
        // The index goes first and comes back last, so an interrupted change is done again.
        try volume.remove(Self.photoIndex)
        try volume.remove("Photos")
        let count = albums.reduce(0) { $0 + $1.photos.count }
        if count > 0 {
            let images = (0..<count).map { Thumbnails.Image(id: 100 + $0, key: UInt64(100 + $0), position: $0, date: Date()) }
            var lists = [Thumbnails.Album(name: "Photo Library", images: images.map(\.id))], next = 100
            for a in albums { lists.append(.init(name: a.name, images: Array(next..<next + a.photos.count))); next += a.photos.count }
            for (f, file) in zip(Thumbnails.photos, pictures) { try volume.copy(from: file, to: "Photos/Thumbs/F\(f.id)_1.ithmb") }
            try volume.write("Photos/Photo Database", Thumbnails.encode(images, Thumbnails.photos, albums: lists, folder: ":Thumbs"))
            try volume.write(Self.photoIndex, JSONEncoder().encode(albums))
        }
        volume.flush()
    }

    /// Takes in what the iPod recorded by itself: plays, ratings and On-The-Go lists.
    private func merge() {
        func words(_ name: String) -> [Int]? {
            guard let d = try? volume.read(Self.control + "/" + name), d.count >= 16 else { return nil }
            let b = [UInt8](d)
            return stride(from: 0, to: b.count - 3, by: 4).map { i in (0..<4).reduce(0) { $0 | Int(b[i + $1]) << ($1 * 8) } }
        }
        if let w = words("Play Counts"), w[2] >= 16, w[3] == contents.tracks.count {
            for i in 0..<w[3] {
                let p = (w[1] + i * w[2]) / 4
                guard p + 3 < w.count else { break }
                contents.tracks[i].plays += w[p]
                if w[p + 1] > 0 { contents.tracks[i].lastPlayed = w[p + 1] }
                contents.tracks[i].rating = w[p + 3] & 0xFF
            }
        }
        for n in ["OTGPlaylistInfo"] + (1...20).map({ "OTGPlaylistInfo_\($0)" }) {
            guard let w = words(n), w[2] == 4 else { continue }
            let list = w.dropFirst(w[1] / 4).prefix(w[3]).compactMap { contents.tracks.indices.contains($0) ? contents.tracks[$0].id : nil }
            if !list.isEmpty { contents.playlists.append(Playlist(name: "On-The-Go \(contents.playlists.filter { $0.name.hasPrefix("On-The-Go") }.count + 1)", tracks: list)) }
        }
    }
}
