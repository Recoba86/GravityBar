import Foundation

struct CodexAccount: Equatable {
    let email: String
    let plan: String
    let isChatGPT: Bool
    let userID: String?
    let workspaceID: String?
    let workspace: String?

    func matches(_ other: CodexAccount) -> Bool {
        guard isChatGPT, other.isChatGPT, workspaceID == other.workspaceID else { return false }
        if let userID, let otherID = other.userID { return userID == otherID }
        return !email.isEmpty && email.caseInsensitiveCompare(other.email) == .orderedSame
    }

    init?(result: [String: Any]) {
        guard let account = result["account"] as? [String: Any],
              let type = account["type"] as? String, !type.isEmpty else { return nil }
        isChatGPT = type == "chatgpt"
        userID = result["userId"] as? String
        workspaceID = (result["workspaceRouting"] as? [String: Any])?["chatgptAccountId"] as? String
        workspace = account["workspaceName"] as? String
        email = account["email"] as? String ?? ""
        plan = account["planType"] as? String ?? ""
    }
}

struct CodexQuota: Equatable {
    let windows: [CodexWindow]

    var fiveHourWindow: CodexWindow? {
        windows.first { $0.label.lowercased() == "5h" }
    }

    var weeklyRemaining: Int? {
        if let sevenDay = windows.first(where: { $0.label.lowercased() == "7d" }) {
            return sevenDay.remaining
        }
        if let weekly = windows.first(where: {
            let lower = $0.label.lowercased()
            return lower.hasSuffix("d") || lower.contains("week") || lower == "secondary"
        }) {
            return weekly.remaining
        }
        return nil
    }

    init(result: [String: Any]) {
        let buckets = result["rateLimitsByLimitId"] as? [String: Any]
        let limits = buckets?["codex"] as? [String: Any] ?? result["rateLimits"] as? [String: Any]
        windows = ["primary", "secondary"].compactMap { key in
            guard let window = limits?[key] as? [String: Any],
                  let used = Self.integer(window["usedPercent"]) else { return nil }
            let minutes = Self.integer(window["windowDurationMins"]) ?? 0
            let label: String
            if minutes <= 0 { label = key.capitalized }
            else if minutes.isMultiple(of: 1440) { label = "\(minutes / 1440)d" }
            else if minutes.isMultiple(of: 60) { label = "\(minutes / 60)h" }
            else { label = "\(minutes)m" }
            return CodexWindow(
                label: label,
                remaining: 100 - min(100, max(0, used)),
                resetsAt: Self.integer(window["resetsAt"]).map { Date(timeIntervalSince1970: Double($0)) }
            )
        }
    }

    // JSONSerialization bridges booleans to NSNumber too.
    private static func integer(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return number as? Int
    }
}

struct CodexWindow: Equatable {
    let label: String
    let remaining: Int
    let resetsAt: Date?
}

enum CodexTimerCheck {
    struct Observation: Equatable {
        let quota: CodexQuota
        let observedAt: Date
    }

    static func accountIdentifier(account: CodexAccount, profileID: UUID?) -> String {
        if let userID = account.userID, !userID.isEmpty {
            return "user:\(userID):\(account.workspaceID ?? "")"
        }
        let email = account.email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !email.isEmpty {
            return "email:\(email):\(account.workspaceID ?? "")"
        }
        return "profile:\(profileID?.uuidString ?? "default")"
    }

    /// Eligible when a ChatGPT Codex account has a 5-hour window at 100% remaining,
    /// has weekly quota left (when reported), and its 5-hour timer is not already running.
    static func canStart(
        account: CodexAccount?,
        quota: CodexQuota,
        previous: Observation? = nil,
        now: Date = Date()
    ) -> Bool {
        guard let account, account.isChatGPT else { return false }
        guard let fiveHour = quota.fiveHourWindow, fiveHour.remaining == 100 else { return false }
        if let weekly = quota.weeklyRemaining, weekly <= 0 { return false }
        guard let reset = fiveHour.resetsAt else { return true }
        if reset <= now { return true }

        // Like Antigravity, an idle 5h Codex window reports a moving "now + 5h" placeholder.
        // Require two observations so a real active window that rounded to 0% used never re-triggers.
        guard let previous,
              let priorFive = previous.quota.fiveHourWindow,
              priorFive.remaining == 100,
              let priorReset = priorFive.resetsAt else { return false }
        let elapsed = now.timeIntervalSince(previous.observedAt)
        let duration: TimeInterval = 5 * 3600
        return (15...900).contains(elapsed)
            && abs(priorReset.timeIntervalSince(previous.observedAt) - duration) <= 15
            && abs(reset.timeIntervalSince(now) - duration) <= 15
            && abs(reset.timeIntervalSince(priorReset) - elapsed) <= 15
    }
}
