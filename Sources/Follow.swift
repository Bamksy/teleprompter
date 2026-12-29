import Foundation
import Combine

// MARK: - Words + voice follow

struct Word {
    let text: String     // as shown
    let norm: String     // lowercase letters/digits, for matching
    let weight: Double   // 0 = filler; rare words and CAPS terms weigh more
    let newLine: Bool    // first word of a script line
}

let stopWords: Set<String> = ["a", "an", "the", "and", "or", "but", "so", "to", "of", "in", "on", "at", "by", "for", "with", "from",
    "is", "are", "was", "were", "be", "been", "it", "its", "this", "that", "these", "those", "there", "their", "they", "them",
    "i", "im", "me", "my", "you", "your", "we", "our", "he", "she", "his", "her", "do", "does", "did", "dont", "not", "no",
    "yes", "if", "then", "than", "as", "up", "down", "out", "into", "about", "just", "like", "really", "very", "can", "will",
    "would", "could", "should", "have", "has", "had", "what", "when", "why", "how", "which", "who", "all", "some", "any",
    "more", "less", "one", "two", "way", "ways", "thats", "okay", "um", "uh", "yeah", "get", "got", "go", "know", "now"]

func normalize(_ s: String) -> String {
    String(String.UnicodeScalarView(s.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }))
}

func makeWords(_ text: String) -> [Word] {
    var raw: [(String, Bool)] = []
    for line in text.components(separatedBy: "\n") {
        for (i, tok) in line.split(whereSeparator: \.isWhitespace).enumerated() { raw.append((String(tok), i == 0)) }
    }
    let norms = raw.map { normalize($0.0) }
    var counts: [String: Int] = [:]
    for n in norms where !n.isEmpty { counts[n, default: 0] += 1 }
    return zip(raw, norms).map { r, n in
        var w = 0.0
        if !n.isEmpty && !stopWords.contains(n) {
            w = 1
            let c = counts[n] ?? 1
            if c == 1 { w += 1 } else if c == 2 { w += 0.5 }
            let letters = r.0.filter(\.isLetter)
            if letters.count >= 2 && letters == letters.uppercased() { w += 1 }
        }
        return Word(text: r.0 == "--" ? "–" : r.0, norm: n, weight: w, newLine: r.1)
    }
}

/// Same word, or same stem ("cytokine" / "cytokines", "microglia" / "microglial").
func similar(_ a: String, _ b: String) -> Bool {
    if a == b { return true }
    let m = min(a.count, b.count)
    guard m >= 4 else { return false }
    return zip(a, b).prefix { $0 == $1 }.count >= max(4, m - 2)
}

func tokens(_ transcript: String) -> [String] {
    transcript.split(whereSeparator: \.isWhitespace).map { normalize(String($0)) }.filter { !$0.isEmpty }
}

/// Tracks where Banks is in the script from what he says.
/// - Locked at the start until he says the opening words (off-script chat doesn't move it).
/// - Then moves word by word, small words too, ignoring ad-libs.
/// - Catches up when he is clearly reading further on (see catchUp), or skipped a part (see skipped).
/// - Never goes back by itself: Banks restarts a take with the reset button (one-take videos).
/// Tests/follow replays two rough readings through this before every build.
final class Follower: ObservableObject {
    @Published private(set) var pos = 0
    @Published private(set) var locked = true
    @Published private(set) var words: [Word] = []
    private var spoken: [Int] = []    // the words that can be heard (not "-"), as places in `words`
    private var cur = 0               // where the transcript puts him; `pos` is this, but never goes back
    private var base = 0              // place at the last reset or tap
    private var total = 0, since = 0  // transcript words so far; those before `since` are already dealt with
    private var heard: [String] = []  // transcript words after `since`
    private var trail: [Int] = []     // place after each heard word: a corrected word is replayed from there

    func load(_ w: [Word], transcript: String) {
        words = w
        spoken = w.indices.filter { !w[$0].norm.isEmpty }
        reset(transcript: transcript)
    }

    func reset(transcript: String) {
        total = tokens(transcript).count
        start(at: 0); locked = true
    }

    func jump(to i: Int) { guard !words.isEmpty else { return }; start(at: min(max(i, 0), words.count - 1)); locked = false }

    private func start(at i: Int) { pos = i; cur = i; base = i; since = total; heard = []; trail = [] }

    func hear(_ transcript: String) {
        guard !words.isEmpty else { return }
        let whole = tokens(transcript)
        total = whole.count
        let all = Array(whole.dropFirst(since))
        guard !all.isEmpty else { return }
        if locked {
            guard let i = opening(all.suffix(8)) ?? skipped(all) else { return }
            locked = false
            pos = i; cur = i; base = i; heard = all; trail = Array(repeating: i, count: all.count)
            return
        }
        // the recognizer keeps correcting its last words: go back to the first changed one and replay from there
        let same = zip(all, heard).prefix { $0 == $1 }.count
        guard same < all.count || same < heard.count else { return }
        cur = same > 0 ? trail[same - 1] : base
        trail.removeLast(trail.count - same)
        heard = all
        for i in same..<all.count {
            let before = cur, s = all[i]
            step(s)
            if cur == before, !stopWords.contains(s) { catchUp(all[max(0, i - 9)...i].filter { !stopWords.contains($0) }) }
            if cur - before <= 2, let j = skipped(Array(all[max(0, i - 4)...i])), j > cur { cur = j }
            trail.append(cur)
        }
        if cur > pos { pos = cur }
    }

    /// One heard word: the next word or the one after it, whatever it is; else a script word a little further on.
    private func step(_ s: String) {
        let ahead = (cur + 1..<max(cur + 1, min(words.count, cur + 6))).filter { !words[$0].norm.isEmpty }.prefix(2)
        if let j = ahead.first(where: { words[$0].norm == s }) { cur = j; return }
        if !stopWords.contains(s), let j = next(s, from: cur + 1, to: cur + 8) { cur = j }
    }

    /// He got more than 8 words ahead. Catch up only on proof he's reading: the last 3 words he said
    /// (or 2 rare script words) found in order, close together, a little further ahead. One stray word never moves it.
    private func catchUp(_ said: [String]) {
        for need in [3, 2] {
            let recent = Array(said.suffix(need))
            guard recent.count == need else { continue }
            var from = cur + 1, first = -1, last = -1, rare = true
            for s in recent {
                let to = first < 0 ? cur + 40 : last + 4   // the run itself must be tight
                guard let j = next(s, from: from, to: to) else { last = -1; break }
                if first < 0 { first = j }
                rare = rare && words[j].weight >= 2
                last = j; from = j + 1
            }
            if last > cur, need == 3 || rare { cur = last; return }
        }
    }

    /// He skipped or reworded a part (he does in most takes): the last 5 words he said, word for word, anywhere
    /// further on. Also looks a little behind: if the words are there he hasn't skipped anything.
    private func skipped(_ all: [String]) -> Int? {
        let run = Array(all.suffix(5))
        guard run.count == 5, Set(run).subtracting(stopWords).count >= 2, spoken.count >= 5 else { return nil }
        let from = locked ? 0 : spoken.firstIndex { $0 >= cur - 15 } ?? 0
        guard from <= spoken.count - 5 else { return nil }
        return (from...spoken.count - 5).first { q in (0..<5).allSatisfy { similar(words[spoken[q + $0]].norm, run[$0]) } }
            .map { spoken[$0 + 4] }
    }

    private func next(_ s: String, from: Int, to: Int) -> Int? {
        let hi = min(words.count - 1, to)
        guard from <= hi else { return nil }
        return (from...hi).first { words[$0].weight > 0 && similar(s, words[$0].norm) }
    }

    /// Where he is if he just said the opening words.
    private func opening(_ recent: ArraySlice<String>) -> Int? {
        let start = Set(words.prefix(16).filter { $0.weight > 0 }.map(\.norm))
        var last = -1, hits = Set<String>()
        for s in recent where !stopWords.contains(s) {
            if let j = next(s, from: last + 1, to: 15) { last = j; hits.insert(words[j].norm) }
        }
        return hits.count >= min(2, start.count) && last >= 0 ? last : nil
    }
}
