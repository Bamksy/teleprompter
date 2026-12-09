import SwiftUI
import AVFoundation
import QuartzCore

struct ContentView: View {
    @StateObject private var cam = Camera()
    @StateObject private var speech = Speech()
    @StateObject private var meter = FPSMeter()
    @State private var showInfo = false
    @State private var recStart = Date()

    var body: some View {
        ZStack {
            CameraPreview(session: cam.session).ignoresSafeArea()
            VStack(spacing: 10) {
                // live transcript box right under the Dynamic Island
                Text(lastWords(speech.text, 24).isEmpty ? "Say something…" : lastWords(speech.text, 24))
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
                    .frame(width: 230)
                    .padding(8)
                    .background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 12))
                    .padding(.top, 8)
                if cam.isRecording {
                    TimelineView(.periodic(from: .now, by: 1)) { ctx in
                        HStack(spacing: 6) {
                            Circle().fill(.red).frame(width: 8, height: 8)
                            Text(clock(ctx.date.timeIntervalSince(recStart))).font(.caption.monospacedDigit())
                        }
                        .foregroundStyle(.white)
                    }
                }
                if let e = cam.error { Text(e).font(.caption).foregroundStyle(.yellow).padding(.horizontal) }
                Spacer()
                if let take = cam.lastTake, !cam.isRecording { TakeBar(url: take) { cam.lastTake = nil } }
                controls
            }
        }
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .sheet(isPresented: $showInfo) { InfoSheet(cam: cam, speech: speech, meter: meter) }
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            cam.onAudio = { [weak speech] sb in speech?.append(sb) }
            cam.start()
            speech.start()
            meter.start()
        }
    }

    private var controls: some View {
        HStack(alignment: .center) {
            Menu {
                ForEach(cam.formats) { f in
                    Button(f.label) { cam.apply(f, fps: cam.fps, mirror: cam.mirror) }
                }
            } label: { chip(cam.selected.map { "\($0.width)×\($0.height)\($0.hdr ? " HDR" : "")" } ?? "Format") }
            .disabled(cam.isRecording)

            Menu {
                ForEach([24.0, 25, 30, 60].filter { $0 <= (cam.selected?.maxFPS ?? 30) }, id: \.self) { r in
                    Button("\(Int(r)) fps") { if let f = cam.selected { cam.apply(f, fps: r, mirror: cam.mirror) } }
                }
            } label: { chip("\(Int(cam.fps)) fps") }
            .disabled(cam.isRecording)

            Spacer()
            Button {
                if !cam.isRecording { recStart = Date() }
                cam.toggleRecord()
            } label: {
                ZStack {
                    Circle().stroke(.white, lineWidth: 4).frame(width: 72, height: 72)
                    RoundedRectangle(cornerRadius: cam.isRecording ? 6 : 30)
                        .fill(.red).frame(width: cam.isRecording ? 30 : 58, height: cam.isRecording ? 30 : 58)
                }
            }
            Spacer()

            Button { if let f = cam.selected { cam.apply(f, fps: cam.fps, mirror: !cam.mirror) } } label: {
                chip(cam.mirror ? "Mirror on" : "Mirror off")
            }
            .disabled(cam.isRecording)
            Button { showInfo = true } label: { chip("Info") }
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 20)
    }

    private func chip(_ s: String) -> some View {
        Text(s).font(.caption.weight(.semibold)).foregroundStyle(.white)
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(.black.opacity(0.55), in: Capsule())
    }
}

func lastWords(_ s: String, _ n: Int) -> String { s.split(separator: " ").suffix(n).joined(separator: " ") }
func clock(_ t: TimeInterval) -> String { String(format: "%d:%02d", Int(t) / 60, Int(t) % 60) }

struct TakeBar: View {
    let url: URL
    let done: () -> Void
    var body: some View {
        let mb = ((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) / 1_000_000
        HStack(spacing: 12) {
            Text("Take saved · \(mb) MB").font(.caption).foregroundStyle(.white)
            ShareLink(item: url) { Text("Share").font(.caption.bold()) }
            Button("Delete", role: .destructive) { try? FileManager.default.removeItem(at: url); done() }.font(.caption.bold())
        }
        .padding(10).background(.black.opacity(0.7), in: Capsule())
    }
}

struct InfoSheet: View {
    @ObservedObject var cam: Camera
    @ObservedObject var speech: Speech
    @ObservedObject var meter: FPSMeter
    var body: some View {
        NavigationStack {
            List {
                Section("Screen") {
                    Text("Measured refresh: \(meter.fps) Hz")
                    SmoothnessBar().frame(height: 24)
                }
                Section("Speech") { Text(speech.status); Text(lastWords(speech.text, 60)).font(.caption) }
                Section("Device") {
                    Text("\(UIDevice.current.model) · iOS \(UIDevice.current.systemVersion)")
                    Text("Mirror: \(cam.mirror ? "on" : "off")")
                }
                Section("Front camera formats") { ForEach(cam.formats) { Text($0.label).font(.caption) } }
            }
            .navigationTitle("Stage 1 check")
        }
    }
}

/// A bar sliding back and forth: judge 120 Hz smoothness by eye.
struct SmoothnessBar: View {
    var body: some View {
        TimelineView(.animation) { ctx in
            GeometryReader { g in
                let t = ctx.date.timeIntervalSinceReferenceDate
                let x = (sin(t * 3) + 1) / 2 * (g.size.width - 40)
                RoundedRectangle(cornerRadius: 4).fill(.primary).frame(width: 40, height: g.size.height).offset(x: x)
            }
        }
    }
}

/// Counts real display frames per second, asking for 120 Hz on ProMotion.
final class FPSMeter: NSObject, ObservableObject {
    @Published var fps = 0
    private var link: CADisplayLink?
    private var frames = 0
    private var since = CACurrentMediaTime()

    func start() {
        guard link == nil else { return }
        let l = CADisplayLink(target: self, selector: #selector(tick))
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
        l.add(to: .main, forMode: .common)
        link = l
    }

    @objc private func tick() {
        frames += 1
        let now = CACurrentMediaTime()
        if now - since >= 1 { fps = Int(Double(frames) / (now - since) + 0.5); frames = 0; since = now }
    }
}

struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession
    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var preview: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    }
    func makeUIView(context: Context) -> PreviewView {
        let v = PreviewView()
        v.preview.session = session
        v.preview.videoGravity = .resizeAspectFill
        return v
    }
    func updateUIView(_ uiView: PreviewView, context: Context) {}
}
