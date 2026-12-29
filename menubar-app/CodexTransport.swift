import Foundation

// The caller owns the session on the main queue. A Process identifies one
// connection, so late reads and exits cannot affect a subsequent start.
final class CodexTransport {
    private enum Failure: String, LocalizedError {
        case missing = "Codex CLI was not found. Install the official Codex CLI and try again."
        case launch = "Could not start the Codex app server."
        case running = "The Codex app server is already running."
        case disconnected = "The Codex app server disconnected."
        case cancelled = "The Codex request was cancelled."
        case timeout = "The Codex app server did not respond in time."
        case invalid = "The Codex app server sent an invalid response."
        case unsupported = "Update the Codex CLI to use this feature."
        case rejected = "The Codex app server could not complete the request."

        var errorDescription: String? { rawValue }
    }

    var onNotification: ((String, [String: Any]) -> Void)?
    var onExit: (() -> Void)?

    private let executable: URL?
    private let writer = DispatchQueue(label: "GravityBar.CodexTransport.write")
    private let workers = DispatchGroup()
    private var startup: (token: Progress, completion: (Result<Void, Error>) -> Void)?
    private var process: Process?
    private var buffer = Data()
    private var nextID = 0
    private var pending: [Int: (Result<[String: Any], Error>) -> Void] = [:]

    private let home: URL

    init(home: URL, executable: URL? = nil) {
        self.home = home
        self.executable = executable
    }

    // Finder-launched apps normally have only the system directories in PATH.
    // An npm launcher also needs the matching node binary on its own PATH.
    private static let binaries = NSCache<NSArray, NSURL>()

    static func resolveBinary(environment: inout [String: String], executable: URL? = nil) -> URL? {
        let files = FileManager.default
        let home = files.homeDirectoryForCurrentUser.path
        var paths = (environment["PATH"] ?? "").split(separator: ":").map(String.init)
        paths += ["/opt/homebrew/bin", "/usr/local/bin", "\(home)/.local/bin",
                  "\(home)/.npm-global/bin", "\(home)/.volta/bin", "\(home)/.bun/bin",
                  "\(home)/.asdf/shims", "\(home)/.local/share/mise/shims"]
        if let prefix = environment["NPM_CONFIG_PREFIX"] { paths.append(prefix + "/bin") }
        paths += ["/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        paths.removeAll { !$0.hasPrefix("/") }
        let nvm = (environment["NVM_DIR"] ?? home + "/.nvm") + "/versions/node"
        func resolve(_ name: String) -> URL? {
            let key = (paths + [nvm, name]) as NSArray
            if let cached = binaries.object(forKey: key) as URL?,
               files.isExecutableFile(atPath: cached.path), !cached.hasDirectoryPath { return cached }
            func find(in directories: [String]) -> URL? {
                directories.lazy.map { URL(fileURLWithPath: $0 + "/" + name) }
                    .first { files.isExecutableFile(atPath: $0.path) && !$0.hasDirectoryPath }
            }
            var found = find(in: paths)
            if found == nil, nvm.hasPrefix("/"), let versions = try? files.contentsOfDirectory(atPath: nvm) {
                let newestFirst = versions.sorted { $0.compare($1, options: .numeric) == .orderedDescending }
                found = find(in: newestFirst.map { "\(nvm)/\($0)/bin" })
            }
            if let found { binaries.setObject(found as NSURL, forKey: key) }
            return found
        }
        guard let binary = executable ?? resolve("codex") else { return nil }
        paths.insert(binary.deletingLastPathComponent().path, at: 0)
        // A custom npm prefix may contain only the JS launcher, with Node in nvm.
        if executable == nil, binary.resolvingSymlinksInPath().pathExtension == "js",
           let node = resolve("node") {
            paths.append(node.deletingLastPathComponent().path)
        }
        environment["PATH"] = paths.joined(separator: ":")
        return binary
    }

    static func configure(_ environment: inout [String: String], home: URL) {
        environment["CODEX_HOME"] = home.path
        // Inherited login overrides must not mask the account in this home.
        for name in ["CODEX_ACCESS_TOKEN", "CODEX_API_KEY", "OPENAI_API_KEY"] {
            environment.removeValue(forKey: name)
        }
    }

    func start(_ completion: @escaping (Result<Void, Error>) -> Void) {
        guard process == nil, startup == nil else { return completion(.failure(Failure.running)) }
        let token = Progress(totalUnitCount: 1)
        startup = (token, completion)
        workers.enter()
        DispatchQueue.global(qos: .userInitiated).async { [weak self, home, executable, workers, writer] in
            let result = Self.launch(home: home, executable: executable, token: token, workers: workers)
            if case .failure = result { workers.leave() }
            DispatchQueue.main.async { [weak self] in
                guard let self, let startup = self.startup, startup.token === token else {
                    // Cancellation may have raced with Process.run().
                    if case .success(let task) = result { Self.shutdown(task, writer: writer) }
                    return
                }
                self.startup = nil
                switch result {
                case .failure(let error): startup.completion(.failure(error))
                case .success(let task): self.initialize(task, completion: startup.completion)
                }
            }
        }
    }

    private static func launch(home: URL, executable: URL?, token: Progress,
                               workers: DispatchGroup) -> Result<Process, Failure> {
        guard !token.isCancelled else { return .failure(.cancelled) }
        var environment = ProcessInfo.processInfo.environment
        guard let binary = Self.resolveBinary(environment: &environment, executable: executable)
        else { return .failure(.missing) }
        Self.configure(&environment, home: home)

        let task = Process()
        task.executableURL = binary
        task.arguments = ["app-server"] // stdio JSONL is the default transport.
        task.currentDirectoryURL = URL(fileURLWithPath: "/", isDirectory: true)
        environment["PWD"] = "/"
        task.environment = environment
        let input = Pipe()
        let output = Pipe()
        task.standardInput = input
        task.standardOutput = output
        // Both server logs and RPC errors can contain sensitive values.
        task.standardError = FileHandle.nullDevice
        guard fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) != -1 else {
            return .failure(.launch)
        }
        guard !token.isCancelled else { return .failure(.cancelled) }
        task.terminationHandler = { _ in workers.leave() }
        do {
            try task.run()
            return .success(task)
        } catch {
            return .failure(.launch)
        }
    }

    private func initialize(_ task: Process, completion: @escaping (Result<Void, Error>) -> Void) {
        process = task
        // Normally EOF delivers the final response. A descendant may keep stdout open.
        workers.notify(queue: .main) { [weak self, weak task] in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self, weak task] in
                guard let self, let task, self.process === task else { return }
                self.finish(.disconnected)
            }
        }
        (task.standardOutput as? Pipe)?.fileHandleForReading.readabilityHandler = { [weak self, weak task] handle in
            let chunk = handle.availableData
            if chunk.isEmpty { handle.readabilityHandler = nil }
            DispatchQueue.main.async { [weak self, weak task] in
                guard let self, let task, self.process === task else { return }
                if chunk.isEmpty { self.finish(.disconnected) }
                else { self.receive(chunk, from: task) }
            }
        }

        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        let info = ["name": "gravitybar", "title": "GravityBar", "version": version]
        request("initialize", params: ["clientInfo": info]) { [weak self, weak task] result in
            switch result {
            case .failure(let error):
                if let task, self?.process === task { self?.stop() }
                completion(.failure(error))
            case .success:
                self?.send(["method": "initialized"])
                completion(.success(()))
            }
        }
    }

    func request(_ method: String, params: [String: Any],
                 completion: @escaping (Result<[String: Any], Error>) -> Void) {
        guard process != nil else { return completion(.failure(Failure.disconnected)) }
        nextID += 1
        let id = nextID
        pending[id] = completion
        DispatchQueue.main.asyncAfter(deadline: .now() + (method == "initialize" ? 15 : 30)) { [weak self] in
            guard let self, self.pending[id] != nil else { return }
            self.finish(.timeout)
        }
        send(["id": id, "method": method, "params": params])
    }

    private func send(_ message: [String: Any]) {
        guard let task = process, let input = task.standardInput as? Pipe else { return }
        guard JSONSerialization.isValidJSONObject(message),
              let data = try? JSONSerialization.data(withJSONObject: message) else {
            return finish(.rejected)
        }
        writer.async { [weak self, weak task] in
            do {
                try input.fileHandleForWriting.write(contentsOf: data + [0x0a])
            } catch {
                DispatchQueue.main.async { [weak self, weak task] in
                    guard let self, let task, self.process === task else { return }
                    self.finish(.disconnected)
                }
            }
        }
    }

    private func receive(_ chunk: Data, from task: Process) {
        // Split bytes before decoding, since a read can end inside a UTF-8 scalar.
        buffer.append(chunk)
        let maxLine = 4 * 1024 * 1024
        while process === task, let end = buffer.firstIndex(of: 0x0a) {
            let line = buffer[..<end]
            buffer.removeSubrange(...end)
            guard !line.isEmpty else { continue }
            guard line.count <= maxLine,
                  let message = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else {
                return finish(.invalid)
            }
            if let method = message["method"] as? String {
                if let id = message["id"] {
                    // Server-initiated requests are unsupported. Never approve one.
                    send(["id": id, "error": ["code": -32601, "message": "Method not found"]])
                } else {
                    onNotification?(method, message["params"] as? [String: Any] ?? [:])
                }
            } else if let id = message["id"] as? Int, let completion = pending.removeValue(forKey: id) {
                if let error = message["error"] as? [String: Any] {
                    completion(.failure(error["code"] as? Int == -32601 ? Failure.unsupported : Failure.rejected))
                } else if let result = message["result"] as? [String: Any] {
                    completion(.success(result))
                } else if message["result"] is NSNull {
                    completion(.success([:]))
                } else {
                    completion(.failure(Failure.invalid))
                }
            }
        }
        if buffer.count > maxLine { finish(.invalid) }
    }

    func stop() { finish(.cancelled) }

    // The process may already be detached from this transport inside a failure
    // callback. Only actual exit (or a failed launch) releases the home.
    func stopAfterExit(_ callback: @escaping () -> Void) {
        stop()
        workers.notify(queue: .main, execute: callback)
    }

    private func finish(_ reason: Failure) {
        if let startup {
            self.startup = nil
            startup.token.cancel()
            startup.completion(.failure(reason))
            return
        }
        guard let task = process else { return }
        process = nil
        buffer = Data()
        let callbacks = pending.values
        pending.removeAll()
        let exit = reason == .cancelled ? nil : onExit
        Self.shutdown(task, writer: writer)
        for callback in callbacks { callback(.failure(reason)) }
        exit?()
    }

    private static func shutdown(_ task: Process, writer: DispatchQueue) {
        (task.standardOutput as? Pipe)?.fileHandleForReading.readabilityHandler = nil
        if let input = task.standardInput as? Pipe {
            writer.async { try? input.fileHandleForWriting.close() }
        }
        if task.isRunning {
            task.terminate()
            DispatchQueue.global().asyncAfter(deadline: .now() + 1) {
                if task.isRunning { kill(task.processIdentifier, SIGKILL) }
            }
        }
    }

    deinit {
        startup?.token.cancel()
        if let process { Self.shutdown(process, writer: writer) }
    }
}
