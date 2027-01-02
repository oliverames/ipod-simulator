import Foundation
import XCTest
@testable import IPodCore
@testable import IPodLibrary

/// What folder syncs rely on, tried on a real disk image.
final class LibraryTests: XCTestCase {
    private var folder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("ipodsim-\(UUID().uuidString)")
    private var image: String { folder.appendingPathComponent("Disk.img").path }

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try DiskImage.create(path: image, firmware: Data(repeating: 0, count: 512), bytes: 1 << 30)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private func file(_ name: String, _ bytes: [UInt8]) throws -> URL {
        let u = folder.appendingPathComponent(name)
        try Data(bytes).write(to: u)
        return u
    }
    private func track(_ title: String, _ media: Track.Media, _ source: String) -> Track {
        var t = Track()
        t.title = title; t.media = media; t.source = source
        return t
    }

    /// Syncing music used to delete every movie on the iPod.
    func testSyncingOneKindKeepsTheOthers() throws {
        let storage = try IPodStorage(DiskImage(path: image)), media = try file("a.m4v", [1, 2, 3])
        for t in [track("Old song", .song, "/m/old.mp3|3|1"), track("Song", .song, "/m/song.mp3|3|1"), track("Podcast", .podcast, "/p/one.mp3"),
                  track("Old movie", .video, "/v/old.m4v|3|1"), track("Movie", .video, "/v/a|b.m4v|3|1"), track("Added by itself", .video, "/v/own.m4v")] {
            try storage.add(t, from: media, cover: nil)
        }
        try storage.remove(storage.outdated(.song, keeping: ["/m/song.mp3|3|1"]))
        XCTAssertEqual(storage.tracks.map(\.title), ["Song", "Podcast", "Old movie", "Movie", "Added by itself"])
        try storage.remove(storage.outdated(.video, keeping: ["/v/a|b.m4v|3|1"]))
        XCTAssertEqual(storage.tracks.map(\.title), ["Song", "Podcast", "Movie", "Added by itself"])
    }

    private func game(_ id: String, in place: String) throws -> Game {
        let f = folder.appendingPathComponent(place).appendingPathComponent(id)
        try FileManager.default.createDirectory(at: f, withIntermediateDirectories: true)
        let about: [String: Any] = ["Name": "Game \(id)", "Platforms": [["PlatformID": 1, "ExecutablePath": "game.bin"]]]
        try PropertyListSerialization.data(fromPropertyList: about, format: .xml, options: 0).write(to: f.appendingPathComponent("Manifest.plist"))
        return try XCTUnwrap(Game(folder: f))
    }

    /// Syncing a games folder used to delete the games that setup had copied.
    func testSyncingAGamesFolderKeepsTheGamesFromSetup() throws {
        let storage = try IPodStorage(DiskImage(path: image))
        for g in [try game("11002", in: "Setup"), try game("AAAAA", in: "Mine"), try game("BBBBB", in: "Mine")] { try storage.add(g) }
        XCTAssertEqual(storage.outdatedGames(wanted: ["AAAAA"], kept: ["11002"]), ["BBBBB"])
        XCTAssertEqual(storage.outdatedGames(wanted: [], kept: ["11002"]), ["AAAAA", "BBBBB"])
    }

    /// Earlier versions did not record which games came from setup.
    func testGamesFromSetupAreFoundOnOlderIPods() throws {
        let setup = try game("11002", in: "Setup"), mine = try game("AAAAA", in: "Mine"), near = try game("BBBBB", in: "Mine too")
        let chosen = folder.appendingPathComponent("Mine").path
        XCTAssertEqual(Game.fromSetup([setup, mine, near], folders: [chosen]).map(\.id), ["11002", "BBBBB"])
        XCTAssertEqual(Game.fromSetup([setup, mine], folders: []).map(\.id), ["11002", "AAAAA"])
    }

    func testPhotosAreRememberedAndRemoved() throws {
        let albums = [PhotoAlbum(name: "Coast", photos: ["/p/1.jpg|1|1", "/p/2.jpg|1|1"]), PhotoAlbum(name: "Hills", photos: ["/p/3.jpg|1|1"])]
        let pictures = try Thumbnails.photos.map { f in try file("\(f.id)", [UInt8](repeating: 7, count: 3 * f.bytes)) }
        let free: Int
        do {
            let storage = try IPodStorage(DiskImage(path: image))
            XCTAssertEqual(storage.photoAlbums, [])
            free = storage.volume.freeBytes
            try storage.setPhotos(albums, pictures: pictures)
        }
        let storage = try IPodStorage(DiskImage(path: image))
        XCTAssertEqual(storage.photoAlbums, albums)
        XCTAssertEqual(try storage.volume.list("Photos/Thumbs").map(\.size), Thumbnails.photos.map { 3 * $0.bytes })
        try storage.setPhotos([], pictures: [])
        XCTAssertEqual(storage.photoAlbums, [])
        XCTAssertFalse(storage.volume.exists("Photos"))
        XCTAssertGreaterThanOrEqual(storage.volume.freeBytes, free - 4 * storage.volume.clusterBytes) // folders keep their own space
    }

    func testTheDiskTellsBeforeItFirstChanges() throws {
        let disk = try DiskImage(path: image)
        var calls = 0
        disk.beforeFirstWrite = { calls += 1 }
        let storage = try IPodStorage(disk)
        XCTAssertEqual(calls, 0, "opening a disk leaves it as it is")
        try storage.save()
        try storage.save()
        XCTAssertEqual(calls, 1)
    }

    /// A movie with its index last: the index moves forward and still points at the same bytes.
    func testMovieIndexMovesToTheFront() throws {
        func atom(_ kind: String, _ body: [UInt8]) -> [UInt8] { word(body.count + 8) + Array(kind.utf8) + body }
        func word(_ v: Int) -> [UInt8] { (0..<4).map { UInt8(truncatingIfNeeded: v >> (24 - $0 * 8)) } }
        let media = Array("the picture and the sound".utf8), start = atom("ftyp", Array("M4V ".utf8))
        func index(_ at: Int) -> [UInt8] { atom("moov", atom("trak", atom("mdia", atom("minf", atom("stbl", atom("stco", word(0) + word(1) + word(at))))))) }
        let at = start.count + 8, last = try file("last.m4v", start + atom("mdat", media) + index(at)), copy = folder.appendingPathComponent("copy.m4v")
        XCTAssertTrue(try MP4.indexFirst(last, to: copy))
        XCTAssertEqual([UInt8](try Data(contentsOf: copy)), start + index(at + index(0).count) + atom("mdat", media))
        let again = folder.appendingPathComponent("again.m4v")
        XCTAssertFalse(try MP4.indexFirst(copy, to: again))
        XCTAssertFalse(FileManager.default.fileExists(atPath: again.path))
    }
}
