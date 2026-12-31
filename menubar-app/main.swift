import Carbon
import Cocoa
import Combine
import Foundation
import SwiftUI
@preconcurrency import UserNotifications

// MARK: - Store (Native Keychain + official Antigravity CLI)

@MainActor
final class SwitcherStore: ObservableObject {
    static let quotaRefreshInterval: Duration = .seconds(5 * 60)

    @Published var accounts: [AccountItem] = []
    @Published var activeKey: String?
    @Published var hasActiveSession: Bool = false
    @Published var activeSessionUnsaved: Bool = false
    @Published var activeEmail: String?
    @Published var bestSwitchCandidate: String?
    @Published var isLoading: Bool = false
    @Published var isRefreshing: Bool = false
    @Published var switchingKey: String?
    @Published var errorMessage: String?
    @Published var toastMessage: String?
    let codex = CodexModel()
    @Published var screen: ActiveScreen = .accounts

    @Published var selectedIndex: Int = 0
    @Published var isKeyboardNavigating: Bool = false
    @Published var expandedKey: String?
    @Published var listMaxHeight = QuotaHelpers.listMaxHeight(screenHeight: nil)
    @Published var pendingConfirmKey: String?

    @Published var wizardStep: Int = 1
    @Published var wizardMode: AddAccountMode = .agyCli
    @Published var wizardNewLabel: String = ""
    @Published var wizardDetectedEmail: String?
    @Published var wizardAuthURL: URL?
    @Published var wizardAuthURLCopied: Bool = false
    @Published var wizardAuthCodeInput: String = ""
    @Published var wizardVerifyingCode: Bool = false
    @Published var wizardBusy: Bool = false

    @AppStorage("menuBarDisplayMode") var menuBarDisplayRaw: String = MenuBarDisplayMode.weeklyPercent.rawValue {
        didSet { onStatusUpdated?(lastPayload) }
    }
    @AppStorage("accountSortMode") var sortModeRaw: String = AccountSortMode.bestQuota.rawValue
    @AppStorage("accountPlanFilter") var planFilterRaw: String = AccountPlanFilter.all.rawValue
    @AppStorage("enableGlobalHotkey") var enableGlobalHotkey: Bool = true {
        didSet { onHotkeySettingChanged?(enableGlobalHotkey) }
    }
    @AppStorage("lowQuotaAlertsEnabled") var lowQuotaAlertsEnabled: Bool = true
    @AppStorage("expiringQuotaAlertsEnabled") var expiringQuotaAlertsEnabled: Bool = true
    @AppStorage("confirmBeforeSwitch") var confirmBeforeSwitch: Bool = false
    @AppStorage("playSounds") var playSounds: Bool = true
    @AppStorage("cliAutoStartGemini5h") var autoStartGemini5h = false {
        didSet { timerStartStatus = nil }
    }
    @AppStorage("codexAutoStart5h") var autoStartCodex5h = false {
        didSet {
            codex.timerStartStatus = nil
            if autoStartCodex5h { codex.triggerTimerCheckIfEligible() }
        }
    }
    @Published var timerStartStatus: String?
    @Published var quotaProgress: String?
    @Published var quotaErrors: [String: String] = [:]
    @Published private(set) var checkingInitialQuotas: Set<String> = []
    @Published var launchAtLogin: Bool = false

    let manifestStore: NativeManifestStore
    private let quotaExecutable: String?
    var onStatusUpdated: ((StatusPayload?) -> Void)?
    var onHotkeySettingChanged: ((Bool) -> Void)?
    var onRequestPopoverOpen: (() -> Void)?
    var onRequestPopoverClose: (() -> Void)?

    private var lastPayload: StatusPayload?
    private var statusRequestID = 0
    private var appliedStatusRequestID = 0
    private var lastQuotaCheckStartedAt: ContinuousClock.Instant?
    private var toastTask: Task<Void, Never>?
    private var copyFeedbackTask: Task<Void, Never>?
    private var wizardPollTask: Task<Void, Never>?
    private var agyTask: Task<Void, Never>?
    private var activeAgySession: OfficialAgyLoginSession?
    private var pendingOfficialToken: String?
    private var backedUpActiveTokenForWizard: String?
    private var wizardRun = UUID()
    private var desktopLoginPreparing = false
    private var wizardRestoration: Task<Bool, Never>?
    private var lastLowAlertKey: String?
    private var cancellables: Set<AnyCancellable> = []

    var menuBarDisplayMode: MenuBarDisplayMode {
        MenuBarDisplayMode(rawValue: menuBarDisplayRaw) ?? .weeklyPercent
    }

    var sortMode: AccountSortMode {
        AccountSortMode(rawValue: sortModeRaw) ?? .bestQuota
    }

    var sortedAccounts: [AccountItem] {
        sortMode.sort(accounts)
    }

    var planFilter: AccountPlanFilter {
        AccountPlanFilter(rawValue: planFilterRaw) ?? .all
    }

    /// The accounts shown in the main grid. Manage Accounts lists all of `sortedAccounts`.
    var visibleAccounts: [AccountItem] {
        planFilter.apply(sortedAccounts)
    }

    func setPlanFilter(_ filter: AccountPlanFilter) {
        planFilterRaw = filter.rawValue
        selectedIndex = 0
        isKeyboardNavigating = false
        pendingConfirmKey = nil
        if let expandedKey, !visibleAccounts.contains(where: { $0.key == expandedKey }) {
            self.expandedKey = nil
        }
    }

    private var launchAgentURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/com.m4tinbeigi.gravitybar.plist")
    }

    private var legacyLaunchAgentURLs: [URL] {
        let agentsDir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents")
        return [
            agentsDir.appendingPathComponent("com.m4tinbeigi.antigravitymenubar.plist"),
            agentsDir.appendingPathComponent("com.m4tinbeigi.antigravityswitcher.plist")
        ]
    }

    init(manifestStore: NativeManifestStore = NativeManifestStore(), quotaExecutable: String? = nil) {
        self.manifestStore = manifestStore
        self.quotaExecutable = quotaExecutable
        codex.onNotice = { [weak self] in self?.showToast($0) }
        codex.timerStartEnabled = { [weak self] in self?.autoStartCodex5h == true }
        Publishers.CombineLatest(codex.$profiles, codex.$selectedID)
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] _, _ in
                guard let self else { return }
                self.onStatusUpdated?(self.lastPayload)
            }
            .store(in: &cancellables)
        launchAtLogin = FileManager.default.fileExists(atPath: launchAgentURL.path)
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        let fm = FileManager.default
        for legacyURL in legacyLaunchAgentURLs {
            try? fm.removeItem(at: legacyURL)
        }
        if enabled {
            let appExec = "/Applications/GravityBar.app/Contents/MacOS/GravityBar"
            let execPath = fm.fileExists(atPath: appExec)
                ? appExec
                : (Bundle.main.executablePath ?? appExec)
            let plist: [String: Any] = [
                "Label": "com.m4tinbeigi.gravitybar",
                "ProgramArguments": [execPath],
                "RunAtLoad": true
            ]
            do {
                try fm.createDirectory(at: launchAgentURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
                try data.write(to: launchAgentURL, options: .atomic)
                launchAtLogin = true
            } catch {
                errorMessage = "Could not enable Launch at Login: \(error.localizedDescription)"
                launchAtLogin = false
            }
        } else {
            try? fm.removeItem(at: launchAgentURL)
            launchAtLogin = false
        }
    }

    func toggleExpanded(_ key: String) {
        expandedKey = expandedKey == key ? nil : key
    }

    func showToast(_ msg: String) {
        toastTask?.cancel()
        toastMessage = msg
        toastTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            if !Task.isCancelled {
                self?.toastMessage = nil
            }
        }
    }

    func playSystemSound(_ name: String) {
        guard playSounds else { return }
        NSSound(named: NSSound.Name(name))?.play()
    }

    /// Shows saved accounts with their last checked quotas. Never contacts Google.
    func loadInitial() async {
        guard !isRefreshing else { return }
        if accounts.isEmpty { isLoading = true }
        await fetchStatus()
    }

    func refreshIfDue() async {
        guard !accounts.isEmpty, screen != .addWizard, switchingKey == nil else { return }
        if let started = lastQuotaCheckStartedAt,
           started.duration(to: .now) < Self.quotaRefreshInterval { return }
        await refresh()
    }

    private var timerStartOptions: NativeQuotaFetcher.TimerStartOptions {
        .init(enabled: { [weak self] in
            guard let self else { return false }
            return self.autoStartGemini5h && self.screen != .addWizard && self.switchingKey == nil
        }, report: { [weak self] message in
            self?.timerStartStatus = message
        })
    }

    /// Checks each saved account and publishes each result as it arrives.
    func refresh() async {
        guard !isRefreshing else { return }
        let initialQuotaKeys = checkingInitialQuotas
        isRefreshing = true
        lastQuotaCheckStartedAt = .now
        defer {
            isRefreshing = false
            quotaProgress = nil
        }

        let store = manifestStore
        let executable = quotaExecutable
        let timerStart = timerStartOptions
        let progress: @Sendable (Int, Int) async -> Void = { [weak self] current, total in
            await self?.showQuotaProgress(current: current, total: total)
        }
        let update: @Sendable (String, String?) async -> Void = { [weak self] key, error in
            await self?.publishQuotaUpdate(for: key, error: error)
        }
        let result = await Task.detached {
            await NativeQuotaFetcher.loadStatusPayload(
                store: store, checkQuotas: true, includesAccount: { !initialQuotaKeys.contains($0) }, executable: executable,
                timerStart: timerStart, onProgress: progress, onAccountChecked: update
            )
        }.value

        quotaErrors.merge(result.errors) { _, latest in latest }
        await fetchStatus()
        if let payload = lastPayload, let key = payload.activeKey, result.checkedAccounts.contains(key) {
            evaluateLowQuotaNotification(payload)
        }
        if let payload = lastPayload {
            evaluateExpiringQuotaNotification(payload)
        }
    }

    private func showQuotaProgress(current: Int, total: Int) {
        quotaProgress = "Checking \(current)/\(total)…"
    }

    private func publishQuotaUpdate(for key: String, error: String?) async {
        quotaErrors[key] = error
        await fetchStatus()
    }

    private func checkInitialQuota(for key: String) {
        guard checkingInitialQuotas.insert(key).inserted else { return }
        if accounts.isEmpty {
            lastQuotaCheckStartedAt = .now
        }

        let store = manifestStore
        let executable = quotaExecutable
        let timerStart = timerStartOptions
        let check = Task.detached(priority: .userInitiated) {
            await NativeQuotaFetcher.loadStatusPayload(
                store: store, checkQuotas: true, includesAccount: { $0 == key }, executable: executable, timerStart: timerStart
            )
        }
        Task {
            let result = await check.value
            await publishQuotaUpdate(for: key, error: result.errors[key])
            checkingInitialQuotas.remove(key)
        }
    }

    private func fetchStatus() async {
        statusRequestID += 1
        let requestID = statusRequestID
        let store = manifestStore
        let result = await Task.detached(priority: .userInitiated) {
            await NativeQuotaFetcher.loadStatusPayload(store: store, checkQuotas: false)
        }.value

        guard requestID > appliedStatusRequestID else { return }
        appliedStatusRequestID = requestID
        isLoading = false
        applyPayload(result.payload)
    }

    private func applyPayload(_ payload: StatusPayload) {
        let previousOrder = visibleAccounts
        let selectedKey = isKeyboardNavigating && previousOrder.indices.contains(selectedIndex)
            ? previousOrder[selectedIndex].key : nil
        lastPayload = payload
        accounts = payload.accounts
        activeKey = payload.activeKey
        hasActiveSession = payload.hasActiveSession
        activeSessionUnsaved = payload.activeSessionUnsaved
        activeEmail = payload.activeEmail
        bestSwitchCandidate = payload.bestSwitchCandidate
        if let expandedKey, !visibleAccounts.contains(where: { $0.key == expandedKey }) {
            self.expandedKey = nil
        }
        if !accounts.isEmpty {
            isLoading = false
        }
        let updatedOrder = visibleAccounts
        if let selectedKey {
            if let index = updatedOrder.firstIndex(where: { $0.key == selectedKey }) {
                selectedIndex = index
            } else {
                isKeyboardNavigating = false
                selectedIndex = 0
            }
        } else if selectedIndex >= updatedOrder.count {
            selectedIndex = max(0, updatedOrder.count - 1)
        }
        onStatusUpdated?(payload)
    }

    private func evaluateLowQuotaNotification(_ payload: StatusPayload) {
        guard lowQuotaAlertsEnabled, Bundle.main.bundleIdentifier != nil else { return }
        guard let active = payload.accounts.first(where: { $0.isActive }) else { return }
        let minRem = QuotaHelpers.minRemaining(for: active.usage)
        guard minRem >= 0 else { return }

        if minRem < 15.0 {
            if lastLowAlertKey != active.key {
                lastLowAlertKey = active.key
                let title = "GravityBar · Quota Low (\(Int(minRem.rounded()))% left)"
                let body: String
                if let best = payload.bestSwitchCandidate {
                    body = "\(active.label) is running low. Click GravityBar or press ⌥⌘A to switch to \(best)."
                } else {
                    body = "\(active.label) has less than 15% quota remaining."
                }
                sendLocalNotification(title: title, body: body)
            }
        } else if minRem >= 25.0 && lastLowAlertKey == active.key {
            lastLowAlertKey = nil
        }
    }

    /// Runs only after a full quota check, for every account, and alerts once per weekly window.
    private func evaluateExpiringQuotaNotification(_ payload: StatusPayload) {
        guard expiringQuotaAlertsEnabled, Bundle.main.bundleIdentifier != nil else { return }
        let storageKey = "expiringQuotaAlerted"
        let now = Date()
        var alerted = UserDefaults.standard.dictionary(forKey: storageKey) as? [String: Double] ?? [:]
        let expiring = QuotaHelpers.expiringWeekly(accounts: payload.accounts, alerted: alerted, now: now)
        guard !expiring.isEmpty else { return }

        alerted = alerted.filter { $0.value >= now.timeIntervalSince1970 - 7 * 24 * 3600 }
        for item in expiring { alerted[item.account.key] = item.reset.timeIntervalSince1970 }
        UserDefaults.standard.set(alerted, forKey: storageKey)
        sendLocalNotification(
            title: "GravityBar · Weekly quota resets soon",
            body: QuotaHelpers.expiringWeeklyText(expiring.map(\.account), now: now),
            idPrefix: "ag_expiring_quota"
        )
    }

    private func sendLocalNotification(title: String, body: String, idPrefix: String = "ag_low_quota") {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            content.sound = .default
            let req = UNNotificationRequest(identifier: "\(idPrefix)_\(UUID().uuidString)", content: content, trigger: nil)
            UNUserNotificationCenter.current().add(req, withCompletionHandler: nil)
        }
    }

    func switchTo(_ key: String, forceConfirmed: Bool = false) async {
        guard switchingKey == nil else { return }
        if key == activeKey {
            pendingConfirmKey = nil
            playSystemSound("Tink")
            showToast("Already on \(key)")
            return
        }
        if confirmBeforeSwitch && !forceConfirmed {
            // The confirmation is drawn on the account's card, so a filter must not hide it.
            if !visibleAccounts.contains(where: { $0.key == key }) { setPlanFilter(.all) }
            pendingConfirmKey = (pendingConfirmKey == key) ? nil : key
            return
        }

        pendingConfirmKey = nil
        switchingKey = key
        errorMessage = nil

        let store = manifestStore
        let result: (Bool, String) = await Task.detached(priority: .userInitiated) {
            let manifest = store.loadManifest(migrate: true)
            guard let entry = manifest[key] else {
                return (false, "Account '\(key)' not found.")
            }
            guard let token = store.getAccountToken(entry) else {
                return (false, "Saved credential for '\(key)' is missing from Keychain.")
            }
            return NativeKeychain.setActiveToken(token, keychainPath: store.keychainPath)
        }.value

        if result.0 {
            let relaunched = await NativeAppRestarter.restartAntigravity()
            switchingKey = nil
            if relaunched {
                playSystemSound("Glass")
                showToast("Switched to \(key)")
            } else {
                errorMessage = "The active credential was updated. Open Antigravity to use \(key)."
            }
            await fetchStatus()
        } else {
            switchingKey = nil
            errorMessage = result.1.isEmpty ? "Failed to update Keychain." : result.1
        }
    }

    func saveCurrent(label: String?) async -> Bool {
        await saveSession(label: label)
    }

    private func saveSession(label: String?, cliToken: String? = nil, detectedEmail: String? = nil) async -> Bool {
        errorMessage = nil
        let store = manifestStore
        let result = await Task.detached(priority: .userInitiated) { () -> (ok: Bool, error: String, newKey: String?) in
            guard let token = cliToken ?? NativeKeychain.getActiveToken(keychainPath: store.keychainPath) else {
                return (false, "No active Antigravity session found in Keychain.", nil)
            }
            let email = detectedEmail
                ?? NativeQuotaFetcher.emailFromToken(token)
                ?? (cliToken == nil ? label?.trimmingCharacters(in: .whitespacesAndNewlines) : nil)
                ?? "antigravity-account"
            let saved = store.saveAccount(token: token, email: email, customLabel: label)
            if saved.ok, cliToken != nil {
                NativeKeychain.restoreActiveTokenIfMissing(token, keychainPath: store.keychainPath)
            }
            return saved
        }.value

        guard result.ok else {
            errorMessage = result.error
            return false
        }
        playSystemSound("Glass")
        showToast("Account saved to Keychain")
        if let key = result.newKey { checkInitialQuota(for: key) }
        await fetchStatus()
        return true
    }

    func removeAccount(_ key: String) async {
        errorMessage = nil
        let store = manifestStore
        let result = await Task.detached(priority: .userInitiated) {
            store.removeAccount(key: key)
        }.value
        if result.0 {
            playSystemSound("Submarine")
            showToast("Removed \(key)")
            await fetchStatus()
        } else {
            errorMessage = result.1
        }
    }

    func renameAccount(from oldKey: String, to newKey: String) async -> Bool {
        errorMessage = nil
        let store = manifestStore
        let result = await Task.detached(priority: .userInitiated) {
            store.renameAccount(oldKey: oldKey, newKey: newKey)
        }.value
        if result.0 {
            playSystemSound("Glass")
            showToast("Renamed to \(newKey.trimmingCharacters(in: .whitespacesAndNewlines))")
            await fetchStatus()
            return true
        } else {
            errorMessage = result.1
            return false
        }
    }

    func togglePin(_ account: AccountItem) async {
        let store = manifestStore
        let nextPin = !account.pinned
        let res = await Task.detached(priority: .userInitiated) {
            store.setPinned(key: account.key, pinned: nextPin)
        }.value
        if res.0 {
            await fetchStatus()
        } else {
            errorMessage = res.1
        }
    }

    func setPlanLabel(_ key: String, plan: String) async {
        let store = manifestStore
        let res = await Task.detached(priority: .userInitiated) {
            store.setPlanLabel(key: key, planLabel: plan)
        }.value
        if res.0 {
            showToast(plan.isEmpty ? "Plan set to Auto" : "Plan set to \(PlanTag.shortName(plan))")
            await fetchStatus()
        } else {
            errorMessage = res.1
        }
    }

    // MARK: - Add Account Wizard (Official Antigravity CLI --login + Desktop App Fallback)

    var hasOfficialAgyCLI: Bool {
        OfficialAgyLoginSession.findAgyExecutable() != nil
    }

    func beginWizard() {
        cancelWizardLogin()
        wizardStep = 1
        wizardMode = hasOfficialAgyCLI ? .agyCli : .antigravityIDE
        wizardNewLabel = ""
        wizardDetectedEmail = nil
        wizardAuthURL = nil
        wizardAuthURLCopied = false
        copyFeedbackTask?.cancel()
        copyFeedbackTask = nil
        wizardAuthCodeInput = ""
        wizardVerifyingCode = false
        pendingOfficialToken = nil
        backedUpActiveTokenForWizard = nil
        wizardBusy = false
        errorMessage = nil
        screen = .addWizard
    }

    func startOfficialAgyCLILogin() async {
        guard !wizardBusy, !desktopLoginPreparing else { return }
        cancelWizardLogin()
        let run = wizardRun
        wizardMode = .agyCli
        wizardBusy = true
        wizardAuthURL = nil
        wizardAuthURLCopied = false
        copyFeedbackTask?.cancel()
        copyFeedbackTask = nil
        wizardAuthCodeInput = ""
        wizardVerifyingCode = false
        errorMessage = nil
        _ = await wizardRestoration?.value
        guard run == wizardRun else { return }

        let session: OfficialAgyLoginSession
        do {
            session = try OfficialAgyLoginSession()
        } catch {
            wizardBusy = false
            errorMessage = error.localizedDescription
            return
        }

        activeAgySession = session
        wizardStep = 2

        agyTask = Task { @MainActor [weak self] in
            guard let self = self else { return }
            do {
                let authURL = try await session.waitForAuthorizationURL()
                guard !Task.isCancelled, self.activeAgySession === session else { return }
                self.wizardAuthURL = authURL
                self.wizardBusy = false
                if !NSWorkspace.shared.open(authURL) {
                    self.errorMessage = "Couldn't open the browser. Use Copy Link or Re-open Link to try again."
                }

                let res = try await session.waitForCompletion()
                guard !Task.isCancelled, self.activeAgySession === session else { return }
                self.activeAgySession = nil
                self.copyFeedbackTask?.cancel()
                self.copyFeedbackTask = nil
                self.wizardAuthURLCopied = false
                self.wizardVerifyingCode = false
                self.wizardBusy = false
                self.pendingOfficialToken = res.token
                self.wizardDetectedEmail = res.email
                self.wizardNewLabel = res.email
                self.wizardStep = 3
                self.playSystemSound("Hero")
                self.onRequestPopoverOpen?()
            } catch {
                guard !Task.isCancelled, self.activeAgySession === session else { return }
                self.activeAgySession = nil
                self.copyFeedbackTask?.cancel()
                self.copyFeedbackTask = nil
                self.wizardAuthURLCopied = false
                self.wizardBusy = false
                self.wizardVerifyingCode = false
                self.wizardStep = 1
                self.errorMessage = error.localizedDescription
                self.onRequestPopoverOpen?()
            }
        }
    }

    func reopenOfficialAgyURL() {
        if let url = wizardAuthURL {
            errorMessage = NSWorkspace.shared.open(url) ? nil : "Couldn't open the Google sign-in link. Use Copy Link to open it manually."
        }
    }

    func copyOfficialAgyURL() {
        guard let url = wizardAuthURL else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        if pasteboard.setString(url.absoluteString, forType: .string) {
            errorMessage = nil
            wizardAuthURLCopied = true
            showToast("Sign-in link copied")
            copyFeedbackTask?.cancel()
            copyFeedbackTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                if !Task.isCancelled {
                    self?.wizardAuthURLCopied = false
                }
            }
        } else {
            errorMessage = "Couldn't copy the Google sign-in link."
        }
    }

    func submitOfficialAgyCode() {
        guard !wizardVerifyingCode, let session = activeAgySession else { return }
        let code = wizardAuthCodeInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !code.isEmpty else {
            errorMessage = "Paste the code or full URL from the Google Antigravity sign-in page."
            return
        }
        errorMessage = nil
        wizardVerifyingCode = true
        if !session.submitAuthorizationResponse(code) {
            wizardVerifyingCode = false
            errorMessage = "Could not deliver the code to Antigravity CLI. Start sign-in again."
        }
    }

    func cancelWizardLogin(restoreBackup: Bool = true) {
        wizardRun = UUID()
        stopWizardPolling()
        agyTask?.cancel()
        agyTask = nil
        activeAgySession?.cancel()
        activeAgySession = nil
        pendingOfficialToken = nil
        wizardAuthURL = nil
        wizardAuthURLCopied = false
        copyFeedbackTask?.cancel()
        copyFeedbackTask = nil
        wizardAuthCodeInput = ""
        wizardVerifyingCode = false
        wizardBusy = false
        wizardStep = 1

        if restoreBackup, let backup = backedUpActiveTokenForWizard {
            backedUpActiveTokenForWizard = nil
            let store = manifestStore
            let restoration = Task.detached(priority: .userInitiated) {
                NativeKeychain.restoreActiveTokenIfMissing(backup, keychainPath: store.keychainPath)
            }
            wizardRestoration = restoration
            Task { [weak self] in
                if !(await restoration.value) {
                    self?.errorMessage = "Could not restore the previous Antigravity session."
                }
            }
        } else {
            backedUpActiveTokenForWizard = nil
        }
    }

    func startWizardLogin() async {
        guard !wizardBusy, !desktopLoginPreparing else { return }
        cancelWizardLogin()
        let run = wizardRun
        desktopLoginPreparing = true
        defer { desktopLoginPreparing = false }
        wizardMode = .antigravityIDE
        wizardBusy = true
        errorMessage = nil
        _ = await wizardRestoration?.value
        guard run == wizardRun else { return }
        guard NativeAppRestarter.antigravityAppURL() != nil else {
            wizardBusy = false
            errorMessage = "Antigravity app was not found in /Applications. Use 'Sign in via Antigravity CLI' instead."
            return
        }
        let store = manifestStore
        let (prevTok, cleared) = await Task.detached(priority: .userInitiated) {
            NativeKeychain.clearActiveTokenForSignIn(keychainPath: store.keychainPath)
        }.value
        guard run == wizardRun else {
            if cleared, let prevTok {
                let restored = await Task.detached(priority: .userInitiated) {
                    NativeKeychain.restoreActiveTokenIfMissing(prevTok, keychainPath: store.keychainPath)
                }.value
                if !restored { errorMessage = "Could not restore the previous Antigravity session." }
            }
            return
        }
        guard cleared else {
            wizardBusy = false
            errorMessage = "Could not clear the current Antigravity credential."
            return
        }
        backedUpActiveTokenForWizard = prevTok
        let restarted = await NativeAppRestarter.restartAntigravity()
        guard run == wizardRun else { return }
        guard restarted else {
            cancelWizardLogin()
            errorMessage = "Antigravity could not restart for sign-in."
            return
        }
        playSystemSound("Blow")
        wizardBusy = false
        wizardStep = 2
        startWizardPolling()
    }

    func checkWizardSignInNow() async {
        let run = wizardRun
        wizardBusy = true
        await fetchStatus()
        guard run == wizardRun else { return }
        wizardBusy = false
        evaluateWizardDetection()
    }

    func stopWizardPolling() {
        wizardPollTask?.cancel()
        wizardPollTask = nil
    }

    private func startWizardPolling() {
        stopWizardPolling()
        wizardPollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                if Task.isCancelled { break }
                guard let self = self, self.screen == .addWizard, self.wizardStep == 2, self.wizardMode == .antigravityIDE else { break }
                await self.fetchStatus()
                if Task.isCancelled { break }
                if self.activeSessionUnsaved {
                    self.evaluateWizardDetection()
                    break
                }
            }
        }
    }

    private func evaluateWizardDetection() {
        if activeSessionUnsaved {
            stopWizardPolling()
            pendingOfficialToken = nil
            backedUpActiveTokenForWizard = nil
            wizardDetectedEmail = activeEmail
            wizardNewLabel = activeEmail ?? "Account \(accounts.count + 1)"
            playSystemSound("Hero")
            wizardStep = 3
        } else if hasActiveSession, let existing = activeKey {
            errorMessage = "Signed into already saved account (\(existing)). Please sign in with a different Google account."
        }
    }

    func finishWizardSave() async {
        guard !wizardBusy else { return }
        wizardBusy = true
        let saved = await saveSession(
            label: wizardNewLabel, cliToken: pendingOfficialToken,
            detectedEmail: pendingOfficialToken == nil ? nil : wizardDetectedEmail
        )
        wizardBusy = false
        if saved {
            cancelWizardLogin(restoreBackup: false)
            screen = .accounts
        }
    }

    func openAntigravity() {
        onRequestPopoverClose?()
        let res = NativeAppRestarter.openAntigravityApp()
        if !res.ok {
            errorMessage = res.errorMessage ?? "Failed to open Antigravity."
            onRequestPopoverOpen?()
        }
    }

    func openUsageDashboard() {
        DashboardBridge.openWebDashboard()
    }
}

// MARK: - Account grid navigation

enum AccountGrid {
    static let columns = 2

    static func destination(from index: Int, count: Int, keyCode: UInt16) -> Int? {
        guard (0..<count).contains(index) else { return nil }
        let column = index % columns
        switch Int(keyCode) {
        case kVK_LeftArrow:
            return (index + count - 1) % count
        case kVK_RightArrow:
            return (index + 1) % count
        case kVK_UpArrow:
            // Wrap within the same column even when the final row is incomplete.
            let lastRow = (count - 1 - column) / columns
            return index >= columns ? index - columns : lastRow * columns + column
        case kVK_DownArrow:
            return index + columns < count ? index + columns : column
        default:
            return nil
        }
    }
}

// MARK: - Field Editor Keyboard Shortcuts

enum FieldEditorShortcut: Equatable {
    case paste
    case copy
    case cut
    case selectAll
    case undo
    case redo

    private static let ansiKeyLetters: [Int: String] = [
        kVK_ANSI_A: "a",
        kVK_ANSI_C: "c",
        kVK_ANSI_V: "v",
        kVK_ANSI_X: "x",
        kVK_ANSI_Z: "z"
    ]

    nonisolated static func resolve(
        charactersIgnoringModifiers: String?,
        keyCode: UInt16,
        modifierFlags: NSEvent.ModifierFlags
    ) -> FieldEditorShortcut? {
        let modifiers = modifierFlags.intersection([.command, .control, .option, .shift])
        let raw = (charactersIgnoringModifiers ?? "").lowercased()
        let letter: String?
        if raw.count == 1, let scalar = raw.unicodeScalars.first, scalar.value >= 0x20 && scalar.value < 0x7F {
            letter = raw
        } else {
            letter = ansiKeyLetters[Int(keyCode)]
        }
        guard let letter else { return nil }

        if modifiers == .command {
            switch letter {
            case "v": return .paste
            case "c": return .copy
            case "x": return .cut
            case "a": return .selectAll
            case "z": return .undo
            default: return nil
            }
        }
        if modifiers == [.command, .shift], letter == "z" {
            return .redo
        }
        if modifiers == .control, letter == "v" {
            return .paste
        }
        return nil
    }

    @MainActor
    func apply(to editor: NSTextView) -> Bool {
        switch self {
        case .paste:
            guard editor.isEditable else { return false }
            editor.paste(nil)
            return true
        case .copy:
            editor.copy(nil)
            return true
        case .cut:
            guard editor.isEditable else { return false }
            editor.cut(nil)
            return true
        case .selectAll:
            editor.selectAll(nil)
            return true
        case .undo:
            guard editor.isEditable else { return false }
            editor.undoManager?.undo()
            return true
        case .redo:
            guard editor.isEditable else { return false }
            editor.undoManager?.redo()
            return true
        }
    }
}

// MARK: - Unified AppDelegate (Single-Instance Menu Bar Popover + Optional Window Mode)

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private static let activateNotification = Notification.Name("com.m4tinbeigi.gravitybar.activate")

    private let store = SwitcherStore()
    private var statusItem: NSStatusItem?
    private var popover: NSPopover?
    private var mainWindow: NSWindow?
    private var isWindowMode: Bool = false
    private var hotKeyRef: EventHotKeyRef?
    private var hotKeyHandlerRef: EventHandlerRef?
    private var keyMonitor: Any?
    private var quotaRefreshTimer: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let args = CommandLine.arguments
        isWindowMode = args.contains("--window")

        // Single-instance check for unified Menu Bar / Spotlight app
        if !isWindowMode, let bid = Bundle.main.bundleIdentifier {
            let others = NSRunningApplication.runningApplications(withBundleIdentifier: bid)
                .filter { $0 != NSRunningApplication.current }
            if !others.isEmpty {
                DistributedNotificationCenter.default().postNotificationName(
                    Self.activateNotification,
                    object: nil,
                    userInfo: nil,
                    deliverImmediately: true
                )
                NSApp.terminate(nil)
                return
            }
            DistributedNotificationCenter.default().addObserver(
                self,
                selector: #selector(handleExternalActivate),
                name: Self.activateNotification,
                object: nil
            )
        }

        store.onStatusUpdated = { [weak self] payload in
            self?.updateStatusButton(payload: payload)
        }
        store.onHotkeySettingChanged = { [weak self] enabled in
            if enabled {
                self?.registerGlobalHotkey()
            } else {
                self?.unregisterGlobalHotkey()
            }
        }
        store.onRequestPopoverOpen = { [weak self] in
            self?.openPopover()
        }
        store.onRequestPopoverClose = { [weak self] in
            self?.closePopover()
        }

        NSApp.applicationIconImage = AppIconRenderer.renderIcon(size: 512)

        if isWindowMode {
            NSApp.setActivationPolicy(.regular)
            openStandaloneWindow()
        } else {
            NSApp.setActivationPolicy(.accessory)
            setupMenuBar()
            if !args.contains("--background") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                    self?.openPopover()
                }
            }
        }

        installKeyboardMonitor()
        if store.enableGlobalHotkey {
            registerGlobalHotkey()
        }
        UserDefaults.standard.removeObject(forKey: "autoWarmup5hEnabled")
        try? FileManager.default.removeItem(at: store.manifestStore.accountsDir.appendingPathComponent("warmup_state.json"))
        Task {
            await store.loadInitial()
            if !isWindowMode {
                store.codex.scheduleRefresh()
                await store.refreshIfDue()
            }
        }
        if !isWindowMode {
            // Check the deadline more often than the refresh interval so a check started
            // between ticks does not postpone the next one by a full interval.
            quotaRefreshTimer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
                Task { @MainActor in
                    self?.store.codex.refreshIfDue()
                    await self?.store.refreshIfDue()
                }
            }
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        store.codex.shutdown { sender.reply(toApplicationShouldTerminate: true) }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        quotaRefreshTimer?.invalidate()
        unregisterGlobalHotkey()
        removeKeyboardMonitor()
        DistributedNotificationCenter.default().removeObserver(self)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if isWindowMode {
            openStandaloneWindow()
        } else {
            openPopover()
        }
        return true
    }

    @objc private func handleExternalActivate() {
        if isWindowMode {
            openStandaloneWindow()
        } else {
            openPopover()
        }
    }

    private func setupMenuBar() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.imagePosition = .imageLeading
            button.action = #selector(togglePopover(_:))
            button.target = self
            button.toolTip = "GravityBar · Antigravity & Codex (⌥⌘A)"
        }
        self.statusItem = item
        updateStatusButton(payload: nil)

        let hosting = NSHostingController(
            rootView: RootSwitcherView(store: store, isWindowMode: false) {
                NSApplication.shared.terminate(nil)
            }
        )
        hosting.sizingOptions = .preferredContentSize

        let pop = NSPopover()
        pop.behavior = .transient
        pop.animates = true
        pop.contentViewController = hosting
        self.popover = pop
    }

    private func openStandaloneWindow() {
        if let win = mainWindow {
            win.makeKeyAndOrderFront(nil)
            activateApp()
            return
        }

        let rootView = RootSwitcherView(store: store, isWindowMode: true) {
            NSApplication.shared.terminate(nil)
        }
        let hosting = NSHostingController(rootView: rootView)
        hosting.sizingOptions = [.preferredContentSize, .intrinsicContentSize, .minSize]

        let visualEffect = NSVisualEffectView()
        visualEffect.material = .popover
        visualEffect.blendingMode = .behindWindow
        visualEffect.state = .active

        hosting.view.translatesAutoresizingMaskIntoConstraints = false
        visualEffect.addSubview(hosting.view)
        NSLayoutConstraint.activate([
            hosting.view.topAnchor.constraint(equalTo: visualEffect.topAnchor),
            hosting.view.bottomAnchor.constraint(equalTo: visualEffect.bottomAnchor),
            hosting.view.leadingAnchor.constraint(equalTo: visualEffect.leadingAnchor),
            hosting.view.trailingAnchor.constraint(equalTo: visualEffect.trailingAnchor),
        ])

        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 428, height: 340),
            styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.title = "GravityBar"
        win.titleVisibility = .hidden
        win.titlebarAppearsTransparent = true
        win.isMovableByWindowBackground = true
        win.isOpaque = false
        win.backgroundColor = .clear
        win.isReleasedWhenClosed = false
        win.contentView = visualEffect
        win.delegate = self
        updateListMaxHeight(for: win)
        win.center()
        win.makeKeyAndOrderFront(nil)
        activateApp()
        self.mainWindow = win
    }

    @objc func togglePopover(_ sender: AnyObject?) {
        guard let pop = popover else { return }
        if pop.isShown {
            closePopover()
        } else {
            openPopover()
        }
    }

    private func openPopover() {
        guard let pop = popover, let button = statusItem?.button else { return }
        activateApp()
        if !pop.isShown {
            store.expandedKey = nil
            updateListMaxHeight(for: button.window)
            pop.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            if store.screen == .codex || store.menuBarDisplayMode == .weeklyPercent {
                store.codex.scheduleRefresh()
            }
        }
        pop.contentViewController?.view.window?.makeKey()
        Task {
            await store.loadInitial()
            await store.refreshIfDue()
        }
    }

    private func updateListMaxHeight(for window: NSWindow?) {
        let screen = window?.screen ?? NSScreen.main
        store.listMaxHeight = QuotaHelpers.listMaxHeight(screenHeight: screen?.visibleFrame.height)
    }

    func windowDidChangeScreen(_ notification: Notification) {
        updateListMaxHeight(for: notification.object as? NSWindow)
    }

    /// The window grows downward when a card is expanded; keep its bottom edge on the screen.
    func windowDidResize(_ notification: Notification) {
        guard let win = notification.object as? NSWindow, let visible = win.screen?.visibleFrame,
              win.frame.minY < visible.minY else { return }
        let y = min(visible.minY, visible.maxY - win.frame.height)
        win.setFrameOrigin(NSPoint(x: win.frame.minX, y: y))
    }

    private func closePopover() {
        popover?.performClose(nil)
        store.isKeyboardNavigating = false
    }

    private func activateApp() {
        if #available(macOS 14.0, *) {
            NSApp.activate()
        } else {
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    // MARK: - Keyboard Navigation & Global Hotkey (⌥⌘A)

    private func installKeyboardMonitor() {
        removeKeyboardMonitor()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self = self else { return event }
            if let editor = (event.window?.firstResponder ?? NSApp.keyWindow?.firstResponder) as? NSTextView,
               editor.isFieldEditor,
               let shortcut = FieldEditorShortcut.resolve(
                   charactersIgnoringModifiers: event.charactersIgnoringModifiers,
                   keyCode: event.keyCode,
                   modifierFlags: event.modifierFlags
               ),
               shortcut.apply(to: editor) {
                return nil
            }
            if self.popover?.isShown == true, self.handleKeyDown(event) {
                return nil
            }
            return event
        }
    }

    private func removeKeyboardMonitor() {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
    }

    private func handleKeyDown(_ event: NSEvent) -> Bool {
        // Do not hijack typing inside TextFields
        if let firstResp = NSApp.keyWindow?.firstResponder, firstResp is NSTextView {
            if event.keyCode == 53 { // Escape exits subviews or closes
                if store.screen != .accounts && store.screen != .codex {
                    store.stopWizardPolling()
                    store.screen = .accounts
                    return true
                }
                closePopover()
                return true
            }
            return false
        }

        if event.keyCode == 53 { // Esc
            if store.screen != .accounts && store.screen != .codex {
                store.stopWizardPolling()
                store.screen = .accounts
            } else {
                closePopover()
            }
            return true
        }

        guard store.screen == .accounts else { return false }
        let sorted = store.visibleAccounts
        guard !sorted.isEmpty else { return false }

        if let index = AccountGrid.destination(from: store.selectedIndex, count: sorted.count, keyCode: event.keyCode) {
            store.isKeyboardNavigating = true
            store.selectedIndex = index
            return true
        }

        switch event.keyCode {
        case 36, 76: // Return / Enter
            if store.isKeyboardNavigating && store.selectedIndex < sorted.count {
                let targetKey = sorted[store.selectedIndex].key
                let confirmed = store.pendingConfirmKey == targetKey
                Task { await store.switchTo(targetKey, forceConfirmed: confirmed) }
                return true
            }
            return false
        default:
            if let chars = event.charactersIgnoringModifiers,
               chars.count == 1,
               let digit = Int(chars),
               digit >= 1 && digit <= 9 && digit <= sorted.count {
                let targetKey = sorted[digit - 1].key
                let confirmed = store.pendingConfirmKey == targetKey
                Task { await store.switchTo(targetKey, forceConfirmed: confirmed) }
                return true
            }
            return false
        }
    }

    private func registerGlobalHotkey() {
        unregisterGlobalHotkey()
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        let handler: EventHandlerUPP = { _, _, userData -> OSStatus in
            guard let ptr = userData else { return noErr }
            let appDel = Unmanaged<AppDelegate>.fromOpaque(ptr).takeUnretainedValue()
            DispatchQueue.main.async {
                appDel.togglePopover(nil)
            }
            return noErr
        }
        InstallEventHandler(GetApplicationEventTarget(), handler, 1, &spec, selfPtr, &hotKeyHandlerRef)
        let hotKeyID = EventHotKeyID(signature: OSType(0x41475357), id: 1) // 'AGSW'
        RegisterEventHotKey(UInt32(kVK_ANSI_A), UInt32(cmdKey | optionKey), hotKeyID, GetApplicationEventTarget(), 0, &hotKeyRef)
    }

    private func unregisterGlobalHotkey() {
        if let hk = hotKeyRef {
            UnregisterEventHotKey(hk)
            hotKeyRef = nil
        }
        if let handler = hotKeyHandlerRef {
            RemoveEventHandler(handler)
            hotKeyHandlerRef = nil
        }
    }

    private func updateStatusButton(payload: StatusPayload?) {
        guard let button = statusItem?.button else { return }
        let mode = store.menuBarDisplayMode
        let activeAG = payload?.accounts.first(where: { $0.isActive })
        let agWeekly = activeAG.flatMap { QuotaHelpers.geminiWeeklyPool($0.usage)?.remainingPct }
        let gem = activeAG.flatMap { QuotaHelpers.findPool($0.usage, kind: "gemini")?.remainingPct }
        let cla = activeAG.flatMap { QuotaHelpers.findPool($0.usage, kind: "claude")?.remainingPct }
        let codexWeekly = store.codex.quota?.weeklyRemaining

        switch mode {
        case .weeklyPercent:
            button.image = nil
            button.attributedTitle = MenuBarTitleFormatter.weeklyPairAttributedTitle(
                antigravityWeekly: agWeekly,
                codexWeekly: codexWeekly
            )
        case .dualBars:
            button.attributedTitle = NSAttributedString()
            button.title = ""
            button.image = MenuBarGaugeRenderer.renderImage(geminiPct: gem, claudePct: cla)
        case .percentage:
            button.attributedTitle = NSAttributedString()
            if let img = NSImage(systemSymbolName: "arrow.triangle.2.circlepath", accessibilityDescription: "GravityBar") {
                img.isTemplate = true
                button.image = img
            }
            if let w = agWeekly ?? gem {
                button.title = " \(QuotaHelpers.remainingText(w, compact: true))"
                button.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
            } else {
                button.title = ""
            }
        case .iconOnly:
            button.attributedTitle = NSAttributedString()
            button.title = ""
            if let img = NSImage(systemSymbolName: "arrow.triangle.2.circlepath", accessibilityDescription: "GravityBar") {
                img.isTemplate = true
                button.image = img
            }
        }

        var tipParts = ["GravityBar"]
        if let active = activeAG {
            let agLabel = active.displayTitle
            if let w = agWeekly {
                tipParts.append("Antigravity (\(agLabel)): \(QuotaHelpers.remainingText(w, compact: true)) weekly")
            } else {
                tipParts.append("Antigravity (\(agLabel))")
            }
        } else if payload?.hasActiveSession == true {
            tipParts.append("Antigravity: Active Session (Unsaved)")
        }
        if let codexAccount = store.codex.account {
            let cxName = codexAccount.email.isEmpty ? (store.codex.selected?.title ?? "Codex") : codexAccount.email
            if let cw = codexWeekly {
                tipParts.append("Codex (\(cxName)): \(cw)% weekly")
            } else {
                tipParts.append("Codex (\(cxName))")
            }
        }
        button.toolTip = "\(tipParts.joined(separator: " · ")) (⌥⌘A)"
    }
}

// MARK: - Entry Point

if CommandLine.arguments.dropFirst().first == "--codex" {
    CodexProfiles().runCLI(arguments: Array(CommandLine.arguments.dropFirst(2)))
}

if CommandLine.arguments.contains("--self-test") {
    let result = NativeSelfTest.runAll()
    guard result == 0 else { exit(result) }
    Task.detached { exit(await NativeSelfTest.runQuotaProcessTests()) }
    dispatchMain()
}

if let idx = CommandLine.arguments.firstIndex(of: "--generate-iconset"),
   idx + 1 < CommandLine.arguments.count {
    let outDir = CommandLine.arguments[idx + 1]
    exit(AppIconRenderer.writeIconset(to: outDir) ? 0 : 1)
}

@MainActor
private var retainedAppDelegate: AppDelegate?

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    retainedAppDelegate = delegate
    app.delegate = delegate
    app.run()
}
