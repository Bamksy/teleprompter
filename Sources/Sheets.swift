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

/// Saved takes, grouped per script.
struct TakesSheet: View {
    @ObservedObject var takes: TakeStore
    @ObservedObject private var drive = Drive.shared
    @State private var selecting = false
    @State private var picked: Set<UUID> = []

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if takes.takes.isEmpty { Text("No saved takes yet").foregroundStyle(.secondary) }
                    ForEach(Dictionary(grouping: takes.takes, by: \.script).sorted { $0.key < $1.key }, id: \.key) { script, list in
                        DisclosureGroup("\(script.isEmpty ? "No script" : script) (\(list.count))") {
                            ForEach(list) { t in
                                HStack {
                                    if selecting {
                                        Image(systemName: picked.contains(t.id) ? "checkmark.circle.fill" : "circle")
                                            .foregroundStyle(picked.contains(t.id) ? Color.accentColor : .secondary)
                                    }
                                    Text(t.section)
                                    Spacer()
                                    Text("\(t.date.formatted(date: .abbreviated, time: .shortened)) · \(t.mb) MB\(t.uploaded ? " · sent" : "")")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                .contentShape(Rectangle())
                                .onTapGesture { if selecting { picked.formSymmetricDifference([t.id]) } }
                                .swipeActions { Button("Delete", role: .destructive) { delete([t]) } }
                            }
                            Button {
                                drive.send(script: script, takes: list, store: takes)
                            } label: { Label("Send to editor", systemImage: "icloud.and.arrow.up") }
                            if let s = drive.status[script] { Text(s).font(.caption).foregroundStyle(.secondary) }
                        }
                    }
                } header: { Text("Saved takes") } footer: { Text("Send to editor uploads all of a script's takes to Google Drive › Prompter. Your PC editor starts once they're all up.") }
            }
            .scrollContentBackground(.hidden)
            .navigationTitle("Takes").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    if !takes.takes.isEmpty {
                        Button(selecting ? "Cancel" : "Select") { selecting.toggle(); picked = [] }
                    }
                }
                ToolbarItem(placement: .topBarLeading) {
                    if selecting && !picked.isEmpty {
                        Button("Delete (\(picked.count))", role: .destructive) {
                            delete(takes.takes.filter { picked.contains($0.id) })
                        }.tint(.red)
                    }
                }
            }
        }
        .presentationDetents([.fraction(0.45), .large])
        .presentationBackground(.ultraThinMaterial)
    }

    /// Deletes the videos from Photos in one go (iOS asks once; they stay in Recently Deleted 30 days), then from the list.
    private func delete(_ list: [Take]) {
        let ids = Set(list.map(\.id))
        let drop = { DispatchQueue.main.async { takes.takes.removeAll { ids.contains($0.id) }; picked = []; selecting = false } }
        PHPhotoLibrary.requestAuthorization(for: .readWrite) { status in
            guard status == .authorized || status == .limited else { return }   // can't see Photos: keep the takes listed
            let assets = PHAsset.fetchAssets(withLocalIdentifiers: list.map(\.assetID), options: nil)
            guard assets.count > 0 else { drop(); return }   // already gone from Photos
            PHPhotoLibrary.shared().performChanges({ PHAssetChangeRequest.deleteAssets(assets) }) { ok, _ in if ok { drop() } }
        }
    }
}

/// One row per script (a folder); tap it to see its Body and Hooks.
struct ScriptsSheet: View {
    @ObservedObject var store: ScriptStore
    @Binding var p: Prefs
    @State private var pasting = false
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

    var body: some View {
        NavigationStack {
            List {
                if !store.status.isEmpty { Text(store.status).font(.caption).foregroundStyle(.secondary) }
                ForEach(sorted) { s in
                    NavigationLink(value: s.id) {
                        HStack(spacing: 12) {
                            Image(systemName: p.scriptID == s.id ? "folder.fill" : "folder")
                                .foregroundStyle(p.scriptID == s.id ? .yellow : .secondary)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(s.title).font(.body.weight(.semibold))
                                let hooks = s.sections.filter { $0.name.hasPrefix("Hook") }.count
                                Text(([s.date?.formatted(date: .abbreviated, time: .omitted),
                                      hooks > 0 ? "Body + \(hooks) hook\(hooks == 1 ? "" : "s")" : nil,
                                      s.remote ? nil : "pasted"] as [String?]).compactMap { $0 }.joined(separator: " · "))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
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
                ToolbarItem(placement: .topBarTrailing) { Button("Paste new") { pasting = true } }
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
                    if !s.remote { Button("Delete this script", role: .destructive) { store.delete(s.id); dismiss() } }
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
