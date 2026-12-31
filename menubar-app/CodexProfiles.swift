import CryptoKit
import Darwin
import Foundation

// nil identifies the existing CLI home. It never becomes an add-login target.
struct CodexProfile: Identifiable {
    let id: UUID?
    var account: CodexAccount?
    var quota: CodexQuota?
    var issue: String?
    var checked = false

    var title: String {
        if let account, !account.email.isEmpty { return account.email }
        guard let id else { return "Default Codex CLI" }
        return "Codex · \(id.uuidString.prefix(6))"
    }
}

struct CodexProfiles: Sendable {
    struct Index: Codable, Equatable {
        var saved: [UUID] = []
        var selected: UUID?
        var originalPath: String?
        var t3Link: CodexT3Sync.Link?
    }

    let root: URL
    let original: URL
    private let indexURL: URL
    private var fm: FileManager { .default }

    init(root: URL? = nil, original: URL? = nil) {
        let home = FileManager.default.homeDirectoryForCurrentUser
        self.root = root ?? home.appendingPathComponent("Library/Application Support/GravityBar/CodexProfiles")
        indexURL = self.root.appendingPathComponent("profiles.json")
        if let original {
            self.original = original
        } else if let path = try? Self.readIndex(at: indexURL).originalPath {
            self.original = URL(fileURLWithPath: path)
        } else {
            let configured = ProcessInfo.processInfo.environment["CODEX_HOME"] ?? ""
            self.original = configured.hasPrefix("/") ? URL(fileURLWithPath: configured)
                                                     : home.appendingPathComponent(".codex")
        }
    }

    func load() throws -> Index {
        try Self.readIndex(at: indexURL)
    }

    private static func readIndex(at url: URL) throws -> Index {
        let data: Data
        do { data = try Data(contentsOf: url) }
        catch CocoaError.fileReadNoSuchFile { return Index() }
        let index = try JSONDecoder().decode(Index.self, from: data)
        guard Set(index.saved).count == index.saved.count,
              index.originalPath?.hasPrefix("/") != false,
              index.selected.map(index.saved.contains) ?? true else { throw CocoaError(.fileReadCorruptFile) }
        return index
    }

    private func ensureRoot() throws {
        if !fm.fileExists(atPath: root.path) {
            try fm.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        let attrs = try fm.attributesOfItem(atPath: root.path)
        guard attrs[.type] as? FileAttributeType == .typeDirectory else { throw CocoaError(.fileWriteNoPermission) }
        if attrs[.posixPermissions] as? Int != 0o700 {
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
        }
    }

    // Lock the stable directory, since an atomic index write replaces its inode.
    // Callers hold this across the whole read/modify/write, including T3 changes.
    func withLock<T>(_ body: () throws -> T) throws -> T {
        try ensureRoot()
        let fd = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw CocoaError(.fileLocking) }
        defer { close(fd) }
        let deadline = ContinuousClock.now + .milliseconds(250)
        while flock(fd, LOCK_EX | LOCK_NB) != 0 {
            guard (errno == EWOULDBLOCK || errno == EINTR), ContinuousClock.now < deadline else {
                throw CocoaError(.fileLocking)
            }
            usleep(5_000)
        }
        return try body()
    }

    func save(_ index: Index) throws {
        try ensureRoot()
        var index = index
        if index.originalPath == nil { index.originalPath = original.path }
        try JSONEncoder().encode(index).write(to: indexURL, options: .atomic)
    }

    func create() throws -> UUID {
        try ensureRoot()
        let id = UUID()
        try fm.createDirectory(at: root.appendingPathComponent(id.uuidString),
                               withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        return id
    }

    func home(for id: UUID?) throws -> URL {
        guard let id else { return original }
        let url = root.appendingPathComponent(id.uuidString)
        let values = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
        guard values.isDirectory == true, values.isSymbolicLink == false,
              url.resolvingSymlinksInPath().path != original.resolvingSymlinksInPath().path else {
            throw CocoaError(.fileReadNoPermission)
        }
        return url
    }

    @discardableResult
    func discardUnfinished(_ id: UUID) -> Bool {
        guard let index = try? load(), !index.saved.contains(id), let url = try? home(for: id) else { return false }
        let directory = url.resolvingSymlinksInPath().pathComponents
        for path in [original.path, index.originalPath].compactMap({ $0 }) {
            let home = URL(fileURLWithPath: path).resolvingSymlinksInPath()
            guard !home.pathComponents.starts(with: directory) else { return false }
        }
        do {
            try fm.removeItem(at: url)
            return true
        } catch { return false }
    }

    /// Reserve a 5-hour timer-start attempt on disk before launching `codex exec`.
    func reserveTimerStart(identifier: String, now: Date = Date()) throws -> Bool {
        try withLock {
            let url = root.appendingPathComponent("timer_attempts.json")
            var attempts: [String: Date] = [:]
            if fm.fileExists(atPath: url.path) {
                attempts = try JSONDecoder().decode([String: Date].self, from: Data(contentsOf: url))
            }
            attempts = attempts.filter { now.timeIntervalSince($0.value) < 5 * 3600 }
            let digest = SHA256.hash(data: Data(identifier.utf8)).map { String(format: "%02x", $0) }.joined()
            guard attempts[digest] == nil else { return false }
            attempts[digest] = now
            let data = try JSONEncoder().encode(attempts)
            try data.write(to: url, options: .atomic)
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            return true
        }
    }

    // Terminal may inherit a different CODEX_HOME from its shell startup files.
    func launchHome() throws -> URL {
        try withLock {
            let index = try load()
            if let selected = index.selected { return try home(for: selected) }
            if let path = index.originalPath { return URL(fileURLWithPath: path) }
            return original
        }
    }

    // A separate process resolves the selection once, so existing CLI sessions
    // never move to another account when the user clicks Switch.
    func runCLI(arguments: [String]) -> Never {
        do {
            let home = try launchHome()
            var environment = ProcessInfo.processInfo.environment
            guard let binary = CodexTransport.resolveBinary(environment: &environment) else {
                throw CocoaError(.fileNoSuchFile)
            }
            CodexTransport.configure(&environment, home: home)
            let argv = ([binary.path] + arguments).map { strdup($0) } + [nil]
            let envp = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
            _ = execve(binary.path, argv, envp)
        } catch {}
        fputs("Could not open the selected Codex profile. Check the CLI and refresh GravityBar.\n", stderr)
        exit(1)
    }
}
