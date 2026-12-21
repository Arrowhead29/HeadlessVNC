import SwiftUI

/// The controls for arranging the on-screen controller: pick a layout, resize or hide the
/// selected control, set how see-through the controller is, and finish.
struct GamepadEditPanel: View {
    var onDone: () -> Void
    @Binding var atBottom: Bool
    @State private var naming: Naming?
    @State private var name = ""
    @State private var confirmDelete = false
    private let store = GamepadLayoutStore.shared

    private enum Naming: Identifiable {
        case new, rename
        var id: Int { self == .new ? 0 : 1 }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                layoutMenu
                Spacer(minLength: 4)
                Button {
                    withAnimation(.snappy) { atBottom.toggle() }
                } label: {
                    Image(systemName: atBottom ? "arrow.up.to.line" : "arrow.down.to.line")
                        .font(.system(size: 14, weight: .semibold))
                        .frame(width: 32, height: 32)
                }
                .accessibilityLabel(atBottom ? "Move panel to the top" : "Move panel to the bottom")
                Button("Reset") { store.resetArrangement() }
                    .font(.subheadline.weight(.medium))
                Button("Done", action: onDone)
                    .font(.subheadline.weight(.bold))
                    .buttonStyle(.borderedProminent)
                    .tint(Palette.ember)
            }

            if let control = store.selected {
                let placement = store.placement(control)
                HStack(spacing: 10) {
                    Text(control.title)
                        .font(.footnote.weight(.semibold))
                        .frame(width: 78, alignment: .leading)
                    Image(systemName: "minus.magnifyingglass").font(.caption).foregroundStyle(.secondary)
                    Slider(value: Binding(get: { placement.scale }, set: { store.setScale($0, for: control) }),
                           in: 0.6...1.8)
                    Image(systemName: "plus.magnifyingglass").font(.caption).foregroundStyle(.secondary)
                    Button {
                        store.setHidden(!placement.hidden, for: control)
                    } label: {
                        Image(systemName: placement.hidden ? "eye.slash" : "eye")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(placement.hidden ? Palette.ember : .primary)
                            .frame(width: 32, height: 28)
                    }
                    .accessibilityLabel(placement.hidden ? "Show \(control.title)" : "Hide \(control.title)")
                }
            } else {
                Text("Drag a control to move it. Tap one to resize or hide it.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 10) {
                Text("Opacity")
                    .font(.footnote.weight(.semibold))
                    .frame(width: 78, alignment: .leading)
                Image(systemName: "circle.dotted").font(.caption).foregroundStyle(.secondary)
                Slider(value: Binding(get: { store.active.opacity }, set: { store.setOpacity($0) }), in: 0.2...1)
                Image(systemName: "circle.fill").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .frame(maxWidth: 460)
        .glassPanel(cornerRadius: 22)
        .alert(naming == .new ? "New Layout" : "Rename Layout", isPresented: Binding(
            get: { naming != nil }, set: { if !$0 { naming = nil } })) {
            TextField("Name", text: $name)
            Button(naming == .new ? "Create" : "Rename") {
                if naming == .new { store.duplicateActive(named: name) } else { store.renameActive(name) }
                naming = nil
            }
            Button("Cancel", role: .cancel) { naming = nil }
        } message: {
            Text(naming == .new ? "It starts as a copy of \u{201C}\(store.active.name)\u{201D}." : "")
        }
        .confirmationDialog("Delete \u{201C}\(store.active.name)\u{201D}?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete Layout", role: .destructive) { store.deleteActive() }
        }
    }

    private var layoutMenu: some View {
        Menu {
            ForEach(store.layouts) { layout in
                Button {
                    store.use(layout.id)
                } label: {
                    if layout.id == store.activeID {
                        Label(layout.name, systemImage: "checkmark")
                    } else {
                        Text(layout.name)
                    }
                }
            }
            Divider()
            Button("New Layout\u{2026}", systemImage: "plus") {
                name = ""
                naming = .new
            }
            Button("Rename\u{2026}", systemImage: "pencil") {
                name = store.active.name
                naming = .rename
            }
            if store.layouts.count > 1 {
                Button("Delete Layout\u{2026}", systemImage: "trash", role: .destructive) { confirmDelete = true }
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "gamecontroller")
                Text(store.active.name).lineLimit(1)
                Image(systemName: "chevron.up.chevron.down").font(.caption2)
            }
            .font(.subheadline.weight(.semibold))
        }
    }
}
