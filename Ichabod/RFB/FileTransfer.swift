import Foundation

// TightVNC file transfer (TightVNC 2.x and later servers).
//
// Every message starts with a 4-byte code beginning 0xFC. Requests and replies are strictly
// one-for-one and in order, so we keep exactly one request outstanding. Formats follow
// TightVNC's own server (ft-server-lib/FileTransferRequestHandler.cpp) — note that file flags
// in a file list and in an upload-end request are 16-bit, despite the header comments.

enum FTCode {
    static let compressionSupportRequest: UInt32 = 0xFC00_0100
    static let compressionSupportReply: UInt32 = 0xFC00_0101
    static let fileListRequest: UInt32 = 0xFC00_0102
    static let fileListReply: UInt32 = 0xFC00_0103
    static let md5Request: UInt32 = 0xFC00_0104
    static let md5Reply: UInt32 = 0xFC00_0105
    static let uploadStartRequest: UInt32 = 0xFC00_0106
    static let uploadStartReply: UInt32 = 0xFC00_0107
    static let uploadDataRequest: UInt32 = 0xFC00_0108
    static let uploadDataReply: UInt32 = 0xFC00_0109
    static let uploadEndRequest: UInt32 = 0xFC00_010A
    static let uploadEndReply: UInt32 = 0xFC00_010B
    static let downloadStartRequest: UInt32 = 0xFC00_010C
    static let downloadStartReply: UInt32 = 0xFC00_010D
    static let downloadDataRequest: UInt32 = 0xFC00_010E
    static let downloadDataReply: UInt32 = 0xFC00_010F
    static let downloadEndReply: UInt32 = 0xFC00_0110
    static let mkdirRequest: UInt32 = 0xFC00_0111
    static let mkdirReply: UInt32 = 0xFC00_0112
    static let removeRequest: UInt32 = 0xFC00_0113
    static let removeReply: UInt32 = 0xFC00_0114
    static let renameRequest: UInt32 = 0xFC00_0115
    static let renameReply: UInt32 = 0xFC00_0116
    static let dirSizeRequest: UInt32 = 0xFC00_0117
    static let dirSizeReply: UInt32 = 0xFC00_0118
    static let lastRequestFailedReply: UInt32 = 0xFC00_0119
}

/// A file or folder on the PC. On Windows the root ("/") lists drives such as "C:".
struct RemoteFile: Identifiable, Hashable {
    let name: String
    let size: UInt64
    let modified: Date?
    let isFolder: Bool

    var id: String { name }

    var isDrive: Bool { isFolder && name.count == 2 && name.hasSuffix(":") }
}

enum FileTransferReply {
    case compressionSupport(Bool)
    case fileList([RemoteFile])
    case md5
    case uploadStarted
    case uploadDataAccepted
    case uploadFinished
    case downloadStarted
    case downloadData([UInt8])
    case downloadFinished
    case folderCreated
    case removed
    case renamed
    case folderSize(UInt64)
    case failed(String)
}

enum FileTransferError: LocalizedError {
    case notSupported
    case busy
    case timedOut
    case disconnected
    case server(String)
    case unexpectedReply
    case local(String)

    var errorDescription: String? {
        switch self {
        case .notSupported:
            return "File transfer isn't available on this PC. In TightVNC Server's settings, turn on \"Enable file transfers\", then reconnect."
        case .busy:
            return "Another file operation is still running."
        case .timedOut:
            return "The PC stopped answering file requests. Reconnect to try again."
        case .disconnected:
            return "The connection to the PC was closed."
        case .server(let message):
            let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "The PC couldn't do that." : trimmed
        case .unexpectedReply:
            return "The PC sent an unexpected reply."
        case .local(let message):
            return message
        }
    }
}

// MARK: - Paths

enum RemotePath {
    static let root = "/"

    static func join(_ folder: String, _ name: String) -> String {
        folder == root ? "/" + name : folder + "/" + name
    }

    static func parent(of path: String) -> String {
        guard path != root, let slash = path.lastIndex(of: "/") else { return root }
        let p = String(path[..<slash])
        return p.isEmpty ? root : p
    }

    static func name(of path: String) -> String {
        guard path != root, let slash = path.lastIndex(of: "/") else { return "This PC" }
        return String(path[path.index(after: slash)...])
    }
}

// MARK: - Wire format

private enum FTWire {
    static func be16(_ v: UInt16) -> [UInt8] { [UInt8(v >> 8), UInt8(v & 0xFF)] }
    static func be32(_ v: UInt32) -> [UInt8] {
        [UInt8(v >> 24), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)]
    }
    static func be64(_ v: UInt64) -> [UInt8] { be32(UInt32(v >> 32)) + be32(UInt32(v & 0xFFFF_FFFF)) }
    static func utf8(_ s: String) -> [UInt8] {
        let b = Array(s.utf8)
        return be32(UInt32(b.count)) + b
    }

    static func list(_ path: String) -> [UInt8] { be32(FTCode.fileListRequest) + [0] + utf8(path) }
    static func downloadStart(_ path: String) -> [UInt8] { be32(FTCode.downloadStartRequest) + utf8(path) + be64(0) }
    static func downloadData(size: UInt32) -> [UInt8] { be32(FTCode.downloadDataRequest) + [0] + be32(size) }
    static func uploadStart(_ path: String) -> [UInt8] {
        // Flag 0x1 = overwrite: the server creates/truncates the file before writing.
        be32(FTCode.uploadStartRequest) + utf8(path) + [1] + be64(0)
    }
    static func uploadData(_ chunk: [UInt8]) -> [UInt8] {
        let n = UInt32(chunk.count)
        return be32(FTCode.uploadDataRequest) + [0] + be32(n) + be32(n) + chunk
    }
    static func uploadEnd(modifiedMillis: UInt64) -> [UInt8] {
        be32(FTCode.uploadEndRequest) + be16(0) + be64(modifiedMillis)
    }
    static func mkdir(_ path: String) -> [UInt8] { be32(FTCode.mkdirRequest) + utf8(path) }
    static func remove(_ path: String) -> [UInt8] { be32(FTCode.removeRequest) + utf8(path) }
    static func rename(_ from: String, _ to: String) -> [UInt8] { be32(FTCode.renameRequest) + utf8(from) + utf8(to) }
}

/// Reads big-endian fields out of an in-memory reply body.
private struct ByteParser {
    let bytes: [UInt8]
    var index = 0

    mutating func u8() throws -> UInt8 {
        guard index < bytes.count else { throw RFBError.protocolError("file list ended early") }
        defer { index += 1 }
        return bytes[index]
    }

    mutating func u16() throws -> UInt16 { UInt16(try u8()) << 8 | UInt16(try u8()) }
    mutating func u32() throws -> UInt32 { UInt32(try u16()) << 16 | UInt32(try u16()) }
    mutating func u64() throws -> UInt64 { UInt64(try u32()) << 32 | UInt64(try u32()) }

    mutating func utf8() throws -> String {
        let n = Int(try u32())
        guard n <= bytes.count - index else { throw RFBError.protocolError("file name ended early") }
        defer { index += n }
        return String(decoding: bytes[index..<(index + n)], as: UTF8.self)
    }
}

extension RFBClient {
    /// Reads the body of a TightVNC extension message (the 4-byte code is already consumed).
    func readFileTransferReply(code: UInt32, _ r: RFBReader) throws -> FileTransferReply {
        func u64() throws -> UInt64 { UInt64(try r.u32()) << 32 | UInt64(try r.u32()) }
        func utf8() throws -> String {
            let n = Int(try r.u32())
            guard n <= 1 << 20 else { throw RFBError.protocolError("file transfer text too long") }
            return String(decoding: try r.bytes(n), as: UTF8.self)
        }
        /// "Compressed block": level, compressed size, uncompressed size, data. We always ask
        /// for level 0, and TightVNC never compresses when asked for 0.
        func block() throws -> [UInt8] {
            let level = try r.u8()
            let compressed = Int(try r.u32())
            let uncompressed = Int(try r.u32())
            guard compressed <= 64 << 20, uncompressed <= 64 << 20 else {
                throw RFBError.protocolError("file transfer block too large")
            }
            let data = try r.bytes(compressed)
            guard level == 0 else { throw RFBError.protocolError("unexpected compressed file data") }
            return data
        }

        switch code {
        case FTCode.compressionSupportReply:
            return .compressionSupport(try r.u8() == 1)
        case FTCode.fileListReply:
            var p = ByteParser(bytes: try block())
            let count = Int(try p.u32())
            var files: [RemoteFile] = []
            files.reserveCapacity(min(count, 10_000))
            for _ in 0..<count {
                let size = try p.u64()
                let millis = try p.u64()
                let flags = try p.u16()
                let name = try p.utf8()
                let date = millis > 0 ? Date(timeIntervalSince1970: TimeInterval(millis) / 1000) : nil
                files.append(RemoteFile(name: name, size: size, modified: date, isFolder: flags & 0x1 != 0))
            }
            return .fileList(files)
        case FTCode.md5Reply:
            try r.skip(16)
            return .md5
        case FTCode.uploadStartReply:
            return .uploadStarted
        case FTCode.uploadDataReply:
            return .uploadDataAccepted
        case FTCode.uploadEndReply:
            return .uploadFinished
        case FTCode.downloadStartReply:
            return .downloadStarted
        case FTCode.downloadDataReply:
            return .downloadData(try block())
        case FTCode.downloadEndReply:
            _ = try r.u8() // flags
            _ = try u64()  // modification time
            return .downloadFinished
        case FTCode.mkdirReply:
            return .folderCreated
        case FTCode.removeReply:
            return .removed
        case FTCode.renameReply:
            return .renamed
        case FTCode.dirSizeReply:
            return .folderSize(try u64())
        case FTCode.lastRequestFailedReply:
            return .failed(try utf8())
        default:
            throw RFBError.protocolError(String(format: "unknown TightVNC message 0x%08X", code))
        }
    }
}

// MARK: - Service

/// One-at-a-time async lock.
private actor AsyncGate {
    private var locked = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func acquire() async {
        if !locked {
            locked = true
            return
        }
        await withCheckedContinuation { waiters.append($0) }
    }

    func release() {
        if waiters.isEmpty {
            locked = false
        } else {
            waiters.removeFirst().resume()
        }
    }
}

/// Browse, download, upload, rename and delete files on the PC over the VNC connection.
final class FileTransferService: @unchecked Sendable {
    static let chunkSize = 256 * 1024

    private weak var client: RFBClient?
    private let lock = NSLock()
    private var pending: (id: Int, continuation: CheckedContinuation<FileTransferReply, Error>)?
    private var nextID = 0
    private var closedError: FileTransferError?
    private let gate = AsyncGate()

    var isAvailable: Bool { client?.supportsFileTransfer ?? false }

    /// How the session signed in and what the server listed — shown when file transfer is off.
    var diagnostics: String {
        guard let client else { return "Not connected." }
        let caps = client.capabilitySummary
        return caps.isEmpty ? client.connectionInfo : "\(client.connectionInfo)\nServer messages: \(caps)"
    }

    init(client: RFBClient) {
        self.client = client
        client.setFileTransferHandlers(
            reply: { [weak self] reply in self?.deliver(reply) },
            closed: { [weak self] in self?.shutDown(.disconnected) }
        )
    }

    // MARK: Public operations

    func list(_ folder: String) async throws -> [RemoteFile] {
        try await exclusive { () async throws -> [RemoteFile] in try await self.listUnlocked(folder) }
    }

    /// Downloads `path` into `destination`. Reports progress 0…1 when the size is known.
    func download(_ path: String, size: UInt64, to destination: URL,
                  progress: @escaping @Sendable (Double) -> Void) async throws {
        try await exclusive { () async throws -> Void in
            try await self.expectSuccess(FTWire.downloadStart(path)) { if case .downloadStarted = $0 { return true } else { return false } }
            FileManager.default.createFile(atPath: destination.path, contents: nil)
            guard let handle = try? FileHandle(forWritingTo: destination) else {
                throw FileTransferError.local("Couldn't create the file on this iPhone.")
            }
            defer { try? handle.close() }
            var received: UInt64 = 0
            var emptyReplies = 0
            while true {
                try Task.checkCancellation()
                let reply = try await self.request(FTWire.downloadData(size: UInt32(Self.chunkSize)))
                switch reply {
                case .downloadData(let bytes):
                    if bytes.isEmpty {
                        emptyReplies += 1
                        if emptyReplies > 3 { return }
                        continue
                    }
                    emptyReplies = 0
                    try handle.write(contentsOf: bytes)
                    received += UInt64(bytes.count)
                    if size > 0 { progress(min(1, Double(received) / Double(size))) }
                case .downloadFinished:
                    progress(1)
                    return
                case .failed(let message):
                    throw FileTransferError.server(message)
                default:
                    throw FileTransferError.unexpectedReply
                }
            }
        }
    }

    /// Uploads a local file into `folder` on the PC as `name` (replacing a file with that name).
    func upload(_ source: URL, to folder: String, as name: String,
                progress: @escaping @Sendable (Double) -> Void) async throws {
        try await exclusive { () async throws -> Void in
            let path = RemotePath.join(folder, name)
            let attributes = try? FileManager.default.attributesOfItem(atPath: source.path)
            let total = (attributes?[.size] as? NSNumber)?.uint64Value ?? 0
            let modified = (attributes?[.modificationDate] as? Date) ?? Date()
            guard let handle = try? FileHandle(forReadingFrom: source) else {
                throw FileTransferError.local("Couldn't read that file on this iPhone.")
            }
            defer { try? handle.close() }

            try await self.expectSuccess(FTWire.uploadStart(path)) { if case .uploadStarted = $0 { return true } else { return false } }
            var sent: UInt64 = 0
            do {
                while true {
                    try Task.checkCancellation()
                    guard let data = try handle.read(upToCount: Self.chunkSize), !data.isEmpty else { break }
                    try await self.expectSuccess(FTWire.uploadData(Array(data))) {
                        if case .uploadDataAccepted = $0 { return true } else { return false }
                    }
                    sent += UInt64(data.count)
                    if total > 0 { progress(min(1, Double(sent) / Double(total))) }
                }
            } catch {
                // Close the half-written file and remove it so a partial copy isn't left behind.
                _ = try? await self.request(FTWire.uploadEnd(modifiedMillis: UInt64(Date().timeIntervalSince1970 * 1000)))
                _ = try? await self.request(FTWire.remove(path))
                throw error
            }
            let millis = UInt64(max(0, modified.timeIntervalSince1970) * 1000)
            try await self.expectSuccess(FTWire.uploadEnd(modifiedMillis: millis)) {
                if case .uploadFinished = $0 { return true } else { return false }
            }
            progress(1)
        }
    }

    func createFolder(named name: String, in folder: String) async throws {
        try await exclusive { () async throws -> Void in
            try await self.expectSuccess(FTWire.mkdir(RemotePath.join(folder, name))) {
                if case .folderCreated = $0 { return true } else { return false }
            }
        }
    }

    func rename(_ file: RemoteFile, in folder: String, to newName: String) async throws {
        try await exclusive { () async throws -> Void in
            try await self.expectSuccess(FTWire.rename(RemotePath.join(folder, file.name), RemotePath.join(folder, newName))) {
                if case .renamed = $0 { return true } else { return false }
            }
        }
    }

    /// Deletes a file, or a folder and everything in it.
    func delete(_ file: RemoteFile, in folder: String) async throws {
        try await exclusive { () async throws -> Void in try await self.deleteUnlocked(file, in: folder) }
    }

    // MARK: Internals

    private func listUnlocked(_ folder: String) async throws -> [RemoteFile] {
        let reply = try await request(FTWire.list(folder))
        switch reply {
        case .fileList(let files): return files
        case .failed(let message): throw FileTransferError.server(message)
        default: throw FileTransferError.unexpectedReply
        }
    }

    private func deleteUnlocked(_ file: RemoteFile, in folder: String) async throws {
        let path = RemotePath.join(folder, file.name)
        if file.isFolder {
            for child in try await listUnlocked(path) {
                try Task.checkCancellation()
                try await deleteUnlocked(child, in: path)
            }
        }
        try await expectSuccess(FTWire.remove(path)) { if case .removed = $0 { return true } else { return false } }
    }

    private func exclusive<T>(_ body: @escaping () async throws -> T) async throws -> T {
        guard isAvailable else { throw FileTransferError.notSupported }
        await gate.acquire()
        do {
            let result = try await body()
            await gate.release()
            return result
        } catch {
            await gate.release()
            throw error
        }
    }

    private func expectSuccess(_ bytes: [UInt8], _ accept: (FileTransferReply) -> Bool) async throws {
        let reply = try await request(bytes)
        if case .failed(let message) = reply { throw FileTransferError.server(message) }
        guard accept(reply) else { throw FileTransferError.unexpectedReply }
    }

    private func request(_ bytes: [UInt8], timeout: TimeInterval = 45) async throws -> FileTransferReply {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<FileTransferReply, Error>) in
            lock.lock()
            if let closedError {
                lock.unlock()
                continuation.resume(throwing: closedError)
                return
            }
            guard pending == nil, let client else {
                lock.unlock()
                continuation.resume(throwing: pending == nil ? FileTransferError.disconnected : FileTransferError.busy)
                return
            }
            nextID += 1
            let id = nextID
            pending = (id, continuation)
            lock.unlock()
            client.sendFileTransferRequest(bytes)
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout) { [weak self] in
                self?.timeOut(id)
            }
        }
    }

    private func deliver(_ reply: FileTransferReply) {
        lock.lock()
        let waiting = pending
        pending = nil
        lock.unlock()
        waiting?.continuation.resume(returning: reply)
    }

    private func timeOut(_ id: Int) {
        lock.lock()
        guard let waiting = pending, waiting.id == id else {
            lock.unlock()
            return
        }
        pending = nil
        // A late reply would be mistaken for the answer to the next request, so stop here.
        closedError = .timedOut
        lock.unlock()
        waiting.continuation.resume(throwing: FileTransferError.timedOut)
    }

    private func shutDown(_ error: FileTransferError) {
        lock.lock()
        let waiting = pending
        pending = nil
        if closedError == nil { closedError = error }
        lock.unlock()
        waiting?.continuation.resume(throwing: error)
    }
}
