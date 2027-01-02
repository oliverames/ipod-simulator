import AppKit
import CryptoKit
import Foundation
import IPodLibrary
import iTunesLibrary
import MusicKit
import OSLog

/// Finds album covers for songs that have none in their own file.
final class Covers {
    private var library: [String: ITLibMediaItem]?
    static let log = Logger(subsystem: "com.oliverames.ipodsimulator", category: "Covers")
    private var known = 0, marked = 0, held = 0, given = 0
    private var beside: [String: Data?] = [:]

    /// An image in the album's folder.
    func pictureBeside(_ file: URL) -> Data? {
        let folder = file.deletingLastPathComponent()
        if let known = beside[folder.path] { return known }
        let image = Self.image(in: folder)
        beside[folder.path] = .some(image)
        return image
    }

    /// Reads the Mac's Music library, which can take minutes on a busy Mac. Returns false if it cannot be read, does not answer, or the person stops waiting.
    func openLibrary(cancelled: () -> Bool, waiting: (Syncer.Progress.Wait?) -> Void) async -> Bool {
        defer { waiting(nil) }
        let box = Box()
        Task.detached {
            // The status MusicKit keeps can stay undecided after someone has answered, so the answer itself is waited for.
            // Asking without a stated reason would end the process, and only the app states one.
            if Bundle.main.object(forInfoDictionaryKey: "NSAppleMusicUsageDescription") != nil { _ = await MusicAuthorization.request() }
            box.lock.withLock { box.isAnswered = true }
            box.load()
        }
        var answered: Date?, triesAgain = true
        guard await Self.wait(cancelled, until: {
            let (isAnswered, isReady) = box.lock.withLock { (box.isAnswered, box.isReady) }
            // The Mac can take seconds to pass on an answer it already has, so its question is looked for on the screen.
            waiting(!isAnswered && Self.macAsks ? .permission : .musicLibrary)
            guard isAnswered, !isReady else { return isReady }
            let waited = Date().timeIntervalSince(answered ?? Date())
            if answered == nil { answered = Date() }
            if waited > Self.patience / 2, triesAgain {
                triesAgain = false
                Self.log.error("The Music library does not answer, so it is asked again")
                box.load()
            }
            return waited > Self.patience
        }) else { return false }
        library = box.lock.withLock { box.library }
        if library == nil { Self.log.error("The covers in the Music library are left for the next sync") }
        return library != nil
    }
    private final class Box: @unchecked Sendable {
        let lock = NSLock()
        var library: [String: ITLibMediaItem]?, isAnswered = false, isReady = false
        /// The first answer counts.
        func load() {
            Thread.detachNewThread {
                let l = Covers.load()
                self.lock.withLock { if !self.isReady { self.library = l; self.isReady = true } }
            }
        }
    }
    /// Reading the library took four minutes on a busy Mac. Once it never answered.
    private static let patience: TimeInterval = 600
    /// Whether a permission question is on the screen. This process shows them for every app.
    private static var macAsks: Bool {
        let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] ?? []
        return windows.contains { $0[kCGWindowOwnerName as String] as? String == "UserNotificationCenter" }
    }

    /// The cover the Music library gives out.
    func pictureInLibrary(_ file: URL) -> Data? {
        guard let item = library?[Self.place(file)] else { return nil }
        known += 1
        if item.hasArtworkAvailable { marked += 1 }
        guard let art = item.artwork else { return nil }
        held += 1
        guard let d = art.imageData else { return nil }
        given += 1
        return d
    }

    /// The name the Music app knows a song by, if it says that the song has a cover.
    func musicID(for file: URL) -> String? {
        guard let item = library?[Self.place(file)], item.hasArtworkAvailable else { return nil }
        return String(format: "%016llX", item.persistentID.uint64Value)
    }

    private static let script = """
    on run argv
        set place to item 1 of argv
        with timeout of 600 seconds -- long enough for someone to answer the Mac's question
            tell application "Music"
                repeat with i from 2 to count of argv
                    set name1 to item i of argv
                    try
                        set d to raw data of artwork 1 of (first file track of library playlist 1 whose persistent ID is name1)
                        my keep(d, place & "/" & name1)
                    on error m number n
                        if n is in {-1743, -1712, -600, -609} then error m number n -- refused, no answer, or closed
                    end try
                end repeat
            end tell
        end timeout
    end run
    on keep(d, p)
        set f to open for access (POSIX file p) with write permission
        try
            write d to f
        end try
        close access f
    end keep
    """

    enum Answer { case complete, refused, failed, cancelled }

    private static let bundle = "com.apple.Music"
    /// Two iPods can sync at once, but only one at a time may open and close Music.
    private static let turn = DispatchSemaphore(value: 1)
    static func wait(_ cancelled: () -> Bool, until ready: () -> Bool) async -> Bool {
        while !ready() {
            if cancelled() { return false }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return true
    }

    /// Asks the Music app, which holds covers that its library does not give out. It opens in the background and closes again if it was not open.
    /// `done` gets the songs that Music has answered for.
    static func askMusic(_ ids: [String], cancelled: () -> Bool, waiting: (Syncer.Progress.Wait?) -> Void, found: (String, Data) -> Void, done: ([String]) -> Void) async -> Answer {
        waiting(.musicApp)
        defer { waiting(nil) }
        guard await wait(cancelled, until: {
            // A search that was stopped can have left its question open.
            waiting(latest.withLock { $0 }?.isUp == true ? .permission : .musicApp)
            return turn.wait(timeout: .now()) == .success
        }) else { return .cancelled }
        var keepsTurn = false
        defer { if !keepsTurn { turn.signal() } }
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) else { return .failed }
        var opened: NSRunningApplication?
        if NSRunningApplication.runningApplications(withBundleIdentifier: bundle).isEmpty {
            let quiet = NSWorkspace.OpenConfiguration()
            quiet.activates = false; quiet.hides = true; quiet.addsToRecentItems = false
            do { opened = try await NSWorkspace.shared.openApplication(at: app, configuration: quiet) } catch {
                log.error("The Music app did not open: \(error.localizedDescription, privacy: .public)")
                return .failed
            }
        }
        let question = Question()
        latest.withLock { $0 = question }
        let answer = await ask(ids, question, cancelled, waiting, found, done)
        waiting(nil)
        if let opened {
            if question.isUp {
                // Music does not close while the Mac asks about it, so Stop does not wait for that.
                keepsTurn = true
                opened.terminate()
                Task.detached {
                    _ = await wait({ opened.isTerminated }, until: { !question.isUp })
                    await close(opened)
                    turn.signal()
                }
            } else { await close(opened) }
        }
        return answer
    }

    /// Someone who starts using Music meanwhile brings it out of hiding, and keeps it.
    /// Music takes a few seconds to open, hide and then act on a request to close.
    private static func close(_ music: NSRunningApplication) async {
        for i in 0..<150 where !music.isTerminated {
            let isNew = music.launchDate.map { Date().timeIntervalSince($0) < 15 } ?? false
            if music.isActive || (!music.isHidden && !isNew) { return }
            if music.isHidden, music.isFinishedLaunching, i % 10 == 0 { music.terminate() }
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    private final class Question: @unchecked Sendable {
        let lock = NSLock()
        var isOpen = false, isAnswered = false
        var isUp: Bool { lock.withLock { isOpen } }
    }
    private static let latest = OSAllocatedUnfairLock<Question?>(initialState: nil)

    private static func ask(_ ids: [String], _ question: Question, _ cancelled: () -> Bool, _ waiting: (Syncer.Progress.Wait?) -> Void, _ found: (String, Data) -> Void, _ done: ([String]) -> Void) async -> Answer {
        let place = FileManager.default.temporaryDirectory.appendingPathComponent("iPodSim-covers-" + UUID().uuidString)
        guard (try? FileManager.default.createDirectory(at: place, withIntermediateDirectories: false)) != nil else { return .failed }
        defer { try? FileManager.default.removeItem(at: place) }
        // Checking can hang while the Mac's question is open, so it has its own thread and does not hold up Stop.
        Thread.detachNewThread {
            let music = NSAppleEventDescriptor(bundleIdentifier: bundle)
            func check(asks: Bool) -> OSStatus { withExtendedLifetime(music) { AEDeterminePermissionToAutomateTarget(music.aeDesc, typeWildCard, typeWildCard, asks) } }
            if check(asks: false) == OSStatus(errAEEventWouldRequireUserConsent) {
                question.lock.withLock { question.isOpen = true }
                _ = check(asks: true)
            }
            question.lock.withLock { question.isOpen = false; question.isAnswered = true }
        }
        guard await wait(cancelled, until: {
            let (isOpen, isAnswered) = question.lock.withLock { (question.isOpen, question.isAnswered) }
            waiting(isOpen ? .permission : .musicApp)
            return isAnswered
        }) else { return .cancelled }
        for from in stride(from: 0, to: ids.count, by: 25) {
            let part = Array(ids[from..<min(from + 25, ids.count)]), p = Process(), complaint = Pipe()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            p.arguments = ["-e", script, place.path] + part
            p.standardOutput = FileHandle.nullDevice; p.standardError = complaint
            guard (try? p.run()) != nil else { return .failed }
            guard await wait(cancelled, until: { !p.isRunning }) else { p.terminate(); return .cancelled }
            guard p.terminationStatus == 0 else {
                let text = String(decoding: complaint.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                log.error("The Music app did not answer: \(text, privacy: .public)")
                return text.contains("-1743") ? .refused : .failed
            }
            for id in part {
                let f = place.appendingPathComponent(id)
                if let d = try? Data(contentsOf: f), !d.isEmpty { found(id, d) }
                try? FileManager.default.removeItem(at: f)
            }
            waiting(nil)
            done(part)
        }
        return .complete
    }

    func summarize() { Self.log.info("Without a cover in the file: \(self.known) found in the Music library, \(self.marked) marked as having a cover, \(self.held) with one to read, \(self.given) covers given") }

    static func image(in folder: URL) -> Data? {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        for name in ["cover", "folder", "front", "album", "albumart"] {
            if let f = files.first(where: { $0.deletingPathExtension().lastPathComponent.lowercased() == name && ["jpg", "jpeg", "png", "heic"].contains($0.pathExtension.lowercased()) }) {
                return try? Data(contentsOf: f)
            }
        }
        return nil
    }

    /// The Mac may refuse, or have no Music library. Songs then stay without a cover.
    private static func load() -> [String: ITLibMediaItem]? {
        let l: ITLibrary
        do { l = try ITLibrary(apiVersion: "1.1") } catch { log.error("The Music library cannot be read: \(error.localizedDescription, privacy: .public)"); return nil }
        log.info("Music library: \(l.allMediaItems.count) items, \(l.allMediaItems.count { $0.location != nil }) with a file, \(l.allMediaItems.count { $0.hasArtworkAvailable }) with a cover")
        return Dictionary(l.allMediaItems.compactMap { i in i.location.map { (place($0), i) } }, uniquingKeysWith: { a, _ in a })
    }
    /// Accents can be stored in two ways, so both sides use the same one.
    private static func place(_ u: URL) -> String { u.standardizedFileURL.path.precomposedStringWithCanonicalMapping }

    static func key(_ d: Data) -> String { SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined() }
}
