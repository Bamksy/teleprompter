import SwiftUI

/// Splits words into display lines that fit `width`; a new script line always starts a new display line.
func layoutLines(_ words: [Word], font: UIFont, width: CGFloat) -> [Range<Int>] {
    let attrs: [NSAttributedString.Key: Any] = [.font: font]
    let space = (" " as NSString).size(withAttributes: attrs).width
    var out: [Range<Int>] = []
    var start = 0, w: CGFloat = 0
    for (i, word) in words.enumerated() {
        let ww = (word.text as NSString).size(withAttributes: attrs).width
        if i > start && (word.newLine || w + space + ww > width) {
            out.append(start..<i); start = i; w = ww
        } else {
            w += (i > start ? space : 0) + ww
        }
    }
    if start < words.count { out.append(start..<words.count) }
    return out
}

/// The tiny script box under the camera. The current line sits on top, nearest the lens.
struct PrompterBox: View {
    let words: [Word]
    let pos: Int
    let locked: Bool
    let p: Prefs
    var onTap: () -> Void
    var onScrollTo: (Int) -> Void
    @GestureState private var drag: CGFloat = 0

    var body: some View {
        let font = (FontChoice(rawValue: p.font) ?? .system).ui(p.fontSize)
        let lineH = ceil(font.lineHeight * 1.15)
        let pad: CGFloat = 4
        let lines = layoutLines(words, font: font, width: max(10, p.boxWidth - pad * 2))
        let cur = lines.firstIndex { $0.contains(pos) } ?? 0
        let space = (" " as NSString).size(withAttributes: [.font: font]).width
        let mode = Highlight(rawValue: p.highlight) ?? .word
        let text = Color(hex: p.textHex), accent = Color(hex: p.accentHex)

        VStack(spacing: 0) {
            ForEach(lines.indices, id: \.self) { li in
                HStack(spacing: space) {
                    ForEach(lines[li], id: \.self) { i in
                        Text(words[i].text)
                            .font(Font(font))
                            .foregroundStyle(color(i: i, line: li, cur: cur, mode: mode, text: text, accent: accent))
                    }
                }
                .frame(width: p.boxWidth - pad * 2, height: lineH)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .offset(y: -CGFloat(cur) * lineH + drag)
        .animation(.smooth(duration: 0.35), value: cur)
        .animation(.easeOut(duration: 0.15), value: pos)
        .frame(width: p.boxWidth, height: CGFloat(p.boxLines) * lineH, alignment: .top)
        .clipped()
        .background(Color(hex: p.bgHex).opacity(p.bgOpacity))
        .clipShape(RoundedRectangle(cornerRadius: min(10, lineH / 2), style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture(perform: onTap)
        .gesture(
            DragGesture(minimumDistance: 4)
                .updating($drag) { v, s, _ in s = v.translation.height }
                .onEnded { v in
                    guard !lines.isEmpty else { return }
                    let target = (cur - Int((v.translation.height / lineH).rounded())).clamped(0, lines.count - 1)
                    onScrollTo(lines[target].lowerBound)
                }
        )
    }

    private func color(i: Int, line: Int, cur: Int, mode: Highlight, text: Color, accent: Color) -> Color {
        switch mode {
        case .word: return i == pos && !locked ? accent : text
        case .fade: return i < pos ? text.opacity(0.35) : text
        case .line: return line == cur ? text : text.opacity(0.4)
        case .none: return text
        }
    }
}
