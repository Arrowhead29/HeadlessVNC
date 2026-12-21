import Foundation
import Observation

/// A movable part of the on-screen controller.
enum GamepadControl: String, Codable, CaseIterable, Identifiable {
    case leftStick, rightStick, dpad, face, l3, r3, lt, lb, rb, rt, view, guide, menu

    var id: String { rawValue }

    var title: String {
        switch self {
        case .leftStick: return "Left Stick"
        case .rightStick: return "Right Stick"
        case .dpad: return "D-Pad"
        case .face: return "A B X Y"
        case .l3: return "L3"
        case .r3: return "R3"
        case .lt: return "LT"
        case .lb: return "LB"
        case .rb: return "RB"
        case .rt: return "RT"
        case .view: return "View"
        case .guide: return "Guide"
        case .menu: return "Menu"
        }
    }
}

/// Where one control sits, how big it is, and whether it shows. A missing position means the
/// standard spot.
struct ControlPlacement: Codable, Equatable {
    /// Center, from 0 to 1 across the controller's area.
    var x: Double?
    var y: Double?
    var scale: Double = 1
    var hidden = false
}

/// A saved on-screen controller layout. Landscape and portrait are arranged separately.
struct GamepadLayout: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var opacity: Double = 1
    var landscape: [String: ControlPlacement] = [:]
    var portrait: [String: ControlPlacement] = [:]

    func placement(_ control: GamepadControl, portrait isPortrait: Bool) -> ControlPlacement {
        (isPortrait ? portrait : landscape)[control.rawValue] ?? ControlPlacement()
    }

    mutating func update(_ control: GamepadControl, portrait isPortrait: Bool, _ change: (inout ControlPlacement) -> Void) {
        var value = placement(control, portrait: isPortrait)
        change(&value)
        if isPortrait { portrait[control.rawValue] = value } else { landscape[control.rawValue] = value }
    }
}

/// The saved layouts and which one is in use, shared by every controller view, plus the editing
/// state while a layout is being arranged.
@Observable
final class GamepadLayoutStore {
    static let shared = GamepadLayoutStore()
    /// Posted whenever the layout or editing state changes; the controller views redraw.
    static let didChange = Notification.Name("GamepadLayoutStoreDidChange")

    private(set) var layouts: [GamepadLayout]
    private(set) var activeID: UUID
    private(set) var isEditing = false
    var selected: GamepadControl? {
        didSet { if selected != oldValue { notify() } }
    }
    /// Which orientation the controller is in now, so the editor changes the right arrangement.
    var editingPortrait = false

    private static let layoutsKey = "gamepadLayouts"
    private static let activeKey = "gamepadActiveLayout"

    var active: GamepadLayout {
        layouts.first { $0.id == activeID } ?? layouts[0]
    }

    private init() {
        let defaults = UserDefaults.standard
        var saved: [GamepadLayout] = []
        if let data = defaults.data(forKey: Self.layoutsKey),
           let decoded = try? JSONDecoder().decode([GamepadLayout].self, from: data) {
            saved = decoded
        }
        if saved.isEmpty { saved = [GamepadLayout(name: "Standard")] }
        layouts = saved
        let activeString = defaults.string(forKey: Self.activeKey)
        activeID = saved.first { $0.id.uuidString == activeString }?.id ?? saved[0].id
    }

    // MARK: Editing

    func beginEditing() {
        guard !isEditing else { return }
        isEditing = true
        selected = nil
        notify()
    }

    func endEditing() {
        guard isEditing else { return }
        isEditing = false
        selected = nil
        save()
        notify()
    }

    func placement(_ control: GamepadControl) -> ControlPlacement {
        active.placement(control, portrait: editingPortrait)
    }

    func move(_ control: GamepadControl, toX x: Double, y: Double) {
        modifyActive(saving: false) { layout in
            layout.update(control, portrait: editingPortrait) {
                $0.x = min(1, max(0, x))
                $0.y = min(1, max(0, y))
            }
        }
    }

    func setScale(_ scale: Double, for control: GamepadControl) {
        modifyActive { $0.update(control, portrait: editingPortrait) { $0.scale = min(1.8, max(0.6, scale)) } }
    }

    func setHidden(_ hidden: Bool, for control: GamepadControl) {
        modifyActive { $0.update(control, portrait: editingPortrait) { $0.hidden = hidden } }
    }

    func setOpacity(_ opacity: Double) {
        modifyActive { $0.opacity = min(1, max(0.2, opacity)) }
    }

    /// Back to the standard arrangement (this orientation only).
    func resetArrangement() {
        modifyActive { layout in
            if editingPortrait { layout.portrait = [:] } else { layout.landscape = [:] }
        }
        selected = nil
    }

    /// Saves the moves made by dragging.
    func commit() {
        save()
    }

    // MARK: Layouts

    func use(_ id: UUID) {
        guard layouts.contains(where: { $0.id == id }), id != activeID else { return }
        activeID = id
        selected = nil
        save()
        notify()
    }

    /// A copy of the layout in use, under a new name, which becomes the one in use.
    func duplicateActive(named name: String) {
        var copy = active
        copy.id = UUID()
        copy.name = Self.cleanName(name, fallback: "Layout \(layouts.count + 1)")
        layouts.append(copy)
        activeID = copy.id
        selected = nil
        save()
        notify()
    }

    func renameActive(_ name: String) {
        let clean = Self.cleanName(name, fallback: active.name)
        modifyActive { $0.name = clean }
    }

    func deleteActive() {
        guard layouts.count > 1, let index = layouts.firstIndex(where: { $0.id == activeID }) else { return }
        layouts.remove(at: index)
        activeID = layouts[max(0, index - 1)].id
        selected = nil
        save()
        notify()
    }

    // MARK: Internals

    private static func cleanName(_ name: String, fallback: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? fallback : String(trimmed.prefix(30))
    }

    private func modifyActive(saving: Bool = true, _ change: (inout GamepadLayout) -> Void) {
        guard let index = layouts.firstIndex(where: { $0.id == activeID }) else { return }
        change(&layouts[index])
        if saving { save() }
        notify()
    }

    private func save() {
        let defaults = UserDefaults.standard
        if let data = try? JSONEncoder().encode(layouts) { defaults.set(data, forKey: Self.layoutsKey) }
        defaults.set(activeID.uuidString, forKey: Self.activeKey)
    }

    private func notify() {
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }
}
