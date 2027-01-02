import Foundation
import IPodCore

public enum StorageError: LocalizedError {
    case noVolume, notFound(String), full, badName(String)
    public var errorDescription: String? {
        switch self {
        case .noVolume: return "The disk image has no iPod volume."
        case .notFound(let p): return "\(p) is not on the iPod."
        case .full: return "The iPod is full."
        case .badName(let n): return "\(n) is not a usable file name."
        }
    }
}

/// Files on the iPod's FAT32 partition. Use it only while the iPod is off.
public final class FATVolume {
    public struct Entry {
        public let name: String
        public let isDirectory: Bool
        public let size: Int
        let cluster: Int
        let slots: Range<Int> // 32-byte records in the parent, long name included
    }

    private let disk: BlockStorage
    private let block: Int, perCluster: Int, start: Int, fatStart: Int, fatBlocks: Int, dataStart: Int, root: Int
    private var fat: [UInt32]
    private var dirty = Set<Int>()
    private var hint = 2
    public private(set) var freeClusters = 0
    public var clusterBytes: Int { block * perCluster }
    public var freeBytes: Int { freeClusters * clusterBytes }
    public var totalBytes: Int { (fat.count - 2) * clusterBytes }

    public init(_ disk: BlockStorage) throws {
        self.disk = disk
        var mbr = [UInt8](repeating: 0, count: disk.physicalSectorSize)
        disk.read(sector: 0, count: mbr.count / 512, into: &mbr)
        guard let p = (0..<4).map({ 446 + $0 * 16 }).first(where: { mbr[$0 + 4] == 0x0B || mbr[$0 + 4] == 0x0C }) else { throw StorageError.noVolume }
        start = Self.number(mbr, p + 8, 4) * (disk.physicalSectorSize / 512)
        var b = [UInt8](repeating: 0, count: 512)
        disk.read(sector: start, count: 1, into: &b)
        block = Self.number(b, 11, 2)
        guard block >= 512, block % 512 == 0, b[13] > 0, b[16] == 2 else { throw StorageError.noVolume }
        perCluster = Int(b[13])
        fatStart = Self.number(b, 14, 2)
        fatBlocks = Self.number(b, 36, 4)
        dataStart = fatStart + 2 * fatBlocks
        root = Self.number(b, 44, 4)
        let clusters = (Self.number(b, 32, 4) - dataStart) / perCluster
        guard clusters > 0, fatBlocks * block >= (clusters + 2) * 4 else { throw StorageError.noVolume }
        fat = [UInt32](repeating: 0, count: fatBlocks * block / 4)
        fat.withUnsafeMutableBytes { disk.read(sector: start + fatStart * (block / 512), count: $0.count / 512, into: $0.baseAddress!) }
        fat.removeLast(fat.count - clusters - 2)
        freeClusters = fat.dropFirst(2).reduce(0) { $0 + ($1 & 0x0FFF_FFFF == 0 ? 1 : 0) }
    }

    // MARK: Reading

    public func exists(_ path: String) -> Bool { find(path) != nil }

    /// The file with the keys for games from the iTunes Store. iTunes normally writes it.
    public static let keybag = "iPod_Control/iTunes/IC-Info.sidb"
    /// Whether that file is here. This says nothing about which iPod or games it was made for.
    public var hasKeybag: Bool { find(Self.keybag).map { !$0.isDirectory && $0.size > 0 } ?? false }

    public func list(_ path: String) throws -> [Entry] {
        try entries(directory(path)).filter { $0.name != "." && $0.name != ".." }
    }

    public func read(_ path: String) throws -> Data {
        guard let e = find(path), !e.isDirectory else { throw StorageError.notFound(path) }
        return Data(contents(e.cluster).prefix(e.size))
    }

    /// Copies a folder and everything in it to the Mac.
    public func copyOut(_ path: String, to folder: URL) throws {
        let all = try list(path)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for e in all {
            let from = path + "/" + e.name, to = folder.appendingPathComponent(e.name)
            if e.isDirectory { try copyOut(from, to: to) } else { try read(from).write(to: to) }
        }
    }

    // MARK: Writing

    public func createDirectory(_ path: String) throws {
        var at = root
        for part in Self.parts(path) {
            if let e = entries(at).first(where: { $0.name.lowercased() == part.lowercased() }) {
                guard e.isDirectory else { throw StorageError.badName(path) }
                at = e.cluster
                continue
            }
            let c = try allocate(1)[0]
            var body = [UInt8](repeating: 0, count: clusterBytes)
            Self.record(&body, 0, Array(".          ".utf8), 0x10, c, 0)
            Self.record(&body, 1, Array("..         ".utf8), 0x10, at == root ? 0 : at, 0)
            put(body, c)
            try add(part, 0x10, c, 0, to: at)
            at = c
        }
    }

    public func write(_ path: String, _ data: Data) throws {
        var offset = 0
        try write(path, size: data.count) { n in
            defer { offset += n }
            return data.subdata(in: data.startIndex + offset..<data.startIndex + min(data.count, offset + n))
        }
    }

    /// Copies a file from the Mac in pieces.
    public func copy(from file: URL, to path: String) throws {
        let h = try FileHandle(forReadingFrom: file)
        defer { try? h.close() }
        let size = Int(try h.seekToEnd())
        try h.seek(toOffset: 0)
        try write(path, size: size) { try h.read(upToCount: $0) ?? Data() }
    }

    private func write(_ path: String, size: Int, next: (Int) throws -> Data) throws {
        var parts = Self.parts(path)
        guard let name = parts.popLast() else { throw StorageError.badName(path) }
        try createDirectory(parts.joined(separator: "/"))
        if exists(path) { try remove(path) }
        let chain = size == 0 ? [] : try allocate((size + clusterBytes - 1) / clusterBytes)
        do {
            for c in chain {
                var piece = [UInt8](try next(clusterBytes))
                piece += [UInt8](repeating: 0, count: clusterBytes - piece.count)
                put(piece, c)
            }
            try add(name, 0x20, chain.first ?? 0, size, to: directory(parts.joined(separator: "/")))
        } catch {
            if let c = chain.first { release(c) }
            throw error
        }
    }

    /// Removes a file, or a folder and everything in it.
    public func remove(_ path: String) throws {
        guard let e = find(path) else { return }
        if e.isDirectory { for child in try list(path) { try remove(path + "/" + child.name) } }
        var parts = Self.parts(path)
        parts.removeLast()
        let parent = try directory(parts.joined(separator: "/"))
        var body = contents(parent)
        for s in e.slots { body[s * 32] = 0xE5 }
        store(body, parent)
        if e.cluster != 0 { release(e.cluster) }
    }

    /// Writes the allocation tables. Nothing is final before this.
    public func flush() {
        let words = block / 4
        for i in dirty.sorted() {
            var piece = Array(fat[i * words..<min(fat.count, (i + 1) * words)])
            piece += [UInt32](repeating: 0, count: words - piece.count)
            for copy in 0..<2 {
                piece.withUnsafeBytes { disk.write(sector: start + (fatStart + copy * fatBlocks + i) * (block / 512), count: block / 512, from: $0.baseAddress!) }
            }
        }
        dirty = []
        var info = [UInt8](repeating: 0, count: block)
        disk.read(sector: start + block / 512, count: block / 512, into: &info)
        Self.set(&info, 488, freeClusters, 4); Self.set(&info, 492, hint, 4)
        disk.write(sector: start + block / 512, count: block / 512, from: info)
    }

    // MARK: Clusters

    private func sector(_ c: Int) -> Int { start + (dataStart + (c - 2) * perCluster) * (block / 512) }
    private func put(_ b: [UInt8], _ c: Int) { disk.write(sector: sector(c), count: clusterBytes / 512, from: b) }

    private func chain(_ first: Int) -> [Int] {
        var out: [Int] = [], c = first
        while c >= 2, c < fat.count, out.count < fat.count { out.append(c); c = Int(fat[c] & 0x0FFF_FFFF) }
        return out
    }
    private func contents(_ first: Int) -> [UInt8] {
        let c = chain(first), n = clusterBytes
        var out = [UInt8](repeating: 0, count: c.count * n)
        out.withUnsafeMutableBytes { p in for (i, x) in c.enumerated() { disk.read(sector: sector(x), count: n / 512, into: p.baseAddress! + i * n) } }
        return out
    }
    private func store(_ body: [UInt8], _ first: Int) {
        for (i, c) in chain(first).enumerated() { put(Array(body[i * clusterBytes..<(i + 1) * clusterBytes]), c) }
    }
    private func link(_ c: Int, _ v: Int) {
        fat[c] = UInt32(v) | fat[c] & 0xF000_0000
        dirty.insert(c * 4 / block)
    }
    private func allocate(_ n: Int) throws -> [Int] {
        guard n <= freeClusters else { throw StorageError.full }
        var out: [Int] = []
        var c = hint
        while out.count < n {
            if c >= fat.count { c = 2 }
            if fat[c] & 0x0FFF_FFFF == 0 { if let last = out.last { link(last, c) }; link(c, 0x0FFF_FFFF); out.append(c) }
            c += 1
        }
        hint = c >= fat.count ? 2 : c
        freeClusters -= n
        return out
    }
    private func release(_ first: Int) { for c in chain(first) { link(c, 0); freeClusters += 1 } }

    // MARK: Directories

    private func find(_ path: String) -> Entry? {
        var at = root, found: Entry?
        for part in Self.parts(path) {
            if let f = found { guard f.isDirectory else { return nil } }
            guard let e = entries(at).first(where: { $0.name.lowercased() == part.lowercased() }) else { return nil }
            found = e
            at = e.cluster
        }
        return found
    }
    private func directory(_ path: String) throws -> Int {
        if Self.parts(path).isEmpty { return root }
        guard let e = find(path), e.isDirectory else { throw StorageError.notFound(path) }
        return e.cluster
    }

    private func entries(_ cluster: Int) -> [Entry] {
        let b = contents(cluster)
        var out: [Entry] = [], long: [UInt16] = [], first: Int?
        for i in 0..<b.count / 32 {
            let p = i * 32
            if b[p] == 0 { break }
            if b[p] == 0xE5 { long = []; first = nil; continue }
            if b[p + 11] == 0x0F {
                if first == nil { first = i }
                long = Self.longOffsets.map { UInt16(Self.number(b, p + $0, 2)) } + long
                continue
            }
            defer { long = []; first = nil }
            if b[p + 11] & 0x08 != 0 { continue }
            let name: String
            if long.isEmpty {
                func text(_ r: Range<Int>, _ lower: Bool) -> String {
                    let s = String(decoding: b[p + r.lowerBound..<p + r.upperBound], as: UTF8.self).trimmingCharacters(in: .whitespaces)
                    return lower ? s.lowercased() : s
                }
                let base = text(0..<8, b[p + 12] & 8 != 0), ext = text(8..<11, b[p + 12] & 16 != 0)
                name = ext.isEmpty ? base : base + "." + ext
            } else { name = String(decoding: long.prefix { $0 != 0 }, as: UTF16.self) }
            out.append(Entry(name: name, isDirectory: b[p + 11] & 0x10 != 0, size: Self.number(b, p + 28, 4),
                             cluster: Self.number(b, p + 26, 2) | Self.number(b, p + 20, 2) << 16, slots: (first ?? i)..<(i + 1)))
        }
        return out
    }

    private func add(_ name: String, _ attributes: UInt8, _ cluster: Int, _ size: Int, to parent: Int) throws {
        let units = Array(name.utf16)
        guard !units.isEmpty, units.count <= 255, !name.contains(where: { "\\/:*?\"<>|".contains($0) }) else { throw StorageError.badName(name) }
        var body = contents(parent)
        let (short, exact) = shortName(name, body)
        var records: [[UInt8]] = []
        if !exact {
            let sum = short.reduce(UInt8(0)) { ($0 >> 1 | $0 << 7) &+ $1 }
            var padded = units
            if padded.count % 13 != 0 { padded.append(0) }
            while padded.count % 13 != 0 { padded.append(0xFFFF) }
            let n = padded.count / 13
            for k in stride(from: n, through: 1, by: -1) {
                var r = [UInt8](repeating: 0, count: 32)
                r[0] = UInt8(k) | (k == n ? 0x40 : 0); r[11] = 0x0F; r[13] = sum
                for (i, o) in Self.longOffsets.enumerated() { Self.set(&r, o, Int(padded[(k - 1) * 13 + i]), 2) }
                records.append(r)
            }
        }
        var r = [UInt8](repeating: 0, count: 32)
        Self.record(&r, 0, short, attributes, cluster, size)
        records.append(r)

        var at = 0, run = 0, i = 0
        while run < records.count {
            if i * 32 >= body.count { // grow the folder
                let c = try allocate(1)[0]
                link(chain(parent).last!, c)
                body += [UInt8](repeating: 0, count: clusterBytes)
            }
            if body[i * 32] == 0 || body[i * 32] == 0xE5 { if run == 0 { at = i }; run += 1 } else { run = 0 }
            i += 1
        }
        for (k, r) in records.enumerated() { body.replaceSubrange((at + k) * 32..<(at + k + 1) * 32, with: r) }
        store(body, parent)
    }

    private func shortName(_ name: String, _ body: [UInt8]) -> ([UInt8], Bool) {
        let allowed = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-~!#$%&'()@^`{}".utf8)
        let dot = name.lastIndex(of: ".").flatMap { $0 == name.startIndex ? nil : $0 }
        func clean(_ s: Substring) -> [UInt8] { s.uppercased().utf8.filter(allowed.contains) }
        let base = clean(dot.map { name[..<$0] } ?? name[...]), ext = clean(dot.map { name[name.index(after: $0)...] } ?? "")
        func pad(_ b: [UInt8], _ n: Int) -> [UInt8] { Array(b.prefix(n)) + [UInt8](repeating: 32, count: max(0, n - b.count)) }
        let plain = String(decoding: base, as: UTF8.self) + (ext.isEmpty ? "" : "." + String(decoding: ext, as: UTF8.self))
        if plain == name, base.count <= 8, ext.count <= 3 { return (pad(base, 8) + pad(ext, 3), true) }
        let used = Set((0..<body.count / 32).map { Array(body[$0 * 32..<$0 * 32 + 11]) })
        for n in 1... {
            let tail = Array("~\(n)".utf8)
            let s = pad(Array((base.isEmpty ? [95] : base).prefix(8 - tail.count)) + tail, 8) + pad(ext, 3)
            if !used.contains(s) { return (s, false) }
        }
        fatalError()
    }

    // MARK: Bytes

    private static let longOffsets = [1, 3, 5, 7, 9, 14, 16, 18, 20, 22, 24, 28, 30]
    private static func parts(_ p: String) -> [String] { p.split(separator: "/").map(String.init) }
    private static func number(_ b: [UInt8], _ at: Int, _ n: Int) -> Int { (0..<n).reduce(0) { $0 | Int(b[at + $1]) << ($1 * 8) } }
    private static func set(_ b: inout [UInt8], _ at: Int, _ v: Int, _ n: Int) { for i in 0..<n { b[at + i] = UInt8(truncatingIfNeeded: v >> (i * 8)) } }
    private static func record(_ b: inout [UInt8], _ i: Int, _ name: [UInt8], _ attributes: UInt8, _ cluster: Int, _ size: Int) {
        let p = i * 32
        b.replaceSubrange(p..<p + 11, with: name)
        b[p + 11] = attributes
        let t = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day, .hour, .minute], from: Date())
        let day: Int = max(0, t.year! - 1980) << 9 | t.month! << 5 | t.day!, time: Int = t.hour! << 11 | t.minute! << 5
        for o in [14, 22] { set(&b, p + o, time, 2) }
        for o in [16, 18, 24] { set(&b, p + o, day, 2) }
        set(&b, p + 20, cluster >> 16, 2); set(&b, p + 26, cluster & 0xFFFF, 2); set(&b, p + 28, size, 4)
    }
}
