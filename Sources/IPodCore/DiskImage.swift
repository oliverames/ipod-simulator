import Foundation

/// A sparse disk image file.
public final class DiskImage: BlockStorage {
    public let sectorCount: Int
    public let physicalSectorSize: Int
    private let descriptor: Int32
    /// Called once, just before the disk first changes. A suspended iPod remembers the old disk, so its saved state has to go by then.
    public var beforeFirstWrite: (() -> Void)?

    public init(path: String) throws {
        let fd = open(path, O_RDWR)
        descriptor = fd
        guard fd >= 0 else { throw FirmwareError.unreadable(path) }
        sectorCount = Int(lseek(fd, 0, SEEK_END)) / 512
        // The partition table counts in the disk's own sectors, so only the
        // right size leads to the volume.
        func half(_ at: Int) -> Int { var b: [UInt8] = [0, 0]; _ = pread(fd, &b, 2, off_t(at)); return Int(b[0]) | Int(b[1]) << 8 }
        let start = half(470) | half(472) << 16
        physicalSectorSize = [512, 2048].first { half(start * $0 + 510) == 0xAA55 && half(start * $0 + 11) == $0 } ?? 2048
    }
    deinit { close(descriptor) }

    public func read(sector: Int, count: Int, into buffer: UnsafeMutableRawPointer) {
        let n = max(0, pread(descriptor, buffer, count * 512, off_t(sector) * 512))
        if n < count * 512 { memset(buffer + n, 0, count * 512 - n) }
    }
    public func write(sector: Int, count: Int, from buffer: UnsafeRawPointer) {
        if let f = beforeFirstWrite { beforeFirstWrite = nil; f() }
        _ = pwrite(descriptor, buffer, count * 512, off_t(sector) * 512)
    }

    /// Writes a new image laid out as Windows formats an iPod: an MBR, the
    /// firmware partition at block 63, then an empty FAT32 volume. All
    /// addresses in the MBR and the volume count blocks of `blockSize`.
    public static func create(path: String, firmware: Data, bytes: Int = 30_020_272_128, blockSize: Int = 2048) throws {
        let blocks = bytes / blockSize
        let firmwareStart = 63
        let firmwareBlocks = 80 * 1024 * 1024 / blockSize
        let dataStart = firmwareStart + firmwareBlocks, dataBlocks = blocks - dataStart
        guard FileManager.default.createFile(atPath: path, contents: nil) else { throw FirmwareError.unreadable(path) }
        let fd = open(path, O_RDWR)
        guard fd >= 0 else { throw FirmwareError.unreadable(path) }
        defer { close(fd) }
        guard ftruncate(fd, off_t(blocks * blockSize)) == 0 else { throw FirmwareError.unreadable(path) }
        var failed = false
        func put(_ d: [UInt8], _ block: Int) {
            let n = d.withUnsafeBytes { pwrite(fd, $0.baseAddress!, d.count, off_t(block * blockSize)) }
            if n != d.count { failed = true }
        }
        func little(_ d: inout [UInt8], _ at: Int, _ v: Int, _ n: Int) {
            for b in 0..<n { d[at + b] = UInt8(truncatingIfNeeded: v >> (b * 8)) }
        }

        var mbr = [UInt8](repeating: 0, count: 512)
        for (i, type, start, count) in [(0, 0x00, firmwareStart, firmwareBlocks), (1, 0x0B, dataStart, dataBlocks)] {
            let p = 446 + i * 16
            mbr[p + 1] = 1; mbr[p + 2] = 1; mbr[p + 5] = 0xFE; mbr[p + 6] = 0xFF; mbr[p + 7] = 0xFF
            little(&mbr, p + 4, type, 1); little(&mbr, p + 8, start, 4); little(&mbr, p + 12, count, 4)
        }
        little(&mbr, 510, 0xAA55, 2)
        put(mbr, 0)
        put([UInt8](firmware), firmwareStart)

        // FAT32 with 16 KB clusters.
        let perCluster = 16384 / blockSize, reserved = 32
        var fatBlocks = 1
        while true {
            let clusters = (dataBlocks - reserved - 2 * fatBlocks) / perCluster
            let need = ((clusters + 2) * 4 + blockSize - 1) / blockSize
            if need <= fatBlocks { break }
            fatBlocks = need
        }
        let clusters = (dataBlocks - reserved - 2 * fatBlocks) / perCluster
        var boot = [UInt8](repeating: 0, count: blockSize)
        func text(_ at: Int, _ s: String) { for (i, b) in s.utf8.enumerated() { boot[at + i] = b } }
        boot[0] = 0xEB; boot[1] = 0x58; boot[2] = 0x90
        text(3, "MSWIN4.1"); text(71, "IPOD       "); text(82, "FAT32   ")
        for (at, v, n) in [(11, blockSize, 2), (13, perCluster, 1), (14, reserved, 2), (16, 2, 1), (21, 0xF8, 1), (24, 63, 2),
                           (26, 255, 2), (28, dataStart, 4), (32, dataBlocks, 4), (36, fatBlocks, 4), (44, 2, 4), (48, 1, 2),
                           (50, 6, 2), (64, 0x80, 1), (66, 0x29, 1), (67, 0x1234_5678, 4), (510, 0xAA55, 2)] {
            little(&boot, at, v, n)
        }
        var info = [UInt8](repeating: 0, count: blockSize)
        for (at, v) in [(0, 0x4161_5252), (484, 0x6141_7272), (488, clusters - 1), (492, 3), (508, 0xAA55_0000)] { little(&info, at, v, 4) }
        put(boot, dataStart); put(info, dataStart + 1)
        put(boot, dataStart + 6); put(info, dataStart + 7)
        var fat = [UInt8](repeating: 0, count: 12)
        for (i, v) in [0x0FFF_FFF8, 0x0FFF_FFFF, 0x0FFF_FFFF].enumerated() { little(&fat, i * 4, v, 4) }
        put(fat, dataStart + reserved); put(fat, dataStart + reserved + fatBlocks)
        var label = [UInt8]("IPOD       ".utf8) + [UInt8](repeating: 0, count: 21)
        label[11] = 0x08
        put(label, dataStart + reserved + 2 * fatBlocks)
        if failed { throw FirmwareError.unreadable(path) }
    }
}

/// A disk held in memory, for tests.
public final class MemoryDisk: BlockStorage {
    public var bytes: [UInt8]
    public let physicalSectorSize: Int
    public var sectorCount: Int { bytes.count / 512 }
    public init(sectors: Int, physicalSectorSize: Int = 512) {
        bytes = [UInt8](repeating: 0, count: sectors * 512); self.physicalSectorSize = physicalSectorSize
    }
    public func read(sector: Int, count: Int, into buffer: UnsafeMutableRawPointer) {
        bytes.withUnsafeBytes { buffer.copyMemory(from: $0.baseAddress! + sector * 512, byteCount: count * 512) }
    }
    public func write(sector: Int, count: Int, from buffer: UnsafeRawPointer) {
        bytes.withUnsafeMutableBytes { ($0.baseAddress! + sector * 512).copyMemory(from: buffer, byteCount: count * 512) }
    }
}
