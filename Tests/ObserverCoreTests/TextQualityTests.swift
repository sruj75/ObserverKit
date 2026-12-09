import Testing
@testable import ObserverCore

/// Ports of screenpipe's `a11y_content_is_thin` tests in `paired_capture.rs`.
@Suite struct TextQualityTests {
    private func node(_ role: String, _ text: String) -> TextNode { TextNode(role: role, text: text) }

    @Test func knownCanvasAppByTitleIsThin() {
        let nodes = [node("AXStaticText", "Lots of real content here that is very long and should normally be fine")]
        #expect(TextQuality.isThin(nodes: nodes, windowTitle: "Untitled - Google Docs", browserURL: nil))
        #expect(TextQuality.isThin(nodes: [], windowTitle: "My Design - Figma", browserURL: nil))
    }

    @Test func normalWebpageIsNotThin() {
        let nodes = [
            node("AXButton", "Menu"),
            node("AXStaticText", "This is a long article about dogs. Dogs are domesticated descendants of wolves. They were the first species to be domesticated over 14,000 years ago."),
            node("AXLink", "Read more about canine history"),
        ]
        #expect(!TextQuality.isThin(nodes: nodes, windowTitle: "Dog - Wikipedia", browserURL: nil))
    }

    @Test func mostlyChromeIsThin() {
        let chrome = ["File", "Edit", "View", "Insert", "Format", "Tools", "Help"].map { node("AXButton", $0) }
        let menu = ["Undo", "Redo", "Cut", "Copy", "Paste", "Select All", "Find and Replace"].map { node("AXMenuItem", $0) }
        let nodes = chrome + menu + [node("AXStaticText", "Untitled")]
        #expect(TextQuality.isThin(nodes: nodes, windowTitle: "Untitled document", browserURL: nil))
    }

    @Test func veryLittleTextIsThin() {
        #expect(TextQuality.isThin(nodes: [node("AXStaticText", "Loading...")], windowTitle: "Some App", browserURL: nil))
    }

    @Test func editorContentIsNotThin() {
        let nodes = [
            node("AXButton", "Explorer"),
            node("AXButton", "Search"),
            node("AXStaticText", "fn main() { println!(\"hello world\"); } // This is a Rust program with many lines of code that form a substantial amount of content text in the editor buffer area"),
        ]
        #expect(!TextQuality.isThin(nodes: nodes, windowTitle: "main.rs - Visual Studio Code", browserURL: nil))
    }

    @Test func knownCanvasAppByURLIsThin() {
        let nodes = [node("AXStaticText", "Docs home Star Add shortcut to Drive Document status Saved to Drive Request edit access Share Anyone with the link Join a call here or present")]
        let title = "Creon's list of profound books"
        #expect(TextQuality.isThin(nodes: nodes, windowTitle: title, browserURL: "https://docs.google.com/document/d/abc123/edit"))
        #expect(!TextQuality.isThin(nodes: nodes, windowTitle: title, browserURL: "https://example.com"))
    }

    @Test func lengthsAreUTF8Bytes() {
        // 34 characters, 102 bytes: not thin, as screenpipe counts `str::len`.
        let nodes = [node("AXStaticText", String(repeating: "日", count: 34))]
        #expect(!TextQuality.isThin(nodes: nodes, windowTitle: nil, browserURL: nil))
        #expect(TextQuality.isThin(nodes: [node("AXStaticText", String(repeating: "日", count: 33))], windowTitle: nil, browserURL: nil))
    }

    @Test func thirtyPercentContentIsTheBoundary() {
        let atBoundary = [node("AXStaticText", String(repeating: "a", count: 30)), node("AXButton", String(repeating: "b", count: 70))]
        let below = [node("AXStaticText", String(repeating: "a", count: 29)), node("AXButton", String(repeating: "b", count: 71))]
        #expect(!TextQuality.isThin(nodes: atBoundary, windowTitle: nil, browserURL: nil))
        #expect(TextQuality.isThin(nodes: below, windowTitle: nil, browserURL: nil))
    }
}
