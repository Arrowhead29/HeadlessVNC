import Foundation

/// What a session needs from a connection, whether it's VNC or Sunshine.
protocol RemoteClient: AnyObject {
    var framebuffer: Framebuffer { get }
    var isMac: Bool { get }
    var supportsFileTransfer: Bool { get }
    /// Stop for good; no more delegate calls.
    func cancel()
    /// Pointer position in framebuffer pixels, with VNC button bits (RFBClient.Button).
    func sendPointer(x: Int, y: Int, buttons: UInt8)
    func sendKey(_ keysym: UInt32, down: Bool)
    func sendClipboard(_ text: String)
    func stats() -> RFBClient.Stats
    func sendLatencyProbe()
}

extension RFBClient: RemoteClient {
    func cancel() {
        delegate = nil
        stop()
    }
}
