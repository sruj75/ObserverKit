/// Bounded searches over an Accessibility tree, generic over the node type so the caps are tested
/// with a fake tree. `ObserverMac` runs them over live `AXUIElement`s.
package enum AXTreeSearch {
    package static let webAreaDepthCap = 12
    package static let webAreaVisitCap = 75

    /// Depth-first from `root` to the first `AXWebArea`, reading its URL. Returns `.some(url)` once
    /// a web area is reached (its URL may be nil, and the search stops there), or nil when none was
    /// found within the caps. `visited` is checked before every node, so a wide tree never costs
    /// more than `visitCap` reads.
    package static func firstWebAreaURL<Node>(
        from root: Node,
        role: (Node) -> String?,
        url: (Node) -> String?,
        children: (Node) -> [Node],
        depthCap: Int = webAreaDepthCap,
        visitCap: Int = webAreaVisitCap
    ) -> String?? {
        var visited = 0
        func visit(_ node: Node, depth: Int) -> String?? {
            guard visited < visitCap else { return nil }
            visited += 1
            if role(node) == "AXWebArea" { return .some(url(node)) }
            guard depth < depthCap else { return nil }
            for child in children(node) {
                guard visited < visitCap else { break }
                if let found = visit(child, depth: depth + 1) { return found }
            }
            return nil
        }
        return visit(root, depth: 0)
    }

    /// The first `AXTextField` or `AXComboBox`, within 5 levels, whose value looks like a URL,
    /// without entering web areas (a URL typed into a page is not the browser's address).
    package static func addressBarURL<Node>(
        from root: Node,
        role: (Node) -> String?,
        value: (Node) -> String?,
        children: (Node) -> [Node],
        maxDepth: Int = 5
    ) -> String? {
        func visit(_ node: Node, depth: Int) -> String? {
            guard depth < maxDepth else { return nil }
            for child in children(node) {
                let childRole = role(child)
                if childRole == "AXWebArea" { continue }
                if childRole == "AXTextField" || childRole == "AXComboBox",
                   let text = value(child), BrowserURLRules.looksLikeURL(text) {
                    return text
                }
                if let found = visit(child, depth: depth + 1) { return found }
            }
            return nil
        }
        return visit(root, depth: 0)
    }

    /// A labeled element found under the pointer.
    package struct LabeledMatch<Node> {
        package var node: Node
        package var role: String
        package var label: String
        package var bounds: ElementBounds
    }

    /// Searches below an unnamed hit-test element (5 levels, 96 elements) for the labeled control
    /// under the pointer. Only children whose bounds contain the point (edges inclusive) are
    /// entered or matched; a match found deeper wins, and among siblings the smallest area wins.
    /// `label` is `AXRules.label`'s rule.
    package static func labeledDescendant<Node>(
        of root: Node,
        x: Double, y: Double,
        role: (Node) -> String?,
        label: (Node) -> String?,
        bounds: (Node) -> ElementBounds?,
        children: (Node) -> [Node],
        depth: Int = 5,
        budget: Int = 96
    ) -> LabeledMatch<Node>? {
        var remaining = budget
        func search(_ node: Node, depth: Int) -> LabeledMatch<Node>? {
            guard depth > 0, remaining > 0 else { return nil }
            var best: LabeledMatch<Node>?
            for child in children(node) {
                guard remaining > 0 else { break }
                remaining -= 1
                guard let b = bounds(child),
                      x >= b.x, x <= b.x + b.width, y >= b.y, y <= b.y + b.height
                else { continue }
                if let deeper = search(child, depth: depth - 1) { return deeper }
                if let childRole = role(child), let childLabel = label(child),
                   best.map({ b.width * b.height < $0.bounds.width * $0.bounds.height }) ?? true {
                    best = LabeledMatch(node: child, role: childRole, label: childLabel, bounds: b)
                }
            }
            return best
        }
        return search(root, depth: depth)
    }
}
