#if os(iOS)
import SwiftUI

extension EnvironmentValues {
    /// The built-in Tailscale settings section, supplied by the app root when
    /// the app embeds a Tailscale node; Settings shows it under Connection.
    @Entry public var embeddedTailnetSettings: AnyView? = nil
}
#endif
