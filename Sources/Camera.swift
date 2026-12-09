import AVFoundation
import VideoToolbox

struct CamFormat: Identifiable, Hashable {
    let id: Int          // index into device.formats
    let width: Int32
    let height: Int32
    let maxFPS: Double
    let hdr: Bool        // 10-bit format, recorded as HLG HDR
    var label: String { "\(width)×\(height) · up to \(Int(maxFPS)) fps\(hdr ? " · HDR" : "")" }
}

/// Front camera + mic. Records with AVAssetWriter so the same mic buffers can also feed speech recognition.
final class Camera: NSObject, ObservableObject, AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {
    let session = AVCaptureSession()
    @Published var formats: [CamFormat] = []
    @Published var selected: CamFormat?
    @Published var fps: Double = 30
    @Published var mirror = true
    @Published var isRecording = false
    @Published var lastTake: URL?
    @Published var error: String?

    var onAudio: ((CMSampleBuffer) -> Void)?

    private var device: AVCaptureDevice?
    private let videoOut = AVCaptureVideoDataOutput()
    private let audioOut = AVCaptureAudioDataOutput()
    private let queue = DispatchQueue(label: "capture")
    // touched only on `queue`
    private var writer: AVAssetWriter?
    private var vIn: AVAssetWriterInput?
    private var aIn: AVAssetWriterInput?
    private var recording = false
    private var started = false

    func start() {
        Task {
            let cam = await AVCaptureDevice.requestAccess(for: .video)
            let mic = await AVCaptureDevice.requestAccess(for: .audio)
            guard cam && mic else { return report("Camera or microphone permission is off (Settings → Prompter).") }
            queue.async { self.configure() }
        }
    }

    private func report(_ msg: String) { DispatchQueue.main.async { self.error = msg } }

    private func configure() {
        session.beginConfiguration()
        session.automaticallyConfiguresCaptureDeviceForWideColor = false
        guard let dev = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front),
              let vInput = try? AVCaptureDeviceInput(device: dev), session.canAddInput(vInput),
              let mic = AVCaptureDevice.default(for: .audio),
              let aInput = try? AVCaptureDeviceInput(device: mic), session.canAddInput(aInput)
        else { session.commitConfiguration(); return report("Front camera or microphone not available.") }
        session.addInput(vInput)
        session.addInput(aInput)
        videoOut.alwaysDiscardsLateVideoFrames = false
        videoOut.setSampleBufferDelegate(self, queue: queue)
        audioOut.setSampleBufferDelegate(self, queue: queue)
        if session.canAddOutput(videoOut) { session.addOutput(videoOut) }
        if session.canAddOutput(audioOut) { session.addOutput(audioOut) }
        session.commitConfiguration()
        device = dev

        var seen = Set<String>()
        let list: [CamFormat] = dev.formats.enumerated().compactMap { i, f in
            let d = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
            let sub = CMFormatDescriptionGetMediaSubType(f.formatDescription)
            let hdr = sub == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
            guard hdr || sub == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange else { return nil }
            let maxFPS = f.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 30
            let key = "\(d.width)x\(d.height)@\(maxFPS)\(hdr)"
            guard seen.insert(key).inserted else { return nil }
            return CamFormat(id: i, width: d.width, height: d.height, maxFPS: maxFPS, hdr: hdr)
        }.sorted { ($0.width, $0.maxFPS, $0.hdr ? 1 : 0) > ($1.width, $1.maxFPS, $1.hdr ? 1 : 0) }

        session.startRunning()
        DispatchQueue.main.async { self.formats = list }
        // default: best 8-bit format that does 30 fps
        if let def = list.first(where: { !$0.hdr && $0.maxFPS >= 30 }) ?? list.first { apply(def, fps: 30, mirror: true) }
    }

    func apply(_ f: CamFormat, fps wanted: Double, mirror: Bool) {
        queue.async {
            guard let dev = self.device, !self.recording else { return }
            let fps = min(wanted, f.maxFPS)
            do {
                try dev.lockForConfiguration()
                dev.activeFormat = dev.formats[f.id]
                let t = CMTime(value: 1, timescale: CMTimeScale(fps))
                dev.activeVideoMinFrameDuration = t
                dev.activeVideoMaxFrameDuration = t
                if f.hdr, dev.activeFormat.supportedColorSpaces.contains(.HLG_BT2020) {
                    dev.activeColorSpace = .HLG_BT2020
                } else {
                    dev.activeColorSpace = .sRGB
                }
                dev.unlockForConfiguration()
            } catch { return self.report("Could not set camera format: \(error.localizedDescription)") }
            self.videoOut.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String:
                f.hdr ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange]
            if let c = self.videoOut.connection(with: .video) {
                if c.isVideoRotationAngleSupported(90) { c.videoRotationAngle = 90 }  // portrait frames
                if c.isVideoMirroringSupported { c.automaticallyAdjustsVideoMirroring = false; c.isVideoMirrored = mirror }
            }
            DispatchQueue.main.async { self.selected = f; self.fps = fps; self.mirror = mirror }
        }
    }

    func toggleRecord() { queue.async { self.recording ? self.stopRec() : self.startRec() } }

    private func startRec() {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let url = dir.appendingPathComponent("take_\(Int(Date().timeIntervalSince1970)).mov")
        do { writer = try AVAssetWriter(outputURL: url, fileType: .mov) }
        catch { return report("Could not start recording: \(error.localizedDescription)") }
        started = false
        recording = true
        DispatchQueue.main.async { self.isRecording = true; self.lastTake = nil }
    }

    private func stopRec() {
        recording = false
        guard let w = writer, started else {
            writer = nil
            DispatchQueue.main.async { self.isRecording = false }
            return
        }
        vIn?.markAsFinished()
        aIn?.markAsFinished()
        writer = nil; vIn = nil; aIn = nil
        w.finishWriting {
            DispatchQueue.main.async {
                self.isRecording = false
                if w.status == .completed { self.lastTake = w.outputURL }
                else { self.error = "Recording failed: \(w.error?.localizedDescription ?? "unknown")" }
            }
        }
    }

    private func makeInputs(_ w: AVAssetWriter, width: Int, height: Int, hdr: Bool) {
        // shortcut: fixed bits-per-pixel bitrate; tune in Stage 4 after comparing with the Camera app
        let bitrate = max(25_000_000, Int(Double(width * height) * fps * 0.25))
        var compression: [String: Any] = [AVVideoAverageBitRateKey: bitrate,
                                          AVVideoExpectedSourceFrameRateKey: Int(fps)]
        var settings: [String: Any] = [AVVideoCodecKey: AVVideoCodecType.hevc,
                                       AVVideoWidthKey: width, AVVideoHeightKey: height]
        if hdr {
            compression[AVVideoProfileLevelKey] = kVTProfileLevel_HEVC_Main10_AutoLevel as String
            settings[AVVideoColorPropertiesKey] = [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_2020,
                                                   AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_2100_HLG,
                                                   AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_2020]
        }
        settings[AVVideoCompressionPropertiesKey] = compression
        let v = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        v.expectsMediaDataInRealTime = true
        let a = AVAssetWriterInput(mediaType: .audio,
                                   outputSettings: audioOut.recommendedAudioSettingsForAssetWriter(writingTo: .mov))
        a.expectsMediaDataInRealTime = true
        if w.canAdd(v) { w.add(v) }
        if w.canAdd(a) { w.add(a) }
        vIn = v; aIn = a
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sb: CMSampleBuffer, from connection: AVCaptureConnection) {
        if output === audioOut { onAudio?(sb) }
        guard recording, let w = writer else { return }
        if output === videoOut {
            if !started {
                guard let pb = CMSampleBufferGetImageBuffer(sb) else { return }
                makeInputs(w, width: CVPixelBufferGetWidth(pb), height: CVPixelBufferGetHeight(pb),
                           hdr: CVPixelBufferGetPixelFormatType(pb) == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange)
                guard w.startWriting() else {
                    recording = false; writer = nil
                    DispatchQueue.main.async { self.isRecording = false }
                    return report("Writer failed: \(w.error?.localizedDescription ?? "unknown")")
                }
                w.startSession(atSourceTime: CMSampleBufferGetPresentationTimeStamp(sb))
                started = true
            }
            if let v = vIn, v.isReadyForMoreMediaData { v.append(sb) }
        } else if started, let a = aIn, a.isReadyForMoreMediaData {
            a.append(sb)
        }
    }
}
