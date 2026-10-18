import CmuxPanes
import Foundation

/// Where "Run" (terminal context menu) opens the terminal that runs the
/// selected text, and how that text becomes shell input.
///
/// The new terminal goes beside the source in the workspace's long axis: a
/// landscape workspace (width ≥ height) splits to the right, a portrait one
/// splits down, so the new terminal gets the larger share of space.
struct RunSelectionSplitPlacement {
    /// The split direction for a workspace of the given size.
    func direction(workspaceWidth: Double, workspaceHeight: Double) -> SplitDirection {
        workspaceWidth >= workspaceHeight ? .right : .down
    }

    /// The shell input for a terminal selection, or `nil` when it is blank.
    ///
    /// Trailing whitespace and newlines are dropped and exactly one newline is
    /// appended, so a selection that ends at the line break runs once instead
    /// of also submitting an empty line. Interior newlines are kept: a
    /// multi-line selection runs line by line, as if pasted.
    func shellInput(forSelection selection: String) -> String? {
        var text = selection
        while let last = text.unicodeScalars.last,
              CharacterSet.whitespacesAndNewlines.contains(last) {
            text.unicodeScalars.removeLast()
        }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return text + "\n"
    }
}
