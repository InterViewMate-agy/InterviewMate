import Darwin
import Foundation

public enum FileMemoryStoreError: Error, LocalizedError, Sendable, Equatable {
    case symlinkRejected(String)
    case nonRegularFile(String)
    case fileTooLarge(filename: String, maxBytes: Int)
    case ioFailure(String)

    public var errorDescription: String? {
        switch self {
        case .symlinkRejected(let name):
            return "Refused to access symlinked memory file '\(name)'."
        case .nonRegularFile(let name):
            return "Refused to access non-regular memory file '\(name)'."
        case .fileTooLarge(let filename, let maxBytes):
            return "Memory file '\(filename)' exceeds maximum allowed size (\(maxBytes) bytes)."
        case .ioFailure(let message):
            return "Memory store I/O failed: \(message)"
        }
    }
}

/// Local-first JSON file store for Global Memory and per-interview Local Session Memory.
/// Uses owner-only `0700` directories, strict `0600` atomic file creation/replacement,
/// TOCTOU-free regular-file + 16 MB capped reads rejecting symlinks/FIFOs, UUID filename/body
/// consistency validation, corrupt JSON quarantine, and an in-memory session summary index.
public final class FileMemoryStore: MemoryStoreProtocol, @unchecked Sendable {
    public static let maxJSONFileBytes = 16 * 1024 * 1024 // 16 MB

    public static var defaultBaseDirectory: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport
            .appendingPathComponent("InterviewMate", isDirectory: true)
            .appendingPathComponent("Memory", isDirectory: true)
    }

    private struct DirectoryStamp: Equatable {
        let mtimeSec: Int
        let mtimeNsec: Int
        let ctimeSec: Int
        let ctimeNsec: Int
        let size: Int64
        let inode: UInt64
    }

    public let baseDirectory: URL
    private let sessionsDirectory: URL
    private let globalMemoryURL: URL
    private let activeSessionURL: URL
    private let lock = NSLock()
    private var sessionSummariesCache: [UUID: InterviewSessionSummary]?
    private var cachedSessionsDirStamp: DirectoryStamp?

    public init(baseDirectory: URL = FileMemoryStore.defaultBaseDirectory) {
        self.baseDirectory = baseDirectory
        self.sessionsDirectory = baseDirectory.appendingPathComponent("sessions", isDirectory: true)
        self.globalMemoryURL = baseDirectory.appendingPathComponent("global_memory.json", isDirectory: false)
        self.activeSessionURL = baseDirectory.appendingPathComponent("active_session.json", isDirectory: false)
    }

    private static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    private static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    // MARK: - Global Memory

    public func loadGlobalMemory() throws -> GlobalMemory {
        try lock.withLock {
            try loadGlobalMemoryUnlocked()
        }
    }

    public func saveGlobalMemory(_ memory: GlobalMemory) throws {
        try lock.withLock {
            try saveGlobalMemoryUnlocked(memory)
        }
    }

    // MARK: - Sessions

    public func listSessions() throws -> [InterviewSessionSummary] {
        try lock.withLock {
            try listSessionsUnlocked()
        }
    }

    public func loadSession(id: UUID) throws -> InterviewSessionMemory? {
        try lock.withLock {
            try loadSessionUnlocked(id: id)
        }
    }

    public func saveSession(_ session: InterviewSessionMemory) throws {
        try lock.withLock {
            try saveSessionUnlocked(session)
        }
    }

    public func deleteSession(id: UUID) throws {
        try lock.withLock {
            let fileURL = sessionURL(for: id)
            do {
                try FileManager.default.removeItem(at: fileURL)
            } catch let error as CocoaError where error.code == .fileNoSuchFile {
                // Already absent.
            }
            sessionSummariesCache?.removeValue(forKey: id)
            if sessionSummariesCache != nil {
                cachedSessionsDirStamp = currentSessionsDirectoryStamp()
            }
            if let currentActive = try activeSessionIDUnlocked(), currentActive == id {
                try setActiveSessionIDUnlocked(nil)
            }
        }
    }

    public func activeSessionID() throws -> UUID? {
        try lock.withLock {
            try activeSessionIDUnlocked()
        }
    }

    public func setActiveSessionID(_ id: UUID?) throws {
        try lock.withLock {
            try setActiveSessionIDUnlocked(id)
        }
    }

    // MARK: - One-Time Migration from Legacy InterviewContext

    @discardableResult
    public func migrateFromInterviewContextIfNeeded(_ context: InterviewContext) throws -> InterviewSessionMemory? {
        try lock.withLock {
            var global = try loadGlobalMemoryUnlocked()
            let trimmedResume = context.resumeSummary.trimmingCharacters(in: .whitespacesAndNewlines)
            if global.cvText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !trimmedResume.isEmpty {
                global.cvText = trimmedResume
                global.updatedAt = Date()
                try saveGlobalMemoryUnlocked(global)
            }

            // Lightweight existence check without decoding every session JSON on disk.
            if hasAnySessionUnlocked() {
                return nil
            }

            let company = context.companyName.trimmingCharacters(in: .whitespacesAndNewlines)
            let role = context.roleTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            let jd = context.jobDescription.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !company.isEmpty || !role.isEmpty || !jd.isEmpty else {
                return nil
            }

            let migrated = InterviewSessionMemory(
                companyName: company,
                roleTitle: role,
                roundMode: context.interviewMode,
                jobDescription: jd,
                status: .prep
            )
            try saveSessionUnlocked(migrated)
            try setActiveSessionIDUnlocked(migrated.id)
            return migrated
        }
    }

    // MARK: - Unlocked Helpers (Caller Holds Lock)

    private func ensureDirectoriesExist() throws {
        let fm = FileManager.default
        let attributes: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
        try ensureSecureDirectory(baseDirectory, fm: fm, attributes: attributes)
        try ensureSecureDirectory(sessionsDirectory, fm: fm, attributes: attributes)
    }

    private func ensureSecureDirectory(
        _ directory: URL,
        fm: FileManager,
        attributes: [FileAttributeKey: Any]
    ) throws {
        var st = stat()
        if lstat(directory.path, &st) == 0 {
            let fileType = st.st_mode & S_IFMT
            if fileType == S_IFLNK {
                throw FileMemoryStoreError.symlinkRejected(directory.lastPathComponent)
            }
            guard fileType == S_IFDIR else {
                throw FileMemoryStoreError.nonRegularFile(directory.lastPathComponent)
            }
        } else {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: attributes)
        }
        if chmod(directory.path, 0o700) != 0 {
            let err = String(cString: strerror(errno))
            throw FileMemoryStoreError.ioFailure("Failed to enforce 0700 permissions on \(directory.lastPathComponent): \(err)")
        }
    }

    private func sessionURL(for id: UUID) -> URL {
        sessionsDirectory.appendingPathComponent("\(id.uuidString).json", isDirectory: false)
    }

    private func loadGlobalMemoryUnlocked() throws -> GlobalMemory {
        guard let data = try readRegularFileSafely(at: globalMemoryURL) else {
            return .empty
        }
        do {
            return try Self.makeDecoder().decode(GlobalMemory.self, from: data)
        } catch {
            quarantineCorruptFile(at: globalMemoryURL)
            return .empty
        }
    }

    private func saveGlobalMemoryUnlocked(_ memory: GlobalMemory) throws {
        try ensureDirectoriesExist()
        let data = try Self.makeEncoder().encode(memory)
        try atomicWriteSecure(data, to: globalMemoryURL)
    }

    private func currentSessionsDirectoryStamp() -> DirectoryStamp? {
        var st = stat()
        guard lstat(sessionsDirectory.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR else {
            return nil
        }
        return DirectoryStamp(
            mtimeSec: st.st_mtimespec.tv_sec,
            mtimeNsec: st.st_mtimespec.tv_nsec,
            ctimeSec: st.st_ctimespec.tv_sec,
            ctimeNsec: st.st_ctimespec.tv_nsec,
            size: st.st_size,
            inode: st.st_ino
        )
    }

    private func hasAnySessionUnlocked() -> Bool {
        if let cache = sessionSummariesCache,
           cachedSessionsDirStamp == currentSessionsDirectoryStamp(),
           !cache.isEmpty {
            return true
        }
        guard let filenames = try? FileManager.default.contentsOfDirectory(atPath: sessionsDirectory.path) else {
            return false
        }
        for filename in filenames {
            guard filename.hasSuffix(".json"), !filename.contains(".corrupt-") else {
                continue
            }
            let stem = String(filename.dropLast(".json".count))
            if UUID(uuidString: stem) != nil {
                return true
            }
        }
        return false
    }

    private func listSessionsUnlocked() throws -> [InterviewSessionSummary] {
        let dirStamp = currentSessionsDirectoryStamp()
        if let cached = sessionSummariesCache, cachedSessionsDirStamp == dirStamp {
            return Self.sortSummaries(Array(cached.values))
        }

        let files: [URL]
        do {
            files = try FileManager.default.contentsOfDirectory(
                at: sessionsDirectory,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            )
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            sessionSummariesCache = [:]
            cachedSessionsDirStamp = nil
            return []
        }

        let decoder = Self.makeDecoder()
        var summariesByID: [UUID: InterviewSessionSummary] = [:]

        for fileURL in files {
            let filename = fileURL.lastPathComponent
            guard filename.hasSuffix(".json"), !filename.contains(".corrupt-") else {
                continue
            }
            let stem = String(filename.dropLast(".json".count))
            guard let expectedUUID = UUID(uuidString: stem) else {
                continue
            }
            let data: Data
            do {
                guard let loaded = try readRegularFileSafely(at: fileURL) else { continue }
                data = loaded
            } catch {
                // Skip unsafe symlinks/oversized files during directory scan without following them.
                continue
            }

            do {
                let session = try decoder.decode(InterviewSessionMemory.self, from: data)
                guard session.id == expectedUUID else {
                    quarantineCorruptFile(at: fileURL)
                    continue
                }
                summariesByID[session.id] = session.summary
            } catch {
                quarantineCorruptFile(at: fileURL)
            }
        }

        sessionSummariesCache = summariesByID
        // Capture stamp AFTER any quarantine renames so subsequent reads stay cache-hit.
        cachedSessionsDirStamp = currentSessionsDirectoryStamp()
        return Self.sortSummaries(Array(summariesByID.values))
    }

    private func loadSessionUnlocked(id: UUID) throws -> InterviewSessionMemory? {
        let fileURL = sessionURL(for: id)
        guard let data = try readRegularFileSafely(at: fileURL) else {
            sessionSummariesCache?.removeValue(forKey: id)
            return nil
        }
        do {
            let session = try Self.makeDecoder().decode(InterviewSessionMemory.self, from: data)
            guard session.id == id else {
                quarantineCorruptFile(at: fileURL)
                sessionSummariesCache?.removeValue(forKey: id)
                if sessionSummariesCache != nil {
                    cachedSessionsDirStamp = currentSessionsDirectoryStamp()
                }
                return nil
            }
            sessionSummariesCache?[id] = session.summary
            return session
        } catch {
            quarantineCorruptFile(at: fileURL)
            sessionSummariesCache?.removeValue(forKey: id)
            if sessionSummariesCache != nil {
                cachedSessionsDirStamp = currentSessionsDirectoryStamp()
            }
            return nil
        }
    }

    private func saveSessionUnlocked(_ session: InterviewSessionMemory) throws {
        try ensureDirectoriesExist()
        let data = try Self.makeEncoder().encode(session)
        try atomicWriteSecure(data, to: sessionURL(for: session.id))
        sessionSummariesCache?[session.id] = session.summary
        if sessionSummariesCache != nil {
            cachedSessionsDirStamp = currentSessionsDirectoryStamp()
        }
    }

    private func activeSessionIDUnlocked() throws -> UUID? {
        guard let data = try readRegularFileSafely(at: activeSessionURL) else {
            return nil
        }
        do {
            let pointer = try Self.makeDecoder().decode(ActiveSessionPointer.self, from: data)
            return pointer.activeSessionID
        } catch {
            quarantineCorruptFile(at: activeSessionURL)
            return nil
        }
    }

    private func setActiveSessionIDUnlocked(_ id: UUID?) throws {
        try ensureDirectoriesExist()
        let pointer = ActiveSessionPointer(activeSessionID: id, updatedAt: Date())
        let data = try Self.makeEncoder().encode(pointer)
        try atomicWriteSecure(data, to: activeSessionURL)
    }

    // MARK: - TOCTOU-Free Regular-File Reader & Atomic 0600 Writer

    private func readRegularFileSafely(at url: URL) throws -> Data? {
        let fd = open(url.path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW)
        if fd < 0 {
            let code = errno
            if code == ENOENT {
                return nil
            }
            if code == ELOOP {
                throw FileMemoryStoreError.symlinkRejected(url.lastPathComponent)
            }
            throw FileMemoryStoreError.ioFailure(
                "Unable to open \(url.lastPathComponent): \(String(cString: strerror(code)))"
            )
        }
        defer { _ = close(fd) }

        var st = stat()
        guard fstat(fd, &st) == 0 else {
            throw FileMemoryStoreError.ioFailure(
                "Unable to stat \(url.lastPathComponent): \(String(cString: strerror(errno)))"
            )
        }
        guard (st.st_mode & S_IFMT) == S_IFREG else {
            throw FileMemoryStoreError.nonRegularFile(url.lastPathComponent)
        }
        let flags = fcntl(fd, F_GETFL)
        if flags >= 0, (flags & O_NONBLOCK) != 0 {
            _ = fcntl(fd, F_SETFL, flags & ~O_NONBLOCK)
        }
        guard st.st_size >= 0, st.st_size <= Int64(Self.maxJSONFileBytes) else {
            throw FileMemoryStoreError.fileTooLarge(
                filename: url.lastPathComponent,
                maxBytes: Self.maxJSONFileBytes
            )
        }

        let expectedBytes = Int(st.st_size)
        var data = Data(capacity: expectedBytes)
        var buffer = [UInt8](repeating: 0, count: 65_536)

        while true {
            let bytesRead = read(fd, &buffer, buffer.count)
            if bytesRead > 0 {
                if data.count + bytesRead > Self.maxJSONFileBytes {
                    throw FileMemoryStoreError.fileTooLarge(
                        filename: url.lastPathComponent,
                        maxBytes: Self.maxJSONFileBytes
                    )
                }
                data.append(contentsOf: buffer[0..<bytesRead])
            } else if bytesRead == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                throw FileMemoryStoreError.ioFailure(
                    "Read failed for \(url.lastPathComponent): \(String(cString: strerror(errno)))"
                )
            }
        }

        return data
    }

    private func atomicWriteSecure(_ data: Data, to targetURL: URL) throws {
        // Refuse to overwrite an attacker-planted symlink at the target path.
        var existingStat = stat()
        if lstat(targetURL.path, &existingStat) == 0 {
            let fileType = existingStat.st_mode & S_IFMT
            if fileType == S_IFLNK {
                throw FileMemoryStoreError.symlinkRejected(targetURL.lastPathComponent)
            }
            if fileType != S_IFREG {
                throw FileMemoryStoreError.nonRegularFile(targetURL.lastPathComponent)
            }
        }

        let dirURL = targetURL.deletingLastPathComponent()
        let tempName = ".\(targetURL.lastPathComponent).tmp-\(UUID().uuidString)"
        let tempURL = dirURL.appendingPathComponent(tempName, isDirectory: false)

        let fd = open(tempURL.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, mode_t(0o600))
        guard fd >= 0 else {
            throw FileMemoryStoreError.ioFailure(
                "Unable to create temporary file for \(targetURL.lastPathComponent): \(String(cString: strerror(errno)))"
            )
        }

        var fdOpen = true
        var committed = false
        defer {
            if fdOpen {
                _ = close(fd)
            }
            if !committed {
                _ = unlink(tempURL.path)
            }
        }

        try data.withUnsafeBytes { rawBuffer in
            guard let basePtr = rawBuffer.baseAddress else { return }
            var writtenTotal = 0
            while writtenTotal < rawBuffer.count {
                let written = write(fd, basePtr.advanced(by: writtenTotal), rawBuffer.count - writtenTotal)
                if written > 0 {
                    writtenTotal += written
                } else if written < 0 && errno == EINTR {
                    continue
                } else {
                    throw FileMemoryStoreError.ioFailure(
                        "Write failed for \(targetURL.lastPathComponent): \(String(cString: strerror(errno)))"
                    )
                }
            }
        }
        _ = fchmod(fd, mode_t(0o600))
        _ = fsync(fd)
        fdOpen = false
        if close(fd) != 0 {
            throw FileMemoryStoreError.ioFailure(
                "Close failed for \(targetURL.lastPathComponent): \(String(cString: strerror(errno)))"
            )
        }

        if rename(tempURL.path, targetURL.path) != 0 {
            throw FileMemoryStoreError.ioFailure(
                "Atomic replace failed for \(targetURL.lastPathComponent): \(String(cString: strerror(errno)))"
            )
        }
        committed = true
    }

    private func quarantineCorruptFile(at url: URL) {
        var st = stat()
        guard lstat(url.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else {
            return
        }
        let timestamp = Int(Date().timeIntervalSince1970)
        let suffix = UUID().uuidString.prefix(6)
        let stem = url.deletingPathExtension().lastPathComponent
        let backupURL = url.deletingLastPathComponent()
            .appendingPathComponent("\(stem).corrupt-\(timestamp)-\(suffix).json", isDirectory: false)
        _ = rename(url.path, backupURL.path)
    }

    private static func sortSummaries(_ summaries: [InterviewSessionSummary]) -> [InterviewSessionSummary] {
        summaries.sorted { lhs, rhs in
            if lhs.updatedAt != rhs.updatedAt {
                return lhs.updatedAt > rhs.updatedAt
            }
            if lhs.createdAt != rhs.createdAt {
                return lhs.createdAt > rhs.createdAt
            }
            return lhs.id.uuidString < rhs.id.uuidString
        }
    }
}

private struct ActiveSessionPointer: Codable {
    let activeSessionID: UUID?
    let updatedAt: Date
}
