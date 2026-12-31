import SwiftUI

struct CodexView: View {
    @ObservedObject var model: CodexModel
    let listMaxHeight: CGFloat
    @StateObject private var local = LoginChoice()

    private final class LoginChoice: ObservableObject {
        @Published var choosingLogin = false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let error = model.error, model.syncIssue?.hasPrefix(error) != true {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .foregroundColor(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4)
            }
            if let login = model.login {
                loginPanel(login)
                    .padding(12)
                    .adaptiveGlassCard(cornerRadius: 12, tint: nil, border: .primary.opacity(0.1))
            } else {
                HStack {
                    Text("Codex accounts").font(.system(size: 13, weight: .semibold))
                    Spacer()
                    QuickStripPill(title: "Refresh", systemImage: "arrow.clockwise", isBusy: model.busy) {
                        model.refresh()
                    }
                    .keyboardShortcut("r", modifiers: .command)
                    .help("Check all Codex accounts and usage limits")
                }
                .padding(.horizontal, 3)
                if model.profiles.count > 1 {
                    let height = min(CGFloat(model.profiles.count) * 124, 365, listMaxHeight)
                    ScrollView { rows.padding(2) }
                        .frame(height: height)
                } else {
                    rows
                }
                if local.choosingLogin || model.profiles.allSatisfy({ $0.account == nil }) {
                    loginActions
                } else {
                    HStack {
                        Button { local.choosingLogin = true } label: {
                            Label("Add Account", systemImage: "person.badge.plus")
                        }
                        .disabled(model.signingIn)
                        Spacer()
                        Button { model.openCodex() } label: {
                            Label("Open Codex", systemImage: "terminal")
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(model.selected?.checked != true || model.account == nil)
                        .help("Start a new Terminal session with the selected account")
                    }
                }
                if model.showT3 {
                    Toggle("Sync with T3 Code", isOn: Binding(
                        get: { model.syncT3 }, set: { model.setT3Sync($0) }
                    ))
                    .toggleStyle(.switch)
                    .disabled(model.signingIn)
                    .help("Switch the main Codex provider’s config folder. Turning off sync restores it unless it changed elsewhere.")
                }
                if let issue = model.syncIssue {
                    Label(issue, systemImage: "exclamationmark.triangle")
                        .foregroundColor(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                } else if model.selected?.checked == true && model.account != nil {
                    Text(model.syncT3
                         ? "New T3 Code sessions on the main Codex provider use this account."
                         : "Switch applies to new sessions started with Open Codex.")
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .font(.system(size: 11.5))
        .controlSize(.small)
        .padding(12)
    }

    private var rows: some View {
        VStack(spacing: 7) {
            ForEach(model.profiles) { profile in
                let active = profile.id == model.selectedID && profile.checked && profile.account != nil
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 6) {
                        Image(systemName: active ? "checkmark.circle.fill" : "person.crop.circle")
                            .foregroundStyle(active ? Color.accentColor : Color.secondary)
                        Text(profile.title)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(profile.title)
                        if let plan = profile.account?.plan, !plan.isEmpty {
                            let label = plan.lowercased() == "promax" ? "Pro Max" : plan.capitalized
                            Text(label)
                                .font(.system(size: 10, weight: .medium))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.accentColor.opacity(0.14), in: Capsule())
                        }
                        Spacer(minLength: 0)
                        if active {
                            Text("Active").foregroundColor(.accentColor)
                        } else if profile.account != nil {
                            Button("Switch") { model.select(profile.id) }
                                .disabled(model.signingIn || !profile.checked)
                                .accessibilityLabel("Switch to \(profile.title)")
                        }
                    }
                    .font(.system(size: 12, weight: .semibold))
                    if let workspace = profile.account?.workspace, !workspace.isEmpty {
                        Text(workspace).lineLimit(1).foregroundColor(.secondary)
                    }
                    if let issue = profile.issue {
                        Label(issue, systemImage: "exclamationmark.triangle")
                            .foregroundColor(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    } else if let windows = profile.quota?.windows, !windows.isEmpty {
                        ForEach(windows.indices, id: \.self) { index in quotaRow(windows[index]) }
                    } else if !profile.checked || model.refreshing && profile.quota == nil && profile.account?.isChatGPT == true {
                        Text("Checking Codex…").foregroundColor(.secondary)
                    } else if profile.account == nil {
                        Text("Signed out").foregroundColor(.secondary)
                    } else {
                        Text("No usage limits reported").foregroundColor(.secondary)
                    }
                }
                .padding(11)
                .frame(maxWidth: .infinity, alignment: .leading)
                .adaptiveGlassCard(cornerRadius: 12, tint: active ? Color.accentColor.opacity(0.25) : nil,
                                   border: active ? Color.accentColor.opacity(0.48) : Color.primary.opacity(0.12))
            }
        }
    }

    private func quotaRow(_ window: CodexWindow) -> some View {
        let remaining = min(100, max(0, window.remaining))
        let color: Color = remaining < 20 ? .red : remaining < 45 ? .orange : .accentColor
        return VStack(spacing: 4) {
            HStack(spacing: 6) {
                Text(window.label).fontWeight(.medium)
                Text("\(remaining)% left").fontWeight(.semibold)
                Spacer(minLength: 0)
                if let reset = window.resetsAt {
                    Text("Resets \(reset.formatted(date: .abbreviated, time: .shortened))")
                        .font(.system(size: 10.5))
                        .foregroundColor(.secondary)
                }
            }
            .monospacedDigit()
            ProgressView(value: Double(remaining), total: 100)
                .progressViewStyle(.linear)
                .tint(color)
                .accessibilityHidden(true)
        }
        .accessibilityElement(children: .combine)
    }

    private var loginActions: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("New accounts use separate profiles. Existing logins stay signed in.")
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button("Sign In with Browser") { startLogin(device: false) }
                    .buttonStyle(.borderedProminent)
                Button("Use Another Device") { startLogin(device: true) }
                if local.choosingLogin {
                    Spacer(minLength: 0)
                    Button("Cancel") { local.choosingLogin = false }
                }
            }
        }
        .disabled(!model.canStartLogin)
    }

    private func startLogin(device: Bool) {
        local.choosingLogin = false
        model.startLogin(device: device)
    }

    private func loginPanel(_ login: CodexLogin) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                ProgressView().controlSize(.mini)
                Text("Waiting for Codex sign-in")
                    .font(.system(size: 12.5, weight: .semibold))
                Spacer()
                Button("Cancel") { model.cancelLogin() }
            }
            if let code = login.code {
                Text("Open \(login.url.absoluteString) on your own device and enter this code.")
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 10) {
                    Text(code)
                        .font(.system(size: 17, weight: .semibold, design: .monospaced))
                    Button("Copy Code") { model.copyCode() }
                }
            } else {
                Text("Finish signing in on this Mac. Codex CLI will connect automatically.")
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                Button { model.openLogin() } label: {
                    Label("Open Browser", systemImage: "safari")
                }
                .buttonStyle(.borderedProminent)
                Button { model.copyLink() } label: {
                    Label("Copy Link", systemImage: "doc.on.doc")
                }
            }
            Label("Use your own account. Never share sign-in links or codes.", systemImage: "lock.shield")
                .font(.system(size: 11))
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
