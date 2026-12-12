import SwiftUI

/// Settings as a row you swipe sideways, above the record button. Switches flip on tap;
/// sliders open in a bar just above the row, so nothing covers your face.
struct SettingsStrip: View {
    @Binding var p: Prefs
    var stabOK = true
    var openStyle: () -> Void
    var openTakes: () -> Void
    @State private var open: Item?
    @State private var shown = false   // buttons pop in one after another when the strip opens

    enum Item: String, CaseIterable, Identifiable {
        case light = "Light", exposure = "Exposure", warmth = "Warmth", mirror = "Mirror", stabilize = "Stabilize", insta = "Insta", grid = "Grid", level = "Level", shape = "Shape", camera = "Camera",
             hdr = "HDR", countdown = "Countdown", scrolling = "Scrolling", textBox = "Text box", takes = "Takes"
        var id: String { rawValue }
    }

    var body: some View {
        VStack(spacing: 8) {
            if let o = open {
                control(o)
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 18))
                    .padding(.horizontal, 12)
                    .transition(.scale(scale: 0.85, anchor: .bottom).combined(with: .opacity))
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 14) {
                    ForEach(Array(Item.allCases.enumerated()), id: \.element) { n, item in
                        Button { tap(item) } label: {
                            VStack(spacing: 4) {
                                Image(systemName: icon(item)).font(.system(size: 16, weight: .semibold))
                                    .foregroundStyle(lit(item) ? .black : .white)
                                    .frame(width: 42, height: 42)
                                    .background(lit(item) ? AnyShapeStyle(Color.yellow) : AnyShapeStyle(Color.black.opacity(0.55)), in: Circle())
                                    .overlay(Circle().stroke(.white, lineWidth: open == item ? 2 : 0))
                                Text(label(item)).font(.caption2.weight(.semibold)).foregroundStyle(.white)
                            }
                        }
                        .accessibilityLabel(label(item))
                        .scaleEffect(shown ? 1 : 0.3).opacity(shown ? 1 : 0)
                        .animation(.spring(response: 0.38, dampingFraction: 0.62).delay(Double(n) * 0.035), value: shown)
                    }
                }
                .padding(.horizontal, 14)
            }
            .scrollClipDisabled()
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.75), value: open)
        .onAppear { shown = true }
    }

    private func tap(_ i: Item) {
        switch i {
        case .mirror: p.mirror.toggle()
        case .shape: p.vertical.toggle()
        case .stabilize: p.stabilize.toggle()
        case .insta: p.instaGuide.toggle()
        case .grid: p.grid.toggle()
        case .level: p.level.toggle()
        case .camera: p.backCamera.toggle()
        case .hdr: p.hdr.toggle()
        case .countdown: p.countdown.toggle()
        case .textBox: openStyle()
        case .takes: openTakes()
        default: open = open == i ? nil : i
        }
    }

    private func lit(_ i: Item) -> Bool {
        switch i {
        case .light: p.lightOn
        case .mirror: p.mirror
        case .stabilize: p.stabilize && stabOK
        case .insta: p.instaGuide
        case .grid: p.grid
        case .level: p.level
        case .hdr: p.hdr
        case .countdown: p.countdown
        default: false
        }
    }

    private func label(_ i: Item) -> String {
        switch i {
        case .camera: p.backCamera ? "Back" : "Front"
        case .mirror: p.mirror ? "Mirror on" : "Mirror off"
        case .shape: p.vertical ? "Vertical" : "Horizontal"
        case .stabilize: !p.stabilize ? "Stable off" : stabOK ? "Stable" : "No stab. at this fps"
        default: i.rawValue
        }
    }

    private func icon(_ i: Item) -> String {
        switch i {
        case .light: "lightbulb.fill"
        case .exposure: "sun.max.fill"
        case .warmth: "thermometer.medium"
        case .mirror: "arrow.left.and.right"
        case .shape: p.vertical ? "rectangle.portrait" : "rectangle"
        case .stabilize: "hand.raised.slash"
        case .insta: "play.rectangle.on.rectangle"
        case .grid: "grid"
        case .level: "level"
        case .camera: "arrow.triangle.2.circlepath.camera"
        case .hdr: "h.square"
        case .countdown: "timer"
        case .scrolling: "text.line.first.and.arrowtriangle.forward"
        case .textBox: "textformat.size"
        case .takes: "film.stack"
        }
    }

    @ViewBuilder private func control(_ i: Item) -> some View {
        switch i {
        case .light:
            VStack(spacing: 10) {
                HStack {
                    Toggle("Face light", isOn: $p.lightOn).tint(.yellow)
                }
                HStack(spacing: 10) {
                    // quick picks so skin looks natural at night
                    ForEach([("Warm", "#FFE9CC"), ("Daylight", "#FFFFFF"), ("Cool", "#E3F0FF"), ("Soft pink", "#FFDCE6")], id: \.0) { name, hex in
                        Button { p.lightHex = hex; p.lightOn = true } label: {
                            VStack(spacing: 2) {
                                Circle().fill(Color(hex: hex)).frame(width: 26, height: 26)
                                    .overlay(Circle().stroke(.white, lineWidth: p.lightHex == hex ? 2 : 0.5))
                                Text(name).font(.caption2).foregroundStyle(.white)
                            }
                        }
                        .accessibilityLabel("\(name) light")
                    }
                    ColorPicker("", selection: Binding(get: { Color(hex: p.lightHex) }, set: { p.lightHex = $0.hex; p.lightOn = true }),
                                supportsOpacity: false).labelsHidden()
                }
                stripSlider("Frame", $p.lightWidth, 20...200, unit: " pt")
            }
        case .exposure:
            HStack {
                stripSlider("Exposure", $p.exposure, -3...3, step: 0.1)
                Button("Reset") { p.exposure = 0 }.font(.caption.bold()).disabled(p.exposure == 0)
            }
        case .warmth:
            VStack(spacing: 6) {
                Toggle("Auto white balance", isOn: $p.autoWB).tint(.yellow)
                if !p.autoWB { stripSlider("Warmth", $p.warmth, 3000...9000, step: 100, unit: " K") }
            }
        case .scrolling:
            VStack(spacing: 6) {
                Picker("Scrolling", selection: $p.scrollMode) { ForEach(ScrollMode.allCases, id: \.rawValue) { Text($0.rawValue).tag($0.rawValue) } }
                    .pickerStyle(.segmented)
                if p.scrollMode == ScrollMode.auto.rawValue { stripSlider("Speed", $p.autoWPM, 60...260, step: 5, unit: " words/min") }
            }
        default: EmptyView()
        }
    }

    private func stripSlider(_ t: String, _ v: Binding<Double>, _ r: ClosedRange<Double>, step: Double = 1, unit: String = "") -> some View {
        HStack(spacing: 10) {
            Text(t).font(.caption.weight(.semibold)).frame(width: 66, alignment: .leading)
            Slider(value: v, in: r, step: step).tint(.yellow)
            Text((step < 1 ? String(format: "%.1f", v.wrappedValue) : "\(Int(v.wrappedValue))") + unit)
                .font(.caption.monospacedDigit()).frame(minWidth: 44, alignment: .trailing)
        }
        .foregroundStyle(.white)
    }
}
