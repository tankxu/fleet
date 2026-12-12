public import Foundation
public import CMUXMobileCore
import Observation

/// How the phone should reach a paired Mac.
public enum MobileConnectionMethod: String, CaseIterable, Sendable {
    /// Dial the built-in encrypted peer-to-peer transport (direct paths with
    /// managed relays as fallback). The default unless the composition root
    /// disables it (Fleet does: it runs no relay or trust broker).
    case automatic
    /// Require the user's Tailscale network. Requires entering the Tailscale
    /// pairing code shown on the Mac once, which authorizes that exact peer;
    /// Iroh is never used as a fallback while this method is selected.
    case tailscale
}

/// Persists the user's connection-method choice.
///
/// The choice is exclusive: `automatic` uses the built-in encrypted transport,
/// while `tailscale` dials only an authorized Tailscale route. It never
/// manufactures Tailscale authorization by itself; a pairing code entry remains
/// the authorization event for each Mac.
///
/// The backing `UserDefaults` is injected so the store is testable without
/// touching `.standard`; the app constructs it at the composition root.
@MainActor
@Observable
public final class MobileConnectionMethodStore {
    /// The defaults key under which the connection method is stored.
    public static let methodKey = "dev.cmux.mobile.connectionMethod.v1"

    // UserDefaults is Apple-documented thread-safe; OK to hold nonisolated.
    private nonisolated(unsafe) let defaults: UserDefaults
    private let diagnosticLog: DiagnosticLog?
    /// Whether ``MobileConnectionMethod/automatic`` may be chosen. When `false`
    /// the UI hides the method choice entirely.
    public let allowsAutomatic: Bool
    @ObservationIgnored private var continuations:
        [UUID: AsyncStream<MobileConnectionMethod>.Continuation] = [:]

    /// The user's current connection-method choice.
    public var method: MobileConnectionMethod {
        didSet {
            if method == .automatic, !allowsAutomatic {
                method = .tailscale
                return
            }
            guard method != oldValue else { return }
            defaults.set(method.rawValue, forKey: Self.methodKey)
            diagnosticLog?.recordAppEvent(
                .connectionMethodPreferenceChanged,
                count: method == .automatic ? 0 : 1
            )
            for continuation in continuations.values {
                continuation.yield(method)
            }
        }
    }

    /// Create a store backed by the given defaults.
    /// - Parameters:
    ///   - defaults: Where the choice persists.
    ///   - diagnosticLog: Optional recorder for preference changes.
    ///   - allowsAutomatic: Whether ``MobileConnectionMethod/automatic`` may be
    ///     chosen. When `false` (Fleet, which has no Iroh relays or broker),
    ///     the method is pinned to Tailscale and a stored `automatic` is ignored.
    public init(defaults: UserDefaults, diagnosticLog: DiagnosticLog? = nil, allowsAutomatic: Bool = true) {
        self.defaults = defaults
        self.diagnosticLog = diagnosticLog
        self.allowsAutomatic = allowsAutomatic
        let stored = defaults.string(forKey: Self.methodKey).flatMap(MobileConnectionMethod.init(rawValue:))
        let initial = stored ?? .automatic
        self.method = (initial == .automatic && !allowsAutomatic) ? .tailscale : initial
    }

    /// Observes connection-method changes, beginning with the current method.
    ///
    /// Each subscriber owns an independent stream. Cancelling iteration removes
    /// that subscriber without affecting Settings or other connection owners.
    public func changes() -> AsyncStream<MobileConnectionMethod> {
        let id = UUID()
        let current = method
        return AsyncStream { continuation in
            continuations[id] = continuation
            continuation.yield(current)
            continuation.onTermination = { [weak self] _ in
                Task { @MainActor in
                    self?.continuations[id] = nil
                }
            }
        }
    }
}
