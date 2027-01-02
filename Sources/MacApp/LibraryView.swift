import SwiftUI

struct LibraryView: View {
    @Environment(Store.self) private var store
    @Environment(\.openWindow) private var openWindow
    @State private var selection: UUID?
    @State private var adding = false
    @State private var hub = Hub.shared
    @State private var columns = 1
    @FocusState private var focused: Bool

    var body: some View {
        Group {
            if store.iPods.isEmpty { empty } else { grid }
        }
        .safeAreaInset(edge: .top, spacing: 0) { RealIPodBar() }
        .frame(minWidth: 480, minHeight: 360)
        .navigationTitle("iPods")
        .navigationSubtitle(store.iPods.isEmpty ? "" : store.iPods.count == 1 ? "1 iPod" : "\(store.iPods.count) iPods")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { adding = true } label: { Label("New iPod", systemImage: "plus") }.help("Set up a new iPod (\u{2318}N)")
            }
        }
        .focusedSceneValue(\.newIPod) { adding = true }
        .focusedSceneValue(\.chosen, selection)
        .sheet(isPresented: $adding) { Assistant { id in selection = id; if store[id]?.folders.isEmpty == true { openWindow(id: "iPod", value: id) } } }
        .sheet(item: Binding(get: { hub.renaming.flatMap { store[$0] } }, set: { if $0 == nil { hub.renaming = nil } })) { r in RenameSheet(name: r.name) { store.rename(r.id, $0) } }
        .confirmationDialog("Move \u{201C}\(hub.deleting.flatMap { store[$0]?.name } ?? "")\u{201D} to the Trash?", isPresented: Binding(get: { hub.deleting != nil }, set: { if !$0 { hub.deleting = nil } })) {
            Button("Move to Trash", role: .destructive) { if let d = hub.deleting { store.delete(d); selection = nil } }
        } message: { Text("Its storage, settings and saved state go with it. Your music and games folders are not touched.") }
        .alert("Something Went Wrong", isPresented: Binding(get: { store.problem != nil }, set: { if !$0 { store.problem = nil } })) { Button("OK") {} } message: { Text(store.problem ?? "") }
        .onChange(of: hub.wantsNew, initial: true) { if hub.wantsNew { hub.wantsNew = false; adding = true } }
    }

    private var empty: some View {
        ContentUnavailableView {
            Label("No iPods Yet", systemImage: "music.note")
        } description: {
            Text("Set one up with Apple\u{2019}s own software and your music folder.")
        } actions: {
            Button("New iPod\u{2026}") { adding = true }.buttonStyle(.glassProminent).controlSize(.large)
        }
    }

    private var grid: some View {
        ScrollView {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 180, maximum: 300), spacing: 20), count: columns), spacing: 22) {
                ForEach(store.iPods) { r in
                    Card(record: r, selected: selection == r.id, active: focused, open: { open(r.id) })
                        .onTapGesture(count: 2) { open(r.id) }
                        .simultaneousGesture(TapGesture().onEnded { selection = r.id; focused = true })
                        .contextMenu { actions(r) }
                        .accessibilityElement(children: .combine)
                        .accessibilityAddTraits(selection == r.id ? [.isButton, .isSelected] : .isButton)
                        .accessibilityAction { open(r.id) }
                        .accessibilityActions { actions(r) }
                }
            }
            .padding(24)
        }
        .onGeometryChange(for: Int.self) { max(1, Int(($0.size.width - 28) / 240)) } action: { columns = $0 }
        .background { Color.clear.contentShape(.rect).onTapGesture { selection = nil } }
        .focusable().focused($focused).focusEffectDisabled()
        .onMoveCommand { move($0) }
        .onKeyPress(.return) { if let selection { open(selection); return .handled }; return .ignored }
        .onDeleteCommand { if let selection, !store.isBusy(selection) { hub.deleting = selection } }
        .onAppear { focused = true; if selection == nil { selection = store.iPods.first?.id } }
    }

    private func move(_ d: MoveCommandDirection) {
        let all = store.iPods.map(\.id)
        guard let i = selection.flatMap(all.firstIndex) else { selection = all.first; return }
        let n = switch d { case .left: i - 1; case .right: i + 1; case .up: i - columns; default: i + columns }
        if all.indices.contains(n) { selection = all[n] }
    }
    private func open(_ id: UUID) { if store.syncs[id]?.isRunning != true { openWindow(id: "iPod", value: id) } }

    @ViewBuilder private func actions(_ r: IPodRecord) -> some View {
        let on = store.sessions[r.id]?.isOn == true, syncing = store.syncs[r.id]?.isRunning == true, busy = store.isBusy(r.id)
        Button(on ? "Show" : "Start", systemImage: on ? "macwindow" : "play") { open(r.id) }.disabled(syncing)
        if on { Button("Put Away", systemImage: "stop") { store.session(r.id).screen.window?.performClose(nil) } }
        if syncing { Button("Stop Sync", systemImage: "xmark") { store.syncs[r.id]?.cancel() } }
        else { Button("Sync Now", systemImage: "arrow.triangle.2.circlepath") { store.sync(r.id) }.disabled(r.folders.isEmpty) }
        Divider()
        Button("Settings\u{2026}", systemImage: "slider.horizontal.3") { openWindow(id: "iPodSettings", value: r.id) }
        Button("Rename\u{2026}", systemImage: "pencil") { hub.renaming = r.id }
        Button("Duplicate", systemImage: "plus.square.on.square") { store.duplicate(r.id) }.disabled(busy)
        Button("Show in Finder", systemImage: "folder") { NSWorkspace.shared.activateFileViewerSelecting([store.folder(r.id)]) }
        Divider()
        Button("Move to Trash\u{2026}", systemImage: "trash", role: .destructive) { hub.deleting = r.id }.disabled(busy)
    }
}

private struct Card: View {
    let record: IPodRecord, selected: Bool, active: Bool, open: () -> Void
    @Environment(Store.self) private var store
    @State private var hovering = false

    var body: some View {
        let session = store.sessions[record.id], job = store.syncs[record.id].flatMap { $0.isRunning ? $0 : nil }
        VStack(alignment: .leading, spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.black)
                if let p = session?.picture ?? stored {
                    Image(nsImage: p).resizable().interpolation(.high).opacity(session?.isOn == true ? 1 : 0.62)
                        .clipShape(.rect(cornerRadius: 5)).padding(7)
                } else { Image(systemName: "ipod").font(.system(size: 40, weight: .light)).foregroundStyle(.white.opacity(0.35)) }
                if hovering && job == nil {
                    Button(action: open) { Image(systemName: session?.isOn == true ? "macwindow" : "play.fill").font(.title2).frame(width: 34, height: 34) }
                        .buttonStyle(.glass).buttonBorderShape(.circle).environment(\.colorScheme, .dark)
                        .help(session?.isOn == true ? "Show" : "Start").accessibilityHidden(true)
                }
            }
            .aspectRatio(CGFloat(320 + 14) / CGFloat(240 + 14), contentMode: .fit)
            VStack(alignment: .leading, spacing: 3) {
                Text(record.name).font(.headline).lineLimit(1)
                Text("\(record.model.rawValue), \(record.capacity) GB").font(.callout).foregroundStyle(.secondary)
                if let job {
                    ProgressView(value: job.fraction).progressViewStyle(.linear).controlSize(.small).id(job.fraction == nil)
                    Text(job.title).font(.caption).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
                } else { status(session) }
            }
            .padding(.horizontal, 2)
        }
        .padding(10)
        .background {
            RoundedRectangle(cornerRadius: 18, style: .continuous).fill(.background.secondary)
                .overlay { if selected { RoundedRectangle(cornerRadius: 18, style: .continuous).fill(active ? AnyShapeStyle(.tint.opacity(0.16)) : AnyShapeStyle(.quaternary.opacity(0.6))) } }
                .shadow(color: .black.opacity(hovering ? 0.22 : 0.12), radius: hovering ? 9 : 5, y: 2)
        }
        .overlay { RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(selected && active ? AnyShapeStyle(.tint.opacity(0.7)) : AnyShapeStyle(.separator), lineWidth: selected && active ? 1.5 : 1) }
        .animation(.easeOut(duration: 0.15), value: hovering)
        .contentShape(.rect(cornerRadius: 18))
        .onHover { hovering = $0 }
    }

    private var stored: NSImage? { NSImage(contentsOf: store.picture(record.id)) }

    private func status(_ s: Session?) -> some View {
        let away = store.isPutAway(record.id)
        let (text, color): (String, Color) = switch s?.power ?? .off {
        case .on, .starting: (s!.statusText, .green)
        case .saving: ("Saving", .orange)
        case .failed: ("Could not start", .red)
        case .off: record.sync?.problem != nil ? ("Sync needs attention", .orange) : store.waiting.contains(record.id) ? ("Changes to sync", .orange)
            : (away ? "Put away" : "Off", .secondary)
        }
        return HStack(spacing: 5) {
            Circle().fill(color).frame(width: 7, height: 7).accessibilityHidden(true)
            Text([text, record.contentText].joined(separator: "  \u{00B7}  ")).lineLimit(1)
        }.font(.caption).foregroundStyle(.secondary)
    }
}

private struct RenameSheet: View {
    @State var name: String
    let done: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            TextField("Name", text: $name, prompt: Text("Name")).textFieldStyle(.roundedBorder).labelsHidden().onSubmit(save)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Rename", action: save).keyboardShortcut(.defaultAction).disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }.padding(20).frame(width: 340)
    }
    private func save() { done(name); dismiss() }
}
