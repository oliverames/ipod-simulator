import Foundation

public struct Track: Codable, Equatable {
    public enum Media: Int, Codable { case song = 1, video = 2, podcast = 4, audiobook = 8, musicVideo = 32, show = 64
        public var isVideo: Bool { [.video, .musicVideo, .show].contains(self) }
    }
    public var id = 0
    public var key: UInt64 = 0
    public var title = "", artist = "", album = "", albumArtist = "", genre = "", composer = ""
    public var kind = "AAC audio file", file = "" // file is a path on the iPod, such as iPod_Control/Music/F00/ABCD.m4a
    public var milliseconds = 0, bytes = 0, bitrate = 0, sampleRate = 44100
    public var number = 0, numbers = 0, disc = 0, discs = 0, year = 0
    public var compilation = false, hasLyrics = false
    public var rating = 0, plays = 0, lastPlayed = 0
    public var media = Media.song
    public var show: String?, summary: String?, season: Int?, episode: Int? // podcasts and television
    public var added = Date()
    public var artwork: Int? // position of its picture in the thumbnail files
    public var source = "" // the original's path, size and date from a folder sync, or only its path when added by itself
    public init() {}

    /// Whether a folder sync brought it, rather than someone adding the one file.
    public var isFromFolder: Bool {
        let parts = source.split(separator: "|", omittingEmptySubsequences: false)
        return parts.count > 2 && parts.suffix(2).allSatisfy { Int($0) != nil }
    }
}

public struct Playlist: Codable, Equatable {
    public var name: String, tracks: [Int]
    public init(name: String, tracks: [Int]) { self.name = name; self.tracks = tracks }
}

/// Writes iTunesDB, the index that the iPod lists its music from.
enum MusicDatabase {
    static func encode(name: String, tracks: [Track], playlists: [Playlist]) -> Data {
        var db = Record("mhbd", header: 104)
        db.put(12, 1); db.put(16, 0x13); db.put(20, 3); db.put(24, UInt64(0x6950_6F64_5369_6D31)); db.put(32, 2, 2)

        var list = Record("mhlt", header: 92)
        list.put(8, tracks.count)
        for t in tracks { list.append(track(t)) }
        db.append(section(1, list))
        for type in [3, 2] { // the same playlists, once in the podcast-aware form
            var list = Record("mhlp", header: 92)
            let podcasts = tracks.filter { $0.media == .podcast }
            list.put(8, playlists.count + (podcasts.isEmpty ? 1 : 2))
            list.append(playlist(Playlist(name: name, tracks: tracks.map(\.id)), master: tracks, 1))
            for (i, p) in playlists.enumerated() { list.append(playlist(p, master: nil, i + 2)) }
            if !podcasts.isEmpty { list.append(podcastList(podcasts, grouped: type == 3, playlists.count + 2)) }
            db.append(section(type, list))
        }
        return Data(db.closed())
    }

    private static func section(_ type: Int, _ body: Record) -> [UInt8] {
        var s = Record("mhsd", header: 96)
        s.put(12, type)
        s.append(body.bytes)
        return s.closed()
    }

    private static func text(_ type: Int, _ s: String) -> [UInt8]? {
        guard !s.isEmpty else { return nil }
        let units = Array(s.utf16)
        var r = Record("mhod", header: 24)
        r.put(12, type)
        for v in [1, units.count * 2, 1, 0] { r.append(number: v) }
        for u in units { r.append(number: Int(u), 2) }
        return r.closed()
    }

    private static func track(_ t: Track) -> [UInt8] {
        let strings = [text(1, t.title), text(2, ":" + t.file.replacingOccurrences(of: "/", with: ":")), text(3, t.album), text(4, t.artist),
                       text(5, t.genre), text(6, t.kind), text(12, t.composer), text(22, t.albumArtist),
                       text(14, t.summary ?? ""), text(19, t.media == .show ? t.show ?? "" : "")].compactMap { $0 }
        let ext = (t.file.split(separator: ".").last.map(String.init) ?? "").uppercased()
        let mp3 = ext == "MP3"
        var r = Record("mhit", header: 328)
        r.put(12, strings.count); r.put(16, t.id); r.put(20, 1)
        for (i, c) in (ext + "    ").utf8.prefix(4).enumerated() { r.put(27 - i, Int(c), 1) }
        r.put(29, mp3 ? 1 : 0, 1); r.put(30, t.compilation ? 1 : 0, 1); r.put(31, t.rating, 1)
        r.put(32, macTime(t.added)); r.put(36, t.bytes); r.put(40, t.milliseconds)
        r.put(44, t.number); r.put(48, t.numbers); r.put(52, t.year); r.put(56, t.bitrate); r.put(60, t.sampleRate << 16)
        r.put(80, t.plays); r.put(88, t.lastPlayed); r.put(92, t.disc); r.put(96, t.discs)
        r.put(104, macTime(t.added)); r.put(112, t.key)
        r.put(124, t.artwork == nil ? 0 : 1, 2); r.put(126, 0xFFFF, 2); r.put(128, t.artwork == nil ? 0 : Thumbnails.bytesPerPicture)
        r.put(136, Int(Float(t.sampleRate).bitPattern)); r.put(144, mp3 ? 0x0C : 0x33, 2)
        r.put(164, t.artwork == nil ? 2 : 1, 1)
        let long = t.media == .podcast || t.media == .audiobook
        r.put(165, long ? 1 : 0, 1); r.put(166, long ? 1 : 0, 1); r.put(167, t.media == .podcast ? 1 : 0, 1)
        r.put(168, t.key); r.put(176, t.hasLyrics ? 1 : 0, 1)
        r.put(177, t.media.isVideo ? 1 : 0, 1); r.put(178, t.plays == 0 && t.media == .podcast ? 2 : 1, 1)
        r.put(208, t.media.rawValue); r.put(212, t.season ?? 0); r.put(216, t.episode ?? 0)
        for s in strings { r.append(s) }
        return r.closed()
    }

    private static func playlist(_ p: Playlist, master: [Track]?, _ id: Int) -> [UInt8] {
        var children = [text(1, p.name.isEmpty ? "iPod" : p.name)!, layout(p.tracks.count)]
        if let master { children += indexes(master) }
        var r = Record("mhyp", header: 108)
        r.put(12, children.count); r.put(16, p.tracks.count); r.put(20, master == nil ? 0 : 1)
        r.put(24, macTime(Date())); r.put(28, UInt64(id)); r.put(40, 1, 2); r.put(44, 1)
        for c in children { r.append(c) }
        for (i, t) in p.tracks.enumerated() {
            var item = Record("mhip", header: 76)
            item.put(12, 1); item.put(24, t); item.put(28, macTime(Date()))
            var order = Record("mhod", header: 24)
            order.put(12, 100)
            for v in [i + 1, 0, 0, 0, 0] { order.append(number: v) }
            item.append(order.closed())
            r.append(item.closed())
        }
        return r.closed()
    }

    /// The Podcasts menu reads its own list, with one heading for each show.
    private static func podcastList(_ tracks: [Track], grouped: Bool, _ id: Int) -> [UInt8] {
        var items: [[UInt8]] = [], next = 1
        func item(_ track: Int, group: Bool, _ own: Int, _ parent: Int, _ child: [UInt8]) {
            var r = Record("mhip", header: 76)
            r.put(12, 1); r.put(16, group ? 256 : 0); r.put(20, own); r.put(24, track); r.put(28, macTime(Date())); r.put(32, parent)
            r.append(child)
            items.append(r.closed())
        }
        func order(_ n: Int) -> [UInt8] {
            var r = Record("mhod", header: 24)
            r.put(12, 100)
            for v in [n, 0, 0, 0, 0] { r.append(number: v) }
            return r.closed()
        }
        for (show, list) in Dictionary(grouping: tracks, by: \.album).sorted(by: { sortKey($0.key) < sortKey($1.key) }) {
            let group = next
            if grouped { item(0, group: true, group, 0, text(1, show)!); next += 1 }
            for t in list { item(t.id, group: false, next, grouped ? group : 0, order(next)); next += 1 }
        }
        var r = Record("mhyp", header: 108)
        r.put(12, 2); r.put(16, items.count); r.put(24, macTime(Date())); r.put(28, UInt64(id)); r.put(40, 1, 2); r.put(42, 1, 2); r.put(44, 24)
        r.append(text(1, "Podcasts")!); r.append(layout(items.count))
        for i in items { r.append(i) }
        return r.closed()
    }

    /// Column settings that iTunes keeps with a playlist. The iPod only expects the record to be there.
    private static func layout(_ count: Int) -> [UInt8] {
        var r = Record("mhod", header: 24)
        r.put(12, 100)
        r.append([UInt8](repeating: 0, count: 624))
        r.put(48, 0x010084); r.put(52, 5); r.put(56, 9)
        return r.closed()
    }

    /// Ready-made sort orders, so that the iPod does not have to sort a large library itself.
    private static func indexes(_ tracks: [Track]) -> [[UInt8]] {
        let keys = tracks.map { t in (title: sortKey(t.title), album: sortKey(t.album), artist: sortKey(t.artist), genre: sortKey(t.genre),
                                      composer: sortKey(t.composer), place: String(format: "%05d%05d", t.disc, t.number)) }
        let orders: [(Int, [[String]])] = [
            (3, keys.map { [$0.title] }), (4, keys.map { [$0.album, $0.place, $0.title] }),
            (5, keys.map { [$0.artist, $0.album, $0.place, $0.title] }), (7, keys.map { [$0.genre, $0.artist, $0.album, $0.place, $0.title] }),
            (0x12, keys.map { [$0.composer, $0.title] }),
        ]
        return orders.map { type, k in
            var r = Record("mhod", header: 24)
            r.put(12, 52)
            r.append(number: type); r.append(number: k.count)
            r.append([UInt8](repeating: 0, count: 40))
            for i in k.indices.sorted(by: { k[$0] == k[$1] ? $0 < $1 : k[$0].lexicographicallyPrecedes(k[$1]) }) { r.append(number: i) }
            return r.closed()
        }
    }

    /// Ignores case, accents and a leading article, and puts anything that is not a letter last.
    static func sortKey(_ s: String) -> String {
        var k = s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US")).lowercased()
        for a in ["the ", "an ", "a "] where k.hasPrefix(a) && k.count > a.count { k.removeFirst(a.count); break }
        return (k.first?.isLetter == true ? "0" : "1") + k
    }
}
