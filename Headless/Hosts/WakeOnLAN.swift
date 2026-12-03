import Darwin
import Foundation

/// Wake on LAN: a "magic packet" (6 × 0xFF, then the PC's MAC address 16 times) sent over UDP.
/// The PC's network adapter watches for it while the PC sleeps and powers the PC on.
enum WakeOnLAN {
    /// Accepts AA:BB:CC:DD:EE:FF, AA-BB-CC-DD-EE-FF, AABB.CCDD.EEFF or AABBCCDDEEFF.
    static func parseMAC(_ raw: String) -> [UInt8]? {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty,
              trimmed.unicodeScalars.allSatisfy({ CharacterSet(charactersIn: "0123456789abcdefABCDEF:-. ").contains($0) })
        else { return nil }
        let hex = Array(trimmed.filter { $0.isHexDigit })
        guard hex.count == 12 else { return nil }
        var bytes: [UInt8] = []
        for i in stride(from: 0, to: 12, by: 2) {
            guard let b = UInt8(String(hex[i...i + 1]), radix: 16) else { return nil }
            bytes.append(b)
        }
        // All zeros or broadcast isn't a real adapter.
        guard bytes != [0, 0, 0, 0, 0, 0], bytes != [0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF] else { return nil }
        return bytes
    }

    static func format(_ mac: [UInt8]) -> String {
        mac.map { String(format: "%02X", $0) }.joined(separator: ":")
    }

    static func packet(for mac: [UInt8]) -> [UInt8] {
        [UInt8](repeating: 0xFF, count: 6) + (0..<16).flatMap { _ in mac }
    }

    /// Sends the magic packet every way that might reach the PC, a few times over.
    /// Returns false if the host has no valid MAC address or nothing could be sent.
    @discardableResult
    static func wake(_ host: Host) async -> Bool {
        guard let mac = host.wakeMAC else { return false }
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                var sent = false
                for attempt in 0..<3 {
                    if attempt > 0 { usleep(250_000) }
                    if send(mac: mac, host: host) { sent = true }
                }
                continuation.resume(returning: sent)
            }
        }
    }

    // MARK: Sending

    private static func send(mac: [UInt8], host: Host) -> Bool {
        let payload = packet(for: mac)
        var targets: [(String, UInt16)] = [("255.255.255.255", 9)]
        if let subnet = wifiBroadcastAddress() { targets.append((subnet, 9)) }
        // Straight to the PC. Works while the network still knows the PC's adapter, which most
        // adapters keep answering for while asleep.
        let home = host.address.trimmingCharacters(in: .whitespaces)
        if !home.isEmpty {
            targets.append((home, 9))
            targets.append((home, 7))
        }
        // Over the internet, if the router forwards UDP port 9 to the PC.
        if host.hasAwayAddress {
            targets.append((host.awayAddress.trimmingCharacters(in: .whitespaces), 9))
        }

        var sent = 0
        for (name, port) in targets {
            for address in resolve(name, port: port) where sendDatagram(payload, to: address) {
                sent += 1
            }
        }
        return sent > 0
    }

    private static func resolve(_ name: String, port: UInt16) -> [Data] {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_DGRAM
        hints.ai_flags = AI_NUMERICSERV
        var result: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(name, String(port), &hints, &result) == 0, let first = result else { return [] }
        defer { freeaddrinfo(first) }
        var addresses: [Data] = []
        var cursor: UnsafeMutablePointer<addrinfo>? = first
        while let info = cursor {
            if let addr = info.pointee.ai_addr {
                addresses.append(Data(bytes: addr, count: Int(info.pointee.ai_addrlen)))
            }
            cursor = info.pointee.ai_next
        }
        return addresses
    }

    private static func sendDatagram(_ payload: [UInt8], to address: Data) -> Bool {
        address.withUnsafeBytes { raw -> Bool in
            guard let sa = raw.baseAddress?.assumingMemoryBound(to: sockaddr.self) else { return false }
            let fd = socket(Int32(sa.pointee.sa_family), SOCK_DGRAM, IPPROTO_UDP)
            guard fd >= 0 else { return false }
            defer { close(fd) }
            var on: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &on, socklen_t(MemoryLayout<Int32>.size))
            let n = payload.withUnsafeBytes { p in
                sendto(fd, p.baseAddress, p.count, 0, sa, socklen_t(address.count))
            }
            return n == payload.count
        }
    }

    /// The Wi-Fi network's broadcast address, like 192.168.1.255.
    private static func wifiBroadcastAddress() -> String? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return nil }
        defer { freeifaddrs(first) }
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let entry = cursor {
            defer { cursor = entry.pointee.ifa_next }
            guard String(cString: entry.pointee.ifa_name) == "en0",
                  let addr = entry.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET),
                  let mask = entry.pointee.ifa_netmask else { continue }
            let ip = addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr.s_addr }
            let netmask = mask.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr.s_addr }
            var broadcast = in_addr(s_addr: ip | ~netmask)
            var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            guard inet_ntop(AF_INET, &broadcast, &buffer, socklen_t(INET_ADDRSTRLEN)) != nil else { return nil }
            return String(cString: buffer)
        }
        return nil
    }
}
