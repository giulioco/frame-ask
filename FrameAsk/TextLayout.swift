import Foundation

/// Wraps text to fit Frame's 640×400 display with its built-in variable-width font.
/// Glyph widths come from Brilliant Labs' Python SDK (frame_sdk/display.py).
enum TextLayout {
    static let displayWidth = 640
    static let linesPerPage = 6
    static let charSpacing = 4
    static let unknownWidth = 25

    private static let widths: [Character: Int] = {
        let table: [UInt32: Int] = [
            0x20: 13, 0x21: 5, 0x22: 13, 0x23: 19, 0x24: 17, 0x25: 34, 0x26: 20, 0x27: 5,
            0x28: 10, 0x29: 11, 0x2A: 21, 0x2B: 19, 0x2C: 8, 0x2D: 17, 0x2E: 6,
            0x30: 18, 0x31: 16, 0x32: 16, 0x33: 15, 0x34: 18, 0x35: 15, 0x36: 17, 0x37: 15,
            0x38: 18, 0x39: 17, 0x3A: 6, 0x3B: 8, 0x3C: 19, 0x3D: 19, 0x3E: 19, 0x3F: 14,
            0x40: 31, 0x41: 22, 0x42: 18, 0x43: 16, 0x44: 19, 0x45: 17, 0x46: 17, 0x47: 18,
            0x48: 19, 0x49: 12, 0x4A: 14, 0x4B: 19, 0x4C: 16, 0x4D: 23, 0x4E: 19, 0x4F: 20,
            0x50: 18, 0x51: 22, 0x52: 20, 0x53: 17, 0x54: 20, 0x55: 19, 0x56: 21, 0x57: 23,
            0x58: 21, 0x59: 23, 0x5A: 17, 0x5B: 9, 0x5C: 15, 0x5D: 10, 0x5E: 20, 0x5F: 25,
            0x60: 11, 0x61: 19, 0x62: 18, 0x63: 13, 0x64: 18, 0x65: 16, 0x66: 15, 0x67: 20,
            0x68: 18, 0x69: 5, 0x6A: 11, 0x6B: 18, 0x6C: 8, 0x6D: 28, 0x6E: 18, 0x6F: 18,
            0x70: 18, 0x71: 18, 0x72: 11, 0x73: 15, 0x74: 14, 0x75: 17, 0x76: 19, 0x77: 30,
            0x78: 20, 0x79: 20, 0x7A: 16, 0x7B: 12, 0x7C: 5, 0x7D: 12, 0x7E: 17,
        ]
        var result: [Character: Int] = [:]
        for (code, width) in table {
            if let scalar = Unicode.Scalar(code) { result[Character(scalar)] = width }
        }
        return result
    }()

    /// Replace typography the glasses' font can't draw and strip markdown.
    static func sanitize(_ text: String) -> String {
        let replacements: [String: String] = [
            "\u{2018}": "'", "\u{2019}": "'", "\u{201C}": "\"", "\u{201D}": "\"",
            "\u{2013}": "-", "\u{2014}": " - ", "\u{2026}": "...", "\u{00A0}": " ",
            "\u{2022}": "-", "\u{00D7}": "x", "\u{00B0}": " deg",
            "**": "", "__": "", "`": "", "#": "",
        ]
        var result = text
        for (from, to) in replacements { result = result.replacingOccurrences(of: from, with: to) }
        // Fold accents (é → e) and drop anything else the font lacks (emoji, CJK, ...).
        result = result.folding(options: [.diacriticInsensitive, .widthInsensitive], locale: nil)
        result = String(result.map { widths[$0] != nil || $0 == "/" ? $0 : " " })
        result = result.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        // A removed emoji can leave "plant ." behind.
        return result.replacingOccurrences(of: #" ([.,;:!?])"#, with: "$1", options: .regularExpression)
    }

    static func width(of text: String) -> Int {
        text.reduce(0) { $0 + (widths[$1] ?? unknownWidth) + charSpacing }
    }

    /// Greedy word wrap, then split into pages of `linesPerPage` lines.
    static func pages(for text: String) -> [[String]] {
        var lines: [String] = []
        var current = ""
        for word in sanitize(text).split(separator: " ").map(String.init) {
            var word = word
            // Break words wider than the display (rare: URLs, long numbers).
            while width(of: word) > displayWidth {
                var head = ""
                for char in word {
                    if width(of: head + String(char)) > displayWidth { break }
                    head.append(char)
                }
                if !current.isEmpty { lines.append(current); current = "" }
                lines.append(head)
                word = String(word.dropFirst(head.count))
            }
            let candidate = current.isEmpty ? word : current + " " + word
            if width(of: candidate) <= displayWidth {
                current = candidate
            } else {
                lines.append(current)
                current = word
            }
        }
        if !current.isEmpty { lines.append(current) }
        if lines.isEmpty { lines = ["(no answer)"] }
        return stride(from: 0, to: lines.count, by: linesPerPage).map {
            Array(lines[$0..<min($0 + linesPerPage, lines.count)])
        }
    }
}
