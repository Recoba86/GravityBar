import Foundation

// The test binary doubles as a stdio app-server fixture. No CLI installation,
// network requests, browser, clipboard, or saved login is used.
@main
struct CodexLoginTests {
    static func fixture() throws {
        let home = URL(fileURLWithPath: ProcessInfo.processInfo.environment["CODEX_HOME"]!)
        let marker = home.appendingPathComponent("fixture-email")
        let input = home.deletingLastPathComponent().appendingPathComponent("next")
        let original = home.lastPathComponent == "original"
        precondition(original || UUID(uuidString: home.lastPathComponent) != nil)
        var initialized = false
        while let line = readLine() {
            let message = try JSONSerialization.jsonObject(with: Data(line.utf8)) as! [String: Any]
            let method = message["method"] as! String
            if method == "initialized" { initialized = true; continue }
            let id = message["id"] as! Int
            let params = message["params"] as! [String: Any]
            func send(_ value: [String: Any]) throws {
                var data = try JSONSerialization.data(withJSONObject: value)
                data.append(10)
                try FileHandle.standardOutput.write(contentsOf: data)
            }
            func result(_ value: [String: Any]) throws { try send(["id": id, "result": value]) }
            func notify(_ loginID: String) throws {
                try send(["method": "account/login/completed", "params": ["loginId": loginID, "success": true]])
            }

            precondition(method == "initialize" || initialized)
            switch method {
            case "initialize":
                try result([:])
            case "account/read":
                precondition(params["refreshToken"] as? Bool == false)
                if FileManager.default.fileExists(atPath: home.appendingPathComponent("fail-account").path) {
                    try result([:])
                    continue
                }
                if let email = try? String(contentsOf: marker, encoding: .utf8) {
                    try result(["account": ["type": "chatgpt", "email": email, "planType": "plus"]])
                } else { try result(["account": NSNull()]) }
            case "account/login/start":
                precondition(!original && !FileManager.default.fileExists(atPath: marker.path))
                let type = params["type"] as! String
                if type == "chatgptDeviceCode" {
                    try result(["type": type, "loginId": "device", "userCode": "DEMO-ONLY",
                                "verificationUrl": "https://auth.openai.com/codex/device"])
                    try notify("unrelated")
                    if let value = try? Data(contentsOf: input) {
                        try value.write(to: marker)
                        try notify("device")
                    }
                } else {
                    precondition(type == "chatgpt")
                    try result(["type": type, "loginId": "browser", "authUrl": "https://auth.openai.com/oauth/authorize"])
                    try Data(contentsOf: input).write(to: marker)
                    try notify("browser")
                }
            case "account/login/cancel":
                precondition(params["loginId"] as? String == "device")
                try notify("device") // Late success must not override cancellation.
                try result(["status": "canceled"])
            case "account/rateLimits/read":
                precondition(FileManager.default.fileExists(atPath: marker.path))
                precondition(params["excludeResetCreditDetails"] as? Bool == true)
                let gate = home.appendingPathComponent("wait-quota")
                while FileManager.default.fileExists(atPath: gate.path) { usleep(5_000) }
                if FileManager.default.fileExists(atPath: home.appendingPathComponent("fail-quota").path) {
                    try send(["id": id, "error": ["code": -1, "message": "private fixture message"]])
                    continue
                }
                try result(["rateLimits": ["primary": ["usedPercent": 23, "windowDurationMins": 300]]])
            default:
                try send(["id": id, "error": ["code": -32601, "message": "private fixture message"]])
            }
        }
    }

    @MainActor static func main() async throws {
        if CommandLine.arguments.last == "app-server" { try fixture(); return }
        for url in ["http://auth.openai.com/", "https://auth.openai.com.evil.invalid/",
                    "https://auth.openai.com@evil.invalid/", "file:///tmp/index.html"] {
            precondition(CodexLogin(result: ["type": "chatgpt", "loginId": "a", "authUrl": url], device: false) == nil)
        }
        let executable = Bundle.main.executableURL!
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let root = tmp.appendingPathComponent("profiles")
        let original = tmp.appendingPathComponent("original")
        let marker = original.appendingPathComponent("fixture-email")
        let input = root.appendingPathComponent("next")
        let first = "original@example.invalid"
        try fm.createDirectory(at: original, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }
        try Data(first.utf8).write(to: marker)
        let store = CodexProfiles(root: root, original: original)
        let settings = tmp.appendingPathComponent("settings.json")
        let t3 = CodexT3Sync(settings: settings)
        let fixture = #"""
        {
          "theme":"keep",
          "providerInstances":{
            "other":{"driver":"codex","config":{"homePath":"/unchanged"}},
            "codex":{"displayName":"Codex-Main","driver":"codex","config":{"customModels":["sample"]}}
          }
        }
        """#
        try Data(fixture.utf8).write(to: settings)
        func checkT3(_ path: String?) throws {
            let data = try Data(contentsOf: settings)
            let settings = try JSONSerialization.jsonObject(with: data) as! [String: Any]
            let providers = settings["providerInstances"] as! [String: [String: Any]]
            let main = providers["codex"]!["config"] as! [String: Any]
            precondition(main["homePath"] as? String == path)
            precondition(main["customModels"] as? [String] == ["sample"])
            precondition(settings["theme"] as? String == "keep")
            precondition((providers["other"]!["config"] as! [String: String])["homePath"] == "/unchanged")
        }
        func makeModel() -> CodexModel {
            CodexModel(store: store, t3: t3, makeRPC: { CodexTransport(home: $0, executable: executable) })
        }
        let model = makeModel()
        func wait(until condition: () -> Bool) async throws {
            for _ in 0..<500 {
                if condition() { return }
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            fatalError("Timed out waiting for the fixture")
        }

        model.refresh()
        try await wait { !model.busy }
        precondition(model.account?.email == first && model.quota?.windows.first?.remaining == 77)
        precondition(!model.syncT3)
        model.setT3Sync(true)
        precondition(model.syncT3 && model.error == nil)
        try checkT3(original.path)
        model.startLogin(device: true)
        try await wait { !model.busy }
        precondition(model.login?.code == "DEMO-ONLY" && model.account?.email == first)
        model.refresh()
        precondition(!model.busy && model.login?.id == "device")
        model.cancelLogin()
        try await wait { !model.busy }
        precondition(model.login == nil && model.account?.email == first && model.error == nil)
        let leftovers = try fm.contentsOfDirectory(atPath: root.path)
        precondition(leftovers == ["profiles.json"])
        try checkT3(original.path)

        func add(_ email: String, device: Bool) async throws {
            try Data(email.utf8).write(to: input)
            model.startLogin(device: device)
            try await wait { !model.busy && model.login == nil }
        }
        try await add("second@example.invalid", device: true)
        try await add("third@example.invalid", device: false)
        precondition(model.profiles.count == 3 && model.account?.email == first)
        precondition(model.profiles.allSatisfy { $0.quota?.windows.first?.remaining == 77 })
        try await add(first, device: false)
        precondition(model.profiles.count == 3 && model.error?.contains("already saved") == true)
        let second = model.profiles[1].id!
        let third = model.profiles[2].id!
        try checkT3(original.path)
        model.select(second)
        precondition(model.account?.email == "second@example.invalid")
        let index = try store.load()
        precondition(index.saved == [second, third] && index.selected == second)
        let independentLauncher = CodexProfiles(root: root, original: tmp.appendingPathComponent("other"))
        let launchSecond = try independentLauncher.launchHome()
        let secondDirectory = try store.home(for: second)
        precondition(launchSecond.path == secondDirectory.path)
        try checkT3(secondDirectory.path)
        let manifest = try String(contentsOf: root.appendingPathComponent("profiles.json"), encoding: .utf8)
        precondition(!manifest.contains("example.invalid") && !manifest.contains("DEMO-ONLY"))

        precondition(CodexProfiles(root: root).original.path == original.path)
        // Both readers must publish identity before either quota is released.
        let gates = [original, secondDirectory].map { $0.appendingPathComponent("wait-quota") }
        for gate in gates { try Data().write(to: gate) }
        let thirdDirectory = try store.home(for: third)
        let failure = thirdDirectory.appendingPathComponent("fail-quota")
        try Data().write(to: failure)
        var stamp = Date()
        var launches: [String] = []
        let checks = CodexModel(store: store, t3: t3, now: { stamp }, makeRPC: { home in
            launches.append(home.path)
            return CodexTransport(home: home, executable: executable)
        })
        checks.refresh()
        checks.refreshIfDue()
        checks.refresh()
        try await wait { checks.profiles.filter(\.checked).count == 2 }
        precondition(launches == [secondDirectory.path, original.path] && checks.refreshing)
        checks.select(nil)
        precondition(checks.account?.email == first && checks.quota == nil)
        try checkT3(original.path)
        // A second app instance must not overwrite the newer selection.
        model.select(third)
        precondition(model.error != nil)
        try checkT3(original.path)
        for gate in gates { try fm.removeItem(at: gate) }
        try await wait { !checks.busy }
        precondition(launches.count == 3 && checks.profiles[2].checked)
        precondition(checks.profiles[2].issue == "Usage limits unavailable")
        checks.select(second)
        try checkT3(secondDirectory.path)
        try fm.removeItem(at: failure)
        stamp.addTimeInterval(29)
        checks.refreshIfDue()
        precondition(!checks.busy && launches.count == 3)
        stamp.addTimeInterval(2)
        checks.refreshIfDue()
        try await wait { !checks.busy }
        precondition(launches.count == 4 && launches.last == thirdDirectory.path)
        precondition(checks.profiles[2].issue == nil && checks.profiles[2].quota != nil)
        stamp.addTimeInterval(270)
        try fm.removeItem(at: input)
        checks.startLogin(device: true)
        try await wait { checks.login != nil }
        checks.cancelLogin()
        try await wait { !checks.busy }
        launches.removeAll()
        checks.refreshIfDue()
        try await wait { !checks.busy }
        precondition(launches == [secondDirectory.path, original.path])

        // Cancelling a login during a manual refresh must not make the
        // interrupted quota look fresh, even with a previous result on screen.
        try Data().write(to: gates[0])
        checks.refresh()
        try await wait { checks.canStartLogin && checks.profiles[2].quota != nil }
        precondition(checks.refreshing && checks.profiles[0].quota != nil)
        checks.startLogin(device: true)
        try await wait { checks.login != nil }
        checks.cancelLogin()
        try await wait { !checks.busy }
        try fm.removeItem(at: gates[0])
        launches.removeAll()
        checks.refreshIfDue()
        try await wait { !checks.busy }
        precondition(launches.contains(original.path))
        let reopened = makeModel()
        reopened.refresh()
        try await wait { !reopened.busy }
        precondition(reopened.selectedID == second && reopened.account?.email == "second@example.invalid")
        precondition(reopened.syncT3)
        let intact = try Data(contentsOf: settings)
        try Data("invalid json".utf8).write(to: settings)
        reopened.select(third)
        precondition(reopened.error != nil && reopened.selectedID == second)
        let afterFailure = try store.load()
        precondition(afterFailure == index)
        let damaged = try Data(contentsOf: settings)
        precondition(damaged == Data("invalid json".utf8))
        try intact.write(to: settings)
        try t3.update(expected: secondDirectory.path, target: "/someone/else")
        reopened.select(third)
        precondition(reopened.error != nil && reopened.selectedID == second)
        try checkT3("/someone/else")
        reopened.refreshIfDue()
        precondition(!reopened.busy && reopened.syncIssue != nil)
        reopened.setT3Sync(false)
        precondition(!reopened.syncT3 && reopened.syncIssue == nil)
        try checkT3("/someone/else")
        try Data(fixture.utf8).write(to: settings)
        reopened.setT3Sync(true)
        try checkT3(secondDirectory.path)
        try fm.removeItem(at: settings)
        reopened.refreshIfDue()
        precondition(reopened.syncIssue != nil && reopened.showT3)
        reopened.setT3Sync(false)
        precondition(!reopened.syncT3 && !fm.fileExists(atPath: settings.path))
        try Data(fixture.utf8).write(to: settings)
        reopened.setT3Sync(true)
        try checkT3(secondDirectory.path)
        reopened.select(third)
        try checkT3(store.home(for: third).path)
        precondition(reopened.account?.email == "third@example.invalid")
        reopened.select(nil)
        precondition(reopened.account?.email == first)
        let launchOriginal = try independentLauncher.launchHome()
        precondition(launchOriginal.path == original.path)
        try checkT3(original.path)
        reopened.setT3Sync(false)
        precondition(!reopened.syncT3)
        try checkT3(nil)
        let restored = try Data(contentsOf: settings)
        precondition(restored == Data(fixture.utf8))
        reopened.select(third)
        try checkT3(nil)
        reopened.select(nil)
        let managed = fixture.replacingOccurrences(of: #""customModels""#, with: #""setupMode":"managed","customModels""#)
        try Data(managed.utf8).write(to: settings)
        reopened.setT3Sync(true)
        precondition(!reopened.syncT3 && reopened.error != nil)
        try Data(fixture.utf8).write(to: settings)
        store.discardUnfinished(second)
        let secondHome = try store.home(for: second)
        precondition(fm.fileExists(atPath: secondHome.path))
        try fm.moveItem(at: secondHome, to: tmp.appendingPathComponent("unavailable"))
        reopened.refresh()
        try await wait { !reopened.busy }
        precondition(reopened.profiles[1].issue != nil && reopened.profiles[2].checked)
        reopened.select(second)
        precondition(reopened.account?.email == first)
        let beforeQuit = try fm.contentsOfDirectory(atPath: root.path).sorted()
        reopened.startLogin(device: true)
        var complete = false
        reopened.shutdown { complete = true }
        try await wait { complete }
        let afterQuit = try fm.contentsOfDirectory(atPath: root.path).sorted()
        precondition(beforeQuit == afterQuit)
        precondition(reopened.login == nil && !reopened.busy && reopened.error == nil)
        let originalAfter = try Data(contentsOf: marker)
        precondition(originalAfter == Data(first.utf8))

        let bad = CodexModel(store: store, t3: t3, makeRPC: { CodexTransport(home: $0, executable: URL(fileURLWithPath: "/usr/bin/false")) })
        bad.refresh()
        try await wait { !bad.busy }
        precondition(bad.profiles.allSatisfy { $0.issue != nil } && bad.login == nil)
        // A cold read failure is not evidence that the original account is signed out.
        let coldRoot = tmp.appendingPathComponent("fresh")
        let coldStore = CodexProfiles(root: coldRoot, original: original)
        let cold = CodexModel(store: coldStore, t3: t3, makeRPC: { CodexTransport(home: $0, executable: executable) })
        try Data().write(to: original.appendingPathComponent("fail-account"))
        cold.refresh()
        try await wait { !cold.busy }
        precondition(cold.selected?.checked == false)
        try Data("another@example.invalid".utf8).write(to: coldRoot.appendingPathComponent("next"))
        cold.startLogin(device: true)
        try await wait { !cold.busy && cold.login == nil }
        let saved = try coldStore.load()
        precondition(saved.saved.count == 1 && saved.selected == nil && cold.selectedID == nil)

        // Persistent 5h timer cooldown blocks duplicate triggers for 5 hours and resets afterwards.
        let tStart = Date(timeIntervalSince1970: 1_800_000_000)
        let firstAttempt = try coldStore.reserveTimerStart(identifier: "email:plus@example.invalid:", now: tStart)
        let duplicateAttempt = try coldStore.reserveTimerStart(identifier: "email:plus@example.invalid:", now: tStart.addingTimeInterval(3600))
        let otherAccount = try coldStore.reserveTimerStart(identifier: "email:other@example.invalid:", now: tStart.addingTimeInterval(3600))
        let afterWindow = try coldStore.reserveTimerStart(identifier: "email:plus@example.invalid:", now: tStart.addingTimeInterval(18001))
        precondition(firstAttempt && !duplicateAttempt && otherAccount && afterWindow)

        // End-to-end test of CodexTransport.runTimerPrompt (including CLI arg fallback and CODEX_HOME isolation).
        let timerLog = tmp.appendingPathComponent("codex-timer-args.log")
        let timerStub = tmp.appendingPathComponent("codex-timer-stub")
        try """
        #!/bin/sh
        echo "$CODEX_HOME|$*" >> "\(timerLog.path)"
        case "$*" in
            *--ignore-user-config*)
                echo "error: unexpected argument '--ignore-user-config' found" >&2
                exit 2
                ;;
        esac
        exit 0
        """.write(to: timerStub, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: timerStub.path)
        var promptResult: Result<Void, Error>?
        CodexTransport.runTimerPrompt(home: original, executable: timerStub, timeout: 5) { promptResult = $0 }
        try await wait { promptResult != nil }
        guard case .success = promptResult else { fatalError("Expected runTimerPrompt fallback to succeed") }
        let loggedCalls = try String(contentsOf: timerLog, encoding: .utf8).split(separator: "\n")
        precondition(loggedCalls.count == 2)
        precondition(loggedCalls[0].hasPrefix("\(original.path)|exec --ephemeral"))
        precondition(loggedCalls[1].hasPrefix("\(original.path)|exec --ephemeral") && !loggedCalls[1].contains("--ignore-user-config"))
        print("Codex login, cancellation, bounded refresh, retry, switching, T3 sync and recovery tests passed")
    }
}
