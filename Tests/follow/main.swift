// Replays two rough readings of his scripts (skipped parts, swapped words) through the voice follow, word by word, with the
// recognizer first getting every third word half wrong. Runs before each build; a mismatch stops the build.
import Foundation

struct TakeCheck: Decodable { let name: String, script: String, said: [String], expect: [Int] }
let checks = try JSONDecoder().decode([TakeCheck].self, from: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1])))
for c in checks {
    let f = Follower()
    f.load(makeWords(c.script), transcript: "talking before the take")
    var t = "talking before the take"
    for (i, w) in c.said.enumerated() {
        if i % 3 == 0 { f.hear(t + " " + String(w.prefix(max(1, w.count / 2)))) }
        t += " " + w
        f.hear(t)
        guard f.pos == c.expect[i] else { print("\(c.name): word \(i) \"\(w)\" at \(f.pos), expected \(c.expect[i])"); exit(1) }
    }
    f.jump(to: 0)
    guard f.pos == 0 else { print("\(c.name): reset failed"); exit(1) }
    print("\(c.name): ok, \(c.said.count) words")
}
