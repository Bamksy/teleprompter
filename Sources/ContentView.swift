import SwiftUI
import AVFoundation
import Photos
import AVKit

enum SheetKind: String, Identifiable { case style, takes, scripts, edit; var id: String { rawValue } }

struct ContentView: View {
    @StateObject private var cam = Camera()
    // held without observing: its text changes many times a second and redrawing the whole screen for it caused lag
    @State private var speech = Speech()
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
    @State private var showStrip = false
    @State private var flipping = false   // blurred while the camera switches, so the sideways first frame never shows
    @State private var flipAngle = 0.0    // card-flip turn, like the Camera app
    @State private var flipStart = Date()
    @State private var oldBrightness: CGFloat?

    private var script: Script? { scripts.scripts.first { $0.id == prefs.p.scriptID } ?? scripts.scripts.first }
    private var section: ScriptSection? {
        guard let s = script?.sections, !s.isEmpty else { return nil }
        return s[min(prefs.p.section, s.count - 1)]
    }

    var body: some View {
        ZStack {
            CameraPreview(cam: cam) { layerPoint, devicePoint in
                cam.focus(devicePoint)
                prefs.p.exposure = 0          // like the Camera app: a new tap starts from neutral brightness
                focusPoint = layerPoint
                touchFocus()
            }
            .blur(radius: flipping ? 30 : 0)
            .scaleEffect(flipping ? 0.94 : 1)
            .rotation3DEffect(.degrees(flipAngle), axis: (x: 0, y: 1, z: 0), perspective: 0.4)
            .ignoresSafeArea()

            if prefs.p.grid { GridGuide() }
            if prefs.p.level { LevelGuide() }
            if prefs.p.instaGuide {
                InstagramGuide()
                TakesButton { sheet = .takes }.disabled(cam.isRecording)
            }

            if prefs.p.lightOn {
                // bright at the screen edge, fading softly toward the middle; corners follow the screen's curve
                let c = Color(hex: prefs.p.lightHex), w = prefs.p.lightWidth
                ZStack {
                    RoundedRectangle(cornerRadius: 56, style: .continuous).strokeBorder(c, lineWidth: w * 1.6).blur(radius: w * 0.7)
                    RoundedRectangle(cornerRadius: 56, style: .continuous).strokeBorder(c, lineWidth: w * 0.45).blur(radius: w * 0.15)
                }
                .compositingGroup()
                .ignoresSafeArea().allowsHitTesting(false)
                .transition(.opacity)
            }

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
              VStack(spacing: 10) {
                if let e = cam.error { Text(e).font(.caption).foregroundStyle(.yellow).padding(.horizontal) }
                if let n = note { Text(n).font(.caption.bold()).foregroundStyle(.white).padding(8).background(.black.opacity(0.6), in: Capsule()) }
                if !cam.isRecording { SendBanner { sheet = .takes } }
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
                    TakeBar(url: take, view: { playTake(take) }, save: { save(take) }, delete: {
                        try? FileManager.default.removeItem(at: take); cam.lastTake = nil
                    })
                    .transition(.scale(scale: 0.6).combined(with: .opacity))
                } else {
                    HStack(spacing: 8) {
                        if let sc = script, let sec = section {
                            Button { sheet = .scripts } label: { chip("\(sc.title) · \(sec.name)") }
                        }
                        RoomCheck(short: cam.activeShort, fps: cam.activeFPS)
                    }
                }
                if !cam.isRecording && showStrip {
                    SettingsStrip(p: $prefs.p, stabOK: cam.stabOK, openStyle: { sheet = .style }, openTakes: { sheet = .takes })
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                MicBar(cam: cam)
                controls
              }
              .frame(maxWidth: .infinity)
              // taps anywhere in the button area (take bar down to the bottom edge) never reach the camera's
              // tap-to-expose, so a slightly missed tap on record doesn't change the exposure
              .background {
                  Color.clear.contentShape(Rectangle()).onTapGesture {}
                      .padding(.top, -16).ignoresSafeArea(edges: .bottom)
              }
            }
        }
        .buttonStyle(PopStyle())
        .animation(.spring(response: 0.4, dampingFraction: 0.75), value: prefs.p.lightOn)
        .animation(.spring(response: 0.4, dampingFraction: 0.7), value: cam.lastTake)
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .animation(.smooth(duration: 0.25), value: countdown)
        .animation(.spring(response: 0.4, dampingFraction: 0.78), value: showStrip)
        .sensoryFeedback(.impact(weight: .heavy), trigger: cam.isRecording)
        .onChange(of: prefs.p.lightOn, initial: true) {
            // full screen brightness while the face light is on, back to before when it's off
            if prefs.p.lightOn {
                if oldBrightness == nil { oldBrightness = UIScreen.main.brightness }
                UIScreen.main.brightness = 1
            } else if let b = oldBrightness {
                UIScreen.main.brightness = b; oldBrightness = nil
            }
        }
        .sheet(item: $sheet) { kind in
            switch kind {
            case .style: StyleSheet(p: $prefs.p)
            case .edit:
                if let s = script {
                    PasteSheet(title: s.title, text: s.text, heading: "Edit script") { scripts.update(s.id, title: $0, text: $1) }
                }
            case .takes: TakesSheet(takes: takes)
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
        .onChange(of: sheet) { old, new in
            if new == .takes { cam.pause() } else if old == .takes { cam.resume(prefs.p) }
        }
        .onChange(of: prefs.p.backCamera) {
            flipStart = Date()
            withAnimation(.easeIn(duration: 0.12)) { flipping = true }
            withAnimation(.easeInOut(duration: 0.5)) { flipAngle = 180 }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { endFlip() }   // in case the camera never reports back
        }
        .onChange(of: cam.connected) {
            guard flipping else { return }
            // let the turn finish, then clear the blur once the new camera is upright
            let wait = max(0, 0.5 - Date().timeIntervalSince(flipStart)) + 0.1
            DispatchQueue.main.asyncAfter(deadline: .now() + wait) { endFlip() }
        }
        .onChange(of: prefs.p.cameraKey) { cam.apply(prefs.p) }
        .onChange(of: section, initial: true) { loadSection() }
        .onReceive(speech.$text) { t in if prefs.p.scrollMode == ScrollMode.voice.rawValue { follower.hear(t) } }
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
        HStack(alignment: .center, spacing: 0) {
          HStack(spacing: 8) {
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
          }
          .frame(maxWidth: .infinity, alignment: .leading)

            Button(action: tapRecord) {
                ZStack {
                    Circle().stroke(.white, lineWidth: 4).frame(width: 72, height: 72)
                    RoundedRectangle(cornerRadius: cam.isRecording ? 6 : 30)
                        .fill(.red).frame(width: cam.isRecording ? 30 : 58, height: cam.isRecording ? 30 : 58)
                }
                .frame(width: 100, height: 100)
                .contentShape(Circle())   // the whole circle and a bit around it, not just the ring and the dot
            }
            .animation(.spring(response: 0.3, dampingFraction: 0.6), value: cam.isRecording)
            .accessibilityLabel(cam.isRecording ? "Stop recording" : "Record")

          HStack(spacing: 8) {
            // back to the first line of the script
            Button {
                follower.jump(to: 0)
                if autoBase != nil { autoBase = (Date(), 0) }
            } label: { icon("arrow.counterclockwise") }
            .accessibilityLabel("Back to the start of the script")
            Button { sheet = .scripts } label: { icon("doc.text") }.disabled(cam.isRecording)
                .accessibilityLabel("Scripts")
            Button { showStrip.toggle() } label: { icon(showStrip ? "xmark" : "slider.horizontal.3") }.disabled(cam.isRecording)
                .accessibilityLabel(showStrip ? "Close settings" : "Settings")
          }
          .frame(maxWidth: .infinity, alignment: .trailing)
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
        showStrip = false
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
                    // move on to the next part (Body -> Hook 1 -> Hook 2 ...)
                    if let n = script?.sections.count, prefs.p.section + 1 < n {
                        prefs.p.section += 1
                        flash("Saved · next: \(section?.name ?? "")")
                    } else {
                        flash("Saved to Photos")
                    }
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

    /// Apple's own player, shown the way Apple shows it: its X closes it, speed is in its menu.
    private func playTake(_ url: URL) {
        let vc = AVPlayerViewController()
        vc.player = AVPlayer(url: url)
        vc.speeds = [0.5, 1, 1.5, 2, 3].map { AVPlaybackSpeed(rate: $0, localizedName: $0 == 1 ? "Normal" : "\($0.formatted())x") }
        var top = (UIApplication.shared.connectedScenes.first as? UIWindowScene)?.keyWindow?.rootViewController
        while let next = top?.presentedViewController { top = next }
        top?.present(vc, animated: true) { vc.player?.play() }
    }

    private func endFlip() {
        guard flipping else { return }
        var t = Transaction(); t.disablesAnimations = true
        withTransaction(t) { flipAngle = 0 }        // back face to front face, hidden by the blur
        withAnimation(.easeOut(duration: 0.28)) { flipping = false }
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


/// Thin bar that moves with your voice, so you know the mic is working.
/// Bars that bounce with your voice: newest level in the middle, older levels spreading out to the sides.
struct MicBar: View {
    let cam: Camera
    @StateObject private var meter = Meter()

    final class Meter: ObservableObject {
        @Published var levels = [CGFloat](repeating: 0, count: 8)
        private var timer: Timer?
        func run(_ cam: Camera) {
            guard timer == nil else { return }
            timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 24, repeats: true) { [weak self] _ in
                let k = CGFloat(((cam.micLevel() + 55) / 55).clamped(0, 1))
                self?.levels = [k] + (self?.levels.dropLast() ?? [])
            }
        }
        deinit { timer?.invalidate() }
    }

    var body: some View {
        let half = meter.levels
        let bars = Array(half.reversed().dropLast()) + half      // mirrored: 15 bars
        HStack(alignment: .center, spacing: 3) {
            ForEach(bars.indices, id: \.self) { i in
                let k = bars[i]
                Capsule()
                    .fill(LinearGradient(colors: k > 0.85 ? [.yellow, .red] : k > 0.6 ? [.green, .yellow] : [.mint, .green],
                                         startPoint: .bottom, endPoint: .top))
                    .frame(width: 4, height: 4 + 26 * k)
                    .shadow(color: .green.opacity(0.5 * k), radius: 4)
            }
        }
        .frame(height: 30)
        .animation(.spring(response: 0.18, dampingFraction: 0.6), value: meter.levels)
        .onAppear { meter.run(cam) }
        .accessibilityHidden(true)
    }
}

/// Every tap gets a small springy squish.
struct PopStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.86 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.55), value: configuration.isPressed)
    }
}

/// Minutes of space left at the current quality, and a low-battery warning.
struct RoomCheck: View {
    let short: Int
    let fps: Double
    var body: some View {
        let free = (try? URL(fileURLWithPath: NSHomeDirectory())
            .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage) ?? 0
        let px = Double(short) * Double(short) * 16 / 9
        let bps = videoBitrate(pixels: px, fps: max(fps, 24)) + 256e3
        let mins = Int(Double(free) * 8 / bps / 60)
        let battery = UIDevice.current.batteryLevel
        let low = battery >= 0 && battery < 0.15
        HStack(spacing: 6) {
            Text("\(mins) min space").foregroundStyle(mins < 10 ? .yellow : .white)
            if low { Text("Battery \(Int(battery * 100))%").foregroundStyle(.yellow) }
        }
        .font(.caption2.weight(.semibold))
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(.black.opacity(0.55), in: Capsule())
        .onAppear { UIDevice.current.isBatteryMonitoringEnabled = true }
    }
}

func clock(_ t: TimeInterval) -> String { String(format: "%d:%02d", Int(t) / 60, Int(t) % 60) }

struct TakeBar: View {
    let url: URL
    let view: () -> Void
    let save: () -> Void
    let delete: () -> Void
    var body: some View {
        let mb = ((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) / 1_000_000
        VStack(spacing: 8) {
            Text("Take · \(mb) MB").font(.caption).foregroundStyle(.white.opacity(0.8))
            HStack(spacing: 10) {
                pill("View", .white.opacity(0.22), view)
                pill("Save", .blue, save)
                pill("Delete", .red.opacity(0.85), delete)
            }
        }
        .padding(10)
        .background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private func pill(_ t: String, _ c: Color, _ a: @escaping () -> Void) -> some View {
        Button(action: a) {
            Text(t).font(.body.bold()).foregroundStyle(.white)
                .frame(minWidth: 80, minHeight: 46)
                .background(c, in: Capsule())
                .contentShape(Capsule())
        }
    }
}

struct CameraPreview: UIViewRepresentable {
    let cam: Camera
    var session: AVCaptureSession { cam.session }
    var onTap: (CGPoint, CGPoint) -> Void   // (screen point, device point 0...1)

    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var preview: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
        var onTap: ((CGPoint, CGPoint) -> Void)?
        override func layoutSubviews() {
            super.layoutSubviews()
            fixRotation()
        }
        /// The camera finishes starting after the first layout, so redo this when it starts and when the camera changes.
        @objc func refresh() { DispatchQueue.main.async { self.fixRotation() } }
        // Apple's helper knows how each camera sits in the phone (front and back need different turns)
        private var coordinator: AVCaptureDevice.RotationCoordinator?
        private var watch: NSKeyValueObservation?

        /// Called whenever the camera connects or switches.
        func attach(_ dev: AVCaptureDevice) {
            if coordinator?.device !== dev {
                let c = AVCaptureDevice.RotationCoordinator(device: dev, previewLayer: preview)
                coordinator = c
                watch = c.observe(\.videoRotationAngleForHorizonLevelPreview, options: [.new]) { [weak self] _, _ in
                    DispatchQueue.main.async { self?.fixRotation() }
                }
            }
            fixRotation()
        }

        // keep the preview upright, also when the screen rotates
        func fixRotation() {
            guard let angle = coordinator?.videoRotationAngleForHorizonLevelPreview,
                  let c = preview.connection, c.isVideoRotationAngleSupported(angle) else { return }
            c.videoRotationAngle = angle
        }
        @objc func tapped(_ g: UITapGestureRecognizer) {
            let p = g.location(in: self)
            onTap?(p, preview.captureDevicePointConverted(fromLayerPoint: p))
        }
    }

    func makeUIView(context: Context) -> PreviewView {
        let v = PreviewView()
        v.preview.session = session
        cam.previewView = v
        v.preview.videoGravity = .resizeAspectFill
        v.addGestureRecognizer(UITapGestureRecognizer(target: v, action: #selector(PreviewView.tapped(_:))))
        NotificationCenter.default.addObserver(v, selector: #selector(PreviewView.refresh), name: AVCaptureSession.didStartRunningNotification, object: session)
        NotificationCenter.default.addObserver(v, selector: #selector(PreviewView.refresh), name: AVCaptureInput.Port.formatDescriptionDidChangeNotification, object: nil)
        return v
    }

    func updateUIView(_ uiView: PreviewView, context: Context) { uiView.onTap = onTap }
}
