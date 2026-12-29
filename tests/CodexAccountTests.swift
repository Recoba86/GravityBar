import Foundation

@main
struct CodexAccountTests {
    static func result(_ json: String) throws -> [String: Any] {
        try JSONSerialization.jsonObject(with: Data(json.utf8)) as! [String: Any]
    }

    static func main() throws {
        let signedOut = try result(#"{"account":null,"requiresOpenaiAuth":true}"#)
        precondition(CodexAccount(result: signedOut) == nil)
        precondition(CodexAccount(result: [:]) == nil)

        let account = CodexAccount(result: try result("""
            {"account":{"type":"chatgpt","email":"test@example.com","planType":"plus"}}
            """))
        precondition(account?.isChatGPT == true && account?.email == "test@example.com")
        precondition(account?.plan == "plus")
        let anonymous = CodexAccount(result: try result("""
            {"account":{"type":"chatgpt","email":null,"planType":"enterprise"}}
            """))
        precondition(anonymous?.isChatGPT == true && anonymous?.email == "")
        let api = CodexAccount(result: try result(#"{"account":{"type":"apiKey"}}"#))
        precondition(api?.isChatGPT == false && api?.email == "" && api?.plan == "")

        let quota = CodexQuota(result: try result("""
            {"rateLimits":{"primary":{"usedPercent":99}},
             "rateLimitsByLimitId":{
                "other":{"primary":{"usedPercent":90}},
                "codex":{
                    "primary":{"usedPercent":28,"windowDurationMins":300,"resetsAt":1800000000},
                    "secondary":{"usedPercent":100,"windowDurationMins":10080,"resetsAt":null}
                }}}
            """))
        precondition(quota.windows == [
            CodexWindow(label: "5h", remaining: 72, resetsAt: Date(timeIntervalSince1970: 1800000000)),
            CodexWindow(label: "7d", remaining: 0, resetsAt: nil)
        ])
        let legacy = CodexQuota(result: try result("""
            {"rateLimits":{"primary":{"usedPercent":-1,"windowDurationMins":45},
                           "secondary":{"usedPercent":125,"windowDurationMins":null}}}
            """))
        precondition(legacy.windows == [
            CodexWindow(label: "45m", remaining: 100, resetsAt: nil),
            CodexWindow(label: "Secondary", remaining: 0, resetsAt: nil)
        ])
        let missing = CodexQuota(result: try result("""
            {"rateLimits":{"primary":null,"secondary":{"usedPercent":false}}}
            """))
        precondition(missing.windows.isEmpty)
        precondition(CodexQuota(result: [:]).windows.isEmpty)
        print("Codex account and quota tests passed")
    }
}
