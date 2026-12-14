import AppKit
import SwiftUI

/// User-adjustable appearance of the transcript, persisted in UserDefaults as JSON.
struct TextStyle: Codable, Equatable {
    static let systemFamily = "System"

    var fontFamily = TextStyle.systemFamily
    var fontSize: Double = 28
    var isBold = false
    var isItalic = false
    var isUnderlined = false
    var textColor = CodableColor(.white)
    /// Color of words still being recognized, before the sentence is finalized.
    var liveTextColor = CodableColor(NSColor(calibratedWhite: 0.55, alpha: 1))
    var backgroundColor = CodableColor(NSColor(calibratedWhite: 0.1, alpha: 1))
    /// Extra space around the transcript, for displays (e.g. TVs) that overscan and clip the edges.
    var margin: Double = 0

    /// The transcript font, for the AppKit text view that shows it.
    var nsFont: NSFont {
        let size = CGFloat(fontSize)
        let manager = NSFontManager.shared
        var font = fontFamily == Self.systemFamily
            ? NSFont.systemFont(ofSize: size)
            : manager.font(withFamily: fontFamily, traits: [], weight: 5, size: size) ?? NSFont.systemFont(ofSize: size)
        if isBold { font = manager.convert(font, toHaveTrait: .boldFontMask) }
        if isItalic { font = manager.convert(font, toHaveTrait: .italicFontMask) }
        return font
    }
}

// Explicit Codable so encoding doesn't route through `rawValue` (which would recurse forever).
extension TextStyle {
    private enum CodingKeys: String, CodingKey {
        case fontFamily, fontSize, isBold, isItalic, isUnderlined, textColor, liveTextColor, backgroundColor, margin
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = TextStyle()
        fontFamily = try c.decodeIfPresent(String.self, forKey: .fontFamily) ?? defaults.fontFamily
        fontSize = try c.decodeIfPresent(Double.self, forKey: .fontSize) ?? defaults.fontSize
        isBold = try c.decodeIfPresent(Bool.self, forKey: .isBold) ?? defaults.isBold
        isItalic = try c.decodeIfPresent(Bool.self, forKey: .isItalic) ?? defaults.isItalic
        isUnderlined = try c.decodeIfPresent(Bool.self, forKey: .isUnderlined) ?? defaults.isUnderlined
        textColor = try c.decodeIfPresent(CodableColor.self, forKey: .textColor) ?? defaults.textColor
        liveTextColor = try c.decodeIfPresent(CodableColor.self, forKey: .liveTextColor) ?? defaults.liveTextColor
        backgroundColor = try c.decodeIfPresent(CodableColor.self, forKey: .backgroundColor) ?? defaults.backgroundColor
        margin = try c.decodeIfPresent(Double.self, forKey: .margin) ?? defaults.margin
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(fontFamily, forKey: .fontFamily)
        try c.encode(fontSize, forKey: .fontSize)
        try c.encode(isBold, forKey: .isBold)
        try c.encode(isItalic, forKey: .isItalic)
        try c.encode(isUnderlined, forKey: .isUnderlined)
        try c.encode(textColor, forKey: .textColor)
        try c.encode(liveTextColor, forKey: .liveTextColor)
        try c.encode(backgroundColor, forKey: .backgroundColor)
        try c.encode(margin, forKey: .margin)
    }
}

extension TextStyle: RawRepresentable {
    init?(rawValue: String) {
        guard let data = rawValue.data(using: .utf8),
              let style = try? JSONDecoder().decode(TextStyle.self, from: data)
        else { return nil }
        self = style
    }

    var rawValue: String {
        guard let data = try? JSONEncoder().encode(self) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }
}

/// An sRGB color that can be stored as JSON and bound to a SwiftUI ColorPicker.
struct CodableColor: Codable, Equatable {
    var red: Double
    var green: Double
    var blue: Double
    var alpha: Double

    init(_ nsColor: NSColor) {
        let c = nsColor.usingColorSpace(.sRGB) ?? .white
        red = c.redComponent
        green = c.greenComponent
        blue = c.blueComponent
        alpha = c.alphaComponent
    }

    var color: Color {
        get { Color(.sRGB, red: red, green: green, blue: blue, opacity: alpha) }
        set { self = CodableColor(NSColor(newValue)) }
    }
}
