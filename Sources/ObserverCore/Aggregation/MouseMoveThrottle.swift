/// Decides which pointer movements become `move` events: only those at least `threshold` points
/// from the last recorded position, starting from (0, 0).
package struct MouseMoveThrottle: Sendable {
    package let threshold: Double
    private var lastX = 0.0
    private var lastY = 0.0

    package init(threshold: Double = 5.0) {
        self.threshold = threshold
    }

    /// Returns true and records the position when it is far enough from the last recorded one.
    package mutating func accept(x: Double, y: Double) -> Bool {
        let dx = x - lastX
        let dy = y - lastY
        guard (dx * dx + dy * dy).squareRoot() >= threshold else { return false }
        (lastX, lastY) = (x, y)
        return true
    }
}
