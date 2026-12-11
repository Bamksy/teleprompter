import SwiftUI
import AVFoundation
import Photos

enum SheetKind: String, Identifiable { case style, settings, scripts, edit; var id: String { rawValue } }

struct ContentView: View {
    @StateObject private var cam = Camera()
    @StateObject private var speech = Speech()
    @StateObject private var prefs = PrefsStore()
    @StateObject private var scripts = ScriptStore()
    @StateObject private var takes = TakeStore()
    @StateObject private var follower = Follower()
    @State private var sheet: SheetKind?
    @State private var recStart = Date()
    @State private var countdown: Int?
    @State private var countdownTask: Task<Void, Never>?
    @State private var focusPoint: CGPoint?
    @State private var focusTouch = 0            // bumps on every tap/drag; the square hides 2 s after the last one
    @State private var dragStartBias: Double?
    @State private var camSide: Edge?            // nil in portrait; in landscape, the side the front camera is on
    @State private var autoBase: (date: Date, pos: Int)?
    @State private var note: String?

    private var script: Script? { scripts.scripts.first { $0.id == prefs.p.scriptID } ?? scripts.scripts.first }
    private var section: ScriptSection? {
        guard let s = script?.sections, !s.isEmpty else { return nil }
        return s[min(prefs.p.section, s.count - 1)]
    }

    var body: some View {
        ZStack {
            CameraPreview(session: cam.session) { layerPoint, devicePoint in
                cam.focus(devicePoint)
                prefs.p.exposure = 0          // like the Camera app: a new tap starts from neutral brightness
                focusPoint = layerPoint
                touchFocus()
            }
            .ignoresSafeArea()

            if let f = focusPoint {
                // drag up/down anywhere near the square to brighten/darken
                HStack(spacing: 6) {
                    RoundedRectangle(cornerRadius: 4).stroke(.yellow, lineWidth: 1.5).frame(width: 70, height: 70)
                    Image(systemName: "sun.max.fill").foregroundStyle(.yellow).font(.system(size: 14))
                        .offset(y: -CGFloat(prefs.p.exposure) * 20)
                }
                .frame(width: 180, height: 240)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 2)
                    .onChanged { v in
                        let start = dragStartBias ?? prefs.p.exposure
                        dragStartBias = start
                        prefs.p.exposure = ((start - v.translation.height / 80) * 10).rounded() / 10
                        prefs.p.exposure = prefs.p.exposure.clamped(-3, 3)
                        touchFocus()
                    }
                    .onEnded { _ in dragStartBias = nil })
                .position(f)
                .ignoresSafeArea()
            }

            // portrait: under the camera at the top; landscape: beside the camera on its side edge
            Group {
                if follower.words.isEmpty {
                    Text(scripts.scripts.isEmpty ? "No scripts yet" : "")
                        .font(.caption).foregroundStyle(.white)
                } else {
                    PrompterBox(words: follower.words, pos: follower.pos, locked: follower.locked, p: prefs.p,
                                onTap: { sheet = .style }, onScrollTo: { i in
                                    follower.jump(to: i)
                                    if autoBase != nil { autoBase = (Date(), i) }
                                })
                        .onLongPressGesture { sheet = .edit }
                }
            }
            .offset(x: camSide == nil ? prefs.p.boxX : 0, y: camSide == nil ? 0 : prefs.p.boxX)
            .padding(Edge.Set(camSide ?? .top), prefs.p.boxTop)
            .frame(maxWidth: .infinity, maxHeight: .infinity,
                   alignment: camSide == .leading ? .leading : camSide == .trailing ? .trailing : .top)
            .ignoresSafeArea()
            .onReceive(NotificationCenter.default.publisher(for: UIDevice.orientationDidChangeNotification)) { _ in
                DispatchQueue.main.async { updateCamSide() }
            }
            .onAppear { updateCamSide() }

            if let n = countdown {
                Text("\(n)").font(.system(size: 120, weight: .bold, design: .rounded)).foregroundStyle(.white)
                    .shadow(radius: 10).transition(.scale.combined(with: .opacity)).id(n)
            }

            VStack(spacing: 10) {
                Spacer()
                if let e = cam.error { Text(e).font(.caption).foregroundStyle(.yellow).padding(.horizontal) }
                if let n = note { Text(n).font(.caption.bold()).foregroundStyle(.white).padding(8).background(.black.opacity(0.6), in: Capsule()) }
                if cam.isRecording {
                    TimelineView(.periodic(from: .now, by: 1)) { ctx in
                        HStack(spacing: 6) {
                            Circle().fill(.red).frame(width: 8, height: 8)
                            Text(clock(ctx.date.timeIntervalSince(recStart))).font(.caption.monospacedDigit())
                        }
                        .foregroundStyle(.white).padding(.horizontal, 10).padding(.vertical, 5)
                        .background(.black.opacity(0.5), in: Capsule())
                    }
                } else if let take = cam.lastTake {
                    TakeBar(url: take, save: { save(take) }, delete: {
                        try? FileManager.default.removeItem(at: take); cam.lastTake = nil
                    })
                } else if let sc = script, let sec = section {
                    Button { sheet = .scripts } label: { chip("\(sc.title) · \(sec.name)") }
                }
                controls
            }
        }
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .animation(.smooth(duration: 0.25), value: countdown)
        .sheet(item: $sheet) { kind in
            switch kind {
            case .style: StyleSheet(p: $prefs.p)
            case .edit:
                if let s = script {
                    PasteSheet(title: s.title, text: s.text, heading: "Edit script") { scripts.update(s.id, title: $0, text: $1) }
                }
            case .settings: SettingsSheet(p: $prefs.p, takes: takes, openStyle: { sheet = nil; DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { sheet = .style } })
            case .scripts: ScriptsSheet(store: scripts, p: $prefs.p)
            }
        }
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            cam.onAudio = { [weak speech] sb in speech?.append(sb) }
            cam.start(prefs.p)
            speech.start()
        }
        .task { await scripts.refresh() }
        .onChange(of: prefs.p.cameraKey) { cam.apply(prefs.p) }
        .onChange(of: section, initial: true) { loadSection() }
        .onChange(of: speech.text) { if prefs.p.scrollMode == ScrollMode.voice.rawValue { follower.hear(speech.text) } }
        .onChange(of: prefs.p.autoWPM) { if autoBase != nil { autoBase = (Date(), follower.pos) } }
        .onChange(of: cam.isRecording) { if !cam.isRecording { autoBase = nil } }
        .onReceive(Timer.publish(every: 1.0 / 30, on: .main, in: .common).autoconnect()) { now in
            guard let b = autoBase else { return }
            let i = b.pos + Int(now.timeIntervalSince(b.date) * prefs.p.autoWPM / 60)
            if i != follower.pos { follower.jump(to: i) }
        }
    }

    private func loadSection() {
        let w = makeWords(section?.text ?? "")
        follower.load(w, transcript: speech.text)
        var seen = Set<String>()
        speech.hints = w.filter { $0.weight >= 2 }.map { $0.text.trimmingCharacters(in: .punctuationCharacters) }
            .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    }

    private var controls: some View {
        HStack(alignment: .center, spacing: 8) {
            Menu {
                ForEach(cam.resolutions(hdr: prefs.p.hdr).reversed(), id: \.self) { r in
                    Button(resName(r)) { prefs.p.resolution = r }
                }
            } label: { chip(resName(cam.activeShort)) }
            .disabled(cam.isRecording)

            Menu {
                ForEach(cam.fpsOptions(short: cam.activeShort, hdr: prefs.p.hdr).reversed(), id: \.self) { r in
                    Button("\(Int(r)) fps") { prefs.p.fps = r }
                }
            } label: { chip("\(Int(cam.activeFPS)) fps") }
            .disabled(cam.isRecording)

            Spacer()
            Button(action: tapRecord) {
                ZStack {
                    Circle().stroke(.white, lineWidth: 4).frame(width: 72, height: 72)
                    RoundedRectangle(cornerRadius: cam.isRecording ? 6 : 30)
                        .fill(.red).frame(width: cam.isRecording ? 30 : 58, height: cam.isRecording ? 30 : 58)
                }
            }
            .animation(.smooth(duration: 0.2), value: cam.isRecording)
            Spacer()

            // Rotate: quarter turn per tap for the saved video; the icon shows which way it will be
            Button { prefs.p.turns = (prefs.p.turns + 1) % 4 } label: {
                Image(systemName: "rectangle.portrait.and.arrow.forward").font(.system(size: 15, weight: .semibold))
                    .rotationEffect(.degrees(Double(prefs.p.turns) * 90))
                    .foregroundStyle(prefs.p.turns == 0 ? .white : .yellow)
                    .frame(width: 36, height: 36).background(.black.opacity(0.55), in: Circle())
            }
            .disabled(cam.isRecording)
            .accessibilityLabel("Rotate saved video, \(prefs.p.turns * 90) degrees")
            Button { prefs.p.mirror.toggle() } label: {
                Image(systemName: "arrow.left.and.right").font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(prefs.p.mirror ? .yellow : .white)
                    .frame(width: 36, height: 36).background(.black.opacity(0.55), in: Circle())
            }
            .disabled(cam.isRecording)
            .accessibilityLabel(prefs.p.mirror ? "Mirror saved video: on" : "Mirror saved video: off")
            Button { sheet = .scripts } label: { icon("doc.text") }.disabled(cam.isRecording)
            Button { sheet = .settings } label: { icon("gearshape") }.disabled(cam.isRecording)
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 20)
    }

    private func tapRecord() {
        if cam.isRecording { cam.stopRecording(); return }
        if countdown != nil { countdownTask?.cancel(); countdown = nil; return }
        guard prefs.p.countdown else { return startNow() }
        countdownTask = Task { @MainActor in
            for n in [3, 2, 1] {
                countdown = n
                try? await Task.sleep(for: .seconds(1))
                if Task.isCancelled { return }
            }
            countdown = nil
            startNow()
        }
    }

    private func startNow() {
        follower.reset(transcript: speech.text)
        recStart = Date()
        autoBase = prefs.p.scrollMode == ScrollMode.auto.rawValue ? (Date(), 0) : nil   // auto-scroll runs while recording
        let name = [script?.title, section?.name].compactMap { $0 }.joined(separator: "_")
            .replacingOccurrences(of: " ", with: "").lowercased()
        cam.turns = prefs.p.turns
        cam.startRecording(name: name.isEmpty ? "take" : name)
    }

    private func save(_ url: URL) {
        let mb = ((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) / 1_000_000
        let scriptTitle = script?.title ?? "", sectionName = section?.name ?? ""
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else {
                DispatchQueue.main.async { cam.error = "Allow Photos access: Settings → Prompter → Photos." }
                return
            }
            var assetID: String?
            PHPhotoLibrary.shared().performChanges({
                let r = PHAssetCreationRequest.forAsset()
                let o = PHAssetResourceCreationOptions()
                o.shouldMoveFile = true   // move, don't copy: no second copy left on the phone
                r.addResource(with: .video, fileURL: url, options: o)
                assetID = r.placeholderForCreatedAsset?.localIdentifier
            }) { ok, err in
                DispatchQueue.main.async {
                    guard ok else { cam.error = "Could not save: \(err?.localizedDescription ?? "unknown")"; return }
                    takes.takes.insert(Take(assetID: assetID ?? "", script: scriptTitle, section: sectionName, mb: mb), at: 0)
                    cam.lastTake = nil
                    flash("Saved to Photos")
                }
            }
        }
    }

    private func flash(_ s: String) {
        note = s
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { if note == s { note = nil } }
    }

    private func resName(_ r: Int) -> String { r >= 2160 ? "4K" : r == 1440 ? "2K" : r == 0 ? "…" : "\(r)p" }

    private func updateCamSide() {
        switch (UIApplication.shared.connectedScenes.first as? UIWindowScene)?.interfaceOrientation {
        case .landscapeLeft: camSide = .trailing   // home side left, camera right
        case .landscapeRight: camSide = .leading
        default: camSide = nil
        }
    }

    private func touchFocus() {
        focusTouch += 1
        let mine = focusTouch
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { if focusTouch == mine { focusPoint = nil } }
    }

    private func chip(_ s: String) -> some View {
        Text(s).font(.caption.weight(.semibold)).foregroundStyle(.white).lineLimit(1)
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(.black.opacity(0.55), in: Capsule())
    }

    private func icon(_ name: String) -> some View {
        Image(systemName: name).font(.system(size: 16, weight: .semibold)).foregroundStyle(.white)
            .frame(width: 36, height: 36).background(.black.opacity(0.55), in: Circle())
    }
}

func clock(_ t: TimeInterval) -> String { String(format: "%d:%02d", Int(t) / 60, Int(t) % 60) }

struct TakeBar: View {
    let url: URL
    let save: () -> Void
    let delete: () -> Void
    var body: some View {
        let mb = ((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) / 1_000_000
        HStack(spacing: 14) {
            Text("Take · \(mb) MB").font(.caption).foregroundStyle(.white)
            Button(action: save) { Text("Save").font(.caption.bold()) }
            Button(role: .destructive, action: delete) { Text("Delete").font(.caption.bold()) }
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
        .background(.black.opacity(0.7), in: Capsule())
    }
}

struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession
    var onTap: (CGPoint, CGPoint) -> Void   // (screen point, device point 0...1)

    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var preview: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
        var onTap: ((CGPoint, CGPoint) -> Void)?
        override func layoutSubviews() {
            super.layoutSubviews()
            // keep the preview upright when the screen rotates
            let angle: CGFloat = switch window?.windowScene?.interfaceOrientation {
            case .landscapeRight: 0
            case .landscapeLeft: 180
            case .portraitUpsideDown: 270
            default: 90
            }
            if let c = preview.connection, c.isVideoRotationAngleSupported(angle) { c.videoRotationAngle = angle }
        }
        @objc func tapped(_ g: UITapGestureRecognizer) {
            let p = g.location(in: self)
            onTap?(p, preview.captureDevicePointConverted(fromLayerPoint: p))
        }
    }

    func makeUIView(context: Context) -> PreviewView {
        let v = PreviewView()
        v.preview.session = session
        v.preview.videoGravity = .resizeAspectFill
        v.addGestureRecognizer(UITapGestureRecognizer(target: v, action: #selector(PreviewView.tapped(_:))))
        return v
    }

    func updateUIView(_ uiView: PreviewView, context: Context) { uiView.onTap = onTap }
}
