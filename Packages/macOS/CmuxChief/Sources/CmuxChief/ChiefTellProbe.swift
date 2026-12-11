public import Foundation

/// The text checks `fleet chief tell` uses to tell whether a message it typed
/// into an agent's terminal was submitted.
///
/// The authoritative signal is the agent's own prompt-submit hook (Claude
/// Code's and Codex's `UserPromptSubmit`), which carries the prompt text. When
/// it does not arrive (the agent is busy and queued the message, or hooks are
/// off), the screen decides: a message still sitting in the input box was not
/// submitted.
public enum ChiefTellProbe {
    /// Whether a prompt an agent reported submitting is the message that was sent.
    public static func promptMatches(_ prompt: String, sent: String) -> Bool {
        let prompt = normalized(prompt)
        let sent = normalized(sent)
        guard !sent.isEmpty else { return false }
        if prompt == sent || prompt.contains(sent) { return true }
        // Agents may rewrite a long paste; its opening is still recognizable.
        let head = String(sent.prefix(60))
        return sent.count > 60 && prompt.hasPrefix(head)
    }

    /// Whether the agent's input box on `screen` (the last visible rows of its
    /// terminal) still holds `sent`: its last characters, or a collapsed
    /// "[Pasted text …]" placeholder, appear on or below the last prompt line.
    public static func inputStillHolds(_ sent: String, screen: String) -> Bool {
        let lines = screen.components(separatedBy: "\n")
        let promptIndex = lines.lastIndex { line in
            let trimmed = strippingFrame(line).trimmingCharacters(in: .whitespaces)
            return promptMarkers.contains { trimmed.hasPrefix($0) }
        }
        let region = (promptIndex.map { Array(lines[$0...]) } ?? Array(lines.suffix(6)))
            .map(strippingFrame)
            .joined(separator: " ")
        let haystack = normalized(region)
        if haystack.contains("[Pasted text") { return true }
        let needle = normalized(sent)
        guard !needle.isEmpty else { return false }
        return haystack.contains(String(needle.suffix(24)))
    }

    /// Characters that start an agent's input line: Claude Code (`>`, `❯`) and Codex (`›`).
    static let promptMarkers = [">", "❯", "›"]

    /// The line without the box-drawing frame TUIs draw around the input.
    static func strippingFrame(_ line: String) -> String {
        String(line.unicodeScalars.filter { !(0x2500...0x257F).contains($0.value) }.map(Character.init))
    }

    /// Whitespace runs collapsed to one space, trimmed.
    static func normalized(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
