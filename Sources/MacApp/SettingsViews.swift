import IPodImport
import IPodLibrary
import IPodCore
import SwiftUI

/// The settings of one iPod.
struct IPodSettings: View {
    let id: UUID, last: IPodRecord
    @Environment(Store.self) private var store
    @State private var tab = Tab.general
    enum Tab: Hashable { case general, music, movies, photos, games, controls }

    var body: some View {
        let r = Binding<IPodRecord>(get: { store[id] ?? last }, set: { new in store.edit(id) { $0 = new } })
        TabView(selection: $tab) {
            SwiftUI.Tab("General", systemImage: "gearshape", value: Tab.general) { General(r: r).frame(height: 500) }
            SwiftUI.Tab("Music", systemImage: "music.note", value: Tab.music) { MusicTab(r: r).frame(height: 500) }
            SwiftUI.Tab("Movies", systemImage: "film", value: Tab.movies) { MoviesTab(r: r).frame(height: 500) }
            SwiftUI.Tab("Photos", systemImage: "photo.on.rectangle", value: Tab.photos) { PhotosTab(r: r).frame(height: 500) }
            SwiftUI.Tab("Games", systemImage: "gamecontroller", value: Tab.games) { GamesTab(r: r).frame(height: 500) }
            SwiftUI.Tab("Controls", systemImage: "computermouse", value: Tab.controls) { ControlsTab(r: r).frame(height: 500) }
        }
        .formStyle(.grouped)
        .frame(width: 560)
        .navigationTitle("\(r.wrappedValue.name) Settings")
        .focusedSceneValue(\.chosen, id)
    }
}

private struct General: View {
    @Binding var r: IPodRecord
    @Environment(Store.self) private var store
    @State private var name = ""
    @State private var erasing = false

    var body: some View {
        Form {
            Section {
                TextField("Name", text: $name).onSubmit { store.rename(r.id, name) }
                LabeledContent("Model", value: "\(r.model.title) (\(r.model.rawValue)), \(r.capacity) GB")
                LabeledContent("Software", value: "Version \(Software.of(r.model).version)")
                LabeledContent("Serial number") { Text(r.identity.serial).textSelection(.enabled) }.help("Made up by this app for this iPod")
            }
            Section("Storage") { StorageBar(r: r) }
            Section("Display and sound") {
                Toggle("Show the wheel", isOn: Binding(get: { r.body == .whole }, set: { on in
                    if let s = store.sessions[r.id], s.screen.window != nil { s.showWheel(on) } else { r.shape = on ? .whole : .large }
                }))
                Picker("Finish", selection: Binding(get: { r.finish ?? .white }, set: { r.finish = $0 })) { ForEach(Finish.allCases, id: \.self) { Text($0.title).tag($0) } }
                Picker("Screen size", selection: Binding(get: { r.scale }, set: { k in r.scale = k; store.sessions[r.id]?.resize(k) })) {
                    Text("Actual").tag(1); Text("Double").tag(2); Text("Triple").tag(3)
                }
                Toggle("Sound", isOn: $r.sound)
                Slider(value: $r.volume, in: 0...1) { Text("Volume on this Mac") } minimumValueLabel: { Image(systemName: "speaker") } maximumValueLabel: { Image(systemName: "speaker.wave.3") }
                    .disabled(!r.sound)
            }
            Section {
                HStack {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([store.folder(r.id)]) }
                    Spacer()
                    Button("Erase This iPod\u{2026}", role: .destructive) { erasing = true }.disabled(store.syncs[r.id]?.isRunning == true)
                }
            }
        }
        .onAppear { name = r.name }
        .onDisappear { store.rename(r.id, name) }
        .confirmationDialog("Erase everything on \u{201C}\(r.name)\u{201D}?", isPresented: $erasing) {
            Button("Erase", role: .destructive) { store.erase(r.id) }
        } message: { Text("It starts over with an empty disk. The old disk moves to the Trash. Your folders stay chosen, so you can sync again.") }
    }
}

private struct StorageBar: View {
    let r: IPodRecord
    var body: some View {
        let used = Double(r.usedBytes) / Double(max(1, r.totalBytes))
        VStack(alignment: .leading, spacing: 6) {
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(.quaternary)
                    Capsule().fill(used > 0.95 ? AnyShapeStyle(.orange) : AnyShapeStyle(.tint)).frame(width: r.usedBytes == 0 ? 0 : max(8, g.size.width * used))
                }
            }.frame(height: 8)
            HStack { Text("\(r.usedBytes.formatted(.byteCount(style: .file))) used"); Spacer(); Text(r.freeText ?? "") }.font(.callout).foregroundStyle(.secondary)
        }.padding(.vertical, 4).accessibilityElement(children: .combine)
    }
}

/// Sync Now with its progress, and how the last sync went.
private struct SyncSection: View {
    @Binding var r: IPodRecord
    @Environment(Store.self) private var store
    var body: some View {
        let job = store.syncs[r.id].flatMap { $0.isRunning ? $0 : nil }
        Section {
            Toggle("Sync when these folders change", isOn: $r.syncsByItself)
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    if let job {
                        ProgressView(value: job.fraction) { Text(job.title).monospacedDigit() }.id(job.fraction == nil)
                        Text(job.detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    } else if let s = r.sync {
                        if let p = s.problem { Label(p, systemImage: "exclamationmark.triangle.fill").symbolRenderingMode(.multicolor) }
                        Text("Last synced \(s.date.formatted(.relative(presentation: .named)))")
                        Text(summary(s)).font(.caption).foregroundStyle(.secondary)
                    } else { Text("Not synced yet").foregroundStyle(.secondary) }
                }
                Spacer()
                if let job { Button("Stop") { job.cancel() } }
                else { Button("Sync Now") { store.sync(r.id) }.disabled(r.folders.isEmpty).help("Sync now (\u{21E7}\u{2318}S)") }
            }
        } footer: {
            if store.sessions[r.id]?.isOn == true { Text("The iPod is on. It is put away while it syncs, then starts again.").font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading) }
        }
    }
    private func summary(_ s: IPodRecord.Sync) -> String {
        var t = [r.contentText]
        if s.converted > 0 { t.append("\(s.converted.formatted()) converted") }
        if !s.skipped.isEmpty { t.append("\(s.skipped.count.formatted()) skipped") }
        return t.joined(separator: ", ")
    }
}

private struct Skipped: View {
    let items: [Syncer.Skipped]
    @State private var open: Set<String> = []
    var body: some View {
        if !items.isEmpty {
            Section("Skipped files") {
                ForEach(Dictionary(grouping: items, by: \.reason).sorted { $0.value.count > $1.value.count }, id: \.key) { why, files in
                    DisclosureGroup(isExpanded: Binding(get: { open.contains(why) }, set: { if $0 { open.insert(why) } else { open.remove(why) } })) {
                        ForEach(files.prefix(200), id: \.self) { f in
                            HStack {
                                Text(f.name).lineLimit(1).truncationMode(.middle)
                                Spacer()
                                Button("Show \(f.name) in Finder", systemImage: "arrow.forward.circle") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: f.path)]) }
                                    .labelStyle(.iconOnly).buttonStyle(.borderless).help("Show in Finder")
                            }.font(.callout)
                        }
                        if files.count > 200 { Text("and \((files.count - 200).formatted()) more").foregroundStyle(.secondary) }
                    } label: { LabeledContent(why, value: files.count.formatted()) }
                }
            }
        }
    }
}

private struct MusicTab: View {
    @Binding var r: IPodRecord
    @Environment(Store.self) private var store
    var body: some View {
        Form {
            FolderSection(title: "Folders", hint: "Songs are copied onto the iPod. Your own files are only read.", kind: .music, folders: $r.music, capacity: r.capacity, isSyncing: store.syncs[r.id]?.isRunning == true)
            SyncSection(r: $r)
            Section("Storage") { StorageBar(r: r) }
            Skipped(items: r.skipped(.music))
        }
    }
}

private struct MoviesTab: View {
    @Binding var r: IPodRecord
    @Environment(Store.self) private var store
    var body: some View {
        Form {
            FolderSection(title: "Folders", hint: FolderSection.movieHint, kind: .movies, folders: $r.movies, capacity: r.capacity, isSyncing: store.syncs[r.id]?.isRunning == true)
            SyncSection(r: $r)
            Section("Storage") { StorageBar(r: r) }
            Skipped(items: r.skipped(.movies))
        }
    }
}

private struct PhotosTab: View {
    @Binding var r: IPodRecord
    @Environment(Store.self) private var store
    var body: some View {
        Form {
            FolderSection(title: "Folders", hint: FolderSection.photoHint, kind: .photos, folders: $r.photos, capacity: r.capacity, isSyncing: store.syncs[r.id]?.isRunning == true)
            SyncSection(r: $r)
            Section("Storage") { StorageBar(r: r) }
            Skipped(items: r.skipped(.photos))
        }
    }
}

private extension IPodRecord {
    func skipped(_ kind: Syncer.Kind) -> [Syncer.Skipped] {
        // Syncs from before movies and photos say no kind, and were of music or games.
        (sync?.skipped ?? []).filter { s in (s.kind ?? (games.contains { s.path.hasPrefix($0.url.path) } ? .games : .music)) == kind }
    }
}

private struct GamesTab: View {
    @Binding var r: IPodRecord
    @Environment(Store.self) private var store
    @State private var pickingKeybag = false

    var body: some View {
        let games = r.sync?.games ?? [], keybag = store.keybags[r.id]
        Form {
            FolderSection(title: "Folders", hint: "Choose a folder that holds click wheel games in the form iTunes stored them on an iPod.", kind: .games, folders: $r.games, capacity: r.capacity, isSyncing: store.syncs[r.id]?.isRunning == true)
            SyncSection(r: $r)
            if !games.isEmpty {
                Section {
                    if games.contains(where: \.licensed) {
                        Label(explanation(keybag), systemImage: "info.circle")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    ForEach(games) { g in
                        LabeledContent { status(g.access(keybag: keybag)).font(.callout) } label: {
                            Text(g.name)
                            Text("Version \(g.version), \(g.bytes.formatted(.byteCount(style: .file)))")
                        }
                    }
                } header: { Text("On this iPod") }
            }
            if !games.isEmpty {
                Section {
                    Button("Add Keybag Folder\u{2026}") { pickingKeybag = true }
                        .fileImporter(isPresented: $pickingKeybag, allowedContentTypes: [.folder], allowsMultipleSelection: false) { result in
                            guard let urls = try? result.get(), let url = urls.first else { return }
                            let ic = url.appendingPathComponent("IC-Info.sidb")
                            guard FileManager.default.fileExists(atPath: ic.path) else {
                                store.problem = "IC-Info.sidb not found in \(url.lastPathComponent)"
                                return
                            }
                            Task {
                                do { try await store.installPreservedKeybag(r.id, archiveDir: url) }
                                catch { store.problem = "The keybag was not installed: \(error.localizedDescription)." }
                            }
                        }
                        .labelStyle(.iconOnly)
                        .help("Select the archive folder that holds the game folders plus IC-Info.sidb.")
                } header: { Text("Keybag") } footer: {
                    if store.syncs[r.id]?.isRunning == true { Text("A keybag you choose now is added when the sync is done.") }
                }
            }
            Skipped(items: r.skipped(.games))
        }
        .task(id: Check(iPod: r.id, isBusy: store.isBusy(r.id))) { await store.checkKeybag(r.id) }
    }

    /// The disk is looked at again for another iPod, after each sync and after the iPod has run, because its software can remove a keybag.
    private struct Check: Equatable { let iPod: UUID, isBusy: Bool }

    @ViewBuilder private func status(_ a: Game.Access) -> some View {
        switch a {
        case .ready: Text("Ready")
        case .needsKeybag: Label("Needs a keybag", systemImage: "lock")
        case .keybagInstalled: Label("Keybag installed", systemImage: "key")
        case .unknown: Label("Locked to an account", systemImage: "lock")
        }
    }
    private func explanation(_ keybag: Bool?) -> String {
        let why = "Games from the iTunes Store are locked to an account, and the iPod\u{2019}s software only opens them with a matching keybag file, IC-Info.sidb. "
        let state = switch keybag {
        case true?: "This iPod has a keybag. The app can\u{2019}t tell whether it matches these games. If it doesn\u{2019}t, they are listed in the Games menu but won\u{2019}t start."
        case false?: "This iPod doesn\u{2019}t have one, so they are listed in the Games menu but won\u{2019}t start."
        case nil: "Without one they are listed in the Games menu but won\u{2019}t start."
        }
        return why + state
    }
}

private struct ControlsTab: View {
    @Binding var r: IPodRecord
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Form {
            Section("Scrolling") {
                Slider(value: $r.scrollSpeed, in: 0.4...2.5) { Text("Trackpad speed") } minimumValueLabel: { Image(systemName: "tortoise") } maximumValueLabel: { Image(systemName: "hare") }
                Toggle("Reverse direction", isOn: $r.reversed)
            }
            Section {
                Toggle("Swipe sideways to select and go back", isOn: $r.swipes)
            } header: { Text("Trackpad") } footer: { Text("Swipe left for Select and right for Menu. Clicks and keys always work.").font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading) }
            Section("Keys and buttons") {
                ForEach(Control.all.filter { !$0.keys.flatMap(\.codes).isEmpty }) { c in LabeledContent(c.title) { Keys(control: c) } }
                Button("Show All Controls") { openWindow(id: "controls") }
            }
        }
    }
}

/// Settings that belong to the app rather than to one iPod.
struct AppSettings: View {
    @Environment(Store.self) private var store
    @State private var hints = Hints.shared
    @State private var getting: Model?
    @State private var refresh = 0
    @AppStorage(Screenshots.sizeKey) private var shotScale = 4
    @AppStorage(Screenshots.folderKey) private var shotFolder = ""

    private func chooseShotFolder() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = true; p.directoryURL = Screenshots.folder; p.prompt = "Choose"
        if p.runModal() == .OK, let u = p.url { shotFolder = u.path }
    }

    var body: some View {
        Form {
            Section {
                ForEach(Model.allCases.reversed(), id: \.self) { m in
                    let has = store.shelf.has(m)
                    LabeledContent {
                        if has { Button("Remove") { try? store.shelf.remove(m); refresh += 1 }.disabled(store.iPods.contains { $0.model == m }).help("Moves the software to the Trash. An iPod that uses it needs it to start.") }
                        else { Button("Get\u{2026}") { getting = m } }
                    } label: {
                        Text("\(m.title) (\(m.rawValue))")
                        Text(has ? "Version \(Software.of(m).version), from Apple" : "Not installed")
                    }
                }
            } header: { Text("iPod software") }.id(refresh)
            Section("Screenshots") {
                Picker("Size", selection: $shotScale) {
                    Text("320 \u{00D7} 240, as on the iPod").tag(1); Text("1280 \u{00D7} 960, each pixel four times as large").tag(4)
                }
                LabeledContent("Save to \u{201C}\(FileManager.default.displayName(atPath: shotFolder.isEmpty ? Screenshots.folder.path : shotFolder))\u{201D}") { Button("Choose\u{2026}", action: chooseShotFolder) }
            }
            Section("Tips") {
                Toggle("Show tips", isOn: Binding(get: { hints.enabled }, set: { hints.enabled = $0 }))
                LabeledContent("Introduction and tips you have seen") { Button("Show Again") { hints.reset() }.disabled(!hints.anySeen) }
            }
            Section("Storage") {
                LabeledContent("Everything is kept in") { Button("Show in Finder") { try? FileManager.default.createDirectory(at: store.home, withIntermediateDirectories: true); NSWorkspace.shared.open(store.home) } }
            }
        }
        .formStyle(.grouped).frame(width: 500).fixedSize(horizontal: false, vertical: true)
        .sheet(item: $getting) { m in SoftwareSheet(model: m) { refresh += 1 } }
    }
}
extension Model: @retroactive Identifiable { public var id: String { rawValue } }
