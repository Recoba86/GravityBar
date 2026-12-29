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
