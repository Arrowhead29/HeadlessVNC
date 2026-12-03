import AppIntents
import Foundation

// MARK: - Computers as Shortcuts parameters

struct ComputerEntity: AppEntity, Identifiable {
    static var typeDisplayRepresentation = TypeDisplayRepresentation(name: "Computer")
    static var defaultQuery = ComputerQuery()

    var id: UUID
    var name: String

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)")
    }

    init(_ host: Host) {
        id = host.id
        name = host.displayName
    }
}

struct ComputerQuery: EntityQuery {
    func entities(for identifiers: [UUID]) async throws -> [ComputerEntity] {
        HostStore.savedHosts().filter { identifiers.contains($0.id) }.map(ComputerEntity.init)
    }

    func suggestedEntities() async throws -> [ComputerEntity] {
        HostStore.savedHosts().map(ComputerEntity.init)
    }
}

enum ComputerIntentError: Error, CustomLocalizedStringResourceConvertible {
    case notFound
    case noMACAddress(String)
    case sendFailed

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .notFound:
            return "That computer isn\u{2019}t in Headless anymore."
        case .noMACAddress(let name):
            return "Add \(name)\u{2019}s MAC address in Headless (edit the computer, then Wake on LAN) to wake it."
        case .sendFailed:
            return "Headless couldn\u{2019}t send the wake signal. Check that your iPhone is on a network."
        }
    }
}

// MARK: - Intents

struct ConnectToComputerIntent: AppIntent {
    static var title: LocalizedStringResource = "Connect to Computer"
    static var description = IntentDescription("Opens Headless and connects to a computer.")
    static var openAppWhenRun = true

    @Parameter(title: "Computer")
    var computer: ComputerEntity

    static var parameterSummary: some ParameterSummary {
        Summary("Connect to \(\.$computer)")
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        guard HostStore.savedHosts().contains(where: { $0.id == computer.id }) else {
            throw ComputerIntentError.notFound
        }
        AppRouter.shared.pendingConnect = computer.id
        return .result()
    }
}

struct WakeComputerIntent: AppIntent {
    static var title: LocalizedStringResource = "Wake Computer"
    static var description = IntentDescription("Sends a Wake on LAN signal to turn on a sleeping computer.")

    @Parameter(title: "Computer")
    var computer: ComputerEntity

    static var parameterSummary: some ParameterSummary {
        Summary("Wake \(\.$computer)")
    }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let host = HostStore.savedHosts().first(where: { $0.id == computer.id }) else {
            throw ComputerIntentError.notFound
        }
        guard host.canWake else { throw ComputerIntentError.noMACAddress(host.displayName) }
        guard await WakeOnLAN.wake(host) else { throw ComputerIntentError.sendFailed }
        return .result(dialog: "Sent a wake signal to \(host.displayName).")
    }
}

// MARK: - Siri phrases

struct HeadlessShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: ConnectToComputerIntent(),
            phrases: [
                "Connect to \(\.$computer) with \(.applicationName)",
                "Open \(\.$computer) in \(.applicationName)",
                "Connect to my computer with \(.applicationName)",
            ],
            shortTitle: "Connect",
            systemImageName: "desktopcomputer"
        )
        AppShortcut(
            intent: WakeComputerIntent(),
            phrases: [
                "Wake \(\.$computer) with \(.applicationName)",
                "Turn on \(\.$computer) with \(.applicationName)",
                "Wake my computer with \(.applicationName)",
            ],
            shortTitle: "Wake Computer",
            systemImageName: "power"
        )
    }

    static var shortcutTileColor: ShortcutTileColor = .orange
}
