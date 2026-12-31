import AppKit
import Combine

// Codex owns the loopback listener, OAuth exchange and credential storage.
// Only keep the display information for the current sign-in attempt.
struct CodexLogin {
    let id: String
    let url: URL
    let code: String?

    init?(result: [String: Any], device: Bool) {
        guard result["type"] as? String == (device ? "chatgptDeviceCode" : "chatgpt"),
              let id = result["loginId"] as? String, !id.isEmpty,
              let value = result[device ? "verificationUrl" : "authUrl"] as? String,
              let url = URL(string: value), url.scheme == "https",
              url.host == "auth.openai.com", url.user == nil, url.password == nil,
              url.port == nil || url.port == 443 else { return nil }
        if device {
            guard let code = result["userCode"] as? String, !code.isEmpty else { return nil }
            self.code = code
        } else {
            self.code = nil
        }
        self.id = id
        self.url = url
    }
}

@MainActor
final class CodexModel: ObservableObject {
    @Published private(set) var profiles: [CodexProfile] = []
    @Published private(set) var selectedID: UUID?
    @Published private(set) var login: CodexLogin?
    @Published private(set) var error: String?
    @Published private(set) var refreshing = false
    @Published private(set) var signingIn = false
    @Published private(set) var syncT3 = false
    @Published private(set) var syncIssue: String?
    @Published private(set) var showT3 = false
    @Published var timerStartStatus: String?

    var busy: Bool { refreshing || signingIn }
    var canStartLogin: Bool {
        !shuttingDown && rpc == nil && !signingIn && !profiles.isEmpty
            && (!refreshing || profiles.allSatisfy { $0.checked || $0.issue != nil })
    }
    var onNotice: ((String) -> Void)?
    var timerStartEnabled: () -> Bool = { false }
    private let store: CodexProfiles
    private let t3: CodexT3Sync
    private let makeRPC: (URL) -> CodexTransport
    private let runTimerPrompt: (URL, @escaping (Result<Void, Error>) -> Void) -> Void
    private let reader: CodexRefresh
    private let now: () -> Date
    private var nextRead: [UUID?: Date] = [:]
    private var lastObservations: [UUID?: CodexTimerCheck.Observation] = [:]
    private var timerInFlight = Set<UUID?>()
    private var rpc: CodexTransport?
    private var timeout: DispatchWorkItem?
    private var copiedChange: Int?
    private var pending: UUID?
    private let cleanup = DispatchGroup()
    private var shuttingDown = false
    private var scheduled = false

    var selected: CodexProfile? { profiles.first { $0.id == selectedID } }
    var account: CodexAccount? { selected?.account }
    var quota: CodexQuota? { selected?.quota }

    init(store: CodexProfiles = CodexProfiles(), t3: CodexT3Sync = .local,
         now: @escaping () -> Date = Date.init,
         makeRPC: @escaping (URL) -> CodexTransport = { CodexTransport(home: $0) },
         runTimerPrompt: @escaping (URL, @escaping (Result<Void, Error>) -> Void) -> Void = { home, done in
             CodexTransport.runTimerPrompt(home: home, completion: done)
         }) {
        self.store = store
        self.t3 = t3
        self.now = now
        self.makeRPC = makeRPC
        self.runTimerPrompt = runTimerPrompt
        reader = CodexRefresh(store: store, makeRPC: makeRPC)
    }

    func scheduleRefresh() {
        guard !scheduled else { return }
        scheduled = true
        DispatchQueue.main.async { [weak self] in
            self?.scheduled = false
            self?.refreshIfDue()
        }
    }

    func refreshIfDue() { refresh(force: false) }
    func refresh() { refresh(force: true) }

    /// When the user turns on the 5h Codex timer, immediately recheck any 100%-5h profile
    /// whose prior observation is already at least 15 seconds old instead of waiting 5 minutes.
    func triggerTimerCheckIfEligible() {
        guard !shuttingDown, timerStartEnabled() else { return }
        let timestamp = now()
        var triggered = false
        for (id, obs) in lastObservations {
            if obs.quota.fiveHourWindow?.remaining == 100,
               timestamp.timeIntervalSince(obs.observedAt) >= 15 {
                nextRead.removeValue(forKey: id)
                triggered = true
            }
        }
        if triggered { scheduleRefresh() }
    }

    private func refresh(force: Bool) {
        guard !shuttingDown, rpc == nil, !busy else { return }
        do {
            let index = try store.withLock {
                var index = try store.load()
                if index.originalPath == nil {
                    index.originalPath = store.original.path
                    try store.save(index)
                }
                return index
            }
            guard index.originalPath == store.original.path else { throw CodexT3Sync.Failure.changed }
            let ids = [nil] + index.saved.map(Optional.some)
            let timestamp = now()
            var due = ids.filter { force || (nextRead[$0] ?? .distantPast) <= timestamp }
            if selectedID != index.selected { selectedID = index.selected }
            if syncT3 != (index.t3Link != nil) { syncT3 = index.t3Link != nil }
            let visible = syncT3 || t3.available
            if visible != showT3 { showT3 = visible }
            checkSync()
            if profiles.map(\.id) != ids {
                let old = Dictionary(uniqueKeysWithValues: profiles.map { ($0.id, $0) })
                profiles = ids.map { old[$0] ?? CodexProfile(id: $0) }
                let known = Set(ids)
                nextRead = nextRead.filter { known.contains($0.key) }
                lastObservations = lastObservations.filter { known.contains($0.key) }
            }
            guard !due.isEmpty else { return }
            // A prior read may describe a different account after an external CLI login.
            let checking = Set(due)
            // Only a completed read earns a new cache deadline.
            for id in due { nextRead.removeValue(forKey: id) }
            profiles = profiles.map { row in
                guard checking.contains(row.id) else { return row }
                var row = row
                row.checked = false
                row.issue = nil
                return row
            }
            if let i = due.firstIndex(of: selectedID) { due.swapAt(0, i) }
            let rows = Dictionary(uniqueKeysWithValues: ids.enumerated().map { ($1, $0) })
            error = nil
            refreshing = true
            reader.start(ids: due, onUpdate: { [weak self] profile, finished in
                guard let self, let i = rows[profile.id] else { return }
                var row = profile
                if finished {
                    self.recordRead(row)
                } else if row.account == self.profiles[i].account {
                    row.quota = self.profiles[i].quota
                }
                self.profiles[i] = row
            }, onFinish: { [weak self] in self?.refreshing = false })
        } catch {
            self.error = "Couldn’t read saved Codex profiles. Your accounts are unchanged."
        }
    }

    private func recordRead(_ row: CodexProfile) {
        let timestamp = now()
        nextRead[row.id] = timestamp.addingTimeInterval(row.issue == nil ? 300 : 30)
        guard row.issue == nil, let account = row.account, let quota = row.quota else { return }
        let previous = lastObservations[row.id]
        lastObservations[row.id] = CodexTimerCheck.Observation(quota: quota, observedAt: timestamp)
        guard !shuttingDown, timerStartEnabled(), !timerInFlight.contains(row.id),
              CodexTimerCheck.canStart(account: account, quota: quota, previous: previous, now: timestamp) else { return }
        startTimerIfNeeded(for: row, account: account, now: timestamp)
    }

    private func startTimerIfNeeded(for row: CodexProfile, account: CodexAccount, now timestamp: Date) {
        let idKey = CodexTimerCheck.accountIdentifier(account: account, profileID: row.id)
        do {
            guard try store.reserveTimerStart(identifier: idKey, now: timestamp) else { return }
        } catch {
            timerStartStatus = "Could not save Codex timer state. No message sent."
            return
        }
        guard !shuttingDown, timerStartEnabled() else { return }
        let home: URL
        do { home = try store.home(for: row.id) }
        catch {
            timerStartStatus = "\(row.title) · Codex profile folder unavailable."
            return
        }
        let profileID = row.id
        let title = row.title
        timerInFlight.insert(profileID)
        timerStartStatus = "\(title) · Sending a short Codex prompt…"
        runTimerPrompt(home) { [weak self] result in
            guard let self else { return }
            self.timerInFlight.remove(profileID)
            guard !self.shuttingDown else { return }
            switch result {
            case .failure(let err):
                self.timerStartStatus = "\(title) · \(err.localizedDescription)"
            case .success:
                self.timerStartStatus = "\(title) · 5h timer started (\(self.now().formatted(date: .omitted, time: .shortened)))"
                self.nextRead.removeValue(forKey: profileID)
                self.scheduleRefresh()
            }
        }
    }

    // A missing previously selected folder must not prevent switching away.
    private func path(for id: UUID?) -> String {
        id.map { store.root.appendingPathComponent($0.uuidString).path } ?? store.original.path
    }

    private func checkSync() {
        var issue: String?
        if syncT3 {
            do { try t3.check(expected: path(for: selectedID)) }
            catch { issue = error.localizedDescription + " Turn off sync to switch locally." }
        }
        if issue != syncIssue { syncIssue = issue }
    }

    private func currentIndex() throws -> CodexProfiles.Index {
        let index = try store.load()
        guard index.selected == selectedID, (index.t3Link != nil) == syncT3,
              index.originalPath == store.original.path else { throw CodexT3Sync.Failure.changed }
        return index
    }

    // Call under the store lock, so launchers cannot see an intermediate selection.
    private func commit(_ next: CodexProfiles.Index, replacing old: CodexProfiles.Index) throws {
        let before = old.t3Link.map { _ in path(for: old.selected) }
        let after = try next.t3Link.map { _ in try store.home(for: next.selected).path }
        try store.save(next)
        do {
            if let link = old.t3Link ?? next.t3Link {
                try t3.update(expected: before ?? link.previousHome, target: after ?? link.previousHome)
            }
        } catch {
            guard (try? store.load()) == next, (try? store.save(old)) != nil else {
                throw CodexT3Sync.Failure.recovery
            }
            throw error
        }
        selectedID = next.selected
        syncT3 = next.t3Link != nil
        syncIssue = nil
        error = nil
    }

    func setT3Sync(_ enabled: Bool) {
        guard !shuttingDown, pending == nil, !signingIn, enabled != syncT3 else { return }
        do {
            let localOnly = try store.withLock {
                let old = try currentIndex()
                var next = old
                next.t3Link = enabled ? try t3.link(original: store.original) : nil
                if !enabled {
                    do { try t3.check(expected: path(for: old.selected)) }
                    catch {
                        // Respect edits made outside GravityBar, including an unavailable provider.
                        try store.save(next)
                        syncT3 = false
                        syncIssue = nil
                        self.error = nil
                        return true
                    }
                }
                try commit(next, replacing: old)
                return false
            }
            if localOnly { onNotice?("Sync disabled locally. T3 Code settings were left unchanged.") }
            else { onNotice?(enabled ? "T3 Code sync enabled" : "T3 Code sync disabled") }
        } catch {
            checkSync()
            self.error = (error as? CodexT3Sync.Failure)?.localizedDescription ?? "Couldn’t change T3 Code sync."
        }
    }

    func select(_ id: UUID?) {
        guard !shuttingDown, !signingIn, pending == nil, id != selectedID,
              let row = profiles.first(where: { $0.id == id }), row.account != nil, row.checked else { return }
        do {
            try store.withLock {
                let old = try currentIndex()
                guard id.map(old.saved.contains) ?? true else { throw CodexT3Sync.Failure.changed }
                _ = try store.home(for: id)
                var next = old
                next.selected = id
                try commit(next, replacing: old)
            }
            onNotice?(syncT3 ? "Switched in GravityBar and T3 Code" : "Switched to " + row.title)
        } catch {
            checkSync()
            self.error = (error as? CodexT3Sync.Failure)?.localizedDescription
                ?? "Couldn’t select this account. Refresh and try again."
        }
    }

    func openCodex() {
        guard selected?.checked == true, account != nil,
              let index = try? store.load(), index.selected == selectedID,
              let url = Bundle.main.url(forResource: "Open Codex", withExtension: "command"),
              NSWorkspace.shared.open(url) else {
            error = "Couldn’t open Codex in Terminal. Refresh and try again."
            return
        }
    }

    func startLogin(device: Bool) {
        guard canStartLogin else { return }
        let id: UUID
        do {
            id = try store.withLock {
                _ = try currentIndex()
                return try store.create()
            }
        } catch {
            self.error = "Couldn’t create a separate Codex profile. Your existing login is unchanged."
            return
        }
        if refreshing {
            reader.cancel()
            refreshing = false
        }
        pending = id
        error = nil
        connect(id: id) { model, client in
            let type = device ? "chatgptDeviceCode" : "chatgpt"
            client.request("account/login/start", params: ["type": type]) { [weak model, weak client] result in
                guard let model, let client, model.rpc === client else { return }
                guard case .success(let data) = result, let login = CodexLogin(result: data, device: device) else {
                    model.finish(device
                        ? "Couldn’t start device sign-in. Check that device codes are enabled or use the browser."
                        : "Couldn’t start browser sign-in. Update Codex CLI or try another device.")
                    return
                }
                model.login = login
                model.signingIn = false
                let expiry = DispatchWorkItem { [weak model, weak client] in
                    guard let client, model?.rpc === client else { return }
                    model?.cancelLogin(expired: true)
                }
                model.timeout = expiry
                DispatchQueue.main.asyncAfter(deadline: .now() + 15 * 60, execute: expiry)
            }
        }
    }

    func openLogin() {
        guard let login else { return }
        error = NSWorkspace.shared.open(login.url) ? nil : "Couldn’t open the browser. Try Copy Link."
    }

    func copyLink() {
        if let login { copy(login.url.absoluteString, message: "Sign-in link copied") }
    }

    func copyCode() {
        if let code = login?.code { copy(code, message: "Device code copied") }
    }

    private func copy(_ value: String, message: String) {
        let board = NSPasteboard.general
        let item = NSPasteboardItem()
        item.setString(value, forType: .string)
        item.setData(Data(), forType: .init("org.nspasteboard.ConcealedType"))
        board.clearContents()
        guard board.writeObjects([item]) else {
            error = "Couldn’t copy to the clipboard."
            return
        }
        copiedChange = board.changeCount
        error = nil
        onNotice?(message)
    }

    func cancelLogin() { cancelLogin(expired: false) }

    private func cancelLogin(expired: Bool) {
        guard let login, let client = rpc else { return }
        clearLogin()
        signingIn = true
        let message = expired ? "Sign-in expired. Start again to get a new link." : nil
        client.request("account/login/cancel", params: ["loginId": login.id]) { [weak self, weak client] _ in
            guard let self, let client, self.rpc === client else { return }
            self.finish(message)
        }
        // Closing this stdio server also shuts down its pending sign-in.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self, weak client] in
            guard let self, let client, self.rpc === client else { return }
            self.finish(message)
        }
    }

    func shutdown(onFinish: (() -> Void)? = nil) {
        shuttingDown = true
        cleanup.enter()
        reader.cancel { [cleanup] in cleanup.leave() }
        refreshing = false
        if rpc != nil { finish() }
        signingIn = false
        if let onFinish { cleanup.notify(queue: .main, execute: onFinish) }
    }

    // Each app-server has one immutable home. Login is only dispatched for
    // the newly allocated profile, never to a previously signed-in account.
    private func connect(id: UUID, _ action: @escaping (CodexModel, CodexTransport) -> Void) {
        let home: URL
        do { home = try store.home(for: id) }
        catch { return finish("Codex profile folder unavailable.") }
        let client = makeRPC(home)
        rpc = client
        signingIn = true
        client.onExit = { [weak self, weak client] in
            guard let self, let client, self.rpc === client else { return }
            self.finish("Codex CLI stopped unexpectedly. Please retry.")
        }
        client.onNotification = { [weak self, weak client] method, params in
            guard let self, let client, self.rpc === client,
                  method == "account/login/completed", let login = self.login,
                  params["loginId"] as? String == login.id, id == self.pending else { return }
            guard params["success"] as? Bool == true else {
                self.finish("Codex sign-in didn’t complete. Start again to get a new link.")
                return
            }
            self.clearLogin()
            self.error = nil
            self.signingIn = true
            self.readAccount(client, id: id)
        }
        client.start { [weak self, weak client] result in
            guard let self, let client, self.rpc === client else { return }
            switch result {
            case .success: action(self, client)
            case .failure(let error): self.finish(error.localizedDescription)
            }
        }
    }

    private func saveNew(_ id: UUID, account: CodexAccount) throws {
        try store.withLock {
            var index = try store.load()
            // Never replace an unknown or temporarily unreadable selection.
            let autoSelect = index.saved.isEmpty && selectedID == nil && selected?.checked == true
                && selected?.account == nil && (index.t3Link != nil) == syncT3
            index.saved.append(id)
            try store.save(index)
            pending = nil
            profiles.append(CodexProfile(id: id, account: account, checked: true))
            if autoSelect {
                var next = index
                next.selected = id
                do { try commit(next, replacing: index) }
                catch {
                    checkSync()
                    self.error = "Account saved. Couldn’t switch automatically. Check T3 Code and retry."
                }
            }
        }
        if error == nil { onNotice?("Codex account added") }
    }

    private func readAccount(_ client: CodexTransport, id: UUID) {
        client.request("account/read", params: ["refreshToken": false]) { [weak self, weak client] result in
            guard let self, let client, self.rpc === client, self.pending == id else { return }
            guard let data = try? result.get(), let current = CodexAccount(result: data), current.isChatGPT else {
                return self.finish("Codex didn’t confirm a new ChatGPT account.")
            }
            if self.profiles.contains(where: { $0.account?.matches(current) == true }) {
                return self.finish("That account is already saved. Select it in the list.")
            }
            do { try self.saveNew(id, account: current) }
            catch { return self.finish("Couldn’t save this account. Existing accounts are unchanged.") }
            self.signingIn = false
            self.refreshing = true
            client.request("account/rateLimits/read", params: ["excludeResetCreditDetails": true]) {
                [weak self, weak client] result in
                guard let self, let client, self.rpc === client,
                      let i = self.profiles.firstIndex(where: { $0.id == id }) else { return }
                switch result {
                case .success(let data): self.profiles[i].quota = CodexQuota(result: data)
                case .failure: self.profiles[i].issue = "Usage limits unavailable"
                }
                self.recordRead(self.profiles[i])
                self.finish()
            }
        }
    }

    private func clearLogin() {
        timeout?.cancel()
        timeout = nil
        login = nil
        if let copiedChange, NSPasteboard.general.changeCount == copiedChange {
            NSPasteboard.general.clearContents()
        }
        copiedChange = nil
    }

    private func finish(_ message: String? = nil) {
        let client = rpc
        rpc = nil
        clearLogin()
        refreshing = false
        if let message { error = message }
        guard let pending else {
            if let client {
                cleanup.enter()
                client.stopAfterExit { [cleanup] in cleanup.leave() }
            }
            signingIn = false
            return
        }
        self.pending = nil
        signingIn = true
        cleanup.enter()
        let discard = { [weak self, store, cleanup] in
            defer { cleanup.leave() }
            if (try? store.withLock({ store.discardUnfinished(pending) })) != true {
                self?.error = "Couldn’t remove the unfinished profile. Existing accounts are unchanged."
            }
            self?.signingIn = false
        }
        if let client { client.stopAfterExit(discard) }
        else { discard() }
    }
}
