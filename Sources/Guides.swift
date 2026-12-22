import CoreMotion
import SwiftUI

/// Camera-app style 3x3 grid.
struct GridGuide: View {
    var body: some View {
        GeometryReader { g in
            Path { p in
                for i in 1...2 {
                    let x = g.size.width * CGFloat(i) / 3, y = g.size.height * CGFloat(i) / 3
                    p.move(to: .init(x: x, y: 0)); p.addLine(to: .init(x: x, y: g.size.height))
                    p.move(to: .init(x: 0, y: y)); p.addLine(to: .init(x: g.size.width, y: y))
                }
            }
            .stroke(.white.opacity(0.45), lineWidth: 0.7)
        }
        .ignoresSafeArea().allowsHitTesting(false)
    }
}

/// Level line like the Camera app: a broken line that tilts with the phone, turns yellow and joins up when level.
struct LevelGuide: View {
    @StateObject private var tilt = Tilt()
    var body: some View {
        let level = abs(tilt.degrees) < 1
        HStack(spacing: level ? 0 : 14) {
            Rectangle().frame(width: 70, height: 1.5)
            Rectangle().frame(width: level ? 40 : 0, height: 1.5)
            Rectangle().frame(width: 70, height: 1.5)
        }
        .foregroundStyle(level ? Color.yellow : .white)
        .rotationEffect(.degrees(level ? 0 : -tilt.degrees))
        .animation(.easeOut(duration: 0.15), value: tilt.degrees)
        .shadow(color: .black.opacity(0.4), radius: 1)
        .allowsHitTesting(false)
        .onAppear { tilt.start() }.onDisappear { tilt.stop() }
    }
}

/// Side-to-side tilt of the phone in degrees, 0 = upright (portrait) or flat horizon (landscape).
final class Tilt: ObservableObject {
    @Published var degrees = 0.0
    private let m = CMMotionManager()
    func start() {
        guard m.isDeviceMotionAvailable else { return }
        m.deviceMotionUpdateInterval = 1 / 30
        m.startDeviceMotionUpdates(to: .main) { [weak self] d, _ in
            guard let g = d?.gravity else { return }
            var a = atan2(g.x, -g.y) * 180 / .pi   // portrait roll
            if abs(a) > 45 { a = a > 0 ? a - 90 : a + 90 }   // held sideways: measure against the landscape horizon
            self?.degrees = a
        }
    }
    func stop() { m.stopDeviceMotionUpdates() }
}

/// Sits where Instagram writes "Reels" and opens the takes (Banks 2026-12-22). Shows the percent while takes upload.
struct TakesButton: View {
    @ObservedObject private var drive = Drive.shared
    let open: () -> Void
    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 8) {
                    Text("Takes").font(.system(size: 24, weight: .bold))
                    Image(systemName: "chevron.down").font(.system(size: 14, weight: .bold))
                }
                if let k = drive.progress.values.min() {
                    Text("Sending \(Int(k * 100))%").font(.caption.bold().monospacedDigit()).foregroundStyle(.yellow)
                }
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 16).padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// What Instagram's Reels screen puts on top of the video, so you keep your face and hands clear of it.
/// Look-alike icons (SF Symbols), not Instagram's own artwork.
struct InstagramGuide: View {
    var body: some View {
        GeometryReader { g in
            let w = g.size.width
            ZStack {
                // soft shade where the buttons and caption sit, like the real app's gradient
                VStack(spacing: 0) {
                    LinearGradient(colors: [.black.opacity(0.35), .clear], startPoint: .top, endPoint: .bottom).frame(height: 140)
                    Spacer()
                    LinearGradient(colors: [.clear, .black.opacity(0.5)], startPoint: .top, endPoint: .bottom).frame(height: 300)
                }
                .ignoresSafeArea()

                VStack(spacing: 0) {
                    // top bar
                    HStack {
                        Spacer()   // "Reels" goes here in Instagram; Prompter has its Takes button there (TakesButton)
                        Image(systemName: "camera").font(.system(size: 22))
                    }
                    .padding(.horizontal, 16).padding(.top, 6)

                    Spacer()

                    HStack(alignment: .bottom, spacing: 12) {
                        // name, caption, audio
                        VStack(alignment: .leading, spacing: 9) {
                            HStack(spacing: 8) {
                                Circle().fill(.gray).frame(width: 32, height: 32)
                                    .overlay(Image(systemName: "person.fill").font(.system(size: 15)).foregroundStyle(.white.opacity(0.8)))
                                Text("bamksy").font(.system(size: 14, weight: .semibold))
                                Text("Follow").font(.system(size: 13, weight: .semibold))
                                    .padding(.horizontal, 10).padding(.vertical, 5)
                                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(.white.opacity(0.8), lineWidth: 1))
                            }
                            Text("Your caption shows here and wraps onto a second line… ").font(.system(size: 14))
                                + Text("more").font(.system(size: 14)).foregroundColor(.white.opacity(0.7))
                            HStack(spacing: 6) {
                                Image(systemName: "music.note").font(.system(size: 11))
                                Text("bamksy · Original audio").font(.system(size: 13))
                            }
                            .padding(.horizontal, 9).padding(.vertical, 5)
                            .background(.white.opacity(0.18), in: Capsule())
                        }
                        .lineLimit(2)
                        .frame(maxWidth: w * 0.72, alignment: .leading)

                        Spacer(minLength: 0)

                        // right-hand buttons
                        VStack(spacing: 20) {
                            stat("heart", "12.3K")
                            stat("bubble.right", "248")
                            stat("arrow.2.squarepath", "96")
                            stat("paperplane", "1,024")
                            Image(systemName: "ellipsis").font(.system(size: 22, weight: .semibold))
                            RoundedRectangle(cornerRadius: 6).stroke(.white, lineWidth: 2)
                                .frame(width: 28, height: 28).background(.gray, in: RoundedRectangle(cornerRadius: 6))
                        }
                    }
                    .padding(.horizontal, 14).padding(.bottom, 16)

                    // bottom tab bar
                    HStack {
                        ForEach(["house", "magnifyingglass", "plus.app", "play.rectangle.fill", "person.crop.circle"], id: \.self) {
                            Image(systemName: $0).font(.system(size: 24)).frame(maxWidth: .infinity)
                        }
                    }
                    .padding(.top, 10)
                    .background(Color.black.ignoresSafeArea(edges: .bottom))
                }
            }
            .foregroundStyle(.white)
        }
        .allowsHitTesting(false)
    }

    private func stat(_ icon: String, _ n: String) -> some View {
        VStack(spacing: 4) {
            Image(systemName: icon).font(.system(size: 26))
            Text(n).font(.system(size: 12, weight: .semibold))
        }
    }
}
