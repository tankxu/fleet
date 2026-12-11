#if os(iOS)
/// The mobile app's primary destinations and transient search selection.
enum MobilePrimaryTab: Hashable {
    case workspaces
    case notifications
    /// Fleet's Chief chat on the connected Mac.
    case chief
    case search
}
#endif
