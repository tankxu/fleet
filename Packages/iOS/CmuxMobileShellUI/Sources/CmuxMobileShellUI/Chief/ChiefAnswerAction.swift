#if os(iOS)
/// The approval-answer action handed to rows below the transcript's lazy
/// stack, so no row holds the model.
struct ChiefAnswerAction {
    let run: (_ entryID: String, _ choice: String) -> Void

    init(_ run: @escaping (_ entryID: String, _ choice: String) -> Void) {
        self.run = run
    }
}
#endif
