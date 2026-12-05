import Foundation

/// A Chief reply split into its visible body and its choice buttons.
///
/// Chief may end a reply with a fenced block whose info string is `choices`,
/// one option per line:
///
/// ````text
/// Where should I deploy?
/// ```choices
/// - Staging
/// - Production
/// ```
/// ````
///
/// The phone never shows the raw block: ``body`` is the text without it and
/// ``options`` are the button titles, with list markers (`- `, `* `, `1. `,
/// `1) `) removed. An unclosed block (a reply still streaming) is hidden too
/// but yields no options yet.
public struct ChiefMobileChoices: Sendable, Equatable {
    /// The reply text without the choices block.
    public let body: String
    /// The button titles, in order; empty when the reply offers none.
    public let options: [String]

    /// Parses `text`, using the last `choices` block.
    ///
    /// - Parameter text: A Chief reply or in-progress draft.
    public init(text: String) {
        var lines = text.components(separatedBy: "\n")
        guard let open = lines.lastIndex(where: { Self.isOpeningFence($0) }) else {
            body = text
            options = []
            return
        }
        let close = lines[(open + 1)...].firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "```" })
        let optionLines = lines[(open + 1)..<(close ?? lines.endIndex)]
        options = close == nil ? [] : optionLines.compactMap(Self.option(from:))
        lines.removeSubrange(open..<(close.map { $0 + 1 } ?? lines.endIndex))
        body = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func isOpeningFence(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("```") else { return false }
        return trimmed.dropFirst(3).trimmingCharacters(in: .whitespaces).lowercased() == "choices"
    }

    private static func option(from line: String) -> String? {
        var option = Substring(line.trimmingCharacters(in: .whitespaces))
        if option.hasPrefix("- ") || option.hasPrefix("* ") || option.hasPrefix("• ") {
            option = option.dropFirst(2)
        } else if let marker = option.firstIndex(where: { !$0.isNumber }),
                  marker != option.startIndex,
                  option[marker] == "." || option[marker] == ")" {
            option = option[option.index(after: marker)...]
        }
        let trimmed = option.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? nil : trimmed
    }
}
