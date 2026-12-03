import Foundation
import Network
import Observation

struct DiscoveredHost: Identifiable, Hashable {
    var id: String { "\(address):\(port)" }
    var name: String
    var address: String
    var port: Int
    var detail: String
}

/// Finds VNC servers on the local network: a quick TCP sweep of the Wi-Fi subnet on port 5900
/// (Windows VNC servers don't usually advertise themselves), plus Bonjour `_rfb._tcp`.
@MainActor
@Observable
final class NetworkScanner {
    var results: [DiscoveredHost] = []
    var isScanning = false
    var progress: Double = 0
    var status = ""

    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var browser: NWBrowser?

    nonisolated private static let probeQueue = DispatchQueue(label: "headless.probe", attributes: .concurrent)

    func start() {
        stop()
        results = []
        startBonjour()

        guard let network = LocalNetwork.current() else {
            status = "Connect to Wi-Fi to scan your network."
            return
        }
        let addresses = network.hostAddresses()
        guard !addresses.isEmpty else {
            status = "Nothing to scan on this network."
            return
        }
        status = "Scanning \(network.summary) for VNC servers…"
        isScanning = true
        progress = 0
        task = Task { [weak self] in
            await self?.sweep(addresses, label: network.summary)
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        browser?.cancel()
        browser = nil
        isScanning = false
    }

    private func add(_ host: DiscoveredHost) {
        guard !results.contains(where: { $0.address == host.address && $0.port == host.port }) else { return }
        results.append(host)
        results.sort { $0.address.compare($1.address, options: .numeric) == .orderedAscending }
    }

    private func sweep(_ addresses: [String], label: String) async {
        let total = addresses.count
        var finished = 0
        await withTaskGroup(of: (String, String?).self) { group in
            var iterator = addresses.makeIterator()
            for _ in 0..<min(48, total) {
                if let ip = iterator.next() {
                    group.addTask { (ip, await NetworkScanner.probe(ip, port: 5900, timeout: 1.2)) }
                }
            }
            while let result = await group.next() {
                let (ip, banner) = result
                finished += 1
                progress = Double(finished) / Double(total)
                if let banner {
                    add(DiscoveredHost(name: ip, address: ip, port: 5900, detail: banner))
                    Task { [weak self] in
                        if let name = await NetworkScanner.reverseLookup(ip) {
                            self?.rename(address: ip, to: name)
                        }
                    }
                }
                if Task.isCancelled {
                    group.cancelAll()
                    break
                }
                if let next = iterator.next() {
                    group.addTask { (next, await NetworkScanner.probe(next, port: 5900, timeout: 1.2)) }
                }
            }
        }
        guard !Task.isCancelled else { return }
        isScanning = false
        status = results.isEmpty
            ? "No VNC servers found on \(label)."
            : "Found \(results.count) VNC server\(results.count == 1 ? "" : "s") on \(label)."
    }

    private func rename(address: String, to name: String) {
        guard let i = results.firstIndex(where: { $0.address == address }) else { return }
        results[i].name = name
    }

    // MARK: Bonjour

    private func startBonjour() {
        let b = NWBrowser(for: .bonjour(type: "_rfb._tcp", domain: nil), using: .tcp)
        b.browseResultsChangedHandler = { [weak self] results, _ in
            for result in results {
                guard case let .service(name, _, _, _) = result.endpoint else { continue }
                let endpoint = result.endpoint
                Task { @MainActor in
                    guard let resolved = await NetworkScanner.resolve(endpoint) else { return }
                    self?.add(DiscoveredHost(name: name, address: resolved.0, port: resolved.1, detail: "Bonjour"))
                }
            }
        }
        b.start(queue: .main)
        browser = b
    }

    // MARK: Probing (off the main actor)

    /// Connects, reads the 12-byte RFB banner, disconnects. Returns the banner if it's VNC.
    nonisolated static func probe(_ ip: String, port: UInt16, timeout: Double) async -> String? {
        await withCheckedContinuation { (continuation: CheckedContinuation<String?, Never>) in
            let connection = NWConnection(host: NWEndpoint.Host(ip), port: NWEndpoint.Port(rawValue: port) ?? 5900, using: .tcp)
            let once = ProbeOnce()
            let finish: @Sendable (String?) -> Void = { value in
                guard once.claim() else { return }
                connection.stateUpdateHandler = nil
                connection.cancel()
                continuation.resume(returning: value)
            }
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    connection.receive(minimumIncompleteLength: 12, maximumLength: 12) { data, _, _, _ in
                        if let data, let banner = String(data: data, encoding: .ascii), banner.hasPrefix("RFB ") {
                            finish("VNC " + banner.dropFirst(4).trimmingCharacters(in: .whitespacesAndNewlines))
                        } else {
                            finish(nil)
                        }
                    }
                case .failed, .waiting, .cancelled:
                    finish(nil)
                default:
                    break
                }
            }
            connection.start(queue: probeQueue)
            probeQueue.asyncAfter(deadline: .now() + timeout) { finish(nil) }
        }
    }

    nonisolated static func resolve(_ endpoint: NWEndpoint) async -> (String, Int)? {
        await withCheckedContinuation { (continuation: CheckedContinuation<(String, Int)?, Never>) in
            let params = NWParameters.tcp
            if let ip = params.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options {
                ip.version = .v4
            }
            let connection = NWConnection(to: endpoint, using: params)
            let once = ProbeOnce()
            let finish: @Sendable ((String, Int)?) -> Void = { value in
                guard once.claim() else { return }
                connection.stateUpdateHandler = nil
                connection.cancel()
                continuation.resume(returning: value)
            }
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if case let .hostPort(host, port)? = connection.currentPath?.remoteEndpoint {
                        let address: String
                        switch host {
                        case .ipv4(let a): address = "\(a)"
                        case .ipv6(let a): address = "\(a)"
                        case .name(let n, _): address = n
                        @unknown default: address = "\(host)"
                        }
                        finish((address.components(separatedBy: "%").first ?? address, Int(port.rawValue)))
                    } else {
                        finish(nil)
                    }
                case .failed, .cancelled:
                    finish(nil)
                default:
                    break
                }
            }
            connection.start(queue: probeQueue)
            probeQueue.asyncAfter(deadline: .now() + 4) { finish(nil) }
        }
    }

    /// Reverse DNS (routers like Google/Nest Wifi often know Windows PCs by name).
    nonisolated static func reverseLookup(_ ip: String) async -> String? {
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        guard inet_pton(AF_INET, ip, &addr.sin_addr) == 1 else { return nil }
        var hostBuffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        let bufferSize = socklen_t(hostBuffer.count)
        let rc = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                getnameinfo(sa, socklen_t(MemoryLayout<sockaddr_in>.size), &hostBuffer, bufferSize,
                            nil, 0, NI_NAMEREQD)
            }
        }
        guard rc == 0 else { return nil }
        let full = hostBuffer.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
        let trimmed = full.hasSuffix(".") ? String(full.dropLast()) : full
        guard !trimmed.isEmpty, trimmed != ip else { return nil }
        // "DESKTOP-ABC123.lan" → "DESKTOP-ABC123"
        return trimmed.split(separator: ".").first.map(String.init) ?? trimmed
    }
}

/// One-shot guard so a probe's continuation is resumed exactly once.
private final class ProbeOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false

    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if done { return false }
        done = true
        return true
    }
}

// MARK: - Local subnet

struct LocalNetwork {
    let address: UInt32   // host byte order
    let netmask: UInt32

    var summary: String {
        let mask = effectiveMask
        return "\(Self.string(address & mask))/\(mask.nonzeroBitCount)"
    }

    /// Scan at most a /24 around this device.
    private var effectiveMask: UInt32 {
        netmask < 0xFFFF_FF00 ? 0xFFFF_FF00 : netmask
    }

    func hostAddresses() -> [String] {
        let mask = effectiveMask
        let network = address & mask
        let broadcast = network | ~mask
        guard broadcast > network &+ 1 else { return [] }
        return ((network + 1)..<broadcast).filter { $0 != address }.map(Self.string)
    }

    static func string(_ v: UInt32) -> String {
        "\(v >> 24).\((v >> 16) & 0xFF).\((v >> 8) & 0xFF).\(v & 0xFF)"
    }

    /// The Wi-Fi (en0) IPv4 network, or another active Ethernet-style interface.
    static func current() -> LocalNetwork? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return nil }
        defer { freeifaddrs(list) }

        var candidates: [(name: String, network: LocalNetwork)] = []
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let entry = cursor {
            let ifa = entry.pointee
            defer { cursor = ifa.ifa_next }
            let flags = Int32(truncatingIfNeeded: ifa.ifa_flags)
            guard let addr = ifa.ifa_addr, let mask = ifa.ifa_netmask,
                  addr.pointee.sa_family == sa_family_t(AF_INET),
                  flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0 else { continue }
            let name = String(cString: ifa.ifa_name)
            let a = addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            let m = mask.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            candidates.append((name, LocalNetwork(address: a, netmask: m)))
        }
        return candidates.first(where: { $0.name == "en0" })?.network
            ?? candidates.first(where: { $0.name.hasPrefix("en") })?.network
    }
}
