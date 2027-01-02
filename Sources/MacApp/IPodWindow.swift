import IPodCore
import SwiftUI

struct IPodWindow: View {
    let id: UUID, last: IPodRecord
    @Environment(Store.self) private var store
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var hints = Hints.shared
    @State private var fullScreen = false
    @State private var pointer = Pointer()

    var body: some View {
        let s = store.session(id), r = store[id] ?? last
        // They stay for as long as there is something to do with them.
        let shown = pointer.awake || s.power != .on || s.paused || NSWorkspace.shared.isVoiceOverEnabled || NSApp.isFullKeyboardAccessEnabled
        let least = Layout(r.body, Session.smallest(r.body)).window
        GeometryReader { g in
            if fullScreen { wide(s, r, shown) } else { floating(s, r, shown, s.changing ?? Layout(r.body, fitting: g.size)) }
        }
        .ignoresSafeArea()
        .frame(minWidth: least.width, minHeight: least.height)
        .background { PointerWatch(pointer: pointer) }
        .animation(still ? .easeOut(duration: 0.2) : .smooth(duration: 0.35), value: shown)
        .navigationTitle(r.name)
        .containerBackground(.clear, for: .window)
        .windowFullScreenBehavior(.enabled)
        .focusedSceneValue(\.session, s)
        .focusedSceneValue(\.chosen, id)
        .sheet(isPresented: Binding(get: { hints.introducing == id }, set: { if !$0 { hints.finishIntroduction() } })) { Introduction() }
        .onAppear { s.pointer = pointer; s.start(); DispatchQueue.main.async { s.showFrame(shown) } }
        .onDisappear { s.suspend() }
        .onChange(of: shown) { s.showFrame(shown) }
        .onChange(of: fullScreen) { pointer.fullScreen = fullScreen }
        .onChange(of: s.power) { if s.power == .on { pointer.stir(for: 4); firstTips(r) } }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willEnterFullScreenNotification)) { if $0.object as? NSWindow === s.screen.window { fullScreen = true } }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didExitFullScreenNotification)) { if $0.object as? NSWindow === s.screen.window { fullScreen = false; s.resize(r.scale, animate: false) } }
    }

    private func floating(_ s: Session, _ r: IPodRecord, _ shown: Bool, _ l: Layout) -> some View {
        let paint = r.paint
        return VStack(spacing: 0) {
            TitleBar(name: r.name, status: s.power == .on && !s.paused && !s.hold ? nil : s.statusText)
                .opacity(shown ? 1 : 0).allowsHitTesting(shown).accessibilityHidden(!shown)
                .frame(width: l.body.width, height: Layout.plate).padding(.top, Layout.top).padding(.bottom, Layout.gap)
            IPodFront(layout: l, paint: paint, press: { s.perform($0, down: $1) }, turn: { s.turn($0) }) {
                ScreenHost(session: s).overlay { Notice(session: s, id: id) }
            }
            .overlay { Corners(session: s, shape: r.body) }
            VStack(spacing: 10) {
                // On the whole iPod, the wheel already plays, pauses and skips.
                ZStack { if shown { ControlBar(session: s, id: id, r: r, axis: .horizontal, playback: l.shape == .large, narrow: l.shape == .large && l.body.width < 420) } }.frame(height: Layout.bar)
                Message(session: s, id: id).frame(minHeight: Layout.message, alignment: .top)
            }
            .padding(.top, Layout.gap + (paint == nil ? 0 : 4))
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .frame(width: l.window.width, height: l.window.height)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// Full screen: the picture as large as it goes, with the controls beside it.
    private func wide(_ s: Session, _ r: IPodRecord, _ shown: Bool) -> some View {
        ZStack {
            Color.black
            ScreenHost(session: s).overlay { Notice(session: s, id: id) }
            HStack { Spacer(); if shown { ControlBar(session: s, id: id, r: r, axis: .vertical, playback: true) } }.padding(16)
            VStack { Spacer(); Message(session: s, id: id) }.padding(24)
        }
        .environment(\.colorScheme, .dark)
    }

    private func firstTips(_ r: IPodRecord) {
        Task {
            try? await Task.sleep(for: .seconds(4))
            if r.folders.isEmpty && r.isEmpty { hints.offer(.music, id) }
            else if store.session(id).resumed { hints.offer(.resume, id) } else { hints.offer(.scroll, id) }
        }
    }
}

extension IPodRecord {
    var body: BodyShape { shape ?? .whole }
    var paint: Paint? { switch finish ?? .white { case .glass: nil; case .white: .white; case .black: .black } }
    var contentText: String {
        func text(_ n: Int, _ one: String) -> String? { n == 0 ? nil : n == 1 ? "1 \(one)" : "\(n.formatted()) \(one)s" }
        if isEmpty { return "Nothing copied yet" }
        return [text(sync?.songs ?? 0, "song"), text(sync?.movies ?? 0, "movie"), text(sync?.photos ?? 0, "photo"), text(sync?.games.count ?? 0, "game")]
            .compactMap { $0 }.joined(separator: ", ")
    }
    /// Whether no sync has put anything on it.
    var isEmpty: Bool { (sync?.songs ?? 0) + (sync?.movies ?? 0) + (sync?.photos ?? 0) + (sync?.games.count ?? 0) == 0 }
    var freeText: String? { totalBytes > 0 ? "\((totalBytes - usedBytes).formatted(.byteCount(style: .file))) free" : nil }
}

/// What stands in for the screen while the iPod itself has nothing to show.
private struct Notice: View {
    let session: Session, id: UUID
    @Environment(Store.self) private var store
    @State private var choosing = false

    var body: some View {
        VStack(spacing: 10) {
            if let job = store.syncs[id], job.isRunning, !session.isOn {
                Text(job.title).font(.headline).monospacedDigit()
                ProgressView(value: job.fraction).frame(width: 220).id(job.fraction == nil)
                Text(job.progress.current.isEmpty ? " " : job.progress.current).foregroundStyle(.secondary).lineLimit(1)
                Button("Stop") { job.cancel() }
            } else {
                switch session.power {
                case .on:
                    if session.paused {
                        Button { session.perform(.pause) } label: { Label("Resume", systemImage: "play.fill").font(.title3).padding(.horizontal, 16).padding(.vertical, 9).background(.black.opacity(0.7), in: .capsule) }
                            .buttonStyle(.plain).foregroundStyle(.white).help(Control.of(.pause).tooltip)
                    }
                case .starting: wait(session.resetting ? "Restarting" : "Starting")
                case .saving: wait("Saving")
                case .off: EmptyView()
                case .failed(let why):
                    Image(systemName: "exclamationmark.triangle").font(.largeTitle).foregroundStyle(.yellow)
                    Text("The iPod Could Not Start").font(.headline)
                    Text(why).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    HStack {
                        if let m = store[id]?.model, !store.shelf.has(m) { Button("Get the Software\u{2026}") { choosing = true } }
                        Button("Try Again") { session.start() }.keyboardShortcut(.defaultAction)
                    }.padding(.top, 4)
                }
            }
        }
        .padding(16).frame(maxWidth: 340)
        .environment(\.colorScheme, .dark) // it always sits on the black screen
        .sheet(isPresented: $choosing) {
            if let m = store[id]?.model { SoftwareSheet(model: m) { session.start() } }
        }
    }
    private func wait(_ t: String) -> some View {
        HStack(spacing: 8) { ProgressView().controlSize(.small); Text(t).foregroundStyle(.secondary) }.accessibilityElement(children: .combine)
    }
}

extension Session {
    /// The smallest body worth using.
    static func smallest(_ shape: BodyShape) -> CGFloat { shape == .whole ? 0.75 : 1 }

    /// Shows the screen at `k` times its size, or as large as this display allows.
    func resize(_ k: Int, animate: Bool = true) {
        Store.shared.edit(id) { $0.scale = k }
        guard let w = screen.window, !w.styleMask.contains(.fullScreen), let shape = Store.shared[id]?.body else { return }
        w.setFrame(Self.frame(layout(shape, k, w).window, in: w), display: true, animate: animate && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }
    private func layout(_ shape: BodyShape, _ k: Int, _ w: NSWindow) -> Layout {
        let fit = w.screen.map { Layout(shape, fitting: $0.visibleFrame.size).k } ?? 3
        return Layout(shape, max(Self.smallest(shape), min(CGFloat(k), fit)))
    }
    /// Around the window's center, but on the display.
    private static func frame(_ size: CGSize, in w: NSWindow) -> NSRect {
        var f = NSRect(x: w.frame.midX - size.width / 2, y: w.frame.midY - size.height / 2, width: size.width, height: size.height)
        if let room = w.screen?.visibleFrame { f.origin.x = max(room.minX, min(f.origin.x, room.maxX - f.width)); f.origin.y = max(room.minY, min(f.origin.y, room.maxY - f.height)) }
        return f
    }

    /// Without its wheel the iPod is only its screen, which grows into the room.
    func showWheel(_ on: Bool) {
        let shape: BodyShape = on ? .whole : .large
        guard changing == nil, let r = Store.shared[id], r.body != shape else { return }
        guard let w = screen.window, !w.styleMask.contains(.fullScreen) else { Store.shared.edit(id) { $0.shape = shape }; return }
        let from = Layout(r.body, fitting: w.frame.size), to = layout(shape, r.scale, w), end = Self.frame(to.window, in: w)
        // The clear window holds both sizes while the iPod inside it changes from one to the other.
        let both = CGSize(width: max(w.frame.width, to.window.width), height: max(w.frame.height, to.window.height))
        changing = from
        Store.shared.edit(id) { $0.shape = shape }
        w.setFrame(NSRect(x: w.frame.midX - both.width / 2, y: w.frame.midY - both.height / 2, width: both.width, height: both.height), display: false)
        // Settle into the larger window before it is drawn, so that the iPod does not jump.
        w.contentView?.layoutSubtreeIfNeeded()
        w.displayIfNeeded()
        DispatchQueue.main.async {
            withAnimation(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil : .smooth(duration: 0.45)) { self.changing = to } completion: {
                w.setFrame(end, display: true, animate: abs(end.midX - w.frame.midX) + abs(end.midY - w.frame.midY) > 1)
                self.changing = nil
            }
        }
    }

    /// The window itself is clear, so that only the iPod and its controls are seen.
    func dress(_ w: NSWindow) {
        w.clear()
        if let r = Store.shared[id] { DispatchQueue.main.async { self.resize(r.scale, animate: false) } }
    }
    /// The close, minimize and full screen buttons come and go with the controls.
    func showFrame(_ on: Bool) {
        guard let w = screen.window else { return }
        let fade = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        NSAnimationContext.runAnimationGroup {
            $0.duration = fade ? 0.3 : 0
            // Never quite zero: the Mac disables a button it cannot see, and Close needs it.
            for b in [.closeButton, .miniaturizeButton, .zoomButton] as [NSWindow.ButtonType] {
                w.standardWindowButton(b)?.animator().alphaValue = on || w.styleMask.contains(.fullScreen) ? 1 : 0.01
            }
        }
    }

    func copyScreen() {
        guard let image = screen.picture(Screenshots.scale) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([NSImage(cgImage: image, size: ScreenView.native)])
    }
    /// Saves exactly what the iPod shows: its own pixels, without the light, the pause or the window.
    func takeScreenshot() {
        guard let image = screen.picture(Screenshots.scale) else { return }
        do {
            let url = try Screenshots.save(image)
            screen.flash()
            let shot = Shot(url: url, picture: NSImage(cgImage: image, size: ScreenView.native))
            self.shot = shot
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { if self.shot == shot { self.shot = nil } }
        } catch { if let w = screen.window { NSAlert(error: error).beginSheetModal(for: w) } }
    }
}

struct Shot: Equatable { let url: URL, picture: NSImage }

/// Where screenshots go, and how large they are.
enum Screenshots {
    static let sizeKey = "screenshotScale", folderKey = "screenshotFolder"
    static var scale: Int { let k = UserDefaults.standard.integer(forKey: sizeKey); return k == 0 ? 4 : k }
    @MainActor static var folder: URL {
        if let p = UserDefaults.standard.string(forKey: folderKey), !p.isEmpty { return URL(fileURLWithPath: p) }
        if ProcessInfo.processInfo.environment["IPODSIM_HOME"] != nil { return Store.shared.home.appendingPathComponent("Screenshots") }
        return FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask)[0]
    }
    @MainActor static func save(_ image: CGImage) throws -> URL {
        guard let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        let base = "iPod Screenshot " + f.string(from: Date())
        var url = folder.appendingPathComponent(base + ".png"), n = 2
        while FileManager.default.fileExists(atPath: url.path) { url = folder.appendingPathComponent("\(base) \(n).png"); n += 1 }
        try png.write(to: url, options: .withoutOverwriting)
        return url
    }
}

extension NSWindow {
    func clear() {
        isOpaque = false; backgroundColor = .clear; hasShadow = false
        titlebarAppearsTransparent = true; titleVisibility = .hidden
        isMovableByWindowBackground = false
    }
}

/// The iPod classic, which cannot start yet and says so.
struct ClassicWindow: View {
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        GeometryReader { g in
            VStack(spacing: 0) {
                TitleBar(name: "iPod classic", status: nil).frame(width: Layout(.whole, fitting: g.size).body.width, height: Layout.plate).padding(.top, Layout.top).padding(.bottom, Layout.gap)
                IPodFront(layout: Layout(.whole, fitting: g.size), paint: .silver) {
                    VStack(spacing: 12) {
                        Text("The classic can\u{2019}t start yet").font(.system(size: 22, weight: .semibold))
                        Text("Apple\u{2019}s download needs a key that only a real iPod classic has. The 2005 and 2006 iPods work now.")
                            .font(.system(size: 16)).foregroundStyle(.white.opacity(0.85)).fixedSize(horizontal: false, vertical: true)
                        Button("Set Up One of Those\u{2026}") { Hub.shared.wantsNew = true; openWindow(id: "library") }.buttonStyle(.borderedProminent).controlSize(.large)
                    }
                    .multilineTextAlignment(.center)
                    .padding(18).frame(maxWidth: .infinity, maxHeight: .infinity).environment(\.colorScheme, .dark)
                    .background(.black, in: .rect(cornerRadius: 8))
                }
                Spacer(minLength: 0)
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .ignoresSafeArea()
        .frame(minWidth: Layout(.whole, 0.9).window.width, minHeight: Layout(.whole, 0.9).window.height)
        .containerBackground(.clear, for: .window)
        .background { WindowSetup() }
    }
    private struct WindowSetup: NSViewRepresentable {
        final class V: NSView { override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); window?.clear() } }
        func makeNSView(context: Context) -> V { V() }
        func updateNSView(_ v: V, context: Context) {}
    }
}
