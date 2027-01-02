import Foundation
import XCTest
@testable import IPodCore
@testable import IPodLibrary

final class KeybagTests: XCTestCase {
    private func withDisk(_ body: (String) throws -> Void) throws {
        let path = NSTemporaryDirectory() + "ipodsim-\(UUID().uuidString)"
        defer { try? FileManager.default.removeItem(atPath: path) }
        try DiskImage.create(path: path, firmware: Data(count: 2048), bytes: 1 << 30)
        try body(path)
    }

    func testKeybagIsFoundOnTheDisk() throws {
        try withDisk { path in
            XCTAssertFalse(try FATVolume(DiskImage(path: path)).hasKeybag)
            let v = try FATVolume(DiskImage(path: path))
            try v.write("iPod_Control/iTunes/IC-Info.sidb", Data([1, 2, 3]))
            v.flush()
            // Opened anew, as for an iPod that got its keybag before or without the app.
            XCTAssertTrue(try FATVolume(DiskImage(path: path)).hasKeybag)
            try v.remove("iPod_Control/iTunes/IC-Info.sidb")
            v.flush()
            XCTAssertFalse(try FATVolume(DiskImage(path: path)).hasKeybag)
        }
    }

    func testEmptyFileOrFolderIsNoKeybag() throws {
        try withDisk { path in
            let v = try FATVolume(DiskImage(path: path))
            try v.write(FATVolume.keybag, Data())
            XCTAssertFalse(v.hasKeybag)
            try v.remove(FATVolume.keybag)
            try v.createDirectory(FATVolume.keybag)
            XCTAssertFalse(v.hasKeybag)
        }
    }

    func testOnlyLicensedGamesDependOnTheKeybag() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("game-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let manifest: [String: Any] = ["Name": "Test", "Platforms": [["PlatformID": 1, "ExecutablePath": "game.bin"]]]
        try PropertyListSerialization.data(fromPropertyList: manifest, format: .xml, options: 0).write(to: folder.appendingPathComponent("Manifest.plist"))
        let free = try XCTUnwrap(Game(folder: folder))
        for k in [true, false, nil] { XCTAssertEqual(free.access(keybag: k), .ready) }

        try Data([0]).write(to: folder.appendingPathComponent("game.bin.sinf"))
        let licensed = try XCTUnwrap(Game(folder: folder))
        XCTAssertEqual(licensed.access(keybag: true), .keybagInstalled)
        XCTAssertEqual(licensed.access(keybag: false), .needsKeybag)
        XCTAssertEqual(licensed.access(keybag: nil), .unknown)
    }
}
