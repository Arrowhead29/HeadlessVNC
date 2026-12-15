import AppIntents
import Foundation
import Observation
import Security
import UIKit

enum InputMode: String, Codable, CaseIterable, Identifiable {
    case trackpad
    case touch

    var id: String { rawValue }
    var title: String { self == .trackpad ? "Trackpad" : "Touch" }
    var symbol: String { self == .trackpad ? "cursorarrow.motionlines" : "hand.point.up.left" }
}

/// How Headless connects to a computer.
enum ConnectionMethod: String, Codable, CaseIterable, Identifiable {
    /// A VNC server on the computer (TightVNC, or a Mac's Screen Sharing).
    case vnc
    /// Sunshine, the game-streaming server: smooth video and sound, like Moonlight.
    case sunshine

    var id: String { rawValue }
    var title: String { self == .vnc ? "VNC" : "Sunshine" }
}

/// Sunshine stream size.
enum StreamResolution: String, Codable, CaseIterable, Identifiable {
    case p720, p1080, p1440, p2160

    var id: String { rawValue }
    var size: (width: Int, height: Int) {
        switch self {
        case .p720: return (1280, 720)
        case .p1080: return (1920, 1080)
        case .p1440: return (2560, 1440)
        case .p2160: return (3840, 2160)
        }
    }
    var title: String {
        switch self {
        case .p720: return "720p"
        case .p1080: return "1080p"
        case .p1440: return "1440p"
        case .p2160: return "4K"
        }
    }
}

/// What Sunshine opens when you connect.
enum SunshineAppChoice: String, Codable, CaseIterable, Identifiable {
    case desktop
    case ask

    var id: String { rawValue }
    var title: String { self == .desktop ? "Desktop" : "Choose Each Time" }
}

/// Which video codec to ask Sunshine for.
enum VideoCodecChoice: String, Codable, CaseIterable, Identifiable {
    case auto, h264, hevc

    var id: String { rawValue }
    var title: String {
        switch self {
        case .auto: return "Automatic"
        case .h264: return "H.264"
        case .hevc: return "HEVC (H.265)"
        }
    }
}

/// A saved computer.
struct Host: Identifiable, Codable, Hashable {
    var id: UUID
    var name: String
    var address: String
    var port: Int
    var rememberPassword: Bool
    var quality: StreamQuality
    var inputMode: InputMode
    var commandSendsControl: Bool
    var lastConnected: Date?
    /// Optional internet address (router port-forward) used when the home address can't be reached.
    var awayAddress: String
    var awayPort: Int?
    /// The PC's network adapter address (AA:BB:CC:DD:EE:FF), for Wake on LAN.
    var macAddress: String
    /// A Mac's account name, for signing in to its built-in Screen Sharing.
    var username: String
    /// PC or Mac (learned on the first connection).
    var kind: ComputerKind
    /// The computer's tile color and icon, so computers are easy to tell apart. A new computer
    /// gets a color no other computer is using.
    var tileColor: TileColor?
    var tileSymbol: String?
    /// VNC or Sunshine.
    var connection: ConnectionMethod = .vnc
    /// Sunshine's port (47989 unless it was changed in Sunshine).
    var sunshinePort: Int = 47989
    var streamResolution: StreamResolution = .p1080
    var streamFPS: Int = 60
    /// Sunshine bitrate in kbps; nil picks one for the resolution and frame rate.
    var streamBitrate: Int?
    var videoCodec: VideoCodecChoice = .auto
    var sunshineOpens: SunshineAppChoice = .desktop
    /// Mouse and trackpad send raw movement (for games that capture the mouse).
    var gameMouse = false
    /// Keep the PC's own speakers playing too.
    var playAudioOnPC = false
    /// Let Sunshine change game settings to match the stream.
    var optimizeGameSettings = false
    /// Stream in HDR when the PC and this screen support it.
    var hdr = false
    /// Sunshine: the home's internet address, found automatically while connected at home
    /// (like Moonlight does), tried away from home when no away address is typed in.
    var sunshineExternalAddress: String?

    static let defaultSunshinePort = 47989

    var usesSunshine: Bool { connection == .sunshine }

    init(id: UUID = UUID(), name: String = "", address: String = "", port: Int = 5900,
         rememberPassword: Bool = true, quality: StreamQuality = .balanced,
         inputMode: InputMode = .trackpad, commandSendsControl: Bool = true, lastConnected: Date? = nil,
         awayAddress: String = "", awayPort: Int? = nil, macAddress: String = "",
         username: String = "", kind: ComputerKind = .pc) {
        self.id = id
        self.name = name
        self.address = address
        self.port = port
        self.rememberPassword = rememberPassword
        self.quality = quality
        self.inputMode = inputMode
        self.commandSendsControl = commandSendsControl
        self.lastConnected = lastConnected
        self.awayAddress = awayAddress
        self.awayPort = awayPort
        self.macAddress = macAddress
        self.username = username
        self.kind = kind
    }

    enum CodingKeys: String, CodingKey {
        case id, name, address, port, rememberPassword, quality, inputMode, commandSendsControl, lastConnected
        case awayAddress, awayPort, macAddress, username, kind, tileColor, tileSymbol
        case connection, sunshinePort, streamResolution, streamFPS
        case streamBitrate, videoCodec, sunshineOpens, gameMouse, playAudioOnPC, optimizeGameSettings, hdr
        case sunshineExternalAddress
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        address = try c.decodeIfPresent(String.self, forKey: .address) ?? ""
        port = try c.decodeIfPresent(Int.self, forKey: .port) ?? 5900
        rememberPassword = try c.decodeIfPresent(Bool.self, forKey: .rememberPassword) ?? true
        quality = (try? c.decodeIfPresent(StreamQuality.self, forKey: .quality)) ?? .balanced
        inputMode = (try? c.decodeIfPresent(InputMode.self, forKey: .inputMode)) ?? .trackpad
        commandSendsControl = try c.decodeIfPresent(Bool.self, forKey: .commandSendsControl) ?? true
        lastConnected = try c.decodeIfPresent(Date.self, forKey: .lastConnected)
        awayAddress = try c.decodeIfPresent(String.self, forKey: .awayAddress) ?? ""
        awayPort = try c.decodeIfPresent(Int.self, forKey: .awayPort)
        macAddress = try c.decodeIfPresent(String.self, forKey: .macAddress) ?? ""
        username = try c.decodeIfPresent(String.self, forKey: .username) ?? ""
        kind = (try? c.decodeIfPresent(ComputerKind.self, forKey: .kind)) ?? .pc
        tileColor = try? c.decodeIfPresent(TileColor.self, forKey: .tileColor)
        tileSymbol = try? c.decodeIfPresent(String.self, forKey: .tileSymbol)
        connection = (try? c.decodeIfPresent(ConnectionMethod.self, forKey: .connection)) ?? .vnc
        sunshinePort = (try? c.decodeIfPresent(Int.self, forKey: .sunshinePort)) ?? Self.defaultSunshinePort
        streamResolution = (try? c.decodeIfPresent(StreamResolution.self, forKey: .streamResolution)) ?? .p1080
        streamFPS = (try? c.decodeIfPresent(Int.self, forKey: .streamFPS)) ?? 60
        streamBitrate = try? c.decodeIfPresent(Int.self, forKey: .streamBitrate)
        videoCodec = (try? c.decodeIfPresent(VideoCodecChoice.self, forKey: .videoCodec)) ?? .auto
        sunshineOpens = (try? c.decodeIfPresent(SunshineAppChoice.self, forKey: .sunshineOpens)) ?? .desktop
        gameMouse = (try? c.decodeIfPresent(Bool.self, forKey: .gameMouse)) ?? false
        playAudioOnPC = (try? c.decodeIfPresent(Bool.self, forKey: .playAudioOnPC)) ?? false
        optimizeGameSettings = (try? c.decodeIfPresent(Bool.self, forKey: .optimizeGameSettings)) ?? false
        hdr = (try? c.decodeIfPresent(Bool.self, forKey: .hdr)) ?? false
        sunshineExternalAddress = try? c.decodeIfPresent(String.self, forKey: .sunshineExternalAddress)
    }

    var tile: TileColor { tileColor ?? .orange }
    var symbol: String { tileSymbol ?? TileSymbol.standard }

    var isMac: Bool { kind == .mac }

    /// The MAC address as 6 bytes, if one is set and valid.
    var wakeMAC: [UInt8]? { WakeOnLAN.parseMAC(macAddress) }
    var canWake: Bool { wakeMAC != nil }

    var hasAwayAddress: Bool { !awayAddress.trimmingCharacters(in: .whitespaces).isEmpty }
    var awayEndpointDescription: String { "\(awayAddress):\(awayPort ?? port)" }

    var displayName: String { name.isEmpty ? address : name }
    var endpointDescription: String {
        if usesSunshine { return sunshinePort == Self.defaultSunshinePort ? address : "\(address):\(sunshinePort)" }
        return port == 5900 ? address : "\(address):\(port)"
    }

    /// Accepts "host", "host:port", "host:N" (VNC display number, N < 100 → 5900 + N)
    /// and "[ipv6]:port".
    static func parseAddress(_ raw: String) -> (host: String, port: Int?) {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("["), let close = s.firstIndex(of: "]") {
            let host = String(s[s.index(after: s.startIndex)..<close])
            let rest = s[s.index(after: close)...]
            if rest.hasPrefix(":"), let n = Int(rest.dropFirst()) {
                return (host, n < 100 ? 5900 + n : n)
            }
            return (host, nil)
        }
        let parts = s.split(separator: ":", omittingEmptySubsequences: false)
        if parts.count == 2, let n = Int(parts[1]) {
            return (String(parts[0]), n < 100 ? 5900 + n : n)
        }
        return (s, nil)
    }
}

// MARK: - Store

@Observable
final class HostStore {
    private(set) var hosts: [Host] = []
    /// Bumped when thumbnails change so the grid reloads images.
    var thumbnailVersion = 0

    private let fileURL: URL

    init() {
        let dir = Self.directory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        fileURL = dir.appendingPathComponent("hosts.json")
        load()
        ThumbnailStore.removeAll()
        HeadlessShortcuts.updateAppShortcutParameters()
    }

    /// Application Support/Headless. Moves the folder over from the app's old name the first time.
    static var directory: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = support.appendingPathComponent("Headless", isDirectory: true)
        let old = support.appendingPathComponent("Ichabod", isDirectory: true)
        let fm = FileManager.default
        if !fm.fileExists(atPath: dir.path), fm.fileExists(atPath: old.path) {
            try? fm.moveItem(at: old, to: dir)
        }
        return dir
    }

    /// Saved computers, read straight from disk (for Siri and Shortcuts, which run without the UI).
    static func savedHosts() -> [Host] {
        let url = directory.appendingPathComponent("hosts.json")
        guard let data = try? Data(contentsOf: url) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([Host].self, from: data)) ?? []
    }

    private func load() {
        hosts = Self.savedHosts()
        // Computers from before colors existed: give each its own, in the order they were added.
        var changed = false
        for i in hosts.indices where hosts[i].tileColor == nil {
            hosts[i].tileColor = nextTileColor(excluding: hosts[i].id)
            changed = true
        }
        if changed { save() }
    }

    /// The first color no other computer uses (cycling once every color is taken).
    func nextTileColor(excluding id: UUID? = nil) -> TileColor {
        let used = hosts.filter { $0.id != id }.compactMap(\.tileColor)
        if let free = TileColor.allCases.first(where: { !used.contains($0) }) { return free }
        return TileColor.allCases[used.count % TileColor.allCases.count]
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(hosts) {
            try? data.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
        // Siri learns the computers' names for "Connect to <name>" and "Wake <name>".
        HeadlessShortcuts.updateAppShortcutParameters()
    }

    var sortedHosts: [Host] {
        hosts.sorted { a, b in
            switch (a.lastConnected, b.lastConnected) {
            case let (x?, y?): return x > y
            case (_?, nil): return true
            case (nil, _?): return false
            default: return a.displayName.localizedCaseInsensitiveCompare(b.displayName) == .orderedAscending
            }
        }
    }

    func host(id: UUID) -> Host? {
        hosts.first { $0.id == id }
    }

    func upsert(_ host: Host) {
        var host = host
        if host.tileColor == nil { host.tileColor = nextTileColor(excluding: host.id) }
        if let i = hosts.firstIndex(where: { $0.id == host.id }) {
            hosts[i] = host
        } else {
            hosts.append(host)
        }
        save()
    }

    func delete(_ host: Host) {
        hosts.removeAll { $0.id == host.id }
        Keychain.setPassword(nil, for: host.id)
        ThumbnailStore.delete(for: host.id)
        save()
    }

    func duplicate(_ host: Host) {
        var copy = host
        copy.id = UUID()
        copy.name = host.displayName + " copy"
        copy.lastConnected = nil
        copy.tileColor = nil
        if let pw = Keychain.password(for: host.id) {
            Keychain.setPassword(pw, for: copy.id)
        }
        upsert(copy)
    }

    /// After a successful connection: remember when, the Mac user name that worked, and whether
    /// it's a Mac.
    /// Sunshine: remember the home's internet address that was just looked up.
    func setExternalAddress(_ id: UUID, _ address: String) {
        guard let i = hosts.firstIndex(where: { $0.id == id }), hosts[i].sunshineExternalAddress != address else { return }
        hosts[i].sunshineExternalAddress = address
        save()
    }

    func markConnected(_ id: UUID, username: String? = nil, isMac: Bool? = nil) {
        guard let i = hosts.firstIndex(where: { $0.id == id }) else { return }
        hosts[i].lastConnected = Date()
        if let username, !username.isEmpty { hosts[i].username = username }
        if let isMac { hosts[i].kind = isMac ? .mac : .pc }
        save()
    }
}

// MARK: - Keychain

enum Keychain {
    private static let service = "app.ichabod.ios.vnc"

    static func password(for id: UUID) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: id.uuidString,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func setPassword(_ password: String?, for id: UUID) {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: id.uuidString,
        ]
        SecItemDelete(base as CFDictionary)
        guard let password, !password.isEmpty, let data = password.data(using: .utf8) else { return }
        var add = base
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }
}

// MARK: - Thumbnails

enum ThumbnailStore {
    private static var directory: URL {
        let dir = HostStore.directory.appendingPathComponent("Thumbnails", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static func url(for id: UUID) -> URL {
        directory.appendingPathComponent("\(id.uuidString).jpg")
    }

    static func save(_ image: CGImage, for id: UUID) {
        guard let data = UIImage(cgImage: image).jpegData(compressionQuality: 0.75) else { return }
        try? data.write(to: url(for: id), options: .atomic)
    }

    static func image(for id: UUID) -> UIImage? {
        UIImage(contentsOfFile: url(for: id).path)
    }

    static func delete(for id: UUID) {
        try? FileManager.default.removeItem(at: url(for: id))
    }

    /// Thumbnails are no longer shown; clear any saved by older builds.
    static func removeAll() {
        try? FileManager.default.removeItem(at: directory)
    }
}

enum ComputerKind: String, Codable {
    case pc, mac
}
