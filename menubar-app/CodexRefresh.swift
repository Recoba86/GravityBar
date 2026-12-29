import Foundation

@MainActor
final class CodexRefresh {
    // A new read object distinguishes callbacks even when a cancelled batch
    // is immediately replaced by another check of the same home.
    @MainActor
    private final class Read {
        var profile: CodexProfile
        var client: CodexTransport?

        init(id: UUID?) { profile = CodexProfile(id: id) }
    }

    private let store: CodexProfiles
    private let makeRPC: (URL) -> CodexTransport
    private let folders = DispatchQueue(label: "GravityBar.CodexRefresh.folders", qos: .userInitiated)
    private var pending: ArraySlice<UUID?> = []
    private var active: [UUID?: Read] = [:]
    private var stopping = Set<UUID?>()
    private let exits = DispatchGroup()
    private var onUpdate: ((CodexProfile, Bool) -> Void)?
    private var onFinish: (() -> Void)?

    init(store: CodexProfiles, makeRPC: @escaping (URL) -> CodexTransport) {
        self.store = store
        self.makeRPC = makeRPC
    }

    // The second argument is false for an early identity, true for the final row.
    func start(ids: [UUID?], onUpdate: @escaping (CodexProfile, Bool) -> Void, onFinish: @escaping () -> Void) {
        cancel()
        var seen = Set<UUID?>()
        pending = ids.filter { seen.insert($0).inserted }[...]
        self.onUpdate = onUpdate
        self.onFinish = onFinish
        fillSlots()
    }

    func cancel(onExit: (() -> Void)? = nil) {
        pending = []
        onUpdate = nil
        onFinish = nil
        let reads = active.values
        active.removeAll()
        for read in reads { stop(read) }
        if let onExit { exits.notify(queue: .main, execute: onExit) }
    }

    // A cancelled process still owns its slot and home until it has exited.
    private func stop(_ read: Read) {
        guard let client = read.client else { return }
        let id = read.profile.id
        stopping.insert(id)
        exits.enter()
        client.stopAfterExit { [weak self, exits] in
            defer { exits.leave() }
            guard let self else { return }
            self.stopping.remove(id)
            self.fillSlots()
        }
    }

    private func fillSlots() {
        // Resolve folders in order off the UI thread. Each slot crosses an
        // async boundary even if folder validation or start fails immediately.
        while active.count + stopping.count < 2, let id = pending.first, !stopping.contains(id) {
            pending.removeFirst()
            let read = Read(id: id)
            active[id] = read
            folders.async { [store, weak self, weak read] in
                let home = try? store.home(for: id)
                DispatchQueue.main.async { [weak self, weak read] in
                    guard let self, let read, self.active[id] === read else { return }
                    guard let home else { return self.complete(read, issue: "Codex profile folder unavailable.") }
                    self.connect(read, home: home)
                }
            }
        }
        guard pending.isEmpty, active.isEmpty, stopping.isEmpty, let finish = onFinish else { return }
        pending = []
        onUpdate = nil
        onFinish = nil
        finish()
    }

    private func connect(_ read: Read, home: URL) {
        let id = read.profile.id
        let client = makeRPC(home)
        read.client = client
        client.onExit = { [weak self, weak read] in
            guard let self, let read, self.active[id] === read else { return }
            self.complete(read, issue: read.profile.checked
                ? "Usage limits unavailable" : "Codex CLI stopped unexpectedly. Please retry.")
        }
        client.start { [weak self, weak read] result in
            guard let self, let read, self.active[id] === read else { return }
            if case .failure(let error) = result {
                return self.complete(read, issue: error.localizedDescription)
            }
            self.readAccount(read)
        }
    }

    private func readAccount(_ read: Read) {
        let id = read.profile.id
        read.client?.request("account/read", params: ["refreshToken": false]) { [weak self, weak read] result in
            guard let self, let read, self.active[id] === read else { return }
            let data = try? result.get()
            let account = data.flatMap(CodexAccount.init)
            guard data?["account"] is NSNull || account != nil else {
                return self.complete(read, issue: "Couldn’t check the Codex account. Refresh to retry.")
            }
            read.profile = CodexProfile(id: id, account: account, checked: true)
            guard account?.isChatGPT == true else { return self.complete(read) }
            self.onUpdate?(read.profile, false)
            guard self.active[id] === read else { return }
            self.readQuota(read)
        }
    }

    private func readQuota(_ read: Read) {
        let id = read.profile.id
        read.client?.request("account/rateLimits/read", params: ["excludeResetCreditDetails": true]) {
            [weak self, weak read] result in
            guard let self, let read, self.active[id] === read else { return }
            guard case .success(let data) = result else {
                return self.complete(read, issue: "Usage limits unavailable")
            }
            read.profile.quota = CodexQuota(result: data)
            self.complete(read)
        }
    }

    private func complete(_ read: Read, issue: String? = nil) {
        active.removeValue(forKey: read.profile.id)
        stop(read)
        read.profile.issue = issue
        onUpdate?(read.profile, true)
        fillSlots()
    }
}
