import SwiftUI

/// The colours of the grades, in one place: the notes in the score and the legend. (The tuner bar keeps its own colours:
/// what matters there is where the dot sits on the gauge.)
///
/// Blue, amber, red. Green against red is the classic confusion for red-green colour blindness, so "in tune" is blue;
/// the amber is light and the red dark, so those two also differ in lightness. Colour is never the only signal: the
/// legend has the words, and the marks (arrows for too high / low, the slide-in hook, "!" for a wrong note) are shapes.
enum GradePalette {
    // The hex strings are for the score's web view, the Colors for SwiftUI; keep them equal.
    static let goodHex = "#1F6FBF"
    static let bitOffHex = "#E8A317"
    static let lotOffHex = "#C0301C"
    /// A note skipped or not heard.
    static let skippedHex = "#9A9A96"
    /// The note to play next is not a colour but a light grey highlight behind it, so it can never be mistaken for a grade.
    static let cursorFillHex = "#DDE2E8"
    static let cursorStrokeHex = "#8A93A0"

    static let good = Color(red: 0x1F / 255.0, green: 0x6F / 255.0, blue: 0xBF / 255.0)
    static let bitOff = Color(red: 0xE8 / 255.0, green: 0xA3 / 255.0, blue: 0x17 / 255.0)
    static let lotOff = Color(red: 0xC0 / 255.0, green: 0x30 / 255.0, blue: 0x1C / 255.0)
}
