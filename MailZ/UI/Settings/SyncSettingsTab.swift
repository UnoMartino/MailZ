import AppKit
import SwiftUI

struct SyncSettingsTab: View {
    @Environment(AppEnvironment.self) private var env
    @State private var accounts: [Account] = []

    private let pollOptions: [(label: String, minutes: Int)] = [
        ("Manual only", 0),
        ("Every 1 minute", 1),
        ("Every 5 minutes", 5),
        ("Every 15 minutes", 15),
        ("Every 30 minutes", 30)
    ]

    private let undoDelayOptions: [(label: String, seconds: Int)] = [
        ("Disabled (Send immediately)", 0),
        ("5 seconds", 5),
        ("10 seconds", 10),
        ("15 seconds", 15)
    ]

    var body: some View {
        @Bindable var store = env.settingsStore

        Form {
            Section("Demo Mode & Database") {
                Toggle("Demo Mode (separate database)", isOn: Binding(
                    get: { env.isDemoMode },
                    set: { enabled in
                        Task { await env.setDemoMode(enabled) }
                    }
                ))
                .disabled(env.isSwitchingDatabase)

                LabeledContent("Active Database") {
                    HStack(spacing: 6) {
                        Image(systemName: env.isDemoMode ? "cylinder.split.1x2.fill" : "cylinder.fill")
                            .foregroundStyle(env.isDemoMode ? .orange : .green)
                        Text(env.activeDatabaseFilename)
                            .font(.caption.monospaced().weight(.medium))
                    }
                }

                LabeledContent("Location") {
                    HStack(spacing: 8) {
                        Text(env.activeDatabasePath)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                        if let url = env.databaseManager.databaseURL {
                            Button("Reveal") {
                                NSWorkspace.shared.activateFileViewerSelecting([url])
                            }
                            .controlSize(.small)
                        }
                    }
                }

                Text("Switching Demo Mode swaps between mailz.sqlite (production) and mailz-demo.sqlite (isolated demo workspace and attachments) without affecting real accounts or emails.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                if env.isDemoMode {
                    Button {
                        Task { await env.resetDemoWorkspace() }
                    } label: {
                        Label("Reset Demo Database", systemImage: "arrow.counterclockwise")
                    }
                    .tint(.orange)
                    .disabled(env.isSwitchingDatabase)
                }
            }

            Section("General, Reading & Sending") {
                Picker("settings.language.title", selection: $store.data.appLanguage) {
                    ForEach(AppLanguage.allCases) { lang in
                        Text(lang.displayTitle).tag(lang)
                    }
                }
                .onChange(of: store.data.appLanguage) { _, _ in
                    env.triggerRefresh()
                }
                Text("settings.language.restart_hint")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                TextField("Agent Display Name", text: $store.data.agentDisplayName)
                Picker("Thread Message Order", selection: $store.data.threadSortNewestFirst) {
                    Text("Newest message on top").tag(true)
                    Text("Oldest message on top").tag(false)
                }
                Picker("Undo Send Delay", selection: $store.data.undoSendDelaySeconds) {
                    ForEach(undoDelayOptions, id: \.seconds) { opt in
                        Text(opt.label).tag(opt.seconds)
                    }
                }
                Toggle("Block remote images in incoming emails by default", isOn: $store.data.blockRemoteImagesByDefault)
                Toggle("Automatically CC myself on outgoing emails", isOn: $store.data.autoCCSelfForMail)
                Text("Adds the sending account's email address to CC on outgoing mail. Returning echo copies with the same Message-ID are automatically deduplicated.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Notifications & Dock Badge") {
                Toggle("System notifications for new emails", isOn: $store.data.notificationsEnabled)
                    .onChange(of: store.data.notificationsEnabled) { _, enabled in
                        if enabled {
                            Task { _ = await env.notificationService.requestAuthorizationIfNeeded() }
                        }
                    }

                Toggle("Show unread count on Dock icon", isOn: $store.data.showDockUnreadBadge)
                    .onChange(of: store.data.showDockUnreadBadge) { _, _ in
                        Task { await env.refreshDockBadge() }
                    }

                Button {
                    Task { await env.sendTestNotification() }
                } label: {
                    Label("Send Test Notification", systemImage: "bell.badge")
                }
            }

            Section("Default POP3 Synchronization") {
                Picker("Default Poll Interval", selection: $store.data.defaultPOP3PollIntervalMinutes) {
                    ForEach(pollOptions, id: \.minutes) { opt in
                        Text(opt.label).tag(opt.minutes)
                    }
                }
                Picker("Default Server Deletion Policy", selection: $store.data.defaultPOP3DeletePolicy) {
                    ForEach(POP3DeletePolicy.allCases, id: \.self) { policy in
                        Text(policy.localizedTitle).tag(policy)
                    }
                }
                if store.data.defaultPOP3DeletePolicy == .afterDays {
                    Stepper("Delete after \(store.data.defaultPOP3DeleteAfterDays) days", value: $store.data.defaultPOP3DeleteAfterDays, in: 1...365)
                }
            }

            let pop3Accounts = accounts.filter { $0.incomingProtocol == .pop3 }
            if pop3Accounts.isEmpty {
                Section("POP3 Accounts Configuration") {
                    Text("No POP3 accounts configured.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                ForEach(pop3Accounts) { account in
                    Section("POP3: \(account.displayName) (\(account.emailAddress))") {
                        POP3AccountSyncRows(account: account) { updated in
                            Task {
                                try? await env.accountRepository.save(updated)
                                await env.syncCoordinator.configureSchedulers()
                                env.triggerRefresh()
                            }
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: env.refreshToken) {
            accounts = (try? await env.accountRepository.fetchAll()) ?? []
        }
    }
}

private struct POP3AccountSyncRows: View {
    let account: Account
    let onUpdate: (Account) -> Void

    @State private var interval: Int
    @State private var deletePolicy: POP3DeletePolicy
    @State private var afterDays: Int

    private let pollOptions: [(label: String, minutes: Int)] = [
        ("Manual only", 0),
        ("Every 1 minute", 1),
        ("Every 5 minutes", 5),
        ("Every 15 minutes", 15),
        ("Every 30 minutes", 30)
    ]

    init(account: Account, onUpdate: @escaping (Account) -> Void) {
        self.account = account
        self.onUpdate = onUpdate
        _interval = State(initialValue: account.pop3PollIntervalMinutes)
        _deletePolicy = State(initialValue: account.pop3DeletePolicy)
        _afterDays = State(initialValue: account.pop3DeleteAfterDays)
    }

    var body: some View {
        Picker("Poll Interval", selection: $interval) {
            ForEach(pollOptions, id: \.minutes) { opt in
                Text(opt.label).tag(opt.minutes)
            }
        }
        .onChange(of: interval) { _, _ in pushUpdate() }

        Picker("Server Retention", selection: $deletePolicy) {
            ForEach(POP3DeletePolicy.allCases, id: \.self) { p in
                Text(p.localizedTitle).tag(p)
            }
        }
        .onChange(of: deletePolicy) { _, _ in pushUpdate() }

        if deletePolicy == .afterDays {
            Stepper("Remove from server after \(afterDays) days", value: $afterDays, in: 1...365)
                .onChange(of: afterDays) { _, _ in pushUpdate() }
        }
    }

    private func pushUpdate() {
        var copy = account
        copy.pop3PollIntervalMinutes = interval
        copy.pop3DeletePolicy = deletePolicy
        copy.pop3DeleteAfterDays = afterDays
        onUpdate(copy)
    }
}
