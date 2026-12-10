import Foundation
import Testing
@testable import ObserverCore

/// Ports of screenpipe's `tree/macos.rs` role and text tests, plus the click/focus naming rules.
@Suite struct AXRulesTests {
    @Test func skipRoles() {
        // test_should_skip_role
        #expect(AXRules.skippedRoles.contains("AXScrollBar"))
        #expect(AXRules.skippedRoles.contains("AXImage"))
        #expect(AXRules.skippedRoles.contains("AXSecureTextField"))
        #expect(!AXRules.skippedRoles.contains("AXStaticText"))
        #expect(!AXRules.skippedRoles.contains("AXButton"))
    }

    @Test func textRoles() {
        // test_should_extract_text
        #expect(AXRules.textRoles.contains("AXStaticText"))
        #expect(AXRules.textRoles.contains("AXTextField"))
        #expect(AXRules.textRoles.contains("AXButton"))
        #expect(!AXRules.textRoles.contains("AXGroup"))
        #expect(!AXRules.textRoles.contains("AXWindow"))
    }

    @Test func appendText() {
        // test_append_text
        var buffer = ""
        AXRules.appendText("hello", to: &buffer)
        #expect(buffer == "hello")
        AXRules.appendText("world", to: &buffer)
        #expect(buffer == "hello\nworld")
        AXRules.appendText("  ", to: &buffer)
        #expect(buffer == "hello\nworld")
    }

    @Test func nodeTextPrefersValueForFieldsAndStaticText() {
        #expect(AXRules.nodeText(role: "AXTextArea", value: " body ", title: "Title", description: nil) == "body")
        #expect(AXRules.nodeText(role: "AXStaticText", value: "", title: "Title", description: nil) == "Title")
        #expect(AXRules.nodeText(role: "AXButton", value: "On", title: "", description: "Send") == "Send")
        #expect(AXRules.nodeText(role: "AXButton", value: "On", title: nil, description: nil) == nil)
        #expect(AXRules.nodeText(role: "AXHeading", value: nil, title: "Intro", description: "x") == "Intro")
    }

    @Test func cutUTF8KeepsCharacterBoundaries() {
        #expect(AXRules.cutUTF8("héllo", maxBytes: 2) == "h")
        #expect(AXRules.cutUTF8("héllo", maxBytes: 3) == "hé")
        #expect(AXRules.cutUTF8("abc", maxBytes: 3) == "abc")
    }

    @Test func unwalkedApps() {
        // apple_screenshot_ui_is_excluded_from_walks, and loginwindow from the excluded list
        #expect(AXRules.isUnwalkedApp("screencaptureui"))
        #expect(AXRules.isUnwalkedApp("Screenshot"))
        #expect(AXRules.isUnwalkedApp("loginwindow"))
        for app in ["Safari", "Google Chrome", "Slack", "Code", "Notion", "Figma"] {
            #expect(!AXRules.isUnwalkedApp(app))
        }
    }

    @Test func editableAndWindowRoles() {
        // test_editable_role_detection, test_window_role_detection
        for role in ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField", "AXSecureTextField"] {
            #expect(AXRules.isEditableRole(role))
        }
        for role in ["AXButton", "AXStaticText", "AXWebArea"] {
            #expect(!AXRules.isEditableRole(role))
        }
        #expect(AXRules.isWindowRole("AXWindow"))
        #expect(AXRules.isWindowRole("AXDialog"))
        #expect(AXRules.isWindowRole("AXSheet"))
        #expect(!AXRules.isWindowRole("AXGroup"))
        #expect(!AXRules.isWindowRole("AXMenuBar"))
        #expect(!AXRules.isWindowRole(nil))
    }

    @Test func valueRoles() {
        #expect(AXRules.clickValueAllowed(role: "AXTextField"))
        #expect(AXRules.clickValueAllowed(role: "AXComboBox"))
        #expect(!AXRules.clickValueAllowed(role: "AXSearchField"))
        #expect(!AXRules.clickValueAllowed(role: "AXButton"))
        #expect(AXRules.focusValueAllowed(role: "AXSearchField"))
        #expect(AXRules.focusValueAllowed(role: "AXTextArea"))
        #expect(!AXRules.focusValueAllowed(role: "AXCheckBox"))
    }

    @Test func clickNameChain() {
        #expect(AXRules.clickName(role: "AXButton", title: "Send", description: "x", value: { "v" }, roleDescription: { "button" }) == "Send")
        // Icon button: no title, description "Compose".
        #expect(AXRules.clickName(role: "AXButton", title: "", description: "Compose", value: { nil }, roleDescription: { "button" }) == "Compose")
        // Value only for buttons, menu items and links.
        #expect(AXRules.clickName(role: "AXLink", title: nil, description: nil, value: { "Docs" }, roleDescription: { "link" }) == "Docs")
        #expect(AXRules.clickName(role: "AXTextField", title: nil, description: nil, value: { "typed" }, roleDescription: { "text field" }) == "text field")
        #expect(AXRules.clickName(role: "AXGroup", title: nil, description: " ", value: { nil }, roleDescription: { nil }) == nil)
    }

    @Test func focusNameChain() {
        #expect(AXRules.focusName(title: nil, description: "To:", roleDescription: { "text field" }) == "To:")
        #expect(AXRules.focusName(title: "", description: nil, roleDescription: { "text field" }) == "text field")
    }

    @Test func labelFollowsTheAttributeThatExists() {
        // element_label: the first attribute present wins, even when it is blank.
        #expect(AXRules.label(title: " Continue ", value: nil, description: nil) == "Continue")
        #expect(AXRules.label(title: nil, value: "42", description: "d") == "42")
        #expect(AXRules.label(title: "", value: "42", description: nil) == nil)
        #expect(AXRules.label(title: nil, value: nil, description: nil) == nil)
    }
}

/// A fake Accessibility tree for the search ports.
private final class FakeNode {
    let role: String
    var url: String?
    var value: String?
    var title: String?
    var bounds: ElementBounds?
    var children: [FakeNode]

    init(_ role: String, url: String? = nil, value: String? = nil, title: String? = nil,
         bounds: ElementBounds? = nil, children: [FakeNode] = []) {
        self.role = role
        self.url = url
        self.value = value
        self.title = title
        self.bounds = bounds
        self.children = children
    }

    static func group(_ children: [FakeNode]) -> FakeNode { FakeNode("AXGroup", children: children) }
}

/// Ports of screenpipe's `web_area_dfs` tests and `test_looks_like_url` / `test_is_browser`.
@Suite struct BrowserURLTests {
    private func webArea(_ root: FakeNode, depthCap: Int = AXTreeSearch.webAreaDepthCap,
                         visitCap: Int = AXTreeSearch.webAreaVisitCap) -> (String??, Int) {
        var visited = 0
        let found = AXTreeSearch.firstWebAreaURL(
            from: root, role: { visited += 1; return $0.role }, url: \.url, children: \.children,
            depthCap: depthCap, visitCap: visitCap)
        return (found, visited)
    }

    @Test func findsFirstURL() {
        let tree = FakeNode.group([.group([FakeNode("AXWebArea", url: "https://mail.google.com/mail/u/0/#inbox")])])
        let (found, visited) = webArea(tree)
        #expect(found == .some("https://mail.google.com/mail/u/0/#inbox"))
        #expect(visited == 3)
    }

    @Test func webAreaWithoutURLStops() {
        let tree = FakeNode.group([FakeNode("AXWebArea"), FakeNode("AXWebArea", url: "https://example.com")])
        let (found, _) = webArea(tree)
        #expect(found == .some(nil))
    }

    @Test func visitCapBoundsWideTree() {
        let tree = FakeNode.group((0..<500).map { _ in FakeNode.group([]) })
        let (found, visited) = webArea(tree, visitCap: 75)
        #expect(found == nil)
        #expect(visited <= 75)
    }

    @Test func depthCapBoundsDeepTree() {
        var node = FakeNode("AXWebArea", url: "https://buried.example")
        for _ in 0..<50 { node = .group([node]) }
        let (found, _) = webArea(node, depthCap: 12)
        #expect(found == nil)
    }

    @Test func addressBarSkipsWebAreasAndNonURLs() {
        let tree = FakeNode.group([
            FakeNode("AXWebArea", children: [FakeNode("AXTextField", value: "typed.example.com")]),
            FakeNode("AXToolbar", children: [
                FakeNode("AXTextField", value: "search terms"),
                FakeNode("AXComboBox", value: "github.com/screenpipe"),
            ]),
        ])
        let url = AXTreeSearch.addressBarURL(from: tree, role: { $0.role }, value: \.value, children: \.children)
        #expect(url == "github.com/screenpipe")
    }

    @Test func addressBarDepthLimit() {
        // Children of nodes at depth 0…4 are checked: a field 5 levels down is found, 6 is not.
        func nested(_ levels: Int) -> FakeNode {
            var node = FakeNode("AXTextField", value: "https://deep.example")
            for _ in 0..<levels { node = .group([node]) }
            return node
        }
        #expect(AXTreeSearch.addressBarURL(from: nested(5), role: { $0.role }, value: \.value, children: \.children) == "https://deep.example")
        #expect(AXTreeSearch.addressBarURL(from: nested(6), role: { $0.role }, value: \.value, children: \.children) == nil)
    }

    @Test func looksLikeURL() {
        #expect(BrowserURLRules.looksLikeURL("https://example.com"))
        #expect(BrowserURLRules.looksLikeURL("http://localhost:3000"))
        #expect(BrowserURLRules.looksLikeURL("example.com"))
        #expect(BrowserURLRules.looksLikeURL("docs.rs"))
        #expect(!BrowserURLRules.looksLikeURL(""))
        #expect(!BrowserURLRules.looksLikeURL("hello world"))
        #expect(!BrowserURLRules.looksLikeURL(".hidden"))
        #expect(!BrowserURLRules.looksLikeURL("abc"))
    }

    @Test func knownBrowsers() {
        for app in ["Google Chrome", "Safari", "Firefox", "Arc", "Brave Browser", "Microsoft Edge",
                    "Vivaldi", "Opera", "Zen", "Chromium"] {
            #expect(BrowserURLRules.isKnownBrowser(app))
        }
        for app in ["Finder", "Terminal", "TextEdit", "Visual Studio Code", "screenpipe"] {
            #expect(!BrowserURLRules.isKnownBrowser(app))
        }
    }

    @Test func httpOnly() {
        #expect(BrowserURLRules.isHTTPURL("https://a.b"))
        #expect(!BrowserURLRules.isHTTPURL("file:///Users/me/doc.txt"))
        #expect(!BrowserURLRules.isHTTPURL("chrome://newtab"))
    }
}

/// `find_labeled_descendant_at`: entered only under the pointer, deepest match first, then smallest.
@Suite struct LabeledDescendantTests {
    private func search(_ root: FakeNode, x: Double = 15, y: Double = 15, budget: Int = 96) -> AXTreeSearch.LabeledMatch<FakeNode>? {
        AXTreeSearch.labeledDescendant(
            of: root, x: x, y: y, role: { $0.role },
            label: { AXRules.label(title: $0.title, value: $0.value, description: nil) },
            bounds: \.bounds, children: \.children, budget: budget)
    }

    private func box(_ x: Double, _ y: Double, _ w: Double, _ h: Double) -> ElementBounds {
        ElementBounds(x: x, y: y, width: w, height: h)
    }

    @Test func findsButtonInsideGroup() {
        let root = FakeNode("AXGroup", children: [
            FakeNode("AXButton", title: "Continue", bounds: box(10, 10, 80, 20)),
        ])
        let match = search(root)
        #expect(match?.role == "AXButton")
        #expect(match?.label == "Continue")
        #expect(match?.bounds == box(10, 10, 80, 20))
    }

    @Test func ignoresElementsNotUnderThePointer() {
        let root = FakeNode("AXGroup", children: [FakeNode("AXButton", title: "Elsewhere", bounds: box(100, 100, 10, 10))])
        #expect(search(root) == nil)
    }

    @Test func deeperMatchWins() {
        let inner = FakeNode("AXStaticText", value: "Inner", bounds: box(12, 12, 10, 10))
        let outer = FakeNode("AXGroup", title: "Outer", bounds: box(0, 0, 100, 100), children: [inner])
        #expect(search(FakeNode("AXGroup", children: [outer]))?.label == "Inner")
    }

    @Test func smallestSiblingWins() {
        let root = FakeNode("AXGroup", children: [
            FakeNode("AXGroup", title: "Big", bounds: box(0, 0, 100, 100)),
            FakeNode("AXButton", title: "Small", bounds: box(10, 10, 20, 20)),
        ])
        #expect(search(root)?.label == "Small")
    }

    @Test func blankTitleBlocksTheLabel() {
        let root = FakeNode("AXGroup", children: [FakeNode("AXButton", value: "v", title: "", bounds: box(10, 10, 20, 20))])
        #expect(search(root) == nil)
    }

    @Test func depthAndBudgetBound() {
        var node = FakeNode("AXButton", title: "Deep", bounds: box(0, 0, 50, 50))
        for _ in 0..<6 { node = FakeNode("AXGroup", bounds: box(0, 0, 50, 50), children: [node]) }
        #expect(search(FakeNode("AXGroup", children: [node])) == nil)

        let wide = FakeNode("AXGroup", children: (0..<200).map { _ in FakeNode("AXGroup", bounds: box(100, 100, 1, 1)) }
            + [FakeNode("AXButton", title: "Late", bounds: box(10, 10, 10, 10))])
        #expect(search(wide) == nil)
    }
}

@Suite struct AdapterCacheTests {
    @Test func enhancedAccessibilityOncePerPid() {
        let start = ContinuousClock.now
        var cache = EnhancedAccessibilityCache()
        func enable(_ pid: Int32, _ now: ContinuousClock.Instant) -> Bool { cache.shouldEnable(pid: pid, now: now) }
        #expect(enable(10, start))
        #expect(!enable(10, start + .seconds(1)))
        // Still focused after an hour: refreshed on every call, never re-poked.
        var t = start
        for _ in 0..<20 { t += .seconds(200); #expect(!enable(10, t)) }
        #expect(enable(11, t))
        // Unseen for 5 minutes: asked again.
        #expect(enable(11, t + .seconds(300)))
    }

    @Test func automationGrantKeptDenialRechecked() {
        let start = ContinuousClock.now
        var cache = AutomationPermissionCache()
        #expect(cache.cached("com.google.Chrome", now: start) == nil)
        cache.record("com.google.Chrome", granted: false, now: start)
        #expect(cache.cached("com.google.Chrome", now: start + .seconds(29)) == false)
        #expect(cache.cached("com.google.Chrome", now: start + .seconds(30)) == nil)
        cache.record("com.google.Chrome", granted: true, now: start + .seconds(30))
        #expect(cache.cached("com.google.Chrome", now: start + .seconds(3600)) == true)
    }

    @Test func stableReadRetriesUntilCountsMatch() {
        var counts = [5, 6, 6, 6].makeIterator()
        let read = StableRead.read(changeCount: { counts.next()! }, content: { "text" })
        #expect(read?.changeCount == 6)
        #expect(read?.content == "text")

        var n = 0
        #expect(StableRead.read(changeCount: { n += 1; return n }, content: { "x" }) == nil)
        #expect(n == 6)
    }
}

/// Ports of screenpipe's `clamp_window_crop`, `focused_window_is_on_monitor` and `pick_monitor` cases.
@Suite struct DisplayGeometryTests {
    @Test func clampWindowCrop() {
        // clamp_window_crop_handles_edges_slivers_and_fullscreen
        func crop(_ x: Int, _ y: Int, _ w: Int, _ h: Int, _ fw: Int = 400, _ fh: Int = 300) -> PixelRect? {
            DisplayGeometry.clampCrop(x: x, y: y, width: w, height: h, imageWidth: fw, imageHeight: fh)
        }
        #expect(crop(100, 50, 200, 150) == PixelRect(x: 100, y: 50, width: 200, height: 150))
        #expect(crop(-40, -30, 200, 150) == PixelRect(x: 0, y: 0, width: 160, height: 120))
        #expect(crop(300, 200, 200, 150) == PixelRect(x: 300, y: 200, width: 100, height: 100))
        #expect(crop(390, 50, 200, 150) == nil)
        #expect(crop(100, 50, 200, 20) == nil)
        #expect(crop(500, 50, 200, 150) == nil)
        #expect(crop(-300, 50, 200, 150) == nil)
        #expect(crop(0, 0, 400, 300) == nil)
        #expect(crop(-10, -10, 420, 320) == nil)
        #expect(crop(0, 0, 100, 100, 0, 0) == nil)
    }

    @Test func windowCropScalesPointsToPixels() {
        // A 1512×982-point display captured at 3024×1964; a window on a second display at x 1512.
        let display = ScreenRect(x: 1512, y: 0, width: 1512, height: 982)
        let window = ScreenRect(x: 1612, y: 100, width: 500, height: 400)
        let crop = DisplayGeometry.windowCrop(window: window, display: display, imageWidth: 3024, imageHeight: 1964)
        #expect(crop == PixelRect(x: 200, y: 200, width: 1000, height: 800))
        #expect(DisplayGeometry.windowCrop(window: nil, display: display, imageWidth: 3024, imageHeight: 1964) == nil)
    }

    private let displays: [(id: UInt32, frame: ScreenRect)] = [
        (1, ScreenRect(x: 0, y: 0, width: 1512, height: 982)),
        (2, ScreenRect(x: 1512, y: 0, width: 1920, height: 1080)),
    ]

    @Test func windowCenterPicksTheDisplay() {
        // Spans both displays; its center is on the external one.
        #expect(DisplayGeometry.display(owning: ScreenRect(x: 1400, y: 100, width: 800, height: 600), displays: displays) == 2)
        #expect(DisplayGeometry.display(owning: ScreenRect(x: 0, y: 0, width: 100, height: 100), displays: displays) == 1)
        #expect(DisplayGeometry.display(owning: ScreenRect(x: 0, y: 0, width: 0, height: 100), displays: displays) == nil)
        #expect(DisplayGeometry.display(owning: ScreenRect(x: .nan, y: 0, width: 10, height: 10), displays: displays) == nil)
    }

    @Test func pointHalfOpenEdges() {
        // pick_monitor_basic_bounds: the seam belongs to the display on its right.
        #expect(DisplayGeometry.display(at: 1511.9, 10, displays: displays) == 1)
        #expect(DisplayGeometry.display(at: 1512, 10, displays: displays) == 2)
        #expect(DisplayGeometry.display(at: 3432, 10, displays: displays) == nil)
        #expect(DisplayGeometry.display(at: -1, 10, displays: displays) == nil)
    }

    @Test func nativeSize() {
        let size = DisplayGeometry.nativePixelSize(points: ScreenRect(x: 0, y: 0, width: 1512, height: 982), scale: 2)
        #expect(size?.width == 3024)
        #expect(size?.height == 1964)
        #expect(DisplayGeometry.nativePixelSize(points: ScreenRect(x: 0, y: 0, width: 0, height: 982), scale: 2) == nil)
        #expect(DisplayGeometry.nativePixelSize(points: ScreenRect(x: 0, y: 0, width: 9000, height: 10), scale: 2) == nil)
    }

    @Test func snapshotSize() {
        #expect(DisplayGeometry.snapshotSize(width: 3024, height: 1964) == (1920, 1247))
        #expect(DisplayGeometry.snapshotSize(width: 1920, height: 1080) == (1920, 1080))
        #expect(DisplayGeometry.snapshotSize(width: 1280, height: 800) == (1280, 800))
        #expect(DisplayGeometry.snapshotSize(width: 100_000, height: 2) == (1920, 1))
    }
}

@Suite struct OCRTextTests {
    @Test func stripsGutterRuns() {
        let gutter = (93...130).map(String.init).joined()
        #expect(OCRText.stripGutterNoise("notes \(gutter) end") == "notes  end")
        let spaced = (1...30).map(String.init).joined(separator: " ")
        #expect(!OCRText.stripGutterNoise(spaced).contains("15"))
    }

    @Test func keepsShortNumbers() {
        for text in ["call 415-555-0100", "id 550e8400-e29b-41d4-a716-446655440000", "2026-12-10T10:00:00Z"] {
            #expect(OCRText.stripGutterNoise(text) == text)
        }
    }
}

/// Ports of screenpipe's VS Code terminal tests (`tree/macos.rs`), plus the ancestor walk of
/// `vscode_terminal_window_name` on a fake chain.
@Suite struct VSCodeRulesTests {
    @Test func knownApps() {
        // test_is_vscode_like_matches_known_apps
        for name in ["code", "cursor", "windsurf", "vscodium", "positron", "void", "aide", "trae", "antigravity"] {
            #expect(VSCodeRules.isVSCodeLike(name))
        }
        #expect(VSCodeRules.isVSCodeLike("Code"))
        #expect(VSCodeRules.isVSCodeLike("Cursor Nightly"))
    }

    @Test func noFalsePositives() {
        // test_is_vscode_like_no_false_positive_on_xcode, test_is_vscode_like_rejects_unrelated_apps
        #expect(!VSCodeRules.isVSCodeLike("xcode"))
        #expect(!VSCodeRules.isVSCodeLike("xcode.app"))
        #expect(!VSCodeRules.isVSCodeLike("finder"))
        #expect(!VSCodeRules.isVSCodeLike("terminal"))
    }

    @Test func numberedTerminalNames() {
        // test_parse_vscode_terminal_name_*
        #expect(VSCodeRules.parseTerminalName("Terminal 4, 2.1.150") == "Terminal - 2.1.150")
        #expect(VSCodeRules.parseTerminalName("Terminal 1, zsh") == "Terminal - zsh")
        #expect(VSCodeRules.parseTerminalName("Terminal 2, zsh Use \u{2325}F1 for terminal accessibility help") == "Terminal - zsh")
        #expect(VSCodeRules.parseTerminalName("Terminal 3") == "Terminal 3")
        #expect(VSCodeRules.parseTerminalName("Editor pane") == nil)
        #expect(VSCodeRules.parseTerminalName("") == nil)
        #expect(VSCodeRules.parseTerminalName("Terminal ") == nil)
    }

    @Test func bareDescriptions() {
        // test_parse_xterm_bare_desc_*
        #expect(VSCodeRules.parseBareDescription("zsh Use \u{2325}F1 for terminal accessibility help") == "Terminal - zsh")
        #expect(VSCodeRules.parseBareDescription("bash Use \u{2318}F1 for terminal accessibility help") == "Terminal - bash")
        #expect(VSCodeRules.parseBareDescription("fish Use ^F1 for terminal accessibility help") == "Terminal - fish")
        #expect(VSCodeRules.parseBareDescription("zsh") == nil)
        #expect(VSCodeRules.parseBareDescription("macos.rs") == nil)
        #expect(VSCodeRules.parseBareDescription("") == nil)
        #expect(VSCodeRules.parseBareDescription("my session Use \u{2325}F1 help") == nil)
        #expect(VSCodeRules.parseBareDescription("Terminal Use \u{2325}F1 for terminal accessibility help") == nil)
    }

    @Test func terminalListGating() {
        // test_terminal_list_gating_*
        #expect(!VSCodeRules.isTerminalList(role: "AXList", depth: 30, insideWebArea: false))
        #expect(VSCodeRules.isTerminalList(role: "AXList", depth: 20, insideWebArea: true))
        #expect(VSCodeRules.isTerminalList(role: "AXList", depth: 27, insideWebArea: true))
        #expect(!VSCodeRules.isTerminalList(role: "AXList", depth: 19, insideWebArea: true))
        #expect(!VSCodeRules.isTerminalList(role: "AXList", depth: 11, insideWebArea: true))
        #expect(!VSCodeRules.isTerminalList(role: "AXGroup", depth: 30, insideWebArea: true))
        #expect(!VSCodeRules.isTerminalList(role: "AXStaticText", depth: 30, insideWebArea: true))
    }

    /// A chain from the focused element (index 0) up to the window.
    private struct Chain {
        var roles: [String]
        var descriptions: [Int: String] = [:]

        func role(_ index: Int) -> String? { index < roles.count ? roles[index] : nil }
        func parent(_ index: Int) -> Int? { index + 1 < roles.count ? index + 1 : nil }
        func description(_ index: Int) -> String? { descriptions[index] }

        func name() -> String? {
            VSCodeRules.terminalWindowName(
                focused: 0, role: role, parent: parent, description: description, title: { (_: Int) in nil })
        }
    }

    /// `below` groups between the focused element and the web area, then the window.
    private func chain(focused: String = "AXStaticText", listAt: Int? = nil, below: Int) -> Chain {
        var roles = [focused] + Array(repeating: "AXGroup", count: below - 1)
        if let listAt { roles[listAt] = "AXList" }
        return Chain(roles: roles + ["AXWebArea", "AXGroup", "AXWindow"])
    }

    @Test func typingInTerminalUsesTheContainerDescription() {
        var input = chain(focused: "AXTextField", below: 30)
        input.descriptions[5] = "Terminal 2, zsh Use \u{2325}F1 for terminal accessibility help"
        #expect(input.name() == "Terminal - zsh")
    }

    @Test func selectedOutputRowFallsBackToTerminal() {
        // The row list is 28 levels below the web area; no ancestor names the session.
        #expect(chain(listAt: 2, below: 30).name() == "Terminal")
    }

    @Test func outputRowNameSearchedAboveTheList() {
        var row = chain(listAt: 2, below: 30)
        row.descriptions[6] = "Terminal 1, fish"
        #expect(row.name() == "Terminal - fish")
    }

    @Test func shallowFocusIsNotTheTerminal() {
        // A sidebar item: fewer than 20 levels below the web area.
        var sidebar = chain(listAt: 1, below: 12)
        sidebar.descriptions[3] = "Terminal 1, zsh"
        #expect(sidebar.name() == nil)
        // Deep focus, but the closest list is only 10 levels below the web area (editor).
        #expect(chain(listAt: 20, below: 30).name() == nil)
        // No list and no name.
        #expect(chain(below: 30).name() == nil)
    }
}
