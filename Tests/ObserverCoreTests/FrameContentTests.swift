import Testing
@testable import ObserverCore

@Suite struct FrameContentTests {
    @Test func freshPixelTriggers() {
        let fresh = CaptureTrigger.allCases.filter(\.needsFreshPixels)
        #expect(Set(fresh) == [.appSwitch, .windowFocus, .click, .visualChange])
    }

    @Test func accessibilityOnly() {
        let content = FrameContent.compose(accessibility: "Notes text", ocr: nil)
        #expect(content == FrameContent(accessibilityText: "Notes text", fullText: "Notes text", textSource: .accessibility, contentHash: ContentHash.of("Notes text")))
    }

    @Test func ocrOnly() {
        let content = FrameContent.compose(accessibility: "", ocr: "$ ls")
        #expect(content == FrameContent(accessibilityText: nil, fullText: "$ ls", textSource: .ocr, contentHash: ContentHash.of("$ ls")))
    }

    @Test func hybridKeepsTheAccessibilityHash() {
        let content = FrameContent.compose(accessibility: "Docs", ocr: "Quarterly revenue")
        #expect(content.textSource == .hybrid)
        #expect(content.fullText == "Docs\nQuarterly revenue")
        #expect(content.accessibilityText == "Docs")
        #expect(content.contentHash == ContentHash.of("Docs"))
    }

    @Test func noText() {
        #expect(FrameContent.compose(accessibility: nil, ocr: "") == FrameContent(accessibilityText: nil, fullText: nil, textSource: nil, contentHash: nil))
    }

    @Test func ocrRunsForEmptyOrThinText() {
        #expect(FrameContent.needsOCR(accessibilityText: nil, nodes: [], windowTitle: nil, browserURL: nil))
        #expect(FrameContent.needsOCR(accessibilityText: "", nodes: [], windowTitle: nil, browserURL: nil))
        let short = [TextNode(role: "AXStaticText", text: "hi")]
        #expect(FrameContent.needsOCR(accessibilityText: "hi", nodes: short, windowTitle: nil, browserURL: nil))
        let long = String(repeating: "word ", count: 40)
        let rich = [TextNode(role: "AXStaticText", text: long)]
        #expect(!FrameContent.needsOCR(accessibilityText: long, nodes: rich, windowTitle: "Notes", browserURL: nil))
        #expect(FrameContent.needsOCR(accessibilityText: long, nodes: rich, windowTitle: "Plan - Google Docs", browserURL: nil))
    }
}
