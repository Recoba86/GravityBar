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
        precondition(quota.weeklyRemaining == 0)
        let weeklyQuota = CodexQuota(result: try result("""
            {"rateLimitsByLimitId":{"codex":{
                "primary":{"usedPercent":10,"windowDurationMins":300},
                "secondary":{"usedPercent":80,"windowDurationMins":10080}
            }}}
            """))
        precondition(weeklyQuota.weeklyRemaining == 20)
        let legacy = CodexQuota(result: try result("""
            {"rateLimits":{"primary":{"usedPercent":-1,"windowDurationMins":45},
                           "secondary":{"usedPercent":125,"windowDurationMins":null}}}
            """))
        precondition(legacy.windows == [
            CodexWindow(label: "45m", remaining: 100, resetsAt: nil),
            CodexWindow(label: "Secondary", remaining: 0, resetsAt: nil)
        ])
        precondition(legacy.weeklyRemaining == 0)
        let fiveHourOnly = CodexQuota(result: try result("""
            {"rateLimits":{"primary":{"usedPercent":25,"windowDurationMins":300}}}
            """))
        precondition(fiveHourOnly.weeklyRemaining == nil)
        let missing = CodexQuota(result: try result("""
            {"rateLimits":{"primary":null,"secondary":{"usedPercent":false}}}
            """))
        precondition(missing.windows.isEmpty)
        precondition(CodexQuota(result: [:]).windows.isEmpty)

        // Codex 5h timer eligibility checks
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let plusAcct = CodexAccount(result: try result(#"{"account":{"type":"chatgpt","email":"plus@example.com","planType":"plus"}}"#))!
        let idleNoReset = CodexQuota(result: try result("""
            {"rateLimitsByLimitId":{"codex":{
                "primary":{"usedPercent":0,"windowDurationMins":300,"resetsAt":null},
                "secondary":{"usedPercent":5,"windowDurationMins":10080,"resetsAt":1800500000}
            }}}
            """))
        precondition(CodexTimerCheck.canStart(account: plusAcct, quota: idleNoReset, now: now))
        precondition(!CodexTimerCheck.canStart(account: api, quota: idleNoReset, now: now))

        // Exhausted weekly quota blocks 5h timer start
        let exhaustedWeekly = CodexQuota(result: try result("""
            {"rateLimitsByLimitId":{"codex":{
                "primary":{"usedPercent":0,"windowDurationMins":300,"resetsAt":null},
                "secondary":{"usedPercent":100,"windowDurationMins":10080,"resetsAt":1800500000}
            }}}
            """))
        precondition(!CodexTimerCheck.canStart(account: plusAcct, quota: exhaustedWeekly, now: now))

        // ProMax with only 7d window (no 5h window) is never eligible
        let proMaxWeeklyOnly = CodexQuota(result: try result("""
            {"rateLimitsByLimitId":{"codex":{
                "primary":{"usedPercent":0,"windowDurationMins":10080,"resetsAt":null}
            }}}
            """))
        precondition(!CodexTimerCheck.canStart(account: plusAcct, quota: proMaxWeeklyOnly, now: now))

        // Moving "now + 5h" placeholder requires two observations
        let t0 = now
        let t1 = now.addingTimeInterval(300)
        let moving0 = CodexQuota(result: try result("""
            {"rateLimitsByLimitId":{"codex":{
                "primary":{"usedPercent":0,"windowDurationMins":300,"resetsAt":\(Int(t0.timeIntervalSince1970) + 18000)},
                "secondary":{"usedPercent":5,"windowDurationMins":10080}
            }}}
            """))
        let moving1 = CodexQuota(result: try result("""
            {"rateLimitsByLimitId":{"codex":{
                "primary":{"usedPercent":0,"windowDurationMins":300,"resetsAt":\(Int(t1.timeIntervalSince1970) + 18000)},
                "secondary":{"usedPercent":5,"windowDurationMins":10080}
            }}}
            """))
        let fixed1 = CodexQuota(result: try result("""
            {"rateLimitsByLimitId":{"codex":{
                "primary":{"usedPercent":0,"windowDurationMins":300,"resetsAt":\(Int(t0.timeIntervalSince1970) + 18000)},
                "secondary":{"usedPercent":5,"windowDurationMins":10080}
            }}}
            """))
        let obs0 = CodexTimerCheck.Observation(quota: moving0, observedAt: t0)
        precondition(!CodexTimerCheck.canStart(account: plusAcct, quota: moving0, now: t0))
        precondition(CodexTimerCheck.canStart(account: plusAcct, quota: moving1, previous: obs0, now: t1))
        precondition(!CodexTimerCheck.canStart(account: plusAcct, quota: fixed1, previous: obs0, now: t1))
        print("Codex account and quota tests passed")
    }
}
