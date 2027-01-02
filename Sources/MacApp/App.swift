import SwiftUI

@main
struct IPodSimulatorApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var store = Store.shared

    var body: some Scene {
        Window("iPods", id: "library") { LibraryView().environment(store) }
            .defaultSize(width: 860, height: 560)
            .windowResizability(.contentMinSize)
            .commands { MainCommands(store: store) }

        WindowGroup("iPod", id: "iPod", for: UUID.self) { $id in
            if let id, let r = store[id] { IPodWindow(id: id, last: r).environment(store) } else { Gone() }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(Layout(.whole, 1).window)
        .windowResizability(.contentMinSize)
        .restorationBehavior(.disabled)
        .commandsRemoved()

        WindowGroup("iPod Settings", id: "iPodSettings", for: UUID.self) { $id in
            if let id, let r = store[id] { IPodSettings(id: id, last: r).environment(store) } else { Gone() }
        }
        .windowResizability(.contentSize)
        .restorationBehavior(.disabled)
        .commandsRemoved()

        Window("iPod classic", id: "classic") { ClassicWindow() }
            .windowStyle(.hiddenTitleBar)
            .defaultSize(Layout(.whole, 1).window)
            .windowResizability(.contentMinSize)
            .restorationBehavior(.disabled)
            .defaultLaunchBehavior(.suppressed)
            .commandsRemoved()

        Window("Controls", id: "controls") { ControlsView() }
            .windowResizability(.contentSize)
            .restorationBehavior(.disabled)
            .defaultLaunchBehavior(.suppressed)
            .commandsRemoved()

        Settings { AppSettings().environment(store) }
    }
}

/// Closes a window whose iPod is no longer there.
private struct Gone: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View { Color.clear.frame(width: 200, height: 100).onAppear { dismiss() } }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ n: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = false
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        MainActor.assumeIsolated { Store.shared.syncAtLaunch() }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ a: NSApplication) -> Bool { false }
    func applicationShouldTerminate(_ a: NSApplication) -> NSApplication.TerminateReply {
        MainActor.assumeIsolated { Store.shared.suspendAll { a.reply(toApplicationShouldTerminate: true) } }
        return .terminateLater
    }
}

extension FocusedValues {
    /// The iPod whose window is in front.
    @Entry var session: Session?
    /// The iPod selected in the library, or the one in front.
    @Entry var chosen: UUID?
    @Entry var newIPod: (() -> Void)?
}

struct MainCommands: Commands {
    let store: Store
    @FocusedValue(\.session) private var session
    @FocusedValue(\.chosen) private var chosen
    @FocusedValue(\.newIPod) private var newIPod
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New iPod\u{2026}", systemImage: "plus") { if let newIPod { newIPod() } else { Hub.shared.wantsNew = true; openWindow(id: "library") } }
                .keyboardShortcut("n")
            Button("Show Library", systemImage: "square.grid.2x2") { openWindow(id: "library") }.keyboardShortcut("0")
        }
        CommandGroup(after: .newItem) {
            Divider()
            Button("Sync Now", systemImage: "arrow.triangle.2.circlepath") { if let chosen { store.sync(chosen) } }
                .keyboardShortcut("s", modifiers: [.command, .shift]).disabled(!canSync)
            Button("iPod Settings\u{2026}", systemImage: "gearshape") { if let chosen { openWindow(id: "iPodSettings", value: chosen) } }
                .keyboardShortcut("i").disabled(chosen == nil)
            Divider()
            Button("Rename\u{2026}", systemImage: "pencil") { Hub.shared.renaming = chosen; openWindow(id: "library") }.disabled(chosen == nil)
            Button("Duplicate", systemImage: "plus.square.on.square") { if let chosen { store.duplicate(chosen) } }
                .keyboardShortcut("d").disabled(chosen.map(store.isBusy) ?? true)
            Button("Move to Trash\u{2026}", systemImage: "trash") { Hub.shared.deleting = chosen; openWindow(id: "library") }
                .keyboardShortcut(.delete).disabled(chosen.map(store.isBusy) ?? true)
            Button("Show in Finder", systemImage: "folder") { if let chosen { NSWorkspace.shared.activateFileViewerSelecting([store.folder(chosen)]) } }
                .keyboardShortcut("r", modifiers: [.command, .shift]).disabled(chosen == nil)
        }
        CommandGroup(replacing: .saveItem) {
            Button("Close", systemImage: "xmark") { (NSApp.keyWindow ?? NSApp.mainWindow)?.performClose(nil) }.keyboardShortcut("w")
            Button("Take Screenshot", systemImage: "camera") { session?.takeScreenshot() }
                .keyboardShortcut("s").disabled(session?.isOn != true)
        }
        CommandGroup(after: .pasteboard) {
            Button("Copy Screen", systemImage: "photo.on.rectangle") { session?.copyScreen() }
                .keyboardShortcut("c", modifiers: [.command, .shift]).disabled(session?.isOn != true)
        }
        CommandMenu("Controls") {
            ForEach(Control.Group.allCases, id: \.self) { g in
                if g != .move { Divider() }
                ForEach(Control.all.filter { $0.group == g && ![.volume, .controls].contains($0.action) }) { c in ControlItem(control: c, session: session) }
            }
            Divider()
            Button(soundOn ? "Mute" : "Unmute", systemImage: soundOn ? "speaker.slash" : "speaker.wave.2") { if let session { store.edit(session.id) { $0.sound.toggle() } } }
                .keyboardShortcut("m", modifiers: [.command, .shift]).disabled(session == nil)
        }
        CommandGroup(before: .toolbar) {
            ForEach([(1, "Actual Size"), (2, "Double Size"), (3, "Triple Size")], id: \.0) { k, title in
                Button(title) { session?.resize(k) }.keyboardShortcut(KeyEquivalent(Character("\(k)"))).disabled(session == nil)
            }
            Divider()
            Button(wheel ? "Hide Wheel" : "Show Wheel", systemImage: wheel ? "rectangle" : "ipod") { session?.showWheel(!wheel) }
                .keyboardShortcut("w", modifiers: [.command, .control]).disabled(session == nil)
            Divider()
        }
        CommandGroup(replacing: .help) {
            Button("iPod Controls", systemImage: Control.of(.controls).symbol) { openWindow(id: "controls") }
                .keyboardShortcut(Control.of(.controls).keys[0].equivalent!, modifiers: Control.of(.controls).keys[0].modifiers)
            Button("Show Introduction", systemImage: "hand.point.up.left") { Hints.shared.introducing = session?.id }.disabled(session == nil)
        }
    }
    private var wheel: Bool { session.flatMap { store[$0.id]?.body } != .large }
    private var soundOn: Bool { session.flatMap { store[$0.id]?.sound } ?? true }
    private var canSync: Bool { chosen.flatMap { store[$0] }.map { !$0.folders.isEmpty && store.syncs[$0.id]?.isRunning != true } ?? false }
}

private struct ControlItem: View {
    let control: Control, session: Session?
    var body: some View {
        let on = control.action == .hold && session?.hold == true || control.action == .pause && session?.paused == true
        Toggle(isOn: Binding(get: { on }, set: { _ in session?.perform(control.action) })) { Label(control.title, systemImage: control.symbol) }
            .keyboardShortcut(control.keys.first?.equivalent.map { KeyboardShortcut($0, modifiers: control.keys[0].modifiers) })
            .disabled(control.action == .pause ? session?.power != .on : session?.controllable != true)
    }
}

/// Lets the menu bar reach the library window, even before it exists.
@MainActor @Observable final class Hub {
    static let shared = Hub()
    var wantsNew = false
    var renaming: UUID?
    var deleting: UUID?
}
