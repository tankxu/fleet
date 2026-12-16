import Testing

@testable import CmuxRemoteDesktop

@Suite("Remote desktop picture sizing")
struct RemoteDesktopSizingTests {
    @Test("a larger display scales down to fit, keeping its aspect")
    func scalesDown() {
        let size = RemoteDesktopCapturer.fitted(width: 5120, height: 2880, maxWidth: 2560, maxHeight: 1600)
        #expect(size.width == 2560)
        #expect(size.height == 1440)
    }

    @Test("a smaller display is never scaled up")
    func neverScalesUp() {
        let size = RemoteDesktopCapturer.fitted(width: 1280, height: 800, maxWidth: 2560, maxHeight: 1600)
        #expect(size.width == 1280)
        #expect(size.height == 800)
    }

    @Test("sizes are even, as H.264 needs")
    func evenSizes() {
        let size = RemoteDesktopCapturer.fitted(width: 1921, height: 1081, maxWidth: 1001, maxHeight: 1001)
        #expect(size.width % 2 == 0)
        #expect(size.height % 2 == 0)
        #expect(size.width <= 1001)
    }
}
