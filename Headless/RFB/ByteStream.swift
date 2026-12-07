import Foundation
import Network

// MARK: - Errors

enum RFBError: LocalizedError, Equatable {
    case connectionClosed
    case connectionFailed(String)
    case timeout
    case notVNCServer
    case unsupportedVersion(String)
    case serverRefused(String)
    case noSupportedSecurity([UInt8])
    case passwordRequired
    /// A Mac: sign in with its user name and password.
    case accountRequired
    case authFailed(String)
    case protocolError(String)

    var errorDescription: String? {
        switch self {
        case .connectionClosed:
            return "The computer closed the connection."
        case .connectionFailed(let reason):
            return "Couldn't connect: \(reason)"
        case .timeout:
            return "The connection timed out. Check the address and that the VNC server is running."
        case .notVNCServer:
            return "That address answered, but it isn't a VNC server."
        case .unsupportedVersion(let v):
            return "Unsupported VNC protocol version (\(v.trimmingCharacters(in: .whitespacesAndNewlines)))."
        case .serverRefused(let reason):
            return reason.isEmpty ? "The server refused the connection." : reason
        case .noSupportedSecurity(let types):
            let list = types.map(String.init).joined(separator: ", ")
            return "The server only offers security types Headless doesn't support (\(list)). "
                + "Set the server to use plain VNC password authentication with encryption off or \"prefer off\"."
        case .passwordRequired:
            return "This computer requires a password."
        case .accountRequired:
            return "Sign in with this Mac\u{2019}s user name and password."
        case .authFailed(let reason):
            return reason.isEmpty ? "Authentication failed. Check the password." : reason
        case .protocolError(let detail):
            return "Protocol error: \(detail)"
        }
    }
}

// MARK: - Stream abstraction

/// A blocking byte source used by the protocol thread, plus a non-blocking sender.
protocol ByteStream: AnyObject {
    /// Blocks until exactly `count` bytes have been copied into `buffer`, or throws.
    func readFully(_ buffer: UnsafeMutableRawPointer, count: Int) throws
    /// Queues bytes for sending. Thread-safe and non-blocking.
    func send(_ bytes: [UInt8])
    /// Bytes received and sent so far (for connection stats).
    var traffic: (received: UInt64, sent: UInt64) { get }
    /// "Wi-Fi", "Cellular", "Ethernet"… and the address connected to.
    var linkDescription: String { get }
    /// Closes the stream; any blocked reader wakes and throws.
    func close()
}

/// Big-endian reader helpers on top of a ByteStream.
final class RFBReader {
    let stream: ByteStream
    private var scratch = [UInt8](repeating: 0, count: 4096)

    init(stream: ByteStream) {
        self.stream = stream
    }

    func u8() throws -> UInt8 {
        var v: UInt8 = 0
        try withUnsafeMutableBytes(of: &v) { try stream.readFully($0.baseAddress!, count: 1) }
        return v
    }

    func u16() throws -> UInt16 {
        var v: UInt16 = 0
        try withUnsafeMutableBytes(of: &v) { try stream.readFully($0.baseAddress!, count: 2) }
        return UInt16(bigEndian: v)
    }

    func u32() throws -> UInt32 {
        var v: UInt32 = 0
        try withUnsafeMutableBytes(of: &v) { try stream.readFully($0.baseAddress!, count: 4) }
        return UInt32(bigEndian: v)
    }

    func s32() throws -> Int32 {
        Int32(bitPattern: try u32())
    }

    /// One 32-bit pixel in our negotiated little-endian format.
    func pixel() throws -> UInt32 {
        var v: UInt32 = 0
        try withUnsafeMutableBytes(of: &v) { try stream.readFully($0.baseAddress!, count: 4) }
        return UInt32(littleEndian: v)
    }

    func bytes(_ count: Int) throws -> [UInt8] {
        guard count > 0 else { return [] }
        var out = [UInt8](repeating: 0, count: count)
        try out.withUnsafeMutableBytes { try stream.readFully($0.baseAddress!, count: count) }
        return out
    }

    func read(into pointer: UnsafeMutableRawPointer, count: Int) throws {
        guard count > 0 else { return }
        try stream.readFully(pointer, count: count)
    }

    func skip(_ count: Int) throws {
        var remaining = count
        while remaining > 0 {
            let n = min(remaining, scratch.count)
            try scratch.withUnsafeMutableBytes { try stream.readFully($0.baseAddress!, count: n) }
            remaining -= n
        }
    }

    /// Tight "compact length": 1–3 bytes, 7 bits each, little-endian groups.
    func compactLength() throws -> Int {
        var b = try u8()
        var length = Int(b & 0x7F)
        if b & 0x80 != 0 {
            b = try u8()
            length |= Int(b & 0x7F) << 7
            if b & 0x80 != 0 {
                b = try u8()
                length |= Int(b) << 14
            }
        }
        return length
    }
}

// MARK: - Network.framework implementation

/// TCP stream backed by NWConnection. Received data is buffered and handed to the
/// protocol thread through blocking reads, with simple back-pressure.
final class NWByteStream: ByteStream {
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "headless.network", qos: .userInteractive)
    private let cond = NSCondition()
    private var buffer = [UInt8]()
    private var readIndex = 0
    private var closed = false
    private var failure: Error?
    private var receiving = false
    private let highWater = 8 << 20
    private var received: UInt64 = 0
    private var sentBytes: UInt64 = 0
    let endpointDescription: String

    var traffic: (received: UInt64, sent: UInt64) {
        cond.lock()
        defer { cond.unlock() }
        return (received, sentBytes)
    }

    var linkDescription: String {
        guard let path = connection.currentPath else { return endpointDescription }
        let kind: String
        if path.usesInterfaceType(.wifi) { kind = "Wi-Fi" }
        else if path.usesInterfaceType(.cellular) { kind = "Cellular" }
        else if path.usesInterfaceType(.wiredEthernet) { kind = "Ethernet" }
        else { kind = "Network" }
        return "\(kind) \u{2022} \(endpointDescription)"
    }

    init(host: String, port: UInt16) {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 20
        tcp.connectionTimeout = 10
        let params = NWParameters(tls: nil, tcp: tcp)
        params.serviceClass = .interactiveVideo
        let nwPort = NWEndpoint.Port(rawValue: port) ?? 5900
        endpointDescription = "\(host):\(port)"
        connection = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: params)
    }

    /// Blocks the calling (protocol) thread until the connection is ready or fails.
    func open(timeout: TimeInterval) throws {
        let ready = DispatchSemaphore(value: 0)
        let startLock = NSLock()
        var signaled = false
        var startError: Error?
        var waitingError: NWError?

        func signal(_ error: Error?) {
            startLock.lock()
            defer { startLock.unlock() }
            guard !signaled else { return }
            signaled = true
            startError = error
            ready.signal()
        }

        let connection = self.connection
        connection.stateUpdateHandler = { [weak self, weak connection] state in
            switch state {
            case .ready:
                signal(nil)
                self?.scheduleReceive()
            case .waiting(let error):
                // A refusal is final. Anything else ("network is down" right after Wi-Fi turns
                // off, no route yet…) can clear up on its own, so keep waiting until the timeout.
                if case .posix(.ECONNREFUSED) = error {
                    signal(RFBError.connectionFailed(Self.describe(error, path: connection?.currentPath)))
                } else {
                    startLock.lock()
                    waitingError = error
                    startLock.unlock()
                }
            case .failed(let error):
                signal(RFBError.connectionFailed(Self.describe(error, path: connection?.currentPath)))
                self?.markClosed(error)
            case .cancelled:
                signal(RFBError.connectionClosed)
                self?.markClosed(nil)
            default:
                break
            }
        }
        connection.start(queue: queue)

        if ready.wait(timeout: .now() + timeout) == .timedOut {
            startLock.lock()
            signaled = true
            let waiting = waitingError
            startLock.unlock()
            let path = connection.currentPath
            connection.cancel()
            if let waiting {
                throw RFBError.connectionFailed(Self.describe(waiting, path: path))
            }
            throw RFBError.timeout
        }
        startLock.lock()
        let err = startError
        startLock.unlock()
        if let err {
            connection.cancel()
            throw err
        }
    }

    private static func describe(_ error: NWError, path: NWPath?) -> String {
        if let path, path.status != .satisfied {
            switch path.unsatisfiedReason {
            case .cellularDenied:
                return "Headless isn't allowed to use cellular data. Turn on Cellular Data for Headless in the Settings app."
            case .wifiDenied:
                return "Headless isn't allowed to use Wi-Fi. Turn on Wireless Data for Headless in the Settings app."
            case .localNetworkDenied:
                return "Headless doesn't have Local Network access. Turn it on for Headless in the Settings app."
            default:
                break
            }
        }
        switch error {
        case .posix(let code):
            switch code {
            case .ECONNREFUSED: return "connection refused. Is the VNC server running on that port?"
            case .EHOSTUNREACH, .ENETUNREACH: return "the computer is unreachable."
            case .ETIMEDOUT: return "the connection timed out."
            case .ENETDOWN: return "no internet connection is available to Headless."
            default: return error.localizedDescription
            }
        case .dns:
            return "couldn't find that host name."
        default:
            return error.localizedDescription
        }
    }

    /// Whether the phone is currently on Wi-Fi or wired networking (so a home/LAN address can work).
    static func isOnLocalNetwork(timeout: TimeInterval = 0.5) -> Bool {
        let monitor = NWPathMonitor()
        let lock = NSLock()
        var result: Bool?
        let done = DispatchSemaphore(value: 0)
        monitor.pathUpdateHandler = { path in
            lock.lock()
            defer { lock.unlock() }
            guard result == nil else { return }
            result = path.status == .satisfied && (path.usesInterfaceType(.wifi) || path.usesInterfaceType(.wiredEthernet))
            done.signal()
        }
        monitor.start(queue: DispatchQueue(label: "headless.path"))
        _ = done.wait(timeout: .now() + timeout)
        monitor.cancel()
        lock.lock()
        defer { lock.unlock() }
        return result ?? true
    }

    private func scheduleReceive() {
        cond.lock()
        if receiving || closed || (buffer.count - readIndex) >= highWater {
            cond.unlock()
            return
        }
        receiving = true
        cond.unlock()

        connection.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            self.cond.lock()
            self.receiving = false
            if let data, !data.isEmpty {
                self.received += UInt64(data.count)
                if self.readIndex > 0 && self.readIndex >= self.buffer.count / 2 {
                    self.buffer.removeFirst(self.readIndex)
                    self.readIndex = 0
                }
                self.buffer.append(contentsOf: data)
            }
            if let error {
                self.closed = true
                self.failure = error
            } else if isComplete {
                self.closed = true
            }
            let stillOpen = !self.closed
            self.cond.broadcast()
            self.cond.unlock()
            if stillOpen { self.scheduleReceive() }
        }
    }

    private func markClosed(_ error: Error?) {
        cond.lock()
        if !closed {
            closed = true
            failure = error
        }
        cond.broadcast()
        cond.unlock()
    }

    func readFully(_ dst: UnsafeMutableRawPointer, count: Int) throws {
        var copied = 0
        while copied < count {
            cond.lock()
            while buffer.count - readIndex == 0 && !closed && receiving {
                cond.wait()
            }
            let available = buffer.count - readIndex
            if available == 0 {
                if closed {
                    let f = failure
                    cond.unlock()
                    if let f { throw RFBError.connectionFailed(f.localizedDescription) }
                    throw RFBError.connectionClosed
                }
                // Receiving was paused (back-pressure) — restart it and wait again.
                cond.unlock()
                scheduleReceive()
                continue
            }
            let n = min(available, count - copied)
            let start = readIndex
            buffer.withUnsafeBytes { src in
                (dst + copied).copyMemory(from: src.baseAddress! + start, byteCount: n)
            }
            readIndex += n
            copied += n
            if readIndex == buffer.count {
                buffer.removeAll(keepingCapacity: true)
                readIndex = 0
            }
            let shouldResume = !receiving && !closed && (buffer.count - readIndex) < highWater
            cond.unlock()
            if shouldResume { scheduleReceive() }
        }
    }

    func send(_ bytes: [UInt8]) {
        cond.lock()
        sentBytes += UInt64(bytes.count)
        cond.unlock()
        connection.send(content: Data(bytes), completion: .contentProcessed { [weak self] error in
            if let error { self?.markClosed(error) }
        })
    }

    func close() {
        connection.cancel()
        markClosed(nil)
    }
}
