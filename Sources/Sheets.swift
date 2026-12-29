import SwiftUI
import Photos

private func sliderRow(_ title: String, _ v: Binding<Double>, _ r: ClosedRange<Double>, step: Double = 1, unit: String = "") -> some View {
    VStack(alignment: .leading, spacing: 2) {
        HStack {
            Text(title)
            Spacer()
            Text((step < 1 ? String(format: "%.1f", v.wrappedValue) : "\(Int(v.wrappedValue))") + unit)
                .monospacedDigit().foregroundStyle(.secondary)
        }
        Slider(value: v, in: r, step: step)
    }
}

/// Opened by tapping the text box. Half-height and see-through so the box stays visible while you tune it.
struct StyleSheet: View {
    @Binding var p: Prefs
    var body: some View {
        NavigationStack {
            Form { StyleControls(p: $p) }
                .scrollContentBackground(.hidden)
                .navigationTitle("Text box").navigationBarTitleDisplayMode(.inline)
        }
        .presentationDetents([.fraction(0.45), .large])
        .presentationBackground(.ultraThinMaterial)
    }
}

struct StyleControls: View {
    @Binding var p: Prefs
    var body: some View {
        Section("Size and place") {
            sliderRow("Width", $p.boxWidth, 30...400, unit: " pt")
            Stepper("Lines: \(p.boxLines)", value: $p.boxLines, in: 1...8)
            sliderRow("Text size", $p.fontSize, 5...40, step: 0.5)
            sliderRow("Distance from camera", $p.boxTop, 0...200, unit: " pt")
            sliderRow("Slide along the edge", $p.boxX, -180...180, unit: " pt")
        }
        Section("Look") {
            Picker("Font", selection: $p.font) { ForEach(FontChoice.allCases, id: \.rawValue) { Text($0.rawValue).tag($0.rawValue) } }
            ColorPicker("Text colour", selection: Binding(get: { Color(hex: p.textHex) }, set: { p.textHex = $0.hex }), supportsOpacity: false)
            ColorPicker("Highlight colour", selection: Binding(get: { Color(hex: p.accentHex) }, set: { p.accentHex = $0.hex }), supportsOpacity: false)
            ColorPicker("Background", selection: Binding(get: { Color(hex: p.bgHex) }, set: { p.bgHex = $0.hex }), supportsOpacity: false)
            Picker("Background", selection: Binding(get: { p.bgOpacity >= 0.99 ? 0 : p.bgOpacity <= 0.01 ? 2 : 1 },
                                                     set: { p.bgOpacity = [1.0, 0.5, 0.0][$0] })) {
                Text("Solid").tag(0); Text("See-through").tag(1); Text("Clear").tag(2)
            }
            .pickerStyle(.segmented)
            sliderRow("Background opacity", $p.bgOpacity, 0...1, step: 0.05)
        }
        Section("While you talk") {
            Picker("Scrolling", selection: $p.scrollMode) { ForEach(ScrollMode.allCases, id: \.rawValue) { Text($0.rawValue).tag($0.rawValue) } }
                .pickerStyle(.segmented)
            if p.scrollMode == ScrollMode.auto.rawValue { sliderRow("Auto-scroll speed", $p.autoWPM, 60...260, step: 5, unit: " words/min") }
            Picker("Highlight", selection: $p.highlight) { ForEach(Highlight.allCases, id: \.rawValue) { Text($0.rawValue).tag($0.rawValue) } }
        }
    }
}

/// "2.1 GB" / "240 MB"
private func size(_ mb: Int) -> String { mb >= 1000 ? String(format: "%.1f GB", Double(mb) / 1000) : "\(mb) MB" }

/// Deletes the videos from Photos in one go (iOS asks once; they stay in Recently Deleted 30 days), then from the list.
private func deleteTakes(_ list: [Take], from store: TakeStore, done: @escaping () -> Void = {}) {
    let ids = Set(list.map(\.id))
    let drop = { DispatchQueue.main.async { store.takes.removeAll { ids.contains($0.id) }; done() } }
    PHPhotoLibrary.requestAuthorization(for: .readWrite) { status in
        guard status == .authorized || status == .limited else { return }   // can't see Photos: keep the takes listed
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: list.map(\.assetID), options: nil)
        guard assets.count > 0 else { drop(); return }   // already gone from Photos
        PHPhotoLibrary.shared().performChanges({ PHAssetChangeRequest.deleteAssets(assets) }) { ok, _ in if ok { drop() } }
    }
}

/// Saved takes: one folder per script, like the Scripts screen (Banks 2026-12-13). Tap a folder to see, send or delete its takes.
/// What a send is doing: "Sending 42% · 3 of 7 takes up" with a bar, or the plain message.
struct SendStatus: View {
    @ObservedObject private var drive = Drive.shared
    let script: String
    var body: some View {
        if let s = drive.status[script] {
            VStack(alignment: .leading, spacing: 5) {
                Text(s).font(.caption.monospacedDigit()).foregroundStyle(drive.progress[script] == nil ? Color.secondary : Color.primary)
                if let k = drive.progress[script] { ProgressView(value: k).tint(.yellow) }
            }
        }
    }
}

/// The same bar on the camera screen, so a send can be checked without opening Takes. Tap it to open Takes.
struct SendBanner: View {
    @ObservedObject private var drive = Drive.shared
    let open: () -> Void
    var body: some View {
        VStack(spacing: 6) {
            ForEach(drive.onCamera, id: \.self) { script in
                Button {
                    // a stopped send (sent or failed) has been seen: clear it
                    if drive.progress[script] == nil, let s = drive.status[script], !s.hasPrefix("Getting ready"), !s.hasPrefix("Preparing") {
                        drive.onCamera.removeAll { $0 == script }
                    }
                    open()
                } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(script.isEmpty ? "No script" : script).font(.caption.weight(.semibold)).lineLimit(1)
                        SendStatus(script: script)
                    }
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 14))
                }
            }
        }
        .padding(.horizontal)
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in drive.showProgress() }
    }
}

struct TakesSheet: View {
    @ObservedObject var takes: TakeStore

    private var folders: [(script: String, list: [Take])] {
        Dictionary(grouping: takes.takes, by: \.script)
            .map { (script: $0.key, list: $0.value) }
            .sorted { ($0.list.map(\.date).max() ?? .distantPast) > ($1.list.map(\.date).max() ?? .distantPast) }   // newest first
    }

    var body: some View {
        NavigationStack {
            List {
                if takes.takes.isEmpty { Text("No saved takes yet").foregroundStyle(.secondary) }
                ForEach(folders, id: \.script) { f in
                    NavigationLink(value: f.script) {
                        HStack(spacing: 12) {
                            Image(systemName: f.list.allSatisfy(\.uploaded) ? "folder.fill" : "folder")
                                .foregroundStyle(f.list.allSatisfy(\.uploaded) ? Color.secondary : Color.yellow)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(f.script.isEmpty ? "No script" : f.script).font(.body.weight(.semibold))
                                let newest = f.list.map(\.date).max() ?? Date()
                                Text("\(newest.formatted(date: .abbreviated, time: .omitted)) · \(f.list.count) take\(f.list.count == 1 ? "" : "s") · \(size(f.list.reduce(0) { $0 + $1.mb }))")
                                    .font(.caption).foregroundStyle(.secondary)
                                SendStatus(script: f.script)
                            }
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .navigationTitle("Takes").navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: String.self) { script in TakeFolder(takes: takes, script: script) }
        }
        .presentationDetents([.large])
        .presentationBackground(.ultraThinMaterial)
    }
}

/// One script's takes: date and size each, Select to pick some, Send to editor (all, or the picked ones), Delete.
struct TakeFolder: View {
    @ObservedObject var takes: TakeStore
    @ObservedObject private var drive = Drive.shared
    let script: String
    @Environment(\.dismiss) private var dismiss
    @State private var selecting = false
    @State private var picked: Set<UUID> = []
    @State private var askSend = false
    @State private var toDelete: [Take] = []

    private var list: [Take] { takes.takes.filter { $0.script == script }.sorted { $0.date < $1.date } }
    /// What Send/Delete act on: the picked takes, or the whole folder when none are picked.
    private var chosen: [Take] { picked.isEmpty ? list : list.filter { picked.contains($0.id) } }
    private var name: String { script.isEmpty ? "No script" : script }
    private func count(_ n: Int) -> String { "\(n) take\(n == 1 ? "" : "s")" }

    var body: some View {
        List {
            if list.isEmpty { Text("No takes left in this folder").foregroundStyle(.secondary) }
            ForEach(list) { t in
                HStack(spacing: 12) {
                    if selecting {
                        Image(systemName: picked.contains(t.id) ? "checkmark.circle.fill" : "circle")
                            .font(.title3).foregroundStyle(picked.contains(t.id) ? Color.accentColor : .secondary)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(t.section.isEmpty ? "Take" : t.section).font(.subheadline.bold())
                        Text("\(t.date.formatted(date: .abbreviated, time: .shortened)) · \(size(t.mb))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if t.uploaded { Text("sent").font(.caption).foregroundStyle(.secondary) }
                    if !selecting {
                        Button { toDelete = [t] } label: { Image(systemName: "trash").foregroundStyle(.red) }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Delete this take")
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture { if selecting { picked.formSymmetricDifference([t.id]) } }
                .swipeActions { Button("Delete", role: .destructive) { toDelete = [t] } }
            }
        }
        .scrollContentBackground(.hidden)
        .navigationTitle(name).navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if !list.isEmpty { Button(selecting ? "Done" : "Select") { selecting.toggle(); picked = [] } }
            }
            ToolbarItem(placement: .topBarLeading) {
                if selecting {
                    Button(picked.count == list.count ? "Select none" : "Select all") {
                        picked = picked.count == list.count ? [] : Set(list.map(\.id))
                    }
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if !list.isEmpty {
                VStack(spacing: 8) {
                    SendStatus(script: script)
                    HStack(spacing: 10) {
                        if selecting && !picked.isEmpty {
                            Button(role: .destructive) { toDelete = chosen } label: {
                                Label("Delete (\(picked.count))", systemImage: "trash").frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered).tint(.red).controlSize(.large)
                        }
                        if drive.isSending(script) {
                            Button { drive.cancel(script) } label: {
                                Label("Cancel sending", systemImage: "xmark").frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered).tint(.red).controlSize(.large)
                        } else {
                            Button { askSend = true } label: {
                                Label(picked.isEmpty ? "Send to editor" : "Send \(picked.count) to editor", systemImage: "paperplane.fill")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent).controlSize(.large)
                        }
                    }
                }
                .padding(.horizontal).padding(.vertical, 10)
                .background(.bar)
            }
        }
        .confirmationDialog("Send \(count(chosen.count)) from \(name) to the editor?", isPresented: $askSend, titleVisibility: .visible) {
            Button("Send to editor") {
                drive.send(script: script, takes: chosen, store: takes)
                selecting = false; picked = []
            }
            Button("Cancel", role: .cancel) {}
        } message: { Text("It uploads to Google Drive and your PC starts editing once they're all up. You can close the app.") }
        .confirmationDialog("Delete \(count(toDelete.count))?", isPresented: Binding(get: { !toDelete.isEmpty }, set: { if !$0 { toDelete = [] } }), titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                let gone = toDelete
                deleteTakes(gone, from: takes) {
                    picked.subtract(gone.map(\.id)); toDelete = []
                    if list.isEmpty { selecting = false; dismiss() }
                }
            }
            Button("Cancel", role: .cancel) { toDelete = [] }
        } message: { Text("They also go to Recently Deleted in Photos, where you can get them back for 30 days.") }
    }
}

/// One row per script (a folder); tap it to see its Body and Hooks.
struct ScriptsSheet: View {
    @ObservedObject var store: ScriptStore
    @Binding var p: Prefs
    @State private var pasting = false
    @State private var selecting = false
    @State private var picked: Set<String> = []
    @State private var confirming = false
    @AppStorage("scriptSort") private var sort = "Newest"

    private var sorted: [Script] {
        let far = Date.distantPast
        switch sort {
        case "Oldest": return store.scripts.sorted { ($0.date ?? far) < ($1.date ?? far) }
        case "A–Z": return store.scripts.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        case "Z–A": return store.scripts.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedDescending }
        default: return store.scripts.sorted { ($0.date ?? far) > ($1.date ?? far) }
        }
    }

    private func pickRow(_ s: Script) -> some View {
        let on = picked.contains(s.id)
        return Button {
            if on { picked.remove(s.id) } else { picked.insert(s.id) }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: on ? "checkmark.circle.fill" : "circle").foregroundStyle(on ? .yellow : .secondary)
                Text(s.title).font(.body.weight(.semibold))
                Spacer()
            }
            .contentShape(Rectangle())
        }
        .tint(.primary)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func row(_ s: Script) -> some View {
        NavigationLink(value: s.id) {
            HStack(spacing: 12) {
                Image(systemName: p.scriptID == s.id ? "folder.fill" : "folder")
                    .foregroundStyle(p.scriptID == s.id ? .yellow : .secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(s.title).font(.body.weight(.semibold))
                    let hooks = s.sections.filter(\.hook).count
                    let hasBody = s.sections.contains { !$0.hook }
                    let parts: String? = hooks == 0 ? nil : hasBody ? "Body + \(hooks) hook\(hooks == 1 ? "" : "s")" : "\(hooks) parts"
                    Text(([s.date?.formatted(date: .abbreviated, time: .omitted),
                          parts,
                          s.remote ? nil : "pasted"] as [String?]).compactMap { $0 }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    var body: some View {
        NavigationStack {
            List {
                if !store.status.isEmpty { Text(store.status).font(.caption).foregroundStyle(.secondary) }
                ForEach(sorted) { s in
                    if selecting { pickRow(s) } else { row(s) }
                }
            }
            .refreshable { await store.refresh() }
            .navigationTitle("Scripts").navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: String.self) { id in ScriptParts(store: store, p: $p, id: id) }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Menu {
                        Picker("Sort", selection: $sort) {
                            Text("Newest first").tag("Newest"); Text("Oldest first").tag("Oldest")
                            Text("A to Z").tag("A–Z"); Text("Z to A").tag("Z–A")
                        }
                        Button { Task { await store.refresh() } } label: { Label("Refresh", systemImage: "arrow.clockwise") }
                    } label: { Image(systemName: "arrow.up.arrow.down") }
                    .accessibilityLabel("Sort scripts")
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if selecting {
                        Button("Delete (\(picked.count))", role: .destructive) { confirming = true }.disabled(picked.isEmpty)
                        Button("Done") { selecting = false; picked = [] }
                    } else {
                        Button("Select") { selecting = true }
                        Button("Paste new") { pasting = true }
                    }
                }
            }
            .alert("Delete \(picked.count) script\(picked.count == 1 ? "" : "s")?", isPresented: $confirming) {
                Button("Delete", role: .destructive) { store.delete(picked); selecting = false; picked = [] }
                Button("Cancel", role: .cancel) { }
            }
            .sheet(isPresented: $pasting) { PasteSheet { title, text in store.add(title: title, text: text) } }
        }
    }
}

/// Body and Hooks of one script: the circle picks what to film, tapping the name opens it to read and edit.
struct ScriptParts: View {
    @ObservedObject var store: ScriptStore
    @Binding var p: Prefs
    let id: String
    @Environment(\.dismiss) private var dismiss
    @State private var editing: Script?
    @State private var reading: ScriptsSheet.PartRef?

    var body: some View {
        if let s = store.scripts.first(where: { $0.id == id }) {
            List {
                ForEach(Array(s.sections.enumerated()), id: \.offset) { i, sec in
                    let picked = p.scriptID == s.id && p.section == i
                    HStack(spacing: 12) {
                        Button { p.scriptID = s.id; p.section = i } label: {
                            Image(systemName: picked ? "largecircle.fill.circle" : "circle")
                                .font(.title3).foregroundStyle(picked ? .yellow : .secondary)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel(picked ? "\(sec.name), picked to film" : "Pick \(sec.name) to film")
                        Button { reading = .init(script: s, index: i) } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(sec.name).font(.subheadline.bold())
                                    Text(sec.text).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Spacer()
                                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless).tint(.primary)
                    }
                }
                Section {
                    Button("Edit whole script") { editing = s }
                    Button("Delete this script", role: .destructive) { store.delete([s.id]); dismiss() }
                }
            }
            .navigationTitle(s.title).navigationBarTitleDisplayMode(.inline)
            .sheet(item: $reading) { r in
                PartEditor(heading: "\(r.script.title): \(r.script.sections[r.index].name)",
                           text: r.script.sections[r.index].text) { store.updateSection(r.script.id, index: r.index, text: $0) }
            }
            .sheet(item: $editing) { s in PasteSheet(title: s.title, text: s.text, heading: "Edit script") { store.update(s.id, title: $0, text: $1) } }
        } else {
            Text("This script was removed.").foregroundStyle(.secondary)
        }
    }
}

extension ScriptsSheet {
    struct PartRef: Identifiable { let script: Script; let index: Int; var id: String { "\(script.id)#\(index)" } }
}

/// Read and edit one part (Body or a Hook). The check mark saves.
struct PartEditor: View {
    let heading: String
    var save: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var text: String

    init(heading: String, text: String, save: @escaping (String) -> Void) {
        self.heading = heading
        self.save = save
        _text = State(initialValue: text)
    }

    var body: some View {
        NavigationStack {
            TextEditor(text: $text)
                .font(.body)
                .padding(.horizontal)
                .navigationTitle(heading).navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button { save(text); dismiss() } label: { Image(systemName: "checkmark").fontWeight(.bold) }
                            .accessibilityLabel("Save")
                            .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
        }
    }
}

struct PasteSheet: View {
    var heading = "New script"
    var save: (String, String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var text = ""

    init(title: String = "", text: String = "", heading: String = "New script", save: @escaping (String, String) -> Void) {
        _title = State(initialValue: title)
        _text = State(initialValue: text)
        self.heading = heading
        self.save = save
    }

    var body: some View {
        NavigationStack {
            Form {
                TextField("Title", text: $title)
                Section {
                    TextEditor(text: $text).frame(minHeight: 260)
                    Button("Paste from clipboard") { text = UIPasteboard.general.string ?? text }
                } footer: { Text("Optional: a line \"BODY\" then the script, and a line \"HOOKS\" with one hook per line.") }
            }
            .navigationTitle(heading).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save(title.isEmpty ? "Untitled" : title, text); dismiss() }
                        .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}
