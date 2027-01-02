import Foundation

/// The iPod only starts an MPEG-4 file whose index comes before its audio.
/// Many encoders write the index last, so copies are put in the other order.
/// The audio itself is unchanged.
public enum MP4 {
    private struct Atom { let kind: String, start: Int, body: Int, end: Int }

    private static func atoms(_ d: [UInt8], _ from: Int, _ to: Int) -> [Atom]? {
        var out: [Atom] = [], p = from
        while p + 8 <= to {
            var size = number(d, p, 4), body = p + 8
            if size == 1, p + 16 <= to { size = number(d, p + 8, 8); body = p + 16 }
            if size == 0 { size = to - p }
            guard size >= body - p, size <= to - p else { return nil }
            out.append(Atom(kind: String(decoding: d[p + 4..<p + 8], as: UTF8.self), start: p, body: body, end: p + size))
            p += size
        }
        return out
    }

    /// Writes a rearranged copy. Returns false, and writes nothing, if the file is fine as it is or cannot be read.
    /// Only the index is held in memory, since a movie can be larger than that.
    public static func indexFirst(_ file: URL, to copy: URL) throws -> Bool {
        let from = try FileHandle(forReadingFrom: file)
        defer { try? from.close() }
        func read(_ at: Int, _ n: Int) throws -> [UInt8] {
            try from.seek(toOffset: UInt64(at))
            return [UInt8](try from.read(upToCount: n) ?? Data())
        }
        let length = Int(try from.seekToEnd())
        var top: [Atom] = [], p = 0
        while p + 8 <= length {
            let head = try read(p, 16)
            var size = number(head, 0, 4), body = 8
            if size == 1, head.count == 16 { size = number(head, 8, 8); body = 16 }
            if size == 0 { size = length - p }
            guard size >= body, size <= length - p else { return false }
            top.append(Atom(kind: String(decoding: head[4..<8], as: UTF8.self), start: p, body: p + body, end: p + size))
            p += size
        }
        guard let index = top.first(where: { $0.kind == "moov" }), let media = top.first(where: { $0.kind == "mdat" }),
              index.start > media.start, index.body - index.start == 8 else { return false }
        var moov = try read(index.start, index.end - index.start)
        let shift = moov.count
        guard shift == index.end - index.start else { return false }
        var ok = true
        func walk(_ from: Int, _ to: Int) {
            for a in atoms(moov, from, to) ?? [] {
                switch a.kind {
                case "trak", "mdia", "minf", "stbl": walk(a.body, a.end)
                case "stco", "co64":
                    let width = a.kind == "stco" ? 4 : 8, count = number(moov, a.body + 4, 4)
                    guard a.body + 8 + count * width <= a.end else { ok = false; return }
                    for i in 0..<count {
                        let at = a.body + 8 + i * width, old = number(moov, at, width)
                        // Only what lies between the two places moves.
                        let new = old >= media.start && old < index.start ? old + shift : old
                        if width == 4 && new > 0xFFFF_FFFF { ok = false }
                        for b in 0..<width { moov[at + b] = UInt8(truncatingIfNeeded: new >> ((width - 1 - b) * 8)) }
                    }
                default: break
                }
            }
        }
        walk(8, moov.count)
        guard ok, FileManager.default.createFile(atPath: copy.path, contents: nil) else { return false }
        let to = try FileHandle(forWritingTo: copy)
        defer { try? to.close() }
        func pass(_ start: Int, _ end: Int) throws {
            try from.seek(toOffset: UInt64(start))
            var left = end - start
            while left > 0, let d = try from.read(upToCount: min(left, 4 << 20)), !d.isEmpty { try to.write(contentsOf: d); left -= d.count }
        }
        try pass(0, media.start)
        try to.write(contentsOf: moov)
        try pass(media.start, index.start)
        try pass(index.end, length)
        return true
    }

    private static func number(_ d: [UInt8], _ at: Int, _ n: Int) -> Int { (0..<n).reduce(0) { $0 << 8 | Int(d[at + $1]) } }
}
