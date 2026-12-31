import Cocoa
import Foundation
import SwiftUI

// MARK: - View State Models (Zero @State macro dependency for CommandLineTools compatibility)

final class HoverState: ObservableObject {
    @Published var isHovered = false
}

final class BannerSavingState: ObservableObject {
    @Published var isSaving = false
}

final class ManageViewState: ObservableObject {
    @Published var showSaveSheet = false
    @Published var saveLabelInput = ""
    @Published var isSaving = false
    @Published var renamingKey: String?
    @Published var renameDraft = ""
    @Published var editingPlanKey: String?
    @Published var confirmingDeleteKey: String?
}

// MARK: - Adaptive Liquid Glass (macOS 26+) & Vibrancy Fallback (macOS 13-15)

extension View {
    @ViewBuilder
    func adaptiveGlassCard(cornerRadius: CGFloat, tint: Color?, border: Color) -> some View {
        if #available(macOS 26.0, *) {
            if let tint = tint {
                self
                    .background(
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .fill(tint.opacity(0.24))
                    )
                    .glassEffect(.regular.tint(tint.opacity(0.28)), in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .stroke(border, lineWidth: 1)
                    )
            } else {
                self
                    .overlay(
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .stroke(border, lineWidth: 1)
                    )
            }
        } else {
            self
                .background(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(tint ?? Color.clear)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .stroke(border, lineWidth: 1)
                )
        }
    }

    @ViewBuilder
    func adaptiveGlassPill(fallbackFill: Color) -> some View {
        if #available(macOS 26.0, *) {
            self.glassEffect(.regular.interactive(), in: Capsule())
        } else {
            self.background(Capsule().fill(fallbackFill))
        }
    }
}

// MARK: - Root Container

struct RootSwitcherView: View {
    @ObservedObject var store: SwitcherStore
    let isWindowMode: Bool
    let onQuit: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(spacing: 0) {
            if isWindowMode {
                HStack(spacing: 6) {
                    Spacer()
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(.secondary)
                    Text("GravityBar")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(.secondary)
                    Spacer()
                }
                .frame(height: 28)
                .padding(.top, 2)
            }

            if store.screen == .accounts || store.screen == .codex {
                Picker("Service", selection: $store.screen) {
                    Text("Antigravity").tag(ActiveScreen.accounts)
                    Text("Codex").tag(ActiveScreen.codex)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .padding(.horizontal, 12)
                .padding(.top, 10)
                .padding(.bottom, 2)
                .onChange(of: store.screen) { _ in
                    store.isKeyboardNavigating = false
                    store.pendingConfirmKey = nil
                }
            }

            if store.screen != .codex, let err = store.errorMessage {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundColor(.orange)
                        .font(.system(size: 12))
                    Text(err)
                        .font(.system(size: 11.5))
                        .foregroundColor(.primary)
                        .lineLimit(2)
                    Spacer(minLength: 4)
                    Button {
                        store.errorMessage = nil
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundColor(.secondary)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color.orange.opacity(colorScheme == .dark ? 0.16 : 0.12))
                Divider().opacity(0.45)
            }

            switch store.screen {
            case .accounts:
                AccountsMainView(store: store, onQuit: onQuit)
            case .codex:
                CodexView(model: store.codex, listMaxHeight: store.listMaxHeight)
                    .onAppear { store.codex.scheduleRefresh() }
                Divider().opacity(0.55)
                HStack {
                    Link("Codex CLI setup", destination: URL(string: "https://developers.openai.com/codex/cli/")!)
                        .font(.system(size: 12))
                    Spacer()
                    FooterActionButton(title: "Quit", systemImage: "power", action: onQuit)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
            case .manage:
                ManageAccountsView(store: store)
            case .addWizard:
                AddAccountWizardView(store: store)
            case .settings:
                SettingsView(store: store)
            }
        }
        .frame(width: 428)
        .overlay(alignment: .top) {
            if let toast = store.toastMessage {
                Text(toast)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundColor(.primary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(.ultraThickMaterial, in: Capsule())
                    .overlay(Capsule().stroke(Color.primary.opacity(0.12), lineWidth: 0.5))
                    .shadow(color: Color.black.opacity(0.18), radius: 8, y: 3)
                    .padding(.top, isWindowMode ? 32 : 10)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.18), value: store.toastMessage)
        .animation(.easeInOut(duration: 0.16), value: store.screen)
    }
}

// MARK: - Main Accounts View

struct AccountsMainView: View {
    @ObservedObject var store: SwitcherStore
    let onQuit: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let sorted = store.visibleAccounts
        let isAlreadySaved = !(store.activeEmail ?? "").isEmpty && store.accounts.contains(where: {
            $0.email.caseInsensitiveCompare(store.activeEmail ?? "") == .orderedSame
                || $0.key.caseInsensitiveCompare(store.activeEmail ?? "") == .orderedSame
        })
        VStack(spacing: 0) {
            if store.activeSessionUnsaved && !isAlreadySaved {
                UnsavedSessionBanner(store: store)
                    .padding(.horizontal, 10)
                    .padding(.top, 10)
            }

            if store.accounts.count > 1 {
                HStack(spacing: 6) {
                    PlanFilterMenu(store: store)

                    Spacer()

                    HStack(spacing: 2) {
                        ForEach(AccountSortMode.allCases, id: \.self) { mode in
                            Button {
                                store.sortModeRaw = mode.rawValue
                            } label: {
                                Text(mode.title)
                                    .font(.system(size: 10.5, weight: store.sortMode == mode ? .semibold : .medium))
                                    .foregroundColor(store.sortMode == mode ? .primary : .secondary)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3)
                                    .background(
                                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                                            .fill(store.sortMode == mode ? Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.10) : Color.clear)
                                    )
                            }
                            .buttonStyle(.plain)
                            .help(mode.helpText)
                        }
                    }
                    .padding(2)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.primary.opacity(colorScheme == .dark ? 0.05 : 0.04))
                    )
                }
                .padding(.horizontal, 14)
                .padding(.top, 10)
                .padding(.bottom, 2)
            }

            if store.accounts.isEmpty {
                EmptyAccountsView(store: store)
                    .padding(16)
            } else if sorted.isEmpty {
                HStack(spacing: 8) {
                    Text("No \(store.planFilter.title) accounts")
                        .font(.system(size: 11.5))
                        .foregroundColor(.secondary)
                    Button("Show All") { store.setPlanFilter(.all) }
                        .controlSize(.small)
                }
                .frame(maxWidth: .infinity)
                .padding(16)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(spacing: 6) {
                            ForEach(Array(stride(from: 0, to: sorted.count, by: AccountGrid.columns)), id: \.self) { start in
                                let row = sorted[start...].prefix(AccountGrid.columns)
                                HStack(alignment: .top, spacing: 6) {
                                    ForEach(row.indices, id: \.self) { index in
                                        accountCard(row[index], index: index)
                                    }
                                    if row.count == 1 && store.accounts.count > 1 {
                                        Color.clear.frame(height: 0)
                                    }
                                }
                                .id(start)
                                // The model table needs the full width of the popover.
                                ForEach(row) { account in
                                    if store.expandedKey == account.key {
                                        ExpandedBreakdownView(
                                            account: account,
                                            quotaError: store.quotaErrors[account.key],
                                            onSetPlan: { plan in Task { await store.setPlanLabel(account.key, plan: plan) } },
                                            onClose: { store.toggleExpanded(account.key) }
                                        )
                                        .id(account.key)
                                    }
                                }
                            }
                        }
                        .padding(8)
                    }
                    .frame(maxHeight: store.listMaxHeight)
                    .onChange(of: store.expandedKey) { key in
                        if let key { proxy.scrollTo(key) }
                    }
                    .onChange(of: store.selectedIndex) { index in
                        if store.isKeyboardNavigating && sorted.indices.contains(index) {
                            proxy.scrollTo(index - index % AccountGrid.columns)
                        }
                    }
                }
            }

            Divider().opacity(0.55)

            // Quick actions
            HStack(spacing: 6) {
                if let bestKey = store.bestSwitchCandidate {
                    let best = store.accounts.first { $0.key == bestKey }
                    let reason = best.map { NativeQuotaFetcher.bestReason(for: $0) } ?? ""
                    let bestHelp = "Switch to \(best?.displayTitle ?? bestKey)" + (reason.isEmpty ? "" : " (\(reason))")
                        + ". Pro accounts come first, then the soonest weekly Gemini reset."
                    Button {
                        Task { await store.switchTo(bestKey) }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "sparkles")
                                .font(.system(size: 10.5, weight: .semibold))
                            Text("Best")
                                .font(.system(size: 11, weight: .semibold))
                        }
                        .foregroundColor(.white)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4.5)
                        .background(
                            Capsule().fill(Color.accentColor)
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(store.switchingKey != nil)
                    .help(bestHelp)
                    .accessibilityLabel(bestHelp)

                    if !reason.isEmpty {
                        Text(reason)
                            .font(.system(size: 10.5))
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .layoutPriority(-1)
                            .help(bestHelp)
                            .accessibilityHidden(true)
                    }
                }

                Spacer(minLength: 4)

                QuickStripPill(
                    title: store.quotaProgress ?? "Check",
                    systemImage: "arrow.clockwise",
                    isBusy: store.isRefreshing
                ) {
                    Task { await store.refresh() }
                }
                .help("Check every saved account's quota once with the official Antigravity CLI")
                .keyboardShortcut("r", modifiers: .command)

                QuickStripPill(
                    title: "IDE",
                    systemImage: "macwindow",
                    isBusy: false
                ) {
                    store.openAntigravity()
                }

                Button {
                    store.openUsageDashboard()
                } label: {
                    Image(systemName: "arrow.up.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(.secondary)
                        .frame(width: 24, height: 24)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(Color.primary.opacity(colorScheme == .dark ? 0.06 : 0.045))
                        )
                }
                .buttonStyle(.plain)
                .help("Open web dashboard")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)

            Divider().opacity(0.55)

            // Bottom Footer Bar
            HStack(spacing: 4) {
                FooterActionButton(title: "Manage Accounts", systemImage: "person.2") {
                    store.screen = .manage
                }
                Spacer(minLength: 4)
                FooterActionButton(title: "Settings", systemImage: "gearshape") {
                    store.screen = .settings
                }
                Spacer(minLength: 4)
                FooterActionButton(title: "Quit", systemImage: "power") {
                    onQuit()
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
        }
    }

    private func accountCard(_ account: AccountItem, index: Int) -> some View {
        AccountCardView(
            account: account,
            indexHint: index < 9 ? "\(index + 1)" : nil,
            isKeyboardFocused: store.isKeyboardNavigating && store.selectedIndex == index,
            isExpanded: store.expandedKey == account.key,
            isPendingConfirm: store.pendingConfirmKey == account.key,
            isSwitching: store.switchingKey == account.key,
            isAnySwitching: store.switchingKey != nil,
            isSyncing: store.isLoading || store.isRefreshing || store.checkingInitialQuotas.contains(account.key),
            hasQuotaError: store.quotaErrors[account.key] != nil,
            onToggleExpand: { store.toggleExpanded(account.key) },
            onConfirmSwitch: {
                store.pendingConfirmKey = nil
                Task { await store.switchTo(account.key, forceConfirmed: true) }
            },
            onCancelConfirm: { store.pendingConfirmKey = nil },
            onSwitch: { Task { await store.switchTo(account.key) } }
        )
    }
}

struct PlanFilterMenu: View {
    @ObservedObject var store: SwitcherStore

    var body: some View {
        let current = store.planFilter
        let isActive = current != .all
        Menu {
            ForEach(AccountPlanFilter.allCases, id: \.self) { filter in
                Button {
                    store.setPlanFilter(filter)
                } label: {
                    if filter == current {
                        Label(title(filter), systemImage: "checkmark")
                    } else {
                        Text(title(filter))
                    }
                }
            }
        } label: {
            HStack(spacing: 3) {
                Text(title(current))
                    .font(.system(size: 11, weight: .semibold))
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .semibold))
            }
            .foregroundColor(isActive ? .accentColor : .secondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isActive ? Color.accentColor.opacity(0.14) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .controlSize(.small)
        .fixedSize()
        .help("Filter accounts by plan")
        .accessibilityLabel("Filter accounts by plan")
        .accessibilityValue(title(current))
    }

    private func title(_ filter: AccountPlanFilter) -> String {
        "\(filter.title) (\(filter.apply(store.accounts).count))"
    }
}

struct UnsavedSessionBanner: View {
    @ObservedObject var store: SwitcherStore
    @StateObject private var local = BannerSavingState()
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: "person.crop.circle.badge.exclamationmark")
                .font(.system(size: 16))
                .foregroundColor(.accentColor)

            VStack(alignment: .leading, spacing: 1) {
                Text(store.activeEmail ?? "Unsaved Active Session")
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                Text("Currently signed into Antigravity")
                    .font(.system(size: 10.5))
                    .foregroundColor(.secondary)
            }

            Spacer(minLength: 4)

            Button {
                guard !local.isSaving else { return }
                local.isSaving = true
                Task {
                    _ = await store.saveCurrent(label: store.activeEmail)
                    local.isSaving = false
                }
            } label: {
                if local.isSaving {
                    ProgressView().controlSize(.small)
                } else {
                    Text("Save")
                        .font(.system(size: 11.5, weight: .semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(Color.accentColor.opacity(colorScheme == .dark ? 0.14 : 0.09))
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .stroke(Color.accentColor.opacity(0.26), lineWidth: 0.75)
                )
        )
    }
}

private extension AccountItem {
    var displaySubtitle: String {
        let plan = planTag.map { "\($0.text): \($0.detail)" } ?? ""
        return [displayTitle.caseInsensitiveCompare(email) == .orderedSame ? "" : email, plan]
            .filter { !$0.isEmpty }.joined(separator: " · ")
    }

    var planTag: PlanTag? { PlanTag(planLabel: planLabel, usage: usage) }
}

struct PlanTagView: View {
    let tag: PlanTag
    @Environment(\.colorScheme) private var colorScheme

    private var isUltra: Bool { tag.access.isUltra }
    private var color: Color {
        switch tag.access {
        case .ultra20x: return .pink
        case .ultra5x, .ultra: return .indigo
        case .pro: return .purple
        case .basic: return .teal
        }
    }

    @ViewBuilder
    private var backgroundFill: some View {
        if tag.access == .ultra20x {
            Capsule().fill(
                LinearGradient(
                    colors: [Color(red: 0.36, green: 0.22, blue: 0.88), Color(red: 0.78, green: 0.20, blue: 0.58)],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            )
        } else {
            Capsule().fill(color.opacity(isUltra ? 1 : colorScheme == .dark ? 0.42 : 0.24))
        }
    }

    var body: some View {
        Text(tag.text.count > 10 ? tag.text.prefix(9) + "…" : tag.text)
            .font(.system(size: 9.5, weight: .bold))
            .foregroundColor(isUltra ? .white : .primary)
            .lineLimit(1)
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background(backgroundFill)
            .overlay(Capsule().strokeBorder(color.opacity(0.7), lineWidth: 0.75))
            .fixedSize()
            .help(tag.detail)
            .accessibilityLabel("\(tag.text) plan. \(tag.detail)")
    }
}

struct AccountCardView: View {
    let account: AccountItem
    let indexHint: String?
    let isKeyboardFocused: Bool
    let isExpanded: Bool
    let isPendingConfirm: Bool
    let isSwitching: Bool
    let isAnySwitching: Bool
    let isSyncing: Bool
    let hasQuotaError: Bool
    let onToggleExpand: () -> Void
    let onConfirmSwitch: () -> Void
    let onCancelConfirm: () -> Void
    let onSwitch: () -> Void

    @StateObject private var hover = HoverState()
    @Environment(\.colorScheme) private var colorScheme

    private var cardTint: Color? {
        if account.isActive {
            return Color.accentColor.opacity(colorScheme == .dark ? 0.18 : 0.105)
        }
        if hover.isHovered || isKeyboardFocused {
            return Color.primary.opacity(colorScheme == .dark ? 0.065 : 0.045)
        }
        return nil
    }

    private var cardBorder: Color {
        if isKeyboardFocused || isExpanded {
            return Color.accentColor.opacity(0.68)
        }
        if account.isActive {
            return Color.accentColor.opacity(colorScheme == .dark ? 0.35 : 0.24)
        }
        return Color.primary.opacity(hover.isHovered ? 0.18 : 0.09)
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                if hasQuotaError {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundColor(.orange)
                        .accessibilityLabel("Quota check failed")
                }
                if account.pinned {
                    Image(systemName: "pin.fill")
                        .font(.system(size: 9))
                        .foregroundColor(.accentColor)
                }
                Text(account.displayTitle)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.tail)
                if let tag = account.planTag {
                    Spacer(minLength: 0)
                    PlanTagView(tag: tag)
                }
            }
            .frame(height: 18)
            .padding(.trailing, 23)
            .padding(.bottom, 2)

            QuotaBarRow(title: "5h", pool: QuotaHelpers.gemini5hPool(account.usage), isSyncing: isSyncing)
            QuotaBarRow(title: "7d", pool: QuotaHelpers.geminiWeeklyPool(account.usage), isSyncing: isSyncing)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private var accountAction: some View {
        if isSwitching {
            ProgressView().controlSize(.mini)
                .accessibilityLabel("Switching")
        } else if account.isActive {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 14))
                .foregroundColor(.accentColor)
                .accessibilityLabel("Active account")
                .allowsHitTesting(false)
        } else {
            Button(action: onSwitch) {
                Image(systemName: "arrow.left.arrow.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(hover.isHovered || isKeyboardFocused ? .accentColor : .secondary)
                    .frame(width: 21, height: 21)
                    .background(Circle().fill(Color.primary.opacity(0.055)))
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isAnySwitching)
            .accessibilityLabel("Switch to \(account.displayTitle)")
            .help("Switch to \(account.displayTitle)" + (indexHint.map { " (\($0))" } ?? ""))
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ZStack(alignment: .topTrailing) {
                Button(action: onToggleExpand) { summary }
                    .buttonStyle(.plain)
                    .accessibilityHint(isExpanded ? "Hide quota details" : "Show quota details")
                    .help([account.displayTitle, account.displaySubtitle,
                           isExpanded ? "Hide quota details" : "Show quota details"]
                        .filter { !$0.isEmpty }.joined(separator: "\n"))

                accountAction
                    .frame(width: 26, height: 26)
                    .padding(.top, 5)
                    .padding(.trailing, 5)
            }

            if isPendingConfirm {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Restart Antigravity and switch?")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(.secondary)
                    HStack {
                        Button("Cancel", action: onCancelConfirm)
                            .buttonStyle(.bordered)
                        Button("Switch", action: onConfirmSwitch)
                            .buttonStyle(.borderedProminent)
                    }
                    .controlSize(.small)
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 8)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .adaptiveGlassCard(cornerRadius: 11, tint: cardTint, border: cardBorder)
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.12)) {
                hover.isHovered = hovering
            }
        }
    }
}

struct ExpandedBreakdownView: View {
    let account: AccountItem
    let quotaError: String?
    let onSetPlan: (String) -> Void
    let onClose: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    private struct GroupSection: Identifiable {
        let title: String
        let modelsSubtitle: String?
        let items: [QuotaPool]
        var id: String { title }
    }

    private var sections: [GroupSection] {
        var order: [String] = []
        var grouped: [String: [QuotaPool]] = [:]
        let usage = account.usage
        let pools = usage?.pools ?? [usage?.daily, usage?.weekly].compactMap { $0 }
        for p in pools {
            let key = p.groupName.flatMap { $0.isEmpty ? nil : $0 } ?? p.name
            if grouped[key] == nil {
                order.append(key)
                grouped[key] = [p]
            } else {
                grouped[key]?.append(p)
            }
        }
        return order.map { title in
            let items = grouped[title] ?? []
            let models = items.first(where: { $0.models?.isEmpty == false })?.models
            let subtitle = models.map { $0.prefix(4).joined(separator: " · ") }
            return GroupSection(title: title, modelsSubtitle: subtitle, items: items)
        }
    }

    private func barColor(for pct: Double) -> Color {
        if pct < 20 { return .red }
        if pct < 45 { return .orange }
        return .accentColor
    }

    private var checkedText: String {
        guard let checkedAt = account.usage?.checkedAt else {
            return account.usage == nil ? "No quota checked yet" : "Saved quota snapshot"
        }
        let date = Date(timeIntervalSince1970: TimeInterval(checkedAt))
        return "Last checked \(date.formatted(date: .abbreviated, time: .standard))"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(account.displayTitle)
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if !account.displaySubtitle.isEmpty {
                        Text(account.displaySubtitle)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .truncationMode(.tail)
                            .fixedSize(horizontal: false, vertical: true)
                            .help(account.displaySubtitle)
                    }
                    Label(checkedText, systemImage: "clock")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Menu(PlanTag.choiceTitle(account.planLabel, usage: account.usage)) {
                    ForEach(PlanTag.choices, id: \.self) { choice in
                        Button {
                            onSetPlan(choice)
                        } label: {
                            let title = PlanTag.choiceTitle(choice, usage: account.usage)
                            if account.planLabel == choice {
                                Label(title, systemImage: "checkmark")
                            } else {
                                Text(title)
                            }
                        }
                    }
                }
                .controlSize(.small)
                .fixedSize()
                .help("Auto detects Free, Pro, Pro Trial, and Ultra from the Antigravity CLI. Choose Ultra 5x or Ultra 20x manually if the CLI reports only Ultra.")
                .accessibilityLabel("Plan for \(account.displayTitle)")
                Button(action: onClose) {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close quota details")
            }
            if let quotaError {
                Label {
                    Text(quotaError).foregroundColor(.primary)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundColor(.orange)
                }
                    .font(.system(size: 11))
                    .fixedSize(horizontal: false, vertical: true)
            }
            TimelineView(.periodic(from: .now, by: 1.0)) { _ in
                ForEach(sections) { section in
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 6) {
                            Text(section.title)
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundColor(.primary)
                                .lineLimit(1)
                            Spacer()
                            if let sub = section.modelsSubtitle, !sub.isEmpty {
                                Text(sub)
                                    .font(.system(size: 9.5))
                                    .foregroundColor(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                            }
                        }

                        ForEach(section.items) { pool in
                            let label = pool.windowLabel ?? pool.name
                            let frac = max(0.0, min(1.0, pool.remainingPct / 100.0))
                            HStack(spacing: 7) {
                                Text(label)
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundColor(.secondary)
                                    .frame(width: 72, alignment: .leading)
                                    .lineLimit(1)

                                GeometryReader { geo in
                                    ZStack(alignment: .leading) {
                                        Capsule()
                                            .fill(Color.primary.opacity(colorScheme == .dark ? 0.13 : 0.09))
                                        Capsule()
                                            .fill(barColor(for: pool.remainingPct))
                                            .frame(width: max(frac > 0 ? 4 : 0, geo.size.width * frac))
                                    }
                                }
                                .frame(height: 4.5)

                                Text("\(QuotaHelpers.remainingText(pool.remainingPct, compact: false)) left")
                                    .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                                    .foregroundColor(.primary)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.9)
                                    .frame(width: 68, alignment: .trailing)

                                let left = QuotaHelpers.formatTimeLeft(isoStr: pool.resetIso)
                                let exact = pool.resetShort.flatMap { $0.isEmpty ? nil : $0 }
                                Text([exact, left].compactMap { $0 }.joined(separator: " · "))
                                    .font(.system(size: 10.5).monospacedDigit())
                                    .foregroundColor(.secondary)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.85)
                                    .frame(width: 124, alignment: .trailing)
                            }
                            .frame(height: 14)
                        }
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 7)
                    .background(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(Color.primary.opacity(colorScheme == .dark ? 0.045 : 0.035))
                    )
                }
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 11, style: .continuous)
            .fill(Color.primary.opacity(0.035)))
    }
}

struct QuotaBarRow: View {
    let title: String
    let pool: QuotaPool?
    let isSyncing: Bool
    @StateObject private var timeHover = HoverState()
    @Environment(\.colorScheme) private var colorScheme

    private var remainingFraction: Double {
        guard let p = pool else { return 0 }
        return max(0, min(1, p.remainingPct / 100.0))
    }

    private var barColor: Color {
        guard let p = pool else { return Color.secondary.opacity(0.3) }
        if p.remainingPct < 20 { return .red }
        if p.remainingPct < 45 { return .orange }
        return .accentColor
    }

    private var pctText: String {
        guard let p = pool else { return "--" }
        return QuotaHelpers.remainingText(p.remainingPct, compact: true)
    }

    var body: some View {
        HStack(spacing: 4) {
            Text(title)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundColor(.secondary)
                .frame(width: 16, alignment: .leading)
                .accessibilityLabel("Gemini \(title)")

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.primary.opacity(colorScheme == .dark ? 0.13 : 0.10))
                    if pool != nil {
                        Capsule()
                            .fill(barColor)
                            .frame(width: max(remainingFraction > 0 ? 4 : 0, geo.size.width * remainingFraction))
                            .animation(.easeOut(duration: 0.3), value: remainingFraction)
                    }
                }
            }
            .frame(height: 5)

            Text(pctText)
                .font(.system(size: 11, weight: .semibold).monospacedDigit())
                .foregroundColor(.primary)
                .frame(width: 33, alignment: .trailing)

            TimelineView(.everyMinute) { _ in
                let reset = QuotaHelpers.formatResetBadge(pool, isSyncing: isSyncing)
                let exact = pool?.resetShort.flatMap { $0.isEmpty ? nil : $0 }
                // The card's own tooltip covers nested ones, so hovering swaps the text instead.
                Text(timeHover.isHovered ? exact ?? reset : reset)
                    .font(.system(size: 10.5).monospacedDigit())
                    .foregroundColor(timeHover.isHovered && exact != nil ? .primary : .secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .frame(width: 70, height: 18, alignment: .trailing)
                    .contentShape(Rectangle())
                    .accessibilityLabel(pool == nil ? reset : "Time until reset: \(reset)" + (exact.map { ", at \($0)" } ?? ""))
            }
            .onHover { timeHover.isHovered = $0 }
        }
        .frame(height: 14)
    }
}

struct EmptyAccountsView: View {
    @ObservedObject var store: SwitcherStore
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "person.2.circle")
                .font(.system(size: 34, weight: .light))
                .foregroundColor(.accentColor)

            VStack(spacing: 4) {
                Text("No Saved Accounts Yet")
                    .font(.system(size: 14, weight: .semibold))
                Text("Save your currently signed-in Antigravity account or sign in with a new Google account for 1-click switching.")
                    .font(.system(size: 11.5))
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
            }

            HStack(spacing: 8) {
                if store.hasActiveSession {
                    Button("Save Active Session") {
                        Task { _ = await store.saveCurrent(label: store.activeEmail) }
                    }
                    .buttonStyle(.borderedProminent)
                }
                Button("Add Account") {
                    store.beginWizard()
                }
                .buttonStyle(.bordered)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.primary.opacity(colorScheme == .dark ? 0.05 : 0.035))
        )
    }
}

struct QuickStripPill: View {
    let title: String
    let systemImage: String
    let isBusy: Bool
    let action: () -> Void

    @StateObject private var hover = HoverState()
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if isBusy {
                    ProgressView().controlSize(.mini)
                } else {
                    Image(systemName: systemImage)
                        .font(.system(size: 10.5, weight: .semibold))
                }
                Text(title)
                    .font(.system(size: 11, weight: .medium))
            }
            .foregroundColor(.primary)
            .padding(.horizontal, 9)
            .padding(.vertical, 4.5)
            .adaptiveGlassPill(
                fallbackFill: Color.primary.opacity(hover.isHovered ? (colorScheme == .dark ? 0.12 : 0.085) : (colorScheme == .dark ? 0.07 : 0.048))
            )
        }
        .buttonStyle(.plain)
        .disabled(isBusy)
        .onHover { hover.isHovered = $0 }
    }
}

struct FooterActionButton: View {
    let title: String
    let systemImage: String
    let action: () -> Void

    @StateObject private var hover = HoverState()
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(hover.isHovered ? .primary : .primary.opacity(0.88))
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(hover.isHovered ? Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.055) : Color.clear)
                )
        }
        .buttonStyle(.plain)
        .onHover { hover.isHovered = $0 }
    }
}

// MARK: - Manage Accounts View

struct ManageAccountsView: View {
    @ObservedObject var store: SwitcherStore
    @StateObject private var local = ManageViewState()
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(spacing: 0) {
            SubViewHeader(title: "Manage Accounts") {
                store.screen = .accounts
            }

            Divider().opacity(0.55)

            VStack(spacing: 10) {
                HStack(spacing: 8) {
                    Button {
                        store.beginWizard()
                    } label: {
                        Label("Add Account", systemImage: "plus")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)

                    Button {
                        local.saveLabelInput = store.activeEmail ?? ""
                        local.showSaveSheet.toggle()
                    } label: {
                        Label("Save Current", systemImage: "square.and.arrow.down")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .disabled(!store.hasActiveSession)
                }

                if local.showSaveSheet {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Save active Antigravity session to Keychain:")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundColor(.secondary)

                        HStack(spacing: 6) {
                            TextField("Account label or email", text: $local.saveLabelInput)
                                .textFieldStyle(.roundedBorder)
                                .onSubmit(saveCurrentSession)
                            Button("Save", action: saveCurrentSession)
                            .buttonStyle(.borderedProminent)
                            .disabled(local.isSaving)

                            Button("Cancel") {
                                local.showSaveSheet = false
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                    .padding(10)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color.primary.opacity(colorScheme == .dark ? 0.06 : 0.04))
                    )
                }

                if store.accounts.isEmpty {
                    Text("No saved accounts.")
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                        .padding(.vertical, 24)
                } else {
                    ScrollView {
                        VStack(spacing: 6) {
                            ForEach(store.sortedAccounts) { acc in
                                manageRow(for: acc)
                            }
                        }
                    }
                    .frame(maxHeight: 330)
                }
            }
            .padding(12)
        }
    }

    private func saveCurrentSession() {
        guard !local.isSaving else { return }
        local.isSaving = true
        Task {
            let ok = await store.saveCurrent(label: local.saveLabelInput)
            local.isSaving = false
            if ok { local.showSaveSheet = false }
        }
    }

    private func saveRename(_ acc: AccountItem) {
        Task {
            if await store.renameAccount(from: acc.key, to: local.renameDraft) {
                local.renamingKey = nil
            }
        }
    }

    @ViewBuilder
    private func manageRow(for acc: AccountItem) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Circle()
                    .fill(acc.isActive ? Color.green : Color.secondary.opacity(0.35))
                    .frame(width: 8, height: 8)

                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 4) {
                        Text(acc.label)
                            .font(.system(size: 12.5, weight: .semibold))
                            .lineLimit(1)
                        if let tag = acc.planTag {
                            PlanTagView(tag: tag)
                        }
                    }
                    if acc.email != acc.label {
                        Text(acc.email)
                            .font(.system(size: 10.5))
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }
                }

                Spacer()

                if local.confirmingDeleteKey == acc.key {
                    Button("Delete") {
                        local.confirmingDeleteKey = nil
                        Task { await store.removeAccount(acc.key) }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .controlSize(.small)

                    Button("Cancel") {
                        local.confirmingDeleteKey = nil
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                } else {
                    Button {
                        Task { await store.togglePin(acc) }
                    } label: {
                        Image(systemName: acc.pinned ? "pin.fill" : "pin")
                            .font(.system(size: 11.5))
                            .foregroundColor(acc.pinned ? .accentColor : .secondary)
                            .frame(width: 24, height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(acc.pinned ? "Unpin \(acc.label)" : "Pin \(acc.label)")
                    .help(acc.pinned ? "Unpin account" : "Pin account to top")

                    Button {
                        local.editingPlanKey = (local.editingPlanKey == acc.key) ? nil : acc.key
                        local.renamingKey = nil
                        local.confirmingDeleteKey = nil
                    } label: {
                        Image(systemName: "tag")
                            .font(.system(size: 11.5))
                            .foregroundColor(.secondary)
                            .frame(width: 24, height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Set plan for \(acc.label)")
                    .help("Set plan (Auto, Pro, Ultra, Ultra 5x, Ultra 20x, Free)")

                    Button {
                        local.renamingKey = acc.key
                        local.renameDraft = acc.label
                        local.confirmingDeleteKey = nil
                        local.editingPlanKey = nil
                    } label: {
                        Image(systemName: "pencil")
                            .font(.system(size: 12))
                            .frame(width: 24, height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Rename \(acc.label)")
                    .help("Rename (shown on the card)")

                    Button {
                        local.confirmingDeleteKey = acc.key
                        local.renamingKey = nil
                        local.editingPlanKey = nil
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 12))
                            .foregroundColor(.red.opacity(0.85))
                            .frame(width: 24, height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Remove \(acc.label)")
                    .help("Remove account")
                }
            }

            if local.editingPlanKey == acc.key {
                let primaryChoices = ["", "Antigravity Pro", "Free"]
                let ultraChoices = ["Antigravity Ultra", "Antigravity Ultra 5x", "Antigravity Ultra 20x"]
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 5) {
                        Text("Plan:")
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                        ForEach(primaryChoices, id: \.self) { choice in
                            planChoiceButton(choice, for: acc)
                        }
                    }
                    HStack(spacing: 5) {
                        Text("Ultra:")
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                        ForEach(ultraChoices, id: \.self) { choice in
                            planChoiceButton(choice, for: acc)
                        }
                    }
                }
            }

            if local.renamingKey == acc.key {
                HStack(spacing: 6) {
                    TextField("New label", text: $local.renameDraft)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { saveRename(acc) }
                    Button("Save") { saveRename(acc) }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)

                    Button("Cancel") {
                        local.renamingKey = nil
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(colorScheme == .dark ? 0.055 : 0.04))
        )
    }

    private func planChoiceButton(_ choice: String, for acc: AccountItem) -> some View {
        let title = PlanTag.choiceTitle(choice, usage: acc.usage)
        let selected = acc.planLabel == choice
        return Button {
            Task {
                await store.setPlanLabel(acc.key, plan: choice)
                local.editingPlanKey = nil
            }
        } label: {
            if selected {
                Label(title, systemImage: "checkmark").labelStyle(.titleAndIcon)
            } else {
                Text(title)
            }
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
        .buttonStyle(.bordered)
        .tint(selected ? .accentColor : nil)
        .controlSize(.mini)
    }
}

// MARK: - Guided Add Account Wizard

struct AddAccountWizardView: View {
    @ObservedObject var store: SwitcherStore

    var body: some View {
        VStack(spacing: 0) {
            SubViewHeader(title: "Add New Account") {
                store.cancelWizardLogin(restoreBackup: true)
                store.screen = .accounts
            }

            Divider().opacity(0.55)

            VStack(alignment: .leading, spacing: 12) {
                if store.wizardStep == 1 {
                    if store.hasOfficialAgyCLI {
                        WizardStepRow(num: "1", text: "Uses Google's Antigravity CLI with a temporary sign-in profile.")
                        WizardStepRow(num: "2", text: "Your active Antigravity session stays signed in while you authorize the new Google account.")
                        WizardStepRow(num: "3", text: "Paste the code from antigravity.google to store your official credential in Keychain.")

                        Button {
                            Task { await store.startOfficialAgyCLILogin() }
                        } label: {
                            HStack(spacing: 6) {
                                if store.wizardBusy && store.wizardMode == .agyCli {
                                    ProgressView().controlSize(.small)
                                } else {
                                    Image(systemName: "checkmark.shield")
                                }
                                Text("Sign in via Antigravity CLI (Official)")
                            }
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(store.wizardBusy)
                    } else {
                        WizardStepRow(num: "1", text: "Antigravity restarts cleanly in signed-out login mode.")
                        WizardStepRow(num: "2", text: "Sign in with your new Google account inside Antigravity.")
                        WizardStepRow(num: "3", text: "GravityBar detects the new session automatically and stores it in Keychain.")
                    }

                    Button {
                        Task { await store.startWizardLogin() }
                    } label: {
                        HStack(spacing: 5) {
                            if store.wizardBusy && store.wizardMode == .antigravityIDE {
                                ProgressView().controlSize(.small)
                            }
                            Text(store.hasOfficialAgyCLI ? "Or sign in inside Antigravity Desktop App" : "Start Login in Antigravity App")
                                .font(.system(size: 11.5))
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(store.hasOfficialAgyCLI ? .small : .regular)
                    .disabled(store.wizardBusy)

                } else if store.wizardStep == 2 {
                    VStack(spacing: 11) {
                        if store.wizardMode == .agyCli {
                            if store.wizardAuthURL == nil {
                                ProgressView()
                                    .controlSize(.regular)
                                    .padding(.top, 6)
                                Text("Starting Official Antigravity CLI...")
                                    .font(.system(size: 13.5, weight: .semibold))
                                Text("Waiting for the Google sign-in link.")
                                    .font(.system(size: 11.5))
                                    .foregroundColor(.secondary)
                                    .multilineTextAlignment(.center)
                                Button("Cancel") {
                                    store.cancelWizardLogin(restoreBackup: true)
                                }
                                .buttonStyle(.bordered)
                            } else {
                                if store.wizardVerifyingCode {
                                    ProgressView().controlSize(.small)
                                }
                                Text("Complete Official Antigravity Sign-In")
                                    .font(.system(size: 13.5, weight: .semibold))
                                Text("Sign in in your browser, then paste the code (or full URL) shown on antigravity.google below:")
                                    .font(.system(size: 11.5))
                                    .foregroundColor(.secondary)
                                    .multilineTextAlignment(.center)

                                HStack(spacing: 8) {
                                    Button {
                                        store.copyOfficialAgyURL()
                                    } label: {
                                        Label(
                                            store.wizardAuthURLCopied ? "Copied" : "Copy Link",
                                            systemImage: store.wizardAuthURLCopied ? "checkmark" : "doc.on.doc"
                                        )
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                    .help("Copy the sign-in link to open in another browser")

                                    Button {
                                        store.reopenOfficialAgyURL()
                                    } label: {
                                        Label("Re-open Link", systemImage: "arrow.up.right.square")
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                    .help("Open the sign-in link in your default browser")
                                }

                                TextField("Paste authorization code or redirect URL...", text: $store.wizardAuthCodeInput)
                                    .textFieldStyle(.roundedBorder)
                                    .onSubmit {
                                        store.submitOfficialAgyCode()
                                    }

                                HStack(spacing: 8) {
                                    Button("Cancel") {
                                        store.cancelWizardLogin(restoreBackup: true)
                                    }
                                    .buttonStyle(.bordered)

                                    Button("Verify & Continue") {
                                        store.submitOfficialAgyCode()
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .disabled(store.wizardVerifyingCode || store.wizardAuthCodeInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                                }
                            }
                        } else {
                            ProgressView()
                                .controlSize(.regular)
                                .padding(.top, 6)

                            Text("Waiting for Google Sign-In...")
                                .font(.system(size: 13.5, weight: .semibold))

                            Text("Complete login in the Antigravity app window. Cancel restores your previous session.")
                                .font(.system(size: 11.5))
                                .foregroundColor(.secondary)
                                .multilineTextAlignment(.center)

                            HStack(spacing: 8) {
                                Button("Cancel") {
                                    store.cancelWizardLogin(restoreBackup: true)
                                }
                                .buttonStyle(.bordered)

                                Button("Open Antigravity") {
                                    store.openAntigravity()
                                }
                                .buttonStyle(.bordered)

                                Button("Check Sign-In") {
                                    Task { await store.checkWizardSignInNow() }
                                }
                                .buttonStyle(.borderedProminent)
                                .disabled(store.wizardBusy)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)

                } else {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 8) {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundColor(.green)
                                .font(.system(size: 18))
                            VStack(alignment: .leading, spacing: 1) {
                                Text("Account Detected")
                                    .font(.system(size: 13, weight: .semibold))
                                if let em = store.wizardDetectedEmail {
                                    Text(em)
                                        .font(.system(size: 11.5))
                                        .foregroundColor(.secondary)
                                }
                            }
                        }

                        TextField("Account label (e.g. Work, Personal)", text: $store.wizardNewLabel)
                            .textFieldStyle(.roundedBorder)

                        Button {
                            Task { await store.finishWizardSave() }
                        } label: {
                            HStack {
                                if store.wizardBusy { ProgressView().controlSize(.small) }
                                Text("Save to Keychain")
                                    .frame(maxWidth: .infinity)
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(store.wizardBusy)
                    }
                }
            }
            .padding(14)
        }
    }
}

struct WizardStepRow: View {
    let num: String
    let text: String
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(alignment: .top, spacing: 9) {
            Text(num)
                .font(.system(size: 11, weight: .bold))
                .foregroundColor(.accentColor)
                .frame(width: 20, height: 20)
                .background(Circle().fill(Color.accentColor.opacity(0.16)))
            Text(text)
                .font(.system(size: 12))
                .foregroundColor(.secondary)
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(colorScheme == .dark ? 0.05 : 0.035))
        )
    }
}

// MARK: - Settings View

struct SettingsView: View {
    @ObservedObject var store: SwitcherStore
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(spacing: 0) {
            SubViewHeader(title: "Settings") {
                store.screen = .accounts
            }

            Divider().opacity(0.55)

            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Menu Bar display")
                        .font(.system(size: 12.5))
                    Spacer()
                    Picker("", selection: $store.menuBarDisplayRaw) {
                        ForEach(MenuBarDisplayMode.allCases, id: \.self) { m in
                            Text(m.title).tag(m.rawValue)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 125)
                }

                Toggle("Global shortcut (⌥⌘A)", isOn: $store.enableGlobalHotkey)
                    .font(.system(size: 12.5))

                Toggle("Low-quota alerts (< 15%)", isOn: $store.lowQuotaAlertsEnabled)
                    .font(.system(size: 12.5))

                Toggle("Unused weekly quota alerts (24h before reset)", isOn: $store.expiringQuotaAlertsEnabled)
                    .font(.system(size: 12.5))

                Toggle("Confirm before switching", isOn: $store.confirmBeforeSwitch)
                    .font(.system(size: 12.5))

                Toggle("Launch at login", isOn: Binding(
                    get: { store.launchAtLogin },
                    set: { store.setLaunchAtLogin($0) }
                ))
                .font(.system(size: 12.5))

                Toggle("Play macOS sound effects", isOn: $store.playSounds)
                    .font(.system(size: 12.5))

                Divider().opacity(0.45)

                VStack(alignment: .leading, spacing: 5) {
                    Toggle("Auto-start weekly Gemini timer", isOn: $store.autoStartGemini5h)
                        .font(.system(size: 12.5))
                    Text("Send a short prompt via the official CLI when an account's weekly and 5h Gemini quotas are both exactly 100%, usually once after each weekly reset. Uses a little quota.")
                        .font(.system(size: 10.5))
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if store.autoStartGemini5h {
                        Text(store.timerStartStatus ?? "Waiting for the next check (about every 5 minutes).")
                            .font(.system(size: 10.5, weight: .medium))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                Divider().opacity(0.45)

                CodexTimerSettingsSection(enabled: $store.autoStartCodex5h, codex: store.codex)

                Divider().opacity(0.45)

                HStack(spacing: 8) {
                    Image(systemName: "lock.shield.fill")
                        .foregroundColor(.green)
                        .font(.system(size: 16))
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Native macOS Keychain Protected")
                            .font(.system(size: 12, weight: .semibold))
                        Text("Zero plaintext .token files · Native Swift engine")
                            .font(.system(size: 10.5))
                            .foregroundColor(.secondary)
                    }
                }
                .padding(9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.green.opacity(colorScheme == .dark ? 0.12 : 0.09))
                )

                HStack {
                    Text("Keys: ⌥⌘A toggle · ↑↓ select · ↵ / 1–9 switch · ⌘R refresh")
                        .font(.system(size: 10))
                        .foregroundColor(.secondary)
                    Spacer()
                    Button("GitHub") {
                        if let url = URL(string: "https://github.com/Recoba86/GravityBar") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    .buttonStyle(.link)
                    .font(.system(size: 11))
                }
            }
            .padding(14)
        }
    }
}

private struct CodexTimerSettingsSection: View {
    @Binding var enabled: Bool
    @ObservedObject var codex: CodexModel

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Toggle("Auto-start 5h Codex timer", isOn: $enabled)
                .font(.system(size: 12.5))
            Text("Send a short ephemeral prompt via the official Codex CLI when a ChatGPT account's 5h window is 100% idle (with weekly quota left), at most once every 5 hours per account. Uses a little quota.")
                .font(.system(size: 10.5))
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if enabled {
                Text(codex.timerStartStatus ?? "Waiting for the next check (about every 5 minutes).")
                    .font(.system(size: 10.5, weight: .medium))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct SubViewHeader: View {
    let title: String
    let onBack: () -> Void

    var body: some View {
        HStack {
            Button(action: onBack) {
                HStack(spacing: 3) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 11.5, weight: .semibold))
                    Text("Back")
                        .font(.system(size: 12, weight: .medium))
                }
                .foregroundColor(.accentColor)
            }
            .buttonStyle(.plain)

            Spacer()

            Text(title)
                .font(.system(size: 13, weight: .semibold))

            Spacer()

            Text("Back")
                .font(.system(size: 12))
                .opacity(0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}
