import IPodCore
import IPodImport
import IPodLibrary
import SwiftUI
import UniformTypeIdentifiers

/// Sets up a new iPod, one question at a time.
struct Assistant: View {
    var created: (UUID) -> Void
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    private enum Step: Int, CaseIterable { case model, software, details, media, gamesSetup
        var title: String { ["Choose an iPod", "Get Apple\u{2019}s software", "Name and storage", "Media", "Preserved games"][rawValue] }
    }
    @State private var step = Step.model
    @State private var record = IPodRecord(name: "iPod", model: .video5_5G, capacity: 30)
    @State private var viewModel = PreservedGamesSetup()
    @State private var picking = false
    @State private var suggested = ""
    @Environment(\.openWindow) private var openWindow
    @State private var download: Download?
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text(step.title).font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
                Spacer()
                Text("Step \(step.rawValue + 1) of \(Step.allCases.count)").font(.callout).foregroundStyle(.secondary)
            }.padding([.horizontal, .top], 28).padding(.bottom, 16)
            Group {
                switch step {
                case .model: models
                case .software: SoftwareView(model: record.model, download: $download).padding(.horizontal, 28)
                case .details: details
                case .media: media
                case .gamesSetup: gamesSetup
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            if let problem { Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red).font(.callout).padding(.horizontal, 28) }
            Divider()
            HStack {
                Button("Cancel") { download?.cancel(); dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                if step != .model { Button("Back") { step = Step(rawValue: step.rawValue - 1)! } }
                Button(step == .gamesSetup ? "Create" : "Continue", action: { Task { await next() } }).keyboardShortcut(.defaultAction).disabled(!ready)
            }.padding(20)
        }
        .frame(width: 620, height: 500)
        .onAppear { nameIt() }
        .interactiveDismissDisabled(step != .model)
    }

    private var ready: Bool {
        switch step {
        case .software: download?.stage == .done || store.shelf.has(record.model)
        case .details: !record.name.trimmingCharacters(in: .whitespaces).isEmpty
        default: true
        }
    }
    /// Suggests a name until the person chooses one.
    private func nameIt() {
        guard record.name == suggested || suggested.isEmpty else { return }
        suggested = store.freeName("iPod " + record.model.rawValue); record.name = suggested
    }
    private func next() async {
        problem = nil
        if step == .model { nameIt() }
        if let n = Step(rawValue: step.rawValue + 1) {
            if step == .model { if download?.model != record.model { download?.cancel(); download = Download(record.model, store.shelf) }
                if !record.model.capacities.contains(record.capacity) { record.capacity = record.model.capacities[0] } }
            step = n
            return
        }
        // On the gamesSetup step, copy any downloaded game folders to the record.
        if step == .gamesSetup { record.games = viewModel.gamesFolders.compactMap { FolderReference($0) } }
        do {
            let id = try store.create(record)
            if let icInfo = viewModel.keybagURL {
                do { try await store.installPreservedKeybag(id, archiveDir: icInfo.deletingLastPathComponent()) }
                catch { store.problem = "The keybag was not installed: \(error.localizedDescription). Add it in Settings → Games." }
            }
            store.sync(id)
            // Once the sync has finished, remove the staging folder, take setup's folders
            // off the list and note which games came from them, so that later syncs keep those.
            let setup = record.games
            let finish = {
                if let staging = viewModel.stagingRoot {
                    try? FileManager.default.removeItem(at: staging)
                    viewModel.stagingRoot = nil
                }
                guard !setup.isEmpty else { return }
                store.edit(id) { $0.games.removeAll { setup.contains($0) }; $0.keptGames = $0.sync?.games ?? [] }
            }
            if let job = store.syncs[id] { job.whenDone(finish) } else { finish() }
            dismiss()
            created(id)
        } catch { problem = error.localizedDescription }
    }

    private var models: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Model.allCases.reversed(), id: \.self) { m in
                let on = record.model == m
                Button { record.model = m } label: {
                    HStack(spacing: 16) {
                        Image(systemName: "ipod").font(.system(size: 34, weight: .light)).foregroundStyle(on ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary)).frame(width: 44)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(m.title).font(.headline)
                            Text(m.generation).foregroundStyle(.secondary)
                            Text(m.blurb).font(.callout).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: on ? "checkmark.circle.fill" : "circle").font(.title2).foregroundStyle(on ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
                    }
                    .padding(16)
                    .background(on ? AnyShapeStyle(.tint.opacity(0.10)) : AnyShapeStyle(.quaternary.opacity(0.4)), in: .rect(cornerRadius: 14))
                    .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(on ? AnyShapeStyle(.tint) : AnyShapeStyle(.clear), lineWidth: 1.5) }
                    .contentShape(.rect(cornerRadius: 14))
                }
                .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
            }
            HStack(spacing: 16) {
                Image(systemName: "ipod").font(.system(size: 26, weight: .light)).foregroundStyle(.tertiary).frame(width: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text("iPod classic").font(.headline)
                    Text("Can\u{2019}t run yet").font(.callout)
                }.foregroundStyle(.secondary)
                Spacer()
                Button("Why?") { openWindow(id: "classic") }
            }.padding(.horizontal, 16).padding(.vertical, 6)
            Text("Each iPod runs Apple\u{2019}s original software. The next step gets it from Apple.").font(.callout).foregroundStyle(.secondary).padding(.top, 4)
        }.padding(.horizontal, 28)
    }

    private var details: some View {
        Form {
            TextField("Name", text: $record.name)
            Picker("Storage", selection: $record.capacity) { ForEach(record.model.capacities, id: \.self) { Text("\($0) GB").tag($0) } }.pickerStyle(.segmented)
            LabeledContent("On this Mac") {
                VStack(alignment: .trailing, spacing: 3) {
                    if let free = Self.free(store.home) { Text("\(free.formatted(.byteCount(style: .file))) free") }
                    Text("The iPod only takes up space as you fill it.").font(.caption).foregroundStyle(.secondary)
                }
            }
        }.formStyle(.grouped).scrollDisabled(true)
    }
    static func free(_ u: URL) -> Int64? {
        let there = FileManager.default.fileExists(atPath: u.path) ? u : FileManager.default.homeDirectoryForCurrentUser
        return try? there.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage
    }

    private var media: some View {
        Form {
            FolderSection(title: "Music", hint: "Songs are copied, and converted only when the iPod can\u{2019}t play the original.", kind: .music, folders: $record.music, capacity: record.capacity)
            FolderSection(title: "Movies", hint: FolderSection.movieHint, kind: .movies, folders: $record.movies, capacity: record.capacity)
            FolderSection(title: "Photos", hint: FolderSection.photoHint, kind: .photos, folders: $record.photos, capacity: record.capacity)
        }.formStyle(.grouped)
    }

    private var gamesSetup: some View {
        Form {
            Section {
                if viewModel.isDownloading {
                    ProgressView(value: viewModel.progress) { Text(viewModel.status).monospacedDigit() }
                } else {
                    Button("Download All Games") { viewModel.startDownload() }
                        .buttonStyle(.borderedProminent)
                }
                Button("Manual Setup") { picking = true }
                if let e = viewModel.errorMessage { Label(e, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red) }
            } header: { Text("Preserved click wheel games") } footer: {
                Text("The games are downloaded from the Clickwheel Games Preservation Project on GitHub.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }.formStyle(.grouped)
        .fileImporter(isPresented: $picking, allowedContentTypes: [.folder], allowsMultipleSelection: false) { r in
            if let u = try? r.get().first { viewModel.manualSetup(at: u) }
        }
    }
}

/// Lists chosen folders with what is in them, and adds or removes them.
struct FolderSection: View {
    static let movieHint = "Movies are copied, and converted only when the iPod can\u{2019}t play the original. Converting a long movie takes a while."
    static let photoHint = "Each folder with photos in it becomes an album. Your own files are only read."
    let title: String, hint: String, kind: Syncer.Kind
    @Binding var folders: [FolderReference]
    let capacity: Int
    /// The folders are counted again when a sync ends.
    var isSyncing = false
    @State private var picking = false
    @State private var counts: [String: String] = [:]

    var body: some View {
        Section {
            ForEach(folders, id: \.self) { f in
                HStack(spacing: 10) {
                    Image(systemName: f.isThere ? "folder" : "folder.badge.questionmark").foregroundStyle(f.isThere ? AnyShapeStyle(.tint) : AnyShapeStyle(.orange))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(f.name)
                        Text(f.isThere ? counts[f.path] ?? "Checking" : "This folder can\u{2019}t be found").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Remove \(f.name)", systemImage: "minus.circle") { folders.removeAll { $0 == f } }.labelStyle(.iconOnly).buttonStyle(.borderless).help("Remove this folder")
                }
                .help((f.url.path as NSString).abbreviatingWithTildeInPath)
                .task(id: Count(folder: f, isSyncing: isSyncing)) {
                    if isSyncing, counts[f.path] != nil { return }
                    let text = await Self.survey(f.url, kind, capacity)
                    if !Task.isCancelled { counts[f.path] = text }
                }
            }
            Button("Add Folder\u{2026}", systemImage: "plus") { picking = true }
                .fileImporter(isPresented: $picking, allowedContentTypes: [.folder], allowsMultipleSelection: true) { r in
                    add((try? r.get()) ?? [])
                }
                .dropDestination(for: URL.self) { urls, _ in add(urls) }
        } header: { Text(title) } footer: { Text(hint).font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading) }
    }

    private struct Count: Equatable { let folder: FolderReference, isSyncing: Bool }

    private func add(_ urls: [URL]) {
        for u in urls where u.hasDirectoryPath { if let f = FolderReference(u), !folders.contains(where: { $0.url == f.url }) { folders.append(f) } }
    }

    nonisolated static func survey(_ u: URL, _ k: Syncer.Kind, _ capacity: Int) async -> String {
        await Task.detached(priority: .utility) { () -> String in
            if k == .games { let n = Game.find(in: u).count; return n == 0 ? "No click wheel games found" : n == 1 ? "1 game" : "\(n) games" }
            let (n, bytes) = Syncer.count(u, k)
            if n == 0 { return "No \(k.rawValue) found" }
            let what = switch k { case .movies: n == 1 ? "movie" : "movies"; case .photos: n == 1 ? "photo" : "photos"; default: n == 1 ? "audio file" : "audio files" }
            let text = "\(n.formatted()) \(what), \(bytes.formatted(.byteCount(style: .file)))"
            return bytes > capacity * 1_000_000_000 ? text + ". More than fits, so the rest will be left out" : text
        }.value
    }
}

/// Gets one model's software: from Apple, or from a file the user already has.
struct SoftwareView: View {
    let model: Model
    @Binding var download: Download?
    @Environment(Store.self) private var store
    @State private var picking = false

    var body: some View {
        let s = Software.of(model), stage = download?.stage ?? .idle
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 16) {
                Image(systemName: stage == .done ? "checkmark.seal.fill" : "arrow.down.circle").font(.system(size: 34, weight: .light))
                    .foregroundStyle(stage == .done ? AnyShapeStyle(.green) : AnyShapeStyle(.tint)).frame(width: 44)
                VStack(alignment: .leading, spacing: 3) {
                    Text("iPod Software \(s.version)").font(.headline)
                    Text("\(model.title), \(s.bytes.formatted(.byteCount(style: .file)))").foregroundStyle(.secondary)
                }
                Spacer()
            }
            switch stage {
            case .idle: buttons("Download from Apple")
            case .running(let f):
                HStack(spacing: 12) {
                    ProgressView(value: f) { Text("Downloading from Apple") } currentValueLabel: { Text(f.formatted(.percent.precision(.fractionLength(0)))).monospacedDigit() }
                    Button("Cancel") { download?.cancel() }
                }
            case .checking: HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Checking the file") }
            case .done: Label("Checked against the fingerprint of Apple\u{2019}s file, and ready.", systemImage: "checkmark").foregroundStyle(.secondary)
            case .failed(let why):
                Label(why, systemImage: "exclamationmark.triangle.fill").symbolRenderingMode(.multicolor).fixedSize(horizontal: false, vertical: true)
                buttons("Try Again")
            }
            Text("The software comes straight from Apple\u{2019}s server (\(s.url.host() ?? "")) and stays on this Mac. It is not part of this app.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .onAppear { if download == nil { download = Download(model, store.shelf) } }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.item]) { if let u = try? $0.get() { download?.choose(u) } }
    }
    private func buttons(_ title: String) -> some View {
        HStack {
            Button(title) { download?.start() }.buttonStyle(.borderedProminent)
            Button("Choose a File\u{2026}") { picking = true }.help("Use \(Software.of(model).url.lastPathComponent) if you already have it")
        }
    }
}

struct SoftwareSheet: View {
    let model: Model, done: () -> Void
    @State private var download: Download?
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            SoftwareView(model: model, download: $download)
            HStack { Spacer(); Button("Cancel") { download?.cancel(); dismiss() }.keyboardShortcut(.cancelAction)
                Button("Done") { dismiss(); done() }.keyboardShortcut(.defaultAction).disabled(download?.stage != .done) }
        }.padding(28).frame(width: 520)
    }
}
