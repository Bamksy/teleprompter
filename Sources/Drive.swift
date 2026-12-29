import AuthenticationServices
import CryptoKit
import Photos
import UIKit

/// Sends a script's saved takes to Google Drive: My Drive/Prompter/<script date time>/Body.mov, Hook 1.mov ...
/// Files go into Prompter/.uploading first; the folder is moved into Prompter only once every take is up,
/// so the PC editor (which watches the Prompter folder) never starts on half a reel.
/// Uploads run in a background URLSession, so they keep going when the app is closed.
final class Drive: NSObject, ObservableObject, URLSessionDataDelegate, ASWebAuthenticationPresentationContextProviding {
    static let shared = Drive()

    // Prompter's Google login ID (iOS client, project "Prompter"). Not a secret: iOS clients have none.
    private let clientID = "959565499415-9s4g7tdocsvitdmap8g5u0e2p9f4uias.apps.googleusercontent.com"
    private var scheme: String { "com.googleusercontent.apps." + clientID.replacingOccurrences(of: ".apps.googleusercontent.com", with: "") }
    private var redirect: String { scheme + ":/oauth" }

    /// script title -> what the Takes screen shows ("Sending 42%", "Sent to editor", an error)
    @Published var status: [String: String] = [:]
    /// script title -> 0...1 while its takes upload
    @Published var progress: [String: Double] = [:]
    /// Scripts whose send shows on the camera screen: while sending, a few seconds after it's sent, or until an error is tapped
    @Published var onCamera: [String] = []

    /// One send = one reel folder. Kept on disk so a relaunch in the background can finish it.
    private struct Batch: Codable { var script: String; var folder: String; var parent: String; var holding: String
                                    var takeIDs: [UUID]; var left: Int; var failed = false
                                    var total: Int?; var sent: Int? }   // bytes; optional so a send saved by an older version still loads
    private var batches: [String: Batch] {
        get { UserDefaults.standard.data(forKey: "driveBatches").flatMap { try? JSONDecoder().decode([String: Batch].self, from: $0) } ?? [:] }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: "driveBatches") }
    }
    private let lock = NSLock()
    var finishEvents: (() -> Void)?   // from the app delegate, called once the background session is done

    lazy var session: URLSession = {
        let c = URLSessionConfiguration.background(withIdentifier: "com.bamksy.teleprompter.drive")
        c.sessionSendsLaunchEvents = true
        c.isDiscretionary = false
        return URLSession(configuration: c, delegate: self, delegateQueue: nil)
    }()

    // MARK: - Send

    func send(script: String, takes: [Take], store: TakeStore) {
        guard !takes.isEmpty else { return }
        show(script, "Getting ready…")
        self.store = store   // marked "sent" when the batch finishes
        let id = UUID().uuidString
        let work = Task {
            var made: String?   // the Drive folder, once it exists
            defer { DispatchQueue.main.async { self.starting[id] = nil } }
            do {
                let token = try await accessToken()
                guard await PHPhotoLibrary.requestAuthorization(for: .readWrite) != .denied else {
                    throw Fail("Allow Photos access: Settings → Prompter → Photos.")
                }
                let root = try await folder("Prompter", in: "root", token)
                let holding = try await folder(".uploading", in: root, token)
                let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HHmm"; f.locale = Locale(identifier: "en_US_POSIX")
                let stamp = f.string(from: Date())   // no slashes: the folder lands on Windows
                let reel = try await folder("\(script.isEmpty ? "take" : script) \(stamp)", in: holding, token, create: true)
                made = reel

                // oldest first; a part filmed twice gets "take 2"
                var seen: [String: Int] = [:]
                var files: [(URL, String, UUID)] = []
                for t in takes.sorted(by: { $0.date < $1.date }) {
                    try Task.checkCancellation()
                    show(script, "Preparing \(files.count + 1) of \(takes.count)…")
                    let part = t.section.isEmpty ? "Take" : t.section
                    seen[part, default: 0] += 1
                    let name = seen[part]! > 1 ? "\(part) take \(seen[part]!).mov" : "\(part).mov"
                    files.append((try await export(t.assetID), name, t.id))
                }

                try Task.checkCancellation()
                lock.withLock { batches[id] = Batch(script: script, folder: reel, parent: root, holding: holding,
                                                    takeIDs: files.map(\.2), left: files.count,
                                                    total: files.reduce(0) { $0 + ((try? $1.0.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }) }
                for (url, name, _) in files {
                    var r = URLRequest(url: URL(string: "https://www.googleapis.com/upload/drive/v3/files?uploadType=resumable")!)
                    r.httpMethod = "POST"
                    r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
                    r.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
                    r.setValue("video/quicktime", forHTTPHeaderField: "X-Upload-Content-Type")
                    r.httpBody = try JSONSerialization.data(withJSONObject: ["name": name, "parents": [reel]])
                    let (_, resp) = try await URLSession.shared.data(for: r)
                    guard let loc = (resp as? HTTPURLResponse)?.value(forHTTPHeaderField: "Location"), let u = URL(string: loc) else {
                        throw Fail("Google Drive refused the upload.")
                    }
                    try Task.checkCancellation()
                    var put = URLRequest(url: u)
                    put.httpMethod = "PUT"
                    put.setValue("video/quicktime", forHTTPHeaderField: "Content-Type")
                    let task = session.uploadTask(with: put, fromFile: url)
                    task.taskDescription = "\(id)|\(url.path)"
                    task.resume()
                }
                showProgress()
            } catch {
                if Task.isCancelled {
                    lock.withLock { batches[id] = nil }
                    if let made { trash(made) }
                    clear(script)
                } else {
                    show(script, (error as? Fail)?.text ?? "Couldn't send: \(error.localizedDescription)")
                }
            }
        }
        starting[id] = (script, work)
    }
    private weak var store: TakeStore?

    // MARK: - Cancel

    private var starting: [String: (script: String, work: Task<Void, Never>)] = [:]   // sends still getting ready; main thread only

    func isSending(_ script: String) -> Bool {
        let s = status[script] ?? ""
        return progress[script] != nil || s.hasPrefix("Getting ready") || s.hasPrefix("Preparing")
    }

    /// Stops this script's send. The PC never sees it (the folder is still in .uploading) and the takes stay on the phone.
    func cancel(_ script: String) {
        starting.values.filter { $0.script == script }.forEach { $0.work.cancel() }
        let gone: [String: Batch] = lock.withLock {
            let g = batches.filter { $0.value.script == script }
            batches = batches.filter { $0.value.script != script }
            return g
        }
        guard !gone.isEmpty else { return }
        session.getAllTasks { [self] tasks in
            for t in tasks where gone.keys.contains(where: { (t.taskDescription ?? "").hasPrefix($0) }) { t.cancel() }
            gone.values.forEach { trash($0.folder) }
            clear(script)
        }
    }

    private func clear(_ script: String) {
        DispatchQueue.main.async {
            self.status[script] = nil; self.progress[script] = nil
            self.onCamera.removeAll { $0 == script }
        }
    }

    /// Half-sent folder into Drive's trash. If this fails it just stays in .uploading, which the PC ignores.
    private func trash(_ folder: String) {
        Task {
            var r = URLRequest(url: URL(string: "https://www.googleapis.com/drive/v3/files/\(folder)")!)
            r.httpMethod = "PATCH"
            r.setValue("Bearer \(try await accessToken())", forHTTPHeaderField: "Authorization")
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = Data(#"{"trashed": true}"#.utf8)
            try await check(r)
        }
    }

    /// Copies a take out of Photos into a temp file to upload.
    private func export(_ assetID: String) async throws -> URL {
        guard let a = PHAsset.fetchAssets(withLocalIdentifiers: [assetID], options: nil).firstObject,
              let res = PHAssetResource.assetResources(for: a).first(where: { $0.type == .video }) else {
            throw Fail("A take is missing from Photos (deleted?).")
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mov")
        let o = PHAssetResourceRequestOptions(); o.isNetworkAccessAllowed = true
        try await PHAssetResourceManager.default().writeData(for: res, toFile: url, options: o)
        return url
    }

    // MARK: - Background upload results

    private var lastShown = Date.distantPast   // only touched on the session's own (serial) queue

    func urlSession(_ s: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64, totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        guard Date().timeIntervalSince(lastShown) > 0.3 else { return }
        lastShown = Date()
        showProgress()
    }

    private var samples: [String: [(at: Date, bytes: Int)]] = [:]   // batch id -> last ~20 s of progress; guarded by lock

    /// "about 3 min left" from the last ~20 s of upload speed, or nil until there's enough to go on.
    private func timeLeft(_ id: String, sent: Int, total: Int) -> String? {
        let now = Date()
        let window: [(at: Date, bytes: Int)] = lock.withLock {
            var w = (samples[id] ?? []).filter { now.timeIntervalSince($0.at) < 20 }
            if let last = w.last, last.bytes > sent { w = [] }   // iOS restarted an upload: measure again
            w.append((at: now, bytes: sent))
            samples[id] = w
            return w
        }
        guard let first = window.first, now.timeIntervalSince(first.at) >= 3, sent > first.bytes else { return nil }
        let secs = Double(total - sent) / (Double(sent - first.bytes) / now.timeIntervalSince(first.at))
        if secs < 60 { return "under a minute left" }
        let mins = Int((secs / 60).rounded(.up))
        return mins < 60 ? "about \(mins) min left" : "about \(mins / 60) h \(mins % 60) min left"
    }

    /// Percent of every running send: bytes of its finished takes + what its running uploads have sent so far.
    /// Asks iOS for the numbers instead of counting, so it's right again after the app was closed.
    func showProgress() {
        session.getAllTasks { [self] tasks in
            for (id, b) in lock.withLock({ batches }) where !b.failed {
                guard let total = b.total, total > 0 else { continue }
                let moving = tasks.filter { $0.state != .completed && ($0.taskDescription ?? "").hasPrefix(id) }
                    .reduce(0) { $0 + Int($1.countOfBytesSent) }
                let sent = (b.sent ?? 0) + moving
                let k = min(0.99, Double(sent) / Double(total))   // 100% is "Sent to editor"
                let left = timeLeft(id, sent: sent, total: total).map { " · " + $0 } ?? ""
                show(b.script, "Sending \(Int(k * 100))%\(left) · \(b.takeIDs.count - b.left) of \(b.takeIDs.count) takes up", k)
            }
        }
    }

    func urlSession(_ s: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let parts = (task.taskDescription ?? "").split(separator: "|", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return }
        try? FileManager.default.removeItem(atPath: parts[1])
        let code = (task.response as? HTTPURLResponse)?.statusCode ?? 0
        let ok = error == nil && (200..<300).contains(code)
        var done: Batch?
        lock.withLock {
            guard var b = batches[parts[0]] else { return }
            b.left -= 1; if !ok { b.failed = true }
            b.sent = (b.sent ?? 0) + Int(task.countOfBytesSent)
            if b.left == 0 { batches[parts[0]] = nil; samples[parts[0]] = nil; done = b } else { batches[parts[0]] = b }
            if !ok { show(b.script, "A take failed to send. Try again.") }
        }
        if ok { showProgress() }
        guard let b = done, !b.failed else { return }
        let bg = UIApplication.shared.beginBackgroundTask()
        Task {
            defer { UIApplication.shared.endBackgroundTask(bg) }
            do {
                // all takes are up: move the reel folder out of .uploading so the editor picks it up
                var r = URLRequest(url: URL(string: "https://www.googleapis.com/drive/v3/files/\(b.folder)?addParents=\(b.parent)&removeParents=\(b.holding)")!)
                r.httpMethod = "PATCH"
                r.setValue("Bearer \(try await accessToken())", forHTTPHeaderField: "Authorization")
                r.setValue("application/json", forHTTPHeaderField: "Content-Type")
                r.httpBody = Data("{}".utf8)
                _ = try await check(r)
                show(b.script, sentText)
                await MainActor.run {
                    guard let st = store else { return }
                    for i in st.takes.indices where b.takeIDs.contains(st.takes[i].id) { st.takes[i].uploaded = true }
                }
            } catch {
                show(b.script, "Couldn't finish sending: \(error.localizedDescription)")
            }
        }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        DispatchQueue.main.async { self.finishEvents?(); self.finishEvents = nil }
    }

    // MARK: - Drive folders

    private func folder(_ name: String, in parent: String, _ token: String, create: Bool = false) async throws -> String {
        let mime = "application/vnd.google-apps.folder"
        if !create {
            let q = "name = '\(name.replacingOccurrences(of: "'", with: "\\'"))' and mimeType = '\(mime)' and '\(parent)' in parents and trashed = false"
            var c = URLComponents(string: "https://www.googleapis.com/drive/v3/files")!
            c.queryItems = [URLQueryItem(name: "q", value: q), URLQueryItem(name: "fields", value: "files(id)")]
            var r = URLRequest(url: c.url!)
            r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            if let id = ((try await check(r))["files"] as? [[String: Any]])?.first?["id"] as? String { return id }
        }
        var r = URLRequest(url: URL(string: "https://www.googleapis.com/drive/v3/files?fields=id")!)
        r.httpMethod = "POST"
        r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try JSONSerialization.data(withJSONObject: ["name": name, "mimeType": mime, "parents": [parent]])
        guard let id = (try await check(r))["id"] as? String else { throw Fail("Couldn't make the Drive folder.") }
        return id
    }

    @discardableResult
    private func check(_ r: URLRequest) async throws -> [String: Any] {
        let (d, resp) = try await URLSession.shared.data(for: r)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else { throw Fail("Google Drive error \(code).") }
        return (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] ?? [:]
    }

    // MARK: - Google sign-in (OAuth with PKCE; the refresh token lives in the Keychain)

    private func accessToken() async throws -> String {
        if refreshToken == nil { try await signIn() }
        guard let rt = refreshToken else { throw Fail("Sign in to Google to send takes.") }
        let j = try await tokenCall(["grant_type": "refresh_token", "refresh_token": rt, "client_id": clientID])
        guard let t = j["access_token"] as? String else {
            refreshToken = nil   // revoked or expired: ask to sign in again next time
            throw Fail("Google sign-in expired. Tap Send again to sign in.")
        }
        return t
    }

    @MainActor private func signIn() async throws {
        let verifier = (0..<64).map { _ in "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~".randomElement()! }.map(String.init).joined()
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        var c = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        c.queryItems = [.init(name: "client_id", value: clientID), .init(name: "redirect_uri", value: redirect),
                        .init(name: "response_type", value: "code"), .init(name: "scope", value: "https://www.googleapis.com/auth/drive.file"),
                        .init(name: "code_challenge", value: challenge), .init(name: "code_challenge_method", value: "S256")]
        let back: URL = try await withCheckedThrowingContinuation { cont in
            let s = ASWebAuthenticationSession(url: c.url!, callbackURLScheme: scheme) { url, err in
                if let url { cont.resume(returning: url) } else { cont.resume(throwing: err ?? Fail("Sign-in cancelled.")) }
            }
            s.presentationContextProvider = self
            s.start()
        }
        guard let code = URLComponents(url: back, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "code" })?.value else {
            throw Fail("Google sign-in didn't finish.")
        }
        let j = try await tokenCall(["grant_type": "authorization_code", "code": code, "client_id": clientID,
                                     "redirect_uri": redirect, "code_verifier": verifier])
        refreshToken = j["refresh_token"] as? String
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        (UIApplication.shared.connectedScenes.first as? UIWindowScene)?.keyWindow ?? ASPresentationAnchor()
    }

    private func tokenCall(_ form: [String: String]) async throws -> [String: Any] {
        var r = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        r.httpMethod = "POST"
        r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var c = URLComponents(); c.queryItems = form.map { URLQueryItem(name: $0.key, value: $0.value) }
        r.httpBody = Data((c.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B").utf8)
        let (d, _) = try await URLSession.shared.data(for: r)
        return (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] ?? [:]
    }

    private var refreshToken: String? {
        get {
            var out: AnyObject?
            let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "drive",
                                    kSecReturnData as String: true]
            guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
            return String(data: d, encoding: .utf8)
        }
        set {
            let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "drive"]
            SecItemDelete(q as CFDictionary)
            if let v = newValue {
                var add = q; add[kSecValueData as String] = Data(v.utf8)
                add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock   // readable while uploading in the background
                SecItemAdd(add as CFDictionary, nil)
            }
        }
    }

    private let sentText = "Sent to editor ✓"

    private func show(_ script: String, _ text: String, _ done: Double? = nil) {
        DispatchQueue.main.async {
            self.status[script] = text; self.progress[script] = done
            if !self.onCamera.contains(script) { self.onCamera.append(script) }
            guard text == self.sentText else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 8) {
                if self.status[script] == self.sentText { self.onCamera.removeAll { $0 == script } }
            }
        }
    }
}

private struct Fail: Error { let text: String; init(_ t: String) { text = t } }
