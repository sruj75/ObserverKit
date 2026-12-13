import Foundation
import ObserverKit
import Testing

/// The README's quick start, verbatim. Never called (it would record the developer); compiling it
/// is the check.
@MainActor
private func quickStart() async throws {
    let observer = try Observer()
    observer.start()
    await observer.shutdown()  // when the host app quits
}

@Suite struct QuickStartTests {
    private static let testFile = URL(fileURLWithPath: #filePath)
    private static let readme = testFile
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("README.md")

    /// The first `swift` block after "## Quick start".
    private static func readmeQuickStart() throws -> String {
        let text = try String(contentsOf: readme, encoding: .utf8)
        let section = try #require(text.range(of: "## Quick start"))
        let open = try #require(text.range(of: "```swift\n", range: section.upperBound..<text.endIndex))
        let close = try #require(text.range(of: "\n```", range: open.upperBound..<text.endIndex))
        return String(text[open.upperBound..<close.lowerBound])
    }

    @Test func readmeQuickStartIsCompiledHere() throws {
        let snippet = try Self.readmeQuickStart()
        #expect(!snippet.isEmpty)
        let indented = snippet.split(separator: "\n", omittingEmptySubsequences: false)
            .map { "    " + $0 }.joined(separator: "\n")
        let source = try String(contentsOf: Self.testFile, encoding: .utf8)
        #expect(source.contains(indented))
    }
}
