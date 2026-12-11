public import CMUXMobileCore
import Darwin
public import Foundation
import Synchronization

/// Errors of a ``CmxFileDescriptorByteTransport``.
public enum CmxFileDescriptorByteTransportError: Error, Equatable, Sendable {
    case closed
    case readFailed(Int32)
    case writeFailed(Int32)
}

/// A ``CmxByteTransport`` over a connected stream socket, such as the
/// socketpair end `tailscale_dial` returns.
///
/// Reads and writes block on their own queues, so a receive waiting for data
/// never holds up a send. ``close()`` shuts the socket down first, which wakes
/// a blocked read with end of stream.
public final class CmxFileDescriptorByteTransport: CmxByteTransport {
    private let descriptor: Int32
    private let maximumReceiveLength: Int
    private let readQueue = DispatchQueue(label: "dev.cmux.mobile.tailnet.read")
    private let writeQueue = DispatchQueue(label: "dev.cmux.mobile.tailnet.write")
    private let isClosed = Mutex(false)

    /// Takes ownership of `descriptor`; ``close()`` closes it.
    public init(descriptor: Int32, maximumReceiveLength: Int = 64 * 1024) {
        self.descriptor = descriptor
        self.maximumReceiveLength = max(1, maximumReceiveLength)
        var on: Int32 = 1
        // A write after the peer closed must fail with EPIPE, not kill the app.
        setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
    }

    deinit {
        if !isClosed.withLock({ $0 }) { Darwin.close(descriptor) }
    }

    /// The socket is connected when it is handed over.
    public func connect() async throws {
        if isClosed.withLock({ $0 }) { throw CmxFileDescriptorByteTransportError.closed }
    }

    public func receive() async throws -> Data? {
        let descriptor = descriptor
        let length = maximumReceiveLength
        return try await withCheckedThrowingContinuation { continuation in
            readQueue.async {
                var buffer = [UInt8](repeating: 0, count: length)
                while true {
                    let count = Darwin.read(descriptor, &buffer, length)
                    if count > 0 {
                        continuation.resume(returning: Data(buffer[0..<count]))
                    } else if count == 0 {
                        continuation.resume(returning: nil)
                    } else if errno == EINTR {
                        continue
                    } else if self.isClosed.withLock({ $0 }) {
                        continuation.resume(returning: nil)
                    } else {
                        continuation.resume(throwing: CmxFileDescriptorByteTransportError.readFailed(errno))
                    }
                    return
                }
            }
        }
    }

    public func send(_ data: Data) async throws {
        let descriptor = descriptor
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            writeQueue.async {
                let failure: Int32? = data.withUnsafeBytes { bytes in
                    var offset = 0
                    while offset < bytes.count {
                        let written = Darwin.write(descriptor, bytes.baseAddress! + offset, bytes.count - offset)
                        if written >= 0 {
                            offset += written
                        } else if errno != EINTR {
                            return errno
                        }
                    }
                    return nil
                }
                if let failure {
                    continuation.resume(throwing: CmxFileDescriptorByteTransportError.writeFailed(failure))
                } else {
                    continuation.resume()
                }
            }
        }
    }

    public func close() async {
        let wasClosed = isClosed.withLock { closed in
            defer { closed = true }
            return closed
        }
        guard !wasClosed else { return }
        shutdown(descriptor, SHUT_RDWR)
        // Close after pending reads and writes return, so the number is not reused under them.
        let descriptor = descriptor
        readQueue.async { self.writeQueue.async { Darwin.close(descriptor) } }
    }
}
