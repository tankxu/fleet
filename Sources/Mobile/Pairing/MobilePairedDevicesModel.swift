import Foundation
import Observation

/// Observable list of devices paired with this Mac, for the pairing window.
///
/// Projects ``MobileHostDevicePairingService/deviceUpdates()`` into main-actor
/// state and routes revocation through the host service so live connections
/// close too.
@MainActor
@Observable
final class MobilePairedDevicesModel {
    private(set) var devices: [MobileHostPairedDevice] = []
    @ObservationIgnored private var observation: Task<Void, Never>?

    /// Starts following the paired-device list; idempotent.
    func start() {
        guard observation == nil else { return }
        observation = Task { [weak self] in
            let updates = await MobileHostDevicePairingService.shared.deviceUpdates()
            for await devices in updates {
                guard let self else { return }
                self.devices = devices
            }
        }
    }

    /// Stops following the list. Call when the window closes.
    func stop() {
        observation?.cancel()
        observation = nil
    }

    /// Unpairs `device` and disconnects it.
    func revoke(_ device: MobileHostPairedDevice) {
        Task {
            await MobileHostService.shared.revokePairedDevice(pairingID: device.pairingID)
        }
    }
}
