import Foundation
import XCTest
@testable import IPodCore
@testable import IPodLibrary

/// Uses a folder made up to look like a mounted iPod.
final class ConnectedIPodTests: XCTestCase {
    private var root: URL!
    private var pod: URL { root.appendingPathComponent("IPOD") }
    private var mac: URL { root.appendingPathComponent("Mac") }
    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("connected-\(UUID().uuidString)")
        try put(pod, "iPod_Control/Device/SysInfo", "ModelNumStr: MA448\nvisibleBuildID: 0x01308000 (1.3)\n")
        try put(pod, "iPod_Control/iTunes/iTunesDB", "songs")
        try put(pod, "iPod_Control/iTunes/Play Counts", "plays")
        try put(pod, "iPod_Control/Music/F00/ABCD.m4a", "music")
        try put(pod, "iPod_Control/GameData_RW/11111/save", "progress")
        try put(pod, "Photos/Photo Database", "photos")
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    private func put(_ base: URL, _ path: String, _ text: String) throws {
        let u = base.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: u)
    }
    private func game(_ id: String, in base: URL? = nil, size: Int = 3_000_000) throws -> Game {
        let base = base ?? mac, m: [String: Any] = ["Name": "Game \(id)", "Version": "1.0", "Platforms": [["PlatformID": 1, "ExecutablePath": "Executables/game.bin"]]]
        try put(base, "\(id)/Executables/game.bin", String(repeating: id, count: size / id.count))
        try put(base, "\(id)/Executables/game.bin.sinf", "licence")
        try PropertyListSerialization.data(fromPropertyList: m, format: .xml, options: 0).write(to: base.appendingPathComponent("\(id)/Manifest.plist"))
        return try XCTUnwrap(Game(folder: base.appendingPathComponent(id)))
    }
    private func contents() throws -> [String: Data] {
        var out: [String: Data] = [:]
        for p in try FileManager.default.subpathsOfDirectory(atPath: pod.path) { out[p] = (try? Data(contentsOf: pod.appendingPathComponent(p))) ?? Data() }
        return out
    }
    private func connect(usb: Int? = nil) throws -> ConnectedIPod { try XCTUnwrap(ConnectedIPod(volume: pod, usbProduct: usb)) }

    func testOnlyIPodsWithVideoAreRecognised() throws {
        XCTAssertEqual(try connect().model, .video5_5G)
        XCTAssertEqual(try connect(usb: 0x1209).software, "1.3")
        XCTAssertNil(ConnectedIPod(volume: pod, usbProduct: 0x1261)) // a classic
        for (n, m) in [("MA146LL", Model.video5G), ("PA446", .video5_5G), ("MA664", .video5_5G)] {
            try put(pod, "iPod_Control/Device/SysInfo", "ModelNumStr: \(n)")
            XCTAssertEqual(try connect().model, m)
        }
        try put(pod, "iPod_Control/Device/SysInfo", "ModelNumStr: MB029\nvisibleBuildID: 0x01118000 (1.1.1)")
        XCTAssertNil(ConnectedIPod(volume: pod, usbProduct: nil))
        XCTAssertTrue(try connect(usb: 0x1209).isTooOldForGames)
        // iTunes often leaves this file empty, so the hardware has to do.
        try put(pod, "iPod_Control/Device/SysInfo", "")
        XCTAssertNil(ConnectedIPod(volume: pod, usbProduct: nil))
        XCTAssertNil(try connect(usb: 0x1209).model)
        XCTAssertFalse(try connect(usb: 0x1209).isTooOldForGames)
        XCTAssertNil(ConnectedIPod(volume: mac, usbProduct: 0x1209))
    }

    func testAddingGamesLeavesEverythingElse() throws {
        try put(pod, "iPod_Control/Games_RO/11111/Manifest.plist", "the iPod's own")
        try put(pod, "iPod_Control/iTunes/IC-Info.sidb", "keys")
        let before = try contents(), new = try game("22222"), old = try game("11111")
        try put(mac, "22222/._Manifest.plist", "a Finder leftover")
        var ipod = try connect()
        XCTAssertTrue(ipod.hasKeybag)
        let o = ipod.add([GameOffer(old), GameOffer(new)])
        XCTAssertNil(o.problem)
        XCTAssertEqual(o.added.map(\.id), ["22222"])
        XCTAssertEqual(o.alreadyThere.map(\.id), ["11111"])
        XCTAssertTrue(ipod.has(new))
        let after = try contents()
        for (p, d) in before { XCTAssertEqual(after[p], d, p) }
        XCTAssertEqual(Set(after.keys).subtracting(before.keys), Set(["", "/Executables", "/Executables/game.bin", "/Executables/game.bin.sinf", "/Manifest.plist"].map { "iPod_Control/Games_RO/22222" + $0 }))
        XCTAssertEqual(after["iPod_Control/Games_RO/22222/Executables/game.bin"], try Data(contentsOf: mac.appendingPathComponent("22222/Executables/game.bin")))
    }

    func testAKeybagIsAddedAndOnlyReplacedAfterACopy() throws {
        let before = try contents(), mine = Data("mine".utf8), theirs = Data("theirs".utf8), path = "iPod_Control/iTunes/IC-Info.sidb"
        let backup = root.appendingPathComponent("Backup")
        var ipod = try connect()
        XCTAssertEqual(ipod.add([], keybag: .init(mine)).keybag, .added)
        XCTAssertTrue(ipod.hasKeybag)
        XCTAssertEqual(ipod.add([], keybag: .init(mine)).keybag, .alreadyThere)
        let refused = ipod.add([GameOffer(try game("22222"))], keybag: .init(theirs))
        XCTAssertEqual(refused.added.count, 1)
        XCTAssertEqual(refused.problem, ConnectedIPod.Problem.hasKeybag.localizedDescription)
        XCTAssertEqual(try contents()[path], mine)
        XCTAssertEqual(ipod.add([], keybag: .init(theirs, replacingInto: backup)).keybag, .replaced(backup: backup))
        XCTAssertEqual(try contents()[path], theirs)
        XCTAssertEqual(try Data(contentsOf: backup.appendingPathComponent("IC-Info.sidb")), mine)
        // A backup is never written over, and without one the iPod keeps what it has.
        XCTAssertNotNil(ipod.add([], keybag: .init(mine, replacingInto: backup)).problem)
        let after = try contents()
        XCTAssertEqual(after[path], theirs)
        for (p, d) in before { XCTAssertEqual(after[p], d, p) }
        XCTAssertFalse(after.keys.contains { $0.contains("Incoming") })
    }

    func testStoppingLeavesNoPartOfAGame() throws {
        let before = try contents(), one = try game("1", size: 10), two = try game("2")
        var ipod = try connect(), asked = 0
        let o = ipod.add([GameOffer(one), GameOffer(two)], cancelled: { asked += 1; return asked > 7 })
        XCTAssertTrue(o.cancelled)
        XCTAssertEqual(o.added.map(\.id), ["1"])
        XCTAssertEqual(ipod.gameIDs, ["1"])
        XCTAssertFalse(try contents().keys.contains { $0.contains("Incoming") || $0.contains("Games_RO/2") })
        for (p, d) in before { XCTAssertEqual(try contents()[p], d, p) }
    }

    func testAnEarlierInterruptedCopyIsClearedAway() throws {
        try put(pod, "iPod_Control/iPod Simulator Incoming/22222/Manifest.plist", "half")
        var ipod = try connect()
        XCTAssertEqual(ipod.gameIDs, [])
        XCTAssertEqual(ipod.add([GameOffer(try game("22222"))]).added.count, 1)
        XCTAssertFalse(try contents().keys.contains { $0.contains("Incoming") })
    }

    func testAMissingIPodGetsNothing() throws {
        var ipod = try connect()
        try FileManager.default.removeItem(at: pod)
        let o = ipod.add([GameOffer(try game("22222"))])
        XCTAssertEqual(o.problem, ConnectedIPod.Problem.disconnected.localizedDescription)
        XCTAssertFalse(FileManager.default.fileExists(atPath: pod.path))
    }

    func testGamesComeOffASimulatedIPod() throws {
        let path = root.appendingPathComponent("Disk").path, g = try game("33333")
        try DiskImage.create(path: path, firmware: Data(count: 2048), bytes: 1 << 30)
        try IPodStorage(DiskImage(path: path)).add(g)
        let original = try Data(contentsOf: mac.appendingPathComponent("33333/Executables/game.bin"))
        try FileManager.default.removeItem(at: mac)
        var ipod = try connect()
        XCTAssertEqual(ipod.add([GameOffer(g, disk: path)]).added.count, 1)
        XCTAssertEqual(try contents()["iPod_Control/Games_RO/33333/Executables/game.bin"], original)
        XCTAssertNotNil(ipod.add([GameOffer(try game("44444"), disk: path)]).problem)
    }
}
