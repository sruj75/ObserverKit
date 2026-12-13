/// Modifier keys held during an event, stored in `ui_events.modifiers`.
///
/// Bits: 1 shift, 2 control, 4 option, 8 command, 16 caps lock, 32 fn.
package struct Modifiers: OptionSet, Sendable, Hashable {
    package let rawValue: UInt8

    package init(rawValue: UInt8) {
        self.rawValue = rawValue
    }

    package static let shift = Modifiers(rawValue: 1 << 0)
    package static let control = Modifiers(rawValue: 1 << 1)
    package static let option = Modifiers(rawValue: 1 << 2)
    package static let command = Modifiers(rawValue: 1 << 3)
    package static let capsLock = Modifiers(rawValue: 1 << 4)
    package static let function = Modifiers(rawValue: 1 << 5)

    /// `CGEventFlags` mask bits, as raw values because this module must not import CoreGraphics.
    private static let cgFlagMapping: [(cgMask: UInt64, modifier: Modifiers)] = [
        (0x0002_0000, .shift),     // maskShift
        (0x0004_0000, .control),   // maskControl
        (0x0008_0000, .option),    // maskAlternate
        (0x0010_0000, .command),   // maskCommand
        (0x0001_0000, .capsLock),  // maskAlphaShift
        (0x0080_0000, .function),  // maskSecondaryFn
    ]

    /// Maps a raw `CGEventFlags` value to the stored bitmask.
    package init(cgEventFlags: UInt64) {
        var result: Modifiers = []
        for (mask, modifier) in Self.cgFlagMapping where cgEventFlags & mask != 0 {
            result.insert(modifier)
        }
        self = result
    }

    /// True when Command or Control is held. Such keystrokes are shortcuts, not typed text.
    package var isChord: Bool {
        !isDisjoint(with: [.command, .control])
    }
}
