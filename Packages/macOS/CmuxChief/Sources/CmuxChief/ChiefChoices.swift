public import Foundation

/// Options Chief offers the user as buttons.
///
/// Chief ends a reply that asks the user to pick with a fenced block whose
/// info string is `choices`, one option per line:
///
///     Deploy to staging or production?
///     ```choices
///     Staging
///     Production
///     ```
///
/// The chat shows the text without the block and one button per option; a
/// click sends that option's text as the user's next message. List markers
/// ("- ", "* ", "1. ", "1) ") in front of an option are dropped.
public struct ChiefChoices: Equatable, Sendable {
    /// The reply without the choices block.
    public let body: String
    /// The options, in order, without duplicates. Empty when the reply offers none.
    public let options: [String]

    /// The most options shown as buttons.
    public static let maximumOptions = 8
    /// Options longer than this are not buttons; the block stays text.
    public static let maximumOptionLength = 120

    public init(body: String, options: [String]) {
        self.body = body
        self.options = options
    }

    /// Splits `text` into its body and options. Only the last `choices` block
    /// counts. An unterminated block (a reply still streaming) is hidden from
    /// the body but yields no options until it closes.
    public static func parse(_ text: String) -> ChiefChoices {
        let lines = text.components(separatedBy: "\n")
        guard let open = lines.lastIndex(where: isOpeningFence) else {
            return ChiefChoices(body: text, options: [])
        }
        let fence = fenceMarker(lines[open])
        let close = lines[(open + 1)...].firstIndex { line in
            line.trimmingCharacters(in: .whitespaces) == fence
        }
        let bodyLines = Array(lines[..<open]) + (close.map { Array(lines[($0 + 1)...]) } ?? [])
        let body = bodyLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard let close else { return ChiefChoices(body: body, options: []) }

        var seen: Set<String> = []
        var options: [String] = []
        for line in lines[(open + 1)..<close] {
            let option = strippingListMarker(line.trimmingCharacters(in: .whitespaces))
            guard !option.isEmpty else { continue }
            guard option.count <= maximumOptionLength else {
                // Not something a button can hold: show the reply as written.
                return ChiefChoices(body: text, options: [])
            }
            if seen.insert(option).inserted { options.append(option) }
        }
        return ChiefChoices(body: body, options: Array(options.prefix(maximumOptions)))
    }

    private static func isOpeningFence(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        let marker = fenceMarker(trimmed)
        guard marker.count >= 3 else { return false }
        let info = trimmed.dropFirst(marker.count).trimmingCharacters(in: .whitespaces).lowercased()
        return info == "choices"
    }

    /// The run of backticks or tildes a fence starts with.
    private static func fenceMarker(_ line: String) -> String {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard let first = trimmed.first, first == "`" || first == "~" else { return "" }
        return String(trimmed.prefix { $0 == first })
    }

    private static func strippingListMarker(_ line: String) -> String {
        for bullet in ["- ", "* ", "• "] where line.hasPrefix(bullet) {
            return String(line.dropFirst(bullet.count)).trimmingCharacters(in: .whitespaces)
        }
        let digits = line.prefix { $0.isASCII && $0.isNumber }
        if !digits.isEmpty, digits.count <= 2 {
            let rest = line.dropFirst(digits.count)
            if rest.hasPrefix(". ") || rest.hasPrefix(") ") {
                return String(rest.dropFirst(2)).trimmingCharacters(in: .whitespaces)
            }
        }
        return line
    }
}
