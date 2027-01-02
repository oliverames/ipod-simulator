import IPodCore
import IPodImport
import IPodLibrary
import SwiftUI

/// The real iPods connected to this Mac.
@MainActor @Observable
final class RealIPods {
    static let shared = RealIPods()
    private(set) var all: [ConnectedIPod] = []
    /// The copy under way, or the last one while its sheet is up.
    private(set) var job: AddJob?
    @ObservationIgnored private var looking = 0

    init() {
        let c = NSWorkspace.shared.notificationCenter
        for n in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification, NSWorkspace.didRenameVolumeNotification] {
            c.addObserver(forName: n, object: nil, queue: .main) { _ in MainActor.assumeIsolated { RealIPods.shared.look() } }
        }
    }

    func look() {
        looking += 1
        let now = looking
        Task {
            let found = await Task.detached { ConnectedIPod.connected() }.value
            if now == looking { all = found }
        }
    }

    func add(_ offers: [GameOffer], keybag: ConnectedIPod.Keybag?, to iPod: ConnectedIPod) {
        guard job?.isRunning != true else { return }
        let j = AddJob()
        job = j
        j.start(offers, keybag, iPod) { [weak self] in self?.look() }
    }
    func clear() { if job?.isRunning != true { job = nil } }

    func eject(_ iPod: ConnectedIPod) async throws {
        try await Task.detached { try NSWorkspace.shared.unmountAndEjectDevice(at: iPod.volume) }.value
    }
}

@MainActor @Observable
final class AddJob {
    private(set) var progress = ConnectedIPod.Progress()
    private(set) var outcome: ConnectedIPod.Outcome?
    private(set) var isStopping = false
    fileprivate private(set) var hadKeybag = false
    var isRunning: Bool { outcome == nil }
    @ObservationIgnored private let stop = SyncJob.Flag()
    @ObservationIgnored private var after: [() -> Void] = []

    func cancel() { isStopping = true; stop.set() }
    func whenDone(_ f: @escaping () -> Void) { if isRunning { after.append(f) } else { f() } }

    fileprivate func start(_ offers: [GameOffer], _ keybag: ConnectedIPod.Keybag?, _ iPod: ConnectedIPod, done: @escaping () -> Void) {
        hadKeybag = keybag != nil
        let stop = stop
        let awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Copying games to an iPod")
        Task.detached(priority: .userInitiated) {
            var iPod = iPod
            let o = iPod.add(offers, keybag: keybag, cancelled: { stop.isSet }) { p in Task { @MainActor in self.progress = p } }
            await MainActor.run {
                ProcessInfo.processInfo.endActivity(awake)
                self.outcome = o
                done()
                self.after.forEach { $0() }; self.after = []
            }
        }
    }
}

/// Says that an iPod is connected, above the library.
struct RealIPodBar: View {
    @State private var real = RealIPods.shared
    @State private var adding: ConnectedIPod?

    var body: some View {
        VStack(spacing: 0) {
            ForEach(real.all) { p in
                HStack(spacing: 12) {
                    Image(systemName: "ipod").font(.title2).foregroundStyle(.tint)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(p.name).font(.headline).lineLimit(1)
                        Text("\(p.title), connected to this Mac").font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Add Games\u{2026}") { real.clear(); adding = p }
                }
                .padding(.horizontal, 20).padding(.vertical, 10)
                Divider()
            }
        }
        .background(.bar)
        .onAppear { real.look() }
        .sheet(item: $adding) { AddGamesSheet(iPod: $0) }
    }
}

private extension ConnectedIPod {
    var title: String { model.map { "\($0.title) (\($0.rawValue))" } ?? "iPod with video" }
}

private struct FoundKeybag: Identifiable, Equatable {
    let from: String, data: Data
    var id: Data { data }
}

private struct AddGamesSheet: View {
    /// The iPod as it was when the sheet opened. `now` is how it is.
    let iPod: ConnectedIPod
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var real = RealIPods.shared
    @State private var offers: [GameOffer]?
    @State private var chosen: Set<String> = []
    @State private var folders: [URL] = []
    @State private var picking = false
    @State private var ejecting = false
    @State private var problem: String?
    @State private var keybags: [FoundKeybag] = []
    @State private var keybag: Data?
    @State private var addsKeybag = true
    @State private var confirming = false

    private var now: ConnectedIPod? { real.all.first { $0.id == iPod.id } }
    /// Whether the chosen keybag differs from one that the iPod already has.
    private var replaces: Bool { keybag.map { k in now.map { $0.hasKeybag && !$0.hasSameKeybag(as: k) } ?? false } ?? false }
    private var keybagToAdd: Data? { addsKeybag ? keybag.flatMap { k in now?.hasSameKeybag(as: k) == false ? k : nil } : nil }
    private var selected: [GameOffer] { (offers ?? []).filter { chosen.contains($0.id) && now?.has($0.game) == false } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Add Games to \u{201C}\(iPod.name)\u{201D}").font(.title2.bold())
                Text("Only games and their keybag are added. Music, movies, photos, saved games and the games already on the iPod stay as they are.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }.padding(24)
            Divider()
            if let job = real.job { copying(job) } else { choose }
            Divider()
            buttons.padding(16)
        }
        .frame(width: 540, height: 560)
        .interactiveDismissDisabled(real.job?.isRunning == true)
        .task(id: folders) { await find() }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.folder], allowsMultipleSelection: true) { r in folders += (try? r.get()) ?? [] }
        .confirmationDialog("Replace the keybag on \u{201C}\(iPod.name)\u{201D}?", isPresented: $confirming) {
            Button("Replace and Add", role: .destructive) { begin() }
        } message: { Text("The iPod already has a different one. Games and videos that need it may stop playing. A copy of the old keybag is kept on this Mac.") }
    }

    private func begin() {
        guard let now else { return }
        let date = Date().formatted(.verbatim("\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)).\(minute: .twoDigits).\(second: .twoDigits)", timeZone: .current, calendar: .current))
        let backup = store.home.appendingPathComponent("iPod Keybags").appendingPathComponent("\(iPod.name) \(date)")
        real.add(selected, keybag: keybagToAdd.map { .init($0, replacingInto: replaces ? backup : nil) }, to: now)
    }

    // MARK: Choosing

    @ViewBuilder private var choose: some View {
        if now == nil {
            ContentUnavailableView("The iPod Is Not Connected", systemImage: "cable.connector.slash", description: Text("Connect it again. If it doesn\u{2019}t appear, turn on disk use for it in Finder."))
        } else if let offers, offers.isEmpty {
            ContentUnavailableView {
                Label("No Games Found", systemImage: "gamecontroller")
            } description: {
                Text("Games of your simulated iPods appear here. You can also choose a folder that holds click wheel games.")
            } actions: { Button("Choose Folder\u{2026}") { picking = true } }
        } else if let offers {
            Form {
                notes(offers)
                Section {
                    ForEach(offers) { o in
                        let there = now?.has(o.game) == true
                        Toggle(isOn: Binding(get: { there || chosen.contains(o.id) }, set: { if $0 { chosen.insert(o.id) } else { chosen.remove(o.id) } })) {
                            Text(o.game.name)
                            Text(there ? "Already on the iPod" : o.game.bytes.formatted(.byteCount(style: .file)))
                        }.toggleStyle(.checkbox).disabled(there)
                    }
                } header: {
                    HStack {
                        Text("Games")
                        Spacer()
                        Button("All") { chosen = Set(offers.map(\.id)) }.buttonStyle(.link)
                        Button("None") { chosen = [] }.buttonStyle(.link)
                    }
                }
            }.formStyle(.grouped)
        } else { ProgressView("Looking for games").frame(maxWidth: .infinity, maxHeight: .infinity) }
    }

    @ViewBuilder private func notes(_ offers: [GameOffer]) -> some View {
        let locked = offers.contains { $0.game.licensed }
        if let now, locked || now.isReadOnly || now.isTooOldForGames {
            Section {
                if now.isReadOnly { warning("This Mac can only read this iPod, so nothing can be added to it.") }
                if now.isTooOldForGames { warning("This iPod has software \(now.software ?? ""). Games need version 1.2 or later.") }
                if locked {
                    keybagRow(now)
                    Text("Games from the iTunes Store only start if the iPod has a keybag (IC-Info.sidb) that fits it and has their keys. The app can\u{2019}t check that in advance.").foregroundStyle(.secondary)
                }
            }.font(.callout)
        }
    }
    @ViewBuilder private func keybagRow(_ now: ConnectedIPod) -> some View {
        if keybags.count > 1 {
            Picker("Keybag", selection: $keybag) { ForEach(keybags) { Text($0.from).tag(Optional($0.data)) } }
        }
        if let keybag {
            if now.hasSameKeybag(as: keybag) { Label("The keybag is already on this iPod", systemImage: "key") }
            else if replaces { Toggle("Replace the different keybag on this iPod", isOn: $addsKeybag).toggleStyle(.checkbox) }
            else { Toggle("Copy the keybag too", isOn: $addsKeybag).toggleStyle(.checkbox) }
        } else if now.hasKeybag { Label("This iPod has a keybag", systemImage: "key") }
        else { warning("This iPod has no keybag, so these games won\u{2019}t start. If you have the file, choose the folder it is in.") }
    }
    private func warning(_ s: String) -> some View { Label(s, systemImage: "exclamationmark.triangle.fill").symbolRenderingMode(.multicolor) }

    /// Games in folders come before those on a simulated iPod's disk, which have to be taken off it first.
    private func find() async {
        let chosenFolders = folders, known = store.iPods.flatMap { $0.games.map(\.url) }
        let stored = store.iPods.filter { store.syncs[$0.id]?.isRunning != true }.flatMap { r in
            ((r.sync?.games ?? []) + (r.keptGames ?? [])).map { GameOffer($0, disk: store.disk(r.id).path) }
        }
        let found = await Task.detached { () -> [GameOffer] in
            var seen: Set<String> = []
            return ((chosenFolders + known).flatMap(Game.find).map { GameOffer($0) } + stored)
                .filter { $0.game.runsOnVideo && seen.insert($0.id).inserted }
                .sorted { $0.game.name.localizedStandardCompare($1.game.name) == .orderedAscending }
        }.value
        // A keybag comes from the chosen folders first, then from the games folders and disks of the simulated iPods.
        let disks = store.iPods.filter { store.syncs[$0.id]?.isRunning != true }.map { ($0.name, store.disk($0.id).path) }
        let bags = await Task.detached { () -> [FoundKeybag] in
            var out: [FoundKeybag] = []
            func take(_ from: String, _ d: Data?) { if let d, !d.isEmpty, !out.contains(where: { $0.data == d }) { out.append(FoundKeybag(from: from, data: d)) } }
            for f in chosenFolders + known { take(f.lastPathComponent, try? Data(contentsOf: f.appendingPathComponent("IC-Info.sidb"))) }
            for (name, path) in disks { take(name, try? FATVolume(DiskImage(path: path)).read(FATVolume.keybag)) }
            return out
        }.value
        guard !Task.isCancelled else { return }
        if bags != keybags {
            keybags = bags
            keybag = bags.first?.data
            addsKeybag = !replaces // replacing one is for the person to choose
        }
        let old = Set((offers ?? []).map(\.id))
        chosen.formUnion(found.map(\.id).filter { !old.contains($0) })
        offers = found
    }

    // MARK: Copying

    @ViewBuilder private func copying(_ job: AddJob) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            if let o = job.outcome {
                if let p = problem ?? o.problem { warning(p) }
                if !o.added.isEmpty { Label(o.added.count == 1 ? "1 game added" : "\(o.added.count) games added", systemImage: "checkmark.circle.fill").symbolRenderingMode(.multicolor).font(.headline) }
                if o.cancelled { Text("Stopped before everything was copied. You can add the rest again.\(job.hadKeybag ? " The keybag was not copied." : "")") }
                switch o.keybag {
                case .added?: Label("Keybag copied", systemImage: "key")
                case .replaced(let backup)?:
                    HStack { Label("Keybag replaced. The old one is kept on this Mac.", systemImage: "key"); Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([backup]) } }
                case .alreadyThere?, nil: EmptyView()
                }
                if !o.didNotFit.isEmpty { warning("No room for \(o.didNotFit.map(\.name).formatted())") }
                if o.problem != nil { Text("No part of an unfinished game is in the Games menu. You can add the rest again.").foregroundStyle(.secondary) }
                if o.added.contains(where: \.licensed) { Text("If a game is listed but doesn\u{2019}t start, the iPod\u{2019}s keybag has no key for it or doesn\u{2019}t fit this iPod.").foregroundStyle(.secondary) }
                if now != nil { Text("Eject the iPod before you disconnect it.\(o.added.isEmpty ? "" : " The games are in Extras, Games.")").foregroundStyle(.secondary) }
            } else {
                let p = job.progress
                ProgressView(value: Double(p.doneBytes), total: Double(max(1, p.totalBytes, p.doneBytes))) { Text(job.isStopping ? "Stopping" : "Copying games, \(p.done) of \(p.total)").monospacedDigit() }
                Text(p.current.isEmpty ? " " : p.current).font(.callout).foregroundStyle(.secondary)
                Text("Keep the iPod connected.").foregroundStyle(.secondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(24).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    @ViewBuilder private var buttons: some View {
        let job = real.job
        HStack {
            if job == nil {
                Button("Choose Folder\u{2026}") { picking = true }
                if let now {
                    let need = selected.reduce(0) { $0 + $1.game.bytes }
                    Text("\(need.formatted(.byteCount(style: .file))) of \(now.freeBytes.formatted(.byteCount(style: .file))) free").font(.callout).foregroundStyle(need > now.freeBytes ? .orange : .secondary)
                }
            }
            Spacer()
            if let job {
                if job.isRunning { Button("Stop") { job.cancel() }.keyboardShortcut(.cancelAction).disabled(job.isStopping) }
                else {
                    if now != nil { Button("Eject") { eject() }.disabled(ejecting) }
                    Button("Done") { dismiss(); real.clear() }.keyboardShortcut(.defaultAction)
                }
            } else {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(selected.isEmpty && keybagToAdd != nil ? "Add Keybag" : selected.count == 1 ? "Add 1 Game" : "Add \(selected.count) Games") { if replaces, keybagToAdd != nil { confirming = true } else { begin() } }
                    .keyboardShortcut(.defaultAction).disabled(selected.isEmpty && keybagToAdd == nil || now?.isReadOnly != false)
            }
        }
    }

    private func eject() {
        ejecting = true
        Task {
            defer { ejecting = false }
            do { try await real.eject(iPod); dismiss(); real.clear() }
            catch { problem = "The iPod could not be ejected: \(error.localizedDescription)" }
        }
    }
}
