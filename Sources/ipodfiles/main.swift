import Foundation
import IPodCore
import IPodImport
import IPodLibrary

setvbuf(stdout, nil, _IOLBF, 0)
let usage = """
usage:
  ipodfiles sync <disk image> [--music <folder>]... [--movies <folder>]... [--photos <folder>]...
                               [--games <folder>]... [--limit N]
  ipodfiles add <disk image> <file> [field=value]...  add one file; fields are kind (song, podcast, audiobook, movie,
                                                      musicvideo, show), title, artist, album, genre, show, season,
                                                      episode, summary, rating and lyrics
  ipodfiles playlist <disk image> <name> <title>...   make a playlist
  ipodfiles photos <disk image> <folder>...           replace the photos, one album per folder
  ipodfiles list <disk image> [path]                  show files on the iPod
  ipodfiles get <disk image> <path> <file>            copy a file off the iPod
  ipodfiles put <disk image> <file> <path>            copy a file onto the iPod
  ipodfiles remove <disk image> <path>                delete a file or folder
Use these only while the iPod is off.

  ipodfiles connected                                 show the real iPods connected to this Mac
  ipodfiles addgames <volume> <games folder>...       add games to a real iPod, and a keybag if a folder has IC-Info.sidb
                                                      and the iPod has none
"""
func die(_ s: String) -> Never { FileHandle.standardError.write(Data((s + "\n").utf8)); exit(1) }
let a = Array(CommandLine.arguments.dropFirst())
if a == ["connected"] {
    for p in ConnectedIPod.connected() {
        print("\(p.volume.path)\t\(p.model?.rawValue ?? "5G or 5.5G"), software \(p.software ?? "unknown"), \(p.gameIDs.count) games, \(p.hasKeybag ? "keybag" : "no keybag"), \(p.freeBytes / 1_000_000) MB free\(p.isReadOnly ? ", read only" : "")")
    }
    exit(0)
}
guard a.count >= 2 else { die(usage) }
if a[0] == "addgames", a.count > 2 {
    guard var p = ConnectedIPod.connected().first(where: { $0.volume.path == a[1] }) else { die("No iPod with video is connected at \(a[1]).") }
    let o = p.add(a.dropFirst(2).flatMap { Game.find(in: URL(fileURLWithPath: $0)) }.filter(\.runsOnVideo).map { GameOffer($0) },
                  keybag: a.dropFirst(2).lazy.compactMap { try? Data(contentsOf: URL(fileURLWithPath: $0).appendingPathComponent("IC-Info.sidb")) }.first.map { .init($0) })
    if let k = o.keybag { print(k == .added ? "keybag added" : "keybag already there") }
    print("added \(o.added.count), already there \(o.alreadyThere.count), no room for \(o.didNotFit.count)")
    if let e = o.problem { die(e) }
    exit(0)
}
do {
    let disk = try DiskImage(path: a[1])
    func urls() -> [URL] { a.dropFirst(2).map { URL(fileURLWithPath: $0) } }
    switch a[0] {
    case "sync":
        let storage = try IPodStorage(disk), start = Date()
        var music: [URL] = [], movies: [URL] = [], photos: [URL] = [], games: [URL] = [], limit: Int?, i = 2
        while i + 1 < a.count {
            switch a[i] {
            case "--music": music.append(URL(fileURLWithPath: a[i + 1]))
            case "--movies": movies.append(URL(fileURLWithPath: a[i + 1]))
            case "--photos": photos.append(URL(fileURLWithPath: a[i + 1]))
            case "--games": games.append(URL(fileURLWithPath: a[i + 1]))
            case "--limit": limit = Int(a[i + 1])
            default: die(usage)
            }
            i += 2
        }
        let r = try await Syncer(storage).run(music: music.isEmpty ? nil : music, movies: movies.isEmpty ? nil : movies, photos: photos.isEmpty ? nil : photos,
                                                games: games.isEmpty ? nil : games, limit: limit) { p in
            if p.phase == .music, p.done % 100 == 0 { print("\(p.done) of \(p.total), \(p.freeBytes / 1_000_000) MB free") }
        }
        print("songs \(r.songs), movies \(r.movies), photos \(r.photos), added \(r.added), removed \(r.removed), converted \(r.converted), games \(r.games?.count ?? 0), \(r.freeBytes / 1_000_000) MB free, \(Int(Date().timeIntervalSince(start))) s")
        for (why, n) in Dictionary(grouping: r.skipped, by: \.reason).mapValues(\.count).sorted(by: { $0.value > $1.value }) { print("  skipped \(n): \(why)") }
    case "add" where a.count >= 3:
        let storage = try IPodStorage(disk)
        let kinds: [String: Track.Media] = ["podcast": .podcast, "audiobook": .audiobook, "movie": .video, "musicvideo": .musicVideo, "show": .show]
        let kind = a.dropFirst(3).last { $0.hasPrefix("kind=") }.flatMap { kinds[String($0.dropFirst(5))] } ?? .song
        try await Syncer(storage).add(URL(fileURLWithPath: a[2]), as: kind) { t in
            for f in a.dropFirst(3) {
                let p = f.split(separator: "=", maxSplits: 1).map(String.init)
                guard p.count == 2 else { die(usage) }
                switch p[0] {
                case "kind": break
                case "title": t.title = p[1]
                case "artist": t.artist = p[1]
                case "album": t.album = p[1]
                case "genre": t.genre = p[1]
                case "show": t.show = p[1]
                case "summary": t.summary = p[1]
                case "season": t.season = Int(p[1])
                case "episode": t.episode = Int(p[1])
                case "rating": t.rating = (Int(p[1]) ?? 0) * 20
                case "lyrics": t.hasLyrics = p[1] == "yes"
                default: die(usage)
                }
            }
        }
        try storage.save()
    case "playlist" where a.count >= 4:
        let storage = try IPodStorage(disk)
        storage.playlists.removeAll { $0.name == a[2] }
        storage.playlists.append(Playlist(name: a[2], tracks: a.dropFirst(3).compactMap { n in storage.tracks.first { $0.title == n }?.id }))
        try storage.save()
    case "photos":
        let r = try await Syncer(IPodStorage(disk)).run(photos: urls()) { _ in }
        print("photos \(r.photos)")
        for s in r.skipped { print("  skipped \(s.name): \(s.reason)") }
    case "list":
        for e in try FATVolume(disk).list(a.count > 2 ? a[2] : "") { print("\(e.isDirectory ? "d" : "-") \(e.size)\t\(e.name)") }
    case "get" where a.count == 4: try FATVolume(disk).read(a[2]).write(to: URL(fileURLWithPath: a[3]))
    case "put" where a.count == 4:
        let v = try FATVolume(disk)
        try v.copy(from: URL(fileURLWithPath: a[2]), to: a[3]); v.flush()
    case "remove" where a.count == 3: let v = try FATVolume(disk); try v.remove(a[2]); v.flush()
    default: die(usage)
    }
} catch { die(error.localizedDescription) }
