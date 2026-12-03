import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Model

/// Shared state for the PC file browser: the active transfer, errors, and the share sheet.
@MainActor
@Observable
final class FileBrowserModel {
    struct Transfer: Equatable {
        var title: String
        var detail: String
        var progress: Double
        var isUpload: Bool
    }

    struct ShareItem: Identifiable {
        let id = UUID()
        let url: URL
    }

    let service: FileTransferService?
    var transfer: Transfer?
    var errorMessage: String?
    var shareItem: ShareItem?
    var showHidden = false
    /// Bumped after uploads so open folders reload.
    var refreshToken = 0
    @ObservationIgnored private var task: Task<Void, Never>?

    init(service: FileTransferService?) {
        self.service = service
    }

    var isAvailable: Bool { service?.isAvailable ?? false }
    var isBusy: Bool { transfer != nil }

    func cancelTransfer() {
        task?.cancel()
    }

    func download(_ file: RemoteFile, in folder: String) {
        guard let service, transfer == nil else { return }
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("Downloads", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let destination = dir.appendingPathComponent(file.name)
        transfer = Transfer(title: file.name, detail: "Downloading from PC", progress: 0, isUpload: false)
        task = Task { [weak self] in
            do {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                try await service.download(RemotePath.join(folder, file.name), size: file.size, to: destination) { p in
                    Task { @MainActor in self?.transfer?.progress = p }
                }
                self?.transfer = nil
                Haptics.success()
                self?.shareItem = ShareItem(url: destination)
            } catch {
                self?.transfer = nil
                try? FileManager.default.removeItem(at: dir)
                if !(error is CancellationError) { self?.errorMessage = error.localizedDescription }
            }
        }
    }

    /// Uploads local files into `folder`, one after another. Names already in the folder get a
    /// number added ("Photo 2.jpg") rather than replacing what's there.
    func upload(_ urls: [URL], securityScoped: Bool, to folder: String, existing: Set<String>,
                cleanup: Bool = false) {
        guard let service, transfer == nil, !urls.isEmpty else { return }
        var taken = Set(existing.map { $0.lowercased() })
        let jobs: [(URL, String)] = urls.map { url in
            let name = Self.uniqueName(url.lastPathComponent, taken: taken)
            taken.insert(name.lowercased())
            return (url, name)
        }
        transfer = Transfer(title: jobs[0].1, detail: "Uploading to PC", progress: 0, isUpload: true)
        task = Task { [weak self] in
            var failure: Error?
            for (index, job) in jobs.enumerated() {
                if Task.isCancelled { break }
                let (url, name) = job
                self?.transfer = Transfer(
                    title: name,
                    detail: jobs.count > 1 ? "Uploading \(index + 1) of \(jobs.count)" : "Uploading to PC",
                    progress: 0,
                    isUpload: true
                )
                let scoped = securityScoped && url.startAccessingSecurityScopedResource()
                do {
                    try await service.upload(url, to: folder, as: name) { p in
                        Task { @MainActor in self?.transfer?.progress = p }
                    }
                } catch {
                    if !(error is CancellationError) { failure = error }
                    if scoped { url.stopAccessingSecurityScopedResource() }
                    break
                }
                if scoped { url.stopAccessingSecurityScopedResource() }
            }
            if cleanup {
                for url in urls { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
            }
            self?.transfer = nil
            self?.refreshToken += 1
            if let failure {
                self?.errorMessage = failure.localizedDescription
            } else if !Task.isCancelled {
                Haptics.success()
            }
        }
    }

    static func uniqueName(_ name: String, taken: Set<String>) -> String {
        guard taken.contains(name.lowercased()) else { return name }
        let ext = (name as NSString).pathExtension
        let base = (name as NSString).deletingPathExtension
        var n = 2
        while true {
            let candidate = ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)"
            if !taken.contains(candidate.lowercased()) { return candidate }
            n += 1
        }
    }

    /// Windows clutter most people never want to see.
    func isVisible(_ file: RemoteFile) -> Bool {
        if showHidden { return true }
        let lower = file.name.lowercased()
        if lower.hasPrefix("$") || lower.hasPrefix(".") || lower.hasPrefix("~$") { return false }
        let system: Set<String> = [
            "desktop.ini", "thumbs.db", "ntuser.dat", "pagefile.sys", "hiberfil.sys", "swapfile.sys",
            "dumpstack.log", "dumpstack.log.tmp", "system volume information", "recovery", "config.msi",
            "documents and settings", "msocache", "perflogs",
        ]
        if system.contains(lower) { return false }
        if lower.hasPrefix("ntuser.") { return false }
        return true
    }
}

// MARK: - Browser

struct FileBrowserView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var browser: FileBrowserModel
    let computerName: String

    init(service: FileTransferService?, computerName: String) {
        _browser = State(initialValue: FileBrowserModel(service: service))
        self.computerName = computerName
    }

    var body: some View {
        NavigationStack {
            Group {
                if browser.isAvailable {
                    RemoteFolderView(path: RemotePath.root, title: computerName, browser: browser)
                } else {
                    ContentUnavailableView {
                        Label("File Transfer Is Off", systemImage: "folder.badge.minus")
                    } description: {
                        VStack(spacing: 12) {
                            Text("On the PC, open TightVNC Server's settings and turn on \u{201C}Enable file transfers\u{201D} on the Server tab. Then reconnect.")
                            Text(browser.service?.diagnostics ?? "")
                                .font(.caption2.monospaced())
                                .foregroundStyle(.tertiary)
                                .textSelection(.enabled)
                        }
                    }
                    .navigationTitle("Files")
                    .navigationBarTitleDisplayMode(.inline)
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .navigationDestination(for: String.self) { path in
                RemoteFolderView(path: path, title: RemotePath.name(of: path), browser: browser)
            }
        }
        .safeAreaInset(edge: .bottom) {
            if let transfer = browser.transfer {
                TransferBar(transfer: transfer) { browser.cancelTransfer() }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.snappy, value: browser.transfer)
        .alert("Couldn\u{2019}t Finish", isPresented: Binding(
            get: { browser.errorMessage != nil },
            set: { if !$0 { browser.errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) { browser.errorMessage = nil }
        } message: {
            Text(browser.errorMessage ?? "")
        }
        .sheet(item: $browser.shareItem) { item in
            ShareSheet(url: item.url)
                .ignoresSafeArea()
                .presentationDetents([.medium, .large])
        }
        .interactiveDismissDisabled(browser.isBusy)
    }
}

// MARK: - Folder

struct RemoteFolderView: View {
    let path: String
    let title: String
    @Bindable var browser: FileBrowserModel

    @State private var files: [RemoteFile] = []
    @State private var loading = true
    @State private var loadError: String?
    @State private var renaming: RemoteFile?
    @State private var renameText = ""
    @State private var deleting: RemoteFile?
    @State private var creatingFolder = false
    @State private var newFolderName = ""
    @State private var showImporter = false
    @State private var showPhotoPicker = false
    @State private var photoSelection: [PhotosPickerItem] = []

    private var isRoot: Bool { path == RemotePath.root }

    private var visibleFiles: [RemoteFile] {
        files.filter { browser.isVisible($0) }
            .sorted { a, b in
                if a.isFolder != b.isFolder { return a.isFolder }
                return a.name.localizedStandardCompare(b.name) == .orderedAscending
            }
    }

    var body: some View {
        List {
            if let loadError {
                ContentUnavailableView {
                    Label("Can\u{2019}t Open This Folder", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(loadError)
                } actions: {
                    Button("Try Again") { Task { await load() } }
                }
                .listRowBackground(Color.clear)
            } else if !loading, visibleFiles.isEmpty {
                ContentUnavailableView("Empty Folder", systemImage: "folder",
                                       description: Text(isRoot ? "No drives were reported." : "There\u{2019}s nothing in here yet."))
                    .listRowBackground(Color.clear)
            } else {
                ForEach(visibleFiles) { file in
                    row(for: file)
                }
            }
        }
        .listStyle(.insetGrouped)
        .overlay {
            if loading, files.isEmpty, loadError == nil {
                ProgressView()
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(isRoot ? .large : .inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Section {
                        Button("Upload from Files", systemImage: "doc.badge.plus") { showImporter = true }
                        Button("Upload Photos or Videos", systemImage: "photo.badge.plus") { showPhotoPicker = true }
                    }
                    Section {
                        Button("New Folder", systemImage: "folder.badge.plus") {
                            newFolderName = ""
                            creatingFolder = true
                        }
                    }
                    Section {
                        Toggle("Show Hidden Files", systemImage: "eye", isOn: $browser.showHidden)
                    }
                } label: {
                    Image(systemName: "plus")
                }
                .disabled(isRoot || browser.isBusy)
                .accessibilityLabel("Add")
            }
        }
        .task(id: browser.refreshToken) { await load() }
        .refreshable { await load() }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result {
                browser.upload(urls, securityScoped: true, to: path, existing: Set(files.map(\.name)))
            }
        }
        .photosPicker(isPresented: $showPhotoPicker, selection: $photoSelection, maxSelectionCount: 20,
                      matching: .any(of: [.images, .videos]), preferredItemEncoding: .compatible)
        .onChange(of: photoSelection) { _, items in
            guard !items.isEmpty else { return }
            photoSelection = []
            Task { await uploadPhotos(items) }
        }
        .alert("New Folder", isPresented: $creatingFolder) {
            TextField("Name", text: $newFolderName)
            Button("Cancel", role: .cancel) {}
            Button("Create") { createFolder() }
        }
        .alert("Rename", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $renameText)
            Button("Cancel", role: .cancel) { renaming = nil }
            Button("Rename") { rename() }
        }
        .confirmationDialog(
            "Delete \u{201C}\(deleting?.name ?? "")\u{201D}?",
            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) { delete() }
        } message: {
            Text(deleting?.isFolder == true
                 ? "The folder and everything in it are deleted from the PC. This can\u{2019}t be undone."
                 : "The file is deleted from the PC. This can\u{2019}t be undone.")
        }
    }

    @ViewBuilder
    private func row(for file: RemoteFile) -> some View {
        if file.isFolder {
            NavigationLink(value: RemotePath.join(path, file.name)) {
                RemoteFileRow(file: file)
            }
            .contextMenu { if !file.isDrive { actions(for: file) } }
            .swipeActions { if !file.isDrive { swipe(for: file) } }
        } else {
            Button {
                browser.download(file, in: path)
            } label: {
                RemoteFileRow(file: file)
            }
            .tint(.primary)
            .disabled(browser.isBusy)
            .contextMenu {
                Button("Download", systemImage: "arrow.down.circle") { browser.download(file, in: path) }
                actions(for: file)
            }
            .swipeActions { swipe(for: file) }
        }
    }

    @ViewBuilder
    private func actions(for file: RemoteFile) -> some View {
        Button("Rename", systemImage: "pencil") {
            renameText = file.name
            renaming = file
        }
        Button("Delete", systemImage: "trash", role: .destructive) { deleting = file }
    }

    @ViewBuilder
    private func swipe(for file: RemoteFile) -> some View {
        Button(role: .destructive) { deleting = file } label: { Label("Delete", systemImage: "trash") }
        Button {
            renameText = file.name
            renaming = file
        } label: {
            Label("Rename", systemImage: "pencil")
        }
        .tint(.orange)
    }

    // MARK: Actions

    private func load() async {
        guard let service = browser.service else { return }
        loading = true
        do {
            files = try await service.list(path)
            loadError = nil
        } catch is CancellationError {
        } catch {
            loadError = error.localizedDescription
        }
        loading = false
    }

    private func perform(_ work: @escaping (FileTransferService) async throws -> Void) {
        guard let service = browser.service else { return }
        Task {
            do {
                try await work(service)
                Haptics.tap()
            } catch {
                browser.errorMessage = error.localizedDescription
            }
            await load()
        }
    }

    private func createFolder() {
        let name = newFolderName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        let folder = path
        perform { try await $0.createFolder(named: name, in: folder) }
    }

    private func rename() {
        guard let file = renaming else { return }
        renaming = nil
        let name = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != file.name else { return }
        let folder = path
        perform { try await $0.rename(file, in: folder, to: name) }
    }

    private func delete() {
        guard let file = deleting else { return }
        deleting = nil
        let folder = path
        perform { try await $0.delete(file, in: folder) }
    }

    private func uploadPhotos(_ items: [PhotosPickerItem]) async {
        var urls: [URL] = []
        for item in items {
            if let picked = try? await item.loadTransferable(type: PickedFile.self) {
                urls.append(picked.url)
            }
        }
        guard !urls.isEmpty else {
            browser.errorMessage = "Those photos couldn\u{2019}t be loaded from your library."
            return
        }
        browser.upload(urls, securityScoped: false, to: path, existing: Set(files.map(\.name)), cleanup: true)
    }
}

// MARK: - Row

struct RemoteFileRow: View {
    let file: RemoteFile

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 22))
                .foregroundStyle(color)
                .symbolRenderingMode(.hierarchical)
                .frame(width: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(file.isDrive ? "Local Disk (\(file.name))" : file.name)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
    }

    private var detail: String? {
        if file.isDrive { return nil }
        var parts: [String] = []
        if !file.isFolder {
            parts.append(ByteCountFormatter.string(fromByteCount: Int64(clamping: file.size), countStyle: .file))
        }
        if let date = file.modified {
            parts.append(date.formatted(date: .abbreviated, time: .shortened))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " \u{2022} ")
    }

    private var ext: String { (file.name as NSString).pathExtension.lowercased() }

    private var symbol: String {
        if file.isDrive { return "internaldrive.fill" }
        if file.isFolder { return "folder.fill" }
        switch ext {
        case "jpg", "jpeg", "png", "heic", "gif", "bmp", "webp", "tif", "tiff": return "photo.fill"
        case "mp4", "mov", "mkv", "avi", "wmv", "webm", "m4v": return "film.fill"
        case "mp3", "wav", "flac", "m4a", "aac", "ogg": return "music.note"
        case "zip", "rar", "7z", "gz", "tar": return "doc.zipper"
        case "pdf": return "doc.richtext.fill"
        case "txt", "log", "md", "ini", "cfg", "json", "xml", "csv": return "doc.text.fill"
        case "exe", "msi", "bat", "cmd", "ps1": return "gearshape.fill"
        default: return "doc.fill"
        }
    }

    private var color: Color {
        if file.isDrive { return .secondary }
        if file.isFolder { return .accentColor }
        switch symbol {
        case "photo.fill": return .pink
        case "film.fill": return .purple
        case "music.note": return .red
        case "doc.zipper": return .brown
        case "gearshape.fill": return .gray
        default: return .blue
        }
    }
}

// MARK: - Transfer bar

private struct TransferBar: View {
    let transfer: FileBrowserModel.Transfer
    var onCancel: () -> Void

    var body: some View {
        HStack(spacing: 14) {
            ZStack {
                Circle().stroke(.secondary.opacity(0.25), lineWidth: 3)
                Circle()
                    .trim(from: 0, to: max(0.02, transfer.progress))
                    .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.linear(duration: 0.15), value: transfer.progress)
                Image(systemName: transfer.isUpload ? "arrow.up" : "arrow.down")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(Color.accentColor)
            }
            .frame(width: 34, height: 34)
            VStack(alignment: .leading, spacing: 2) {
                Text(transfer.title).font(.subheadline.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                Text("\(transfer.detail) \u{2022} \(Int(transfer.progress * 100))%")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            Spacer(minLength: 0)
            Button(action: onCancel) {
                Image(systemName: "xmark.circle.fill")
                    .font(.title2)
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(.secondary)
            }
            .accessibilityLabel("Cancel transfer")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .glassPanel(cornerRadius: 22)
    }
}

// MARK: - Helpers

/// A photo or video from the library, copied to a temporary file we can stream from.
struct PickedFile: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { received in
            PickedFile(url: try copy(received.file))
        }
        FileRepresentation(importedContentType: .image) { received in
            PickedFile(url: try copy(received.file))
        }
    }

    private static func copy(_ source: URL) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("Uploads", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let target = dir.appendingPathComponent(source.lastPathComponent)
        try FileManager.default.copyItem(at: source, to: target)
        return target
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
