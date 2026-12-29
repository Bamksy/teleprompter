import SwiftUI

// MARK: - Settings

enum FontChoice: String, CaseIterable {
    case system = "Default", rounded = "Rounded", serif = "Serif", avenir = "Avenir", mono = "Mono"
    func ui(_ size: Double) -> UIFont {
        let s = CGFloat(size)
        let base = UIFont.systemFont(ofSize: s, weight: .semibold)
        switch self {
        case .system: return base
        case .rounded: return base.fontDescriptor.withDesign(.rounded).map { UIFont(descriptor: $0, size: s) } ?? base
        case .serif: return base.fontDescriptor.withDesign(.serif).map { UIFont(descriptor: $0, size: s) } ?? base
        case .avenir: return UIFont(name: "AvenirNext-DemiBold", size: s) ?? base
        case .mono: return .monospacedSystemFont(ofSize: s, weight: .medium)
        }
    }
}

enum Highlight: String, CaseIterable {
    case word = "Current word lit", fade = "Read words fade", line = "Current line bold", none = "No highlight"
}

enum ScrollMode: String, CaseIterable {
    case voice = "Follow voice", auto = "Auto-scroll", manual = "Manual"
}

struct Prefs: Codable, Equatable {
    // text box
    var boxWidth = 200.0
    var boxLines = 3
    var fontSize = 13.0
    var font = FontChoice.system.rawValue
    var textHex = "#FFFFFF"
    var accentHex = "#FFD60A"
    var bgHex = "#000000"
    var bgOpacity = 1.0
    var boxTop = 50.0          // points from the top edge of the screen
    var boxX = 0.0             // sideways shift from centre
    var highlight = Highlight.word.rawValue
    var scrollMode = ScrollMode.voice.rawValue
    var autoWPM = 140.0        // auto-scroll speed, words per minute
    // camera
    var backCamera = false
    var mirror = true          // saved video only; the on-screen preview stays like a mirror
    var stabilize = true       // smooth out hand shake (strongest mode the resolution/fps allows; crops slightly)
    var vertical = true        // saved video is vertical (portrait) or horizontal; set by hand, never guessed
    var lightOn = false        // glow frame to light the face
    var lightHex = "#FFE9CC"
    var lightWidth = 70.0
    var hdr = false
    var resolution = 2160      // short side
    var fps = 30.0
    var exposure = 0.0
    var autoWB = true
    var warmth = 5500.0
    var countdown = false
    var grid = false           // 3x3 lines on the preview
    var level = false          // tilt line on the preview
    var instaGuide = false     // Instagram Reels buttons drawn over the preview
    // script
    var scriptID = ""
    var section = 0

    var cameraKey: String { "\(backCamera)\(mirror)\(vertical)\(stabilize)\(hdr)\(resolution)\(fps)\(exposure)\(autoWB)\(warmth)" }
}

final class PrefsStore: ObservableObject {
    @Published var p: Prefs { didSet { if let d = try? JSONEncoder().encode(p) { UserDefaults.standard.set(d, forKey: "prefs") } } }
    init() {
        // saved values laid over the defaults, so adding a setting in an update keeps all the others
        let base = (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(Prefs()))) as? [String: Any] ?? [:]
        let saved = UserDefaults.standard.data(forKey: "prefs").flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any] ?? [:]
        let merged = base.merging(saved) { _, new in new }
        p = (try? JSONSerialization.data(withJSONObject: merged)).flatMap { try? JSONDecoder().decode(Prefs.self, from: $0) } ?? Prefs()
    }
}

extension Color {
    init(hex: String) {
        var v: UInt64 = 0
        Scanner(string: hex.replacingOccurrences(of: "#", with: "")).scanHexInt64(&v)
        self.init(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
    }
    var hex: String {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(self).getRed(&r, green: &g, blue: &b, alpha: &a)
        func c(_ x: CGFloat) -> Int { Int((min(max(x, 0), 1) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", c(r), c(g), c(b))
    }
}

// MARK: - Takes

struct Take: Codable, Identifiable {
    var id = UUID()
    var assetID: String
    var script: String
    var section: String
    var date = Date()
    var mb: Int
    var uploaded = false
}

/// The scripts renamed on 2026-12-22 (Banks: "tribal loyalty, leptin, waypoints, what are these names?"), so takes saved before that show the new name too.
private let renamed = ["microglia": "Microglia", "microglia-cleanup": "Microglia 2", "jnk-pathway": "Insulin", "leptin": "Binge eating",
    "waypoints": "Personal journey", "shame-hiding": "Shame", "neuroinflammation": "Depression", "chronoburn": "Past and future",
    "tribal-loyalty": "Groupthink", "cognitive-distortions": "Distorted thinking", "gut-health": "Bloating",
    "mast-cells": "Histamine 1", "acid-reflux": "Histamine 2", "histamine-3am": "Histamine 3"]

final class TakeStore: ObservableObject {
    @Published var takes: [Take] { didSet { if let d = try? JSONEncoder().encode(takes) { UserDefaults.standard.set(d, forKey: "takes") } } }
    init() {
        let saved = UserDefaults.standard.data(forKey: "takes").flatMap { try? JSONDecoder().decode([Take].self, from: $0) } ?? []
        takes = saved.map { var t = $0; t.script = renamed[t.script] ?? t.script; return t }
    }
}

// MARK: - Scripts

struct Script: Codable, Identifiable, Hashable {
    var id: String
    var title: String
    var text: String
    var remote: Bool
    var sha: String? = nil          // GitHub's version of the file
    var editedFrom: String? = nil   // set when edited in the app: the GitHub version the edit started from
    var created: Date? = nil        // pasted scripts; GitHub scripts take the date from their file name
    var date: Date? {
        if let c = created { return c }
        let name = id.dropFirst(3).prefix(10)   // "gh:YYYY-MM-DD-..."
        return remote ? Script.dayFormat.date(from: String(name)) : nil
    }
    /// "2026-12-22-histamine-1.md" -> "Histamine 1"
    static func title(_ file: String) -> String {
        let s = String(file.dropLast(3)).replacingOccurrences(of: #"^\d{4}-\d{2}-\d{2}-"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "-", with: " ")
        return s.prefix(1).uppercased() + s.dropFirst()
    }
    static let dayFormat: DateFormatter = { let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.locale = Locale(identifier: "en_US_POSIX"); return f }()
    // parsing on every redraw made the scripts list lag; parse each text once
    var sections: [ScriptSection] {
        if let s = sectionCache[text] { return s }
        let s = parseSections(text); sectionCache[text] = s; return s
    }
}

nonisolated(unsafe) private var sectionCache: [String: [ScriptSection]] = [:]   // main thread only

struct ScriptSection: Hashable {
    let name: String
    let text: String
    var hook = false
}

/// "BODY" header -> one Body section; every line under "HOOKS" -> its own Hook section. No headers -> one section.
/// A "## Name" line right above a hook names it ("I always fall off" instead of "Hook 1").
func parseSections(_ text: String) -> [ScriptSection] {
    var body: [String] = [], hooks: [(name: String?, text: String)] = []
    var name: String?
    var inHooks = false, sawHeader = false
    for raw in text.components(separatedBy: .newlines) {
        let t = raw.trimmingCharacters(in: .whitespaces)
        if inHooks && t.hasPrefix("## ") { name = String(t.dropFirst(3)); continue }
        if t.isEmpty || t.hasPrefix("#") { continue }
        let head = t.split(separator: " ").first.map(String.init) ?? ""
        if head == "BODY" { inHooks = false; sawHeader = true; continue }
        if head == "HOOKS" { inHooks = true; sawHeader = true; continue }
        if inHooks { hooks.append((name, t)); name = nil } else { body.append(t) }
    }
    var out: [ScriptSection] = []
    if !body.isEmpty { out.append(.init(name: sawHeader ? "Body" : "Script", text: body.joined(separator: "\n"))) }
    for (i, h) in hooks.enumerated() { out.append(.init(name: h.name ?? "Hook \(i + 1)", text: h.text, hook: true)) }
    return out
}

@MainActor
final class ScriptStore: ObservableObject {
    @Published var scripts: [Script] = []
    @Published var status = ""
    private let file = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("scripts.json")

    init() { scripts = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([Script].self, from: $0) } ?? [] }

    private func save() { try? JSONEncoder().encode(scripts).write(to: file) }

    /// Pulls every scripts/*.md from the GitHub repo. Newest first when files are named YYYY-MM-DD-name.md.
    func refresh() async {
        struct Item: Decodable { let name: String; let sha: String; let download_url: String? }
        status = "Updating…"
        do {
            let api = URL(string: "https://api.github.com/repos/Bamksy/teleprompter/contents/scripts")!
            let (d, _) = try await URLSession.shared.data(from: api)
            let items = try JSONDecoder().decode([Item].self, from: d).filter { $0.name.hasSuffix(".md") }
            var remote: [Script] = []
            for it in items.sorted(by: { $0.name > $1.name }) {
                // an in-app edit wins until the file changes on GitHub (e.g. edited via Jarvis/Telegram), then GitHub wins.
                // Matched by content, so the edit survives the file being renamed there.
                if var o = scripts.first(where: { $0.remote && $0.editedFrom == it.sha }) {
                    if o.id != "gh:" + it.name { o.id = "gh:" + it.name; o.title = Script.title(it.name) }
                    remote.append(o); continue
                }
                guard let u = it.download_url.flatMap(URL.init(string:)) else { continue }
                let (t, _) = try await URLSession.shared.data(from: u)
                remote.append(Script(id: "gh:" + it.name, title: Script.title(it.name),
                                     text: String(decoding: t, as: UTF8.self), remote: true, sha: it.sha))
            }
            scripts = remote.filter { !deleted.contains($0.sha ?? $0.id) } + scripts.filter { !$0.remote }
            save()
            status = ""
        } catch {
            status = "Offline: showing saved scripts"
        }
    }

    func add(title: String, text: String) {
        scripts.insert(Script(id: "local:" + UUID().uuidString, title: title, text: text, remote: false, created: Date()), at: 0)
        save()
    }

    func update(_ id: String, title: String, text: String) {
        guard let i = scripts.firstIndex(where: { $0.id == id }) else { return }
        scripts[i].title = title
        scripts[i].text = text
        if scripts[i].remote { scripts[i].editedFrom = scripts[i].sha }
        save()
    }

    /// Replace one part (Body or a Hook) and rebuild the script text in the BODY / HOOKS format.
    func updateSection(_ id: String, index: Int, text: String) {
        guard let s = scripts.first(where: { $0.id == id }) else { return }
        var parts = s.sections
        guard parts.indices.contains(index) else { return }
        let new = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let old = parts[index]
        parts[index] = ScriptSection(name: old.name, text: old.hook ? new.replacingOccurrences(of: "\n", with: " ") : new, hook: old.hook)  // a hook is one line
        let hooks = parts.filter(\.hook).map { $0.name.hasPrefix("Hook ") ? $0.text : "## \($0.name)\n\($0.text)" }
        let body = parts.first { !$0.hook }?.text ?? ""
        let full = hooks.isEmpty && parts.first?.name == "Script" ? body
            : "BODY\n" + body + (hooks.isEmpty ? "" : "\n\nHOOKS\n" + hooks.joined(separator: "\n"))
        update(id, title: s.title, text: full)
    }

    /// Scripts deleted in the app, by GitHub version: they stay away on refresh, and come back only if the script is changed there.
    private var deleted: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: "deletedScripts") ?? []) }
        set { UserDefaults.standard.set(Array(newValue), forKey: "deletedScripts") }
    }

    func delete(_ ids: Set<String>) {
        deleted.formUnion(scripts.filter { ids.contains($0.id) && $0.remote }.map { $0.sha ?? $0.id })
        scripts.removeAll { ids.contains($0.id) }
        save()
    }
}
