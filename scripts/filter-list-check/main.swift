// Compiles Vela's bundled ad-blocking lists with the real WebKit, the same
// way Vela does, and lists any rules WebKit refuses. Run by
// scripts/check-filter-lists.sh (and by the Build check on GitHub).
import Foundation
import WebKit

@MainActor
func run() async -> Int32 {
    let paths = Array(CommandLine.arguments.dropFirst())
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("vela-filter-check-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    guard let store = WKContentRuleListStore(url: folder) else {
        print("Couldn't open a WebKit rule store")
        return 1
    }
    var totalBad = 0
    for path in paths {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else {
            print("Couldn't read \(path)")
            return 1
        }
        let name = (path as NSString).lastPathComponent
        var start = Date()
        let output = FilterListConverter.convert(text)
        print("▸ \(name): \(output.blockRules.count) block, \(output.hidingRules.count) hiding, \(output.exceptionRules.count) exception rules; \(output.skipped) lines skipped (converted in \(String(format: "%.1f", Date().timeIntervalSince(start)))s)")

        start = Date()
        var bad: [[String: Any]] = []
        let exceptions = await FilterListCompiler.usableRules(output.exceptionRules, store: store, badRules: &bad)
        for (index, body) in FilterListConverter.bodies(output, exceptionCount: exceptions.count).enumerated() {
            let result = await FilterListCompiler.compile(
                body: body, exceptions: exceptions, identifier: "check.\(name).\(index)", store: store, keepBadRules: true
            )
            bad += result.badRules
            print("  list \(index + 1): \(body.count + exceptions.count) rules → \(result.lists.count) compiled, \(result.droppedRules) left out")
        }
        print("  compiled in \(String(format: "%.1f", Date().timeIntervalSince(start)))s")
        for rule in bad.prefix(60) {
            if let data = try? JSONSerialization.data(withJSONObject: rule, options: [.sortedKeys]),
               let line = String(data: data, encoding: .utf8) {
                print("  ✗ \(line)")
            }
        }
        totalBad += bad.count
    }
    try? FileManager.default.removeItem(at: folder)
    print("Rules WebKit refused: \(totalBad)")
    // A handful of odd rules is fine (Vela leaves them out); many means the
    // converter has a bug.
    return totalBad > 300 ? 1 : 0
}

exit(await run())
