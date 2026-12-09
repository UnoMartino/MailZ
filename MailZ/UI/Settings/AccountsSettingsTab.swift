import SwiftUI

struct AccountsSettingsTab: View {
    @Environment(AppEnvironment.self) private var env

    @State private var accounts: [Account] = []
    @State private var selectedAccountId: UUID?
    @State private var editorTarget: AccountEditorTarget?

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    if env.isDemoMode {
                        HStack(spacing: 6) {
                            Image(systemName: "cylinder.split.1x2.fill")
                                .font(.caption)
                                .foregroundStyle(.orange)
                            Text("Demo DB")
                                .font(.caption.weight(.semibold))
                                .lineLimit(1)
                            Spacer()
                            Button("Production") {
                                Task {
                                    await env.setDemoMode(false)
                                    await reload()
                                }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8)
                                .stroke(Color.orange.opacity(0.28), lineWidth: 1)
                        )
                        .padding(.horizontal, 10)
                        .padding(.top, 10)
                        .padding(.bottom, 4)
                    }

                    List(accounts, selection: $selectedAccountId) { account in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Image(systemName: account.incomingProtocol == .imap ? "server.rack" : "tray.and.arrow.down")
                                    .foregroundStyle(.secondary)
                                Text(account.displayName)
                                    .font(.subheadline.weight(.medium))
                                    .lineLimit(1)
                                if account.isDemo {
                                    Text("account.demo_badge")
                                        .font(.caption2)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(Color.accentColor.opacity(0.15), in: Capsule())
                                }
                            }
                            Text(account.emailAddress)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        .padding(.vertical, 2)
                        .tag(account.id)
                    }
                    .listStyle(.inset)

                    Divider()
                    HStack(spacing: 8) {
                        Button {
                            editorTarget = .new
                        } label: {
                            Image(systemName: "plus")
                                .font(.system(size: 12, weight: .medium))
                                .frame(width: 14, height: 14)
                        }
                        .controlSize(.small)
                        .help("Add Account")

                        Button {
                            if let acc = accounts.first(where: { $0.id == selectedAccountId }) {
                                Task { await deleteAccount(acc) }
                            }
                        } label: {
                            Image(systemName: "minus")
                                .font(.system(size: 12, weight: .medium))
                                .frame(width: 14, height: 14)
                        }
                        .controlSize(.small)
                        .disabled(selectedAccountId == nil)
                        .help("Delete Account")

                        Spacer()

                        Menu {
                            if env.isDemoMode {
                                Button("Switch to Production DB") {
                                    Task {
                                        await env.setDemoMode(false)
                                        await reload()
                                    }
                                }
                            } else {
                                Button("Enable Demo Mode (Demo DB)") {
                                    Task {
                                        await env.setDemoMode(true)
                                        await reload()
                                    }
                                }
                            }
                            Button("Reset Demo Database") {
                                Task {
                                    await env.resetDemoWorkspace()
                                    await reload()
                                }
                            }
                        } label: {
                            Label(env.isDemoMode ? "Demo DB" : "Demo", systemImage: env.isDemoMode ? "cylinder.split.1x2.fill" : "sparkles.rectangle.stack")
                                .font(.caption)
                        }
                        .controlSize(.small)
                    }
                    .padding(8)
                    .background(.bar, ignoresSafeAreaEdges: [])
                }
                .frame(width: 275)

                Divider()

                Group {
                    if let account = accounts.first(where: { $0.id == selectedAccountId }) {
                        AccountDetailSummaryView(account: account) {
                            editorTarget = .edit(account)
                        }
                    } else {
                        ContentUnavailableView(
                            "Select an Account",
                            systemImage: "person.crop.circle",
                            description: Text("Add an IMAP/POP3 + SMTP account or load the demo workspace.")
                        )
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .sheet(item: $editorTarget) { target in
            AccountEditorSheet(existingAccount: target.account) {
                Task {
                    try? await env.accountRepository.cleanupAndNormalizeFolders(accountId: target.account?.id)
                    await reload()
                    await env.syncCoordinator.configureSchedulers()
                    env.triggerRefresh()
                }
            }
            .environment(env)
        }
        .task(id: env.refreshToken) {
            await reload()
        }
    }

    private func reload() async {
        accounts = (try? await env.accountRepository.fetchAll()) ?? []
        if selectedAccountId == nil || !accounts.contains(where: { $0.id == selectedAccountId }) {
            selectedAccountId = accounts.first?.id
        }
    }

    private func deleteAccount(_ account: Account) async {
        try? env.keychainService.deleteAllCredentials(for: account.id)
        env.attachmentStorage.deleteAttachments(forAccountId: account.id)
        try? await env.accountRepository.delete(accountId: account.id)
        await env.syncCoordinator.configureSchedulers()
        env.triggerRefresh()
        await reload()
    }
}

private enum AccountEditorTarget: Identifiable {
    case new
    case edit(Account)

    var id: String {
        switch self {
        case .new: return "new"
        case .edit(let acc): return acc.id.uuidString
        }
    }

    var account: Account? {
        switch self {
        case .new: return nil
        case .edit(let acc): return acc
        }
    }
}

private struct AccountDetailSummaryView: View {
    @Environment(AppEnvironment.self) private var env
    let account: Account
    let onEdit: () -> Void

    @State private var isTesting: Bool = false
    @State private var testStatusMessage: String?

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 8)
                            .fill(Color.accentColor.opacity(0.14))
                            .frame(width: 36, height: 36)
                        Image(systemName: account.incomingProtocol == .imap ? "server.rack" : "tray.and.arrow.down")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(Color.accentColor)
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(account.displayName)
                                .font(.headline)
                                .lineLimit(1)
                            if account.isDemo {
                                Text("account.demo_badge")
                                    .font(.caption2.weight(.medium))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.accentColor.opacity(0.15), in: Capsule())
                            }
                        }
                        Text(account.emailAddress)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    Spacer()

                    Button {
                        Task { await runConnectionTest() }
                    } label: {
                        if isTesting {
                            ProgressView().controlSize(.small)
                        } else {
                            Label("action.test_connection", systemImage: "network")
                        }
                    }
                    .disabled(isTesting)

                    Button("Edit Account...", action: onEdit)
                        .buttonStyle(.borderedProminent)
                }

                if let testStatusMessage {
                    let isOK = testStatusMessage.contains("OK")
                    HStack(spacing: 6) {
                        Image(systemName: isOK ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(isOK ? .green : .red)
                        Text(testStatusMessage)
                            .font(.caption)
                            .foregroundStyle(.primary)
                        Spacer()
                        Button {
                            self.testStatusMessage = nil
                        } label: {
                            Image(systemName: "xmark")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background((isOK ? Color.green : Color.red).opacity(0.10), in: RoundedRectangle(cornerRadius: 6))
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .background(Color(nsColor: .controlBackgroundColor), ignoresSafeAreaEdges: [])

            Divider()

            Form {
                Section("Status & Helpdesk") {
                    Toggle("Enabled", isOn: Binding(
                        get: { account.isEnabled },
                        set: { val in
                            var updated = account
                            updated.isEnabled = val
                            Task {
                                try? await env.accountRepository.save(updated)
                                await env.syncCoordinator.configureSchedulers()
                                env.triggerRefresh()
                            }
                        }
                    ))
                    Toggle("account.auto_convert", isOn: Binding(
                        get: { account.autoConvertToTickets },
                        set: { val in
                            var updated = account
                            updated.autoConvertToTickets = val
                            Task {
                                try? await env.accountRepository.save(updated)
                                env.triggerRefresh()
                            }
                        }
                    ))
                }

                Section("Incoming (\(account.incomingProtocol.localizedTitle))") {
                    LabeledContent("Host") {
                        Text("\(account.incomingHost):\(account.incomingPort)")
                            .font(.body.monospaced())
                    }
                    LabeledContent("Security", value: account.incomingTLS.localizedTitle)
                    LabeledContent("Username", value: account.incomingUsername)
                }

                Section("Outgoing (SMTP)") {
                    LabeledContent("Host") {
                        Text("\(account.smtpHost):\(account.smtpPort)")
                            .font(.body.monospaced())
                    }
                    LabeledContent("Security", value: account.smtpTLS.localizedTitle)
                    LabeledContent("Username", value: account.smtpUsername)
                }
            }
            .formStyle(.grouped)
        }
        .onChange(of: account.id) { _, _ in
            testStatusMessage = nil
        }
    }

    private func runConnectionTest() async {
        isTesting = true
        defer { isTesting = false }
        let inPass = (try? env.keychainService.loadPassword(accountId: account.id, kind: .incoming)) ?? ""
        let smtpPass = (try? env.keychainService.loadPassword(accountId: account.id, kind: .smtp)) ?? ""
        do {
            try await SyncCoordinator.testAccountConnection(
                account: account,
                incomingPassword: inPass,
                smtpPassword: smtpPass
            )
            testStatusMessage = account.isDemo ? "OK (Demo account simulated)" : "OK — IMAP/POP3 and SMTP connected."
        } catch {
            testStatusMessage = error.localizedDescription
        }
    }
}

private struct AccountEditorSheet: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss

    let existingAccount: Account?
    let onSaved: () -> Void

    @State private var accountId: UUID = UUID()
    @State private var displayName: String = ""
    @State private var emailAddress: String = ""
    @State private var incomingProtocol: MailIncomingProtocol = .imap
    @State private var incomingHost: String = ""
    @State private var incomingPort: Int = 993
    @State private var incomingTLS: TLSMode = .implicitTLS
    @State private var incomingUsername: String = ""
    @State private var incomingPassword: String = ""

    @State private var smtpHost: String = ""
    @State private var smtpPort: Int = 465
    @State private var smtpTLS: TLSMode = .implicitTLS
    @State private var smtpUsername: String = ""
    @State private var smtpPassword: String = ""
    @State private var autoConvertToTickets: Bool = false
    @State private var isDemo: Bool = false

    @State private var isTesting: Bool = false
    @State private var statusText: String?

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section("Account Identity") {
                    TextField("Display Name", text: $displayName)
                    TextField("Email Address", text: $emailAddress)
                    Toggle("account.auto_convert", isOn: $autoConvertToTickets)
                }

                Section("Incoming Server") {
                    Picker("Protocol", selection: $incomingProtocol) {
                        ForEach(MailIncomingProtocol.allCases, id: \.self) { proto in
                            Text(proto.localizedTitle).tag(proto)
                        }
                    }
                    .onChange(of: incomingProtocol) { _, newProto in
                        if existingAccount == nil {
                            incomingPort = newProto == .imap ? (incomingTLS == .implicitTLS ? 993 : 143) : (incomingTLS == .implicitTLS ? 995 : 110)
                        }
                    }
                    TextField("Host", text: $incomingHost)
                    TextField("Port", value: $incomingPort, format: .number)
                    Picker("Security (TLS)", selection: $incomingTLS) {
                        ForEach(TLSMode.allCases, id: \.self) { mode in
                            Text(mode.localizedTitle).tag(mode)
                        }
                    }
                    TextField("Username", text: $incomingUsername)
                    SecureField("Password (stored in Keychain)", text: $incomingPassword)
                }

                Section("Outgoing Server (SMTP)") {
                    TextField("SMTP Host", text: $smtpHost)
                    TextField("Port", value: $smtpPort, format: .number)
                    Picker("Security (TLS)", selection: $smtpTLS) {
                        ForEach(TLSMode.allCases, id: \.self) { mode in
                            Text(mode.localizedTitle).tag(mode)
                        }
                    }
                    TextField("SMTP Username", text: $smtpUsername)
                    SecureField("SMTP Password (stored in Keychain)", text: $smtpPassword)
                }

                if let statusText {
                    Section {
                        Text(statusText)
                            .font(.caption)
                            .foregroundStyle(statusText.hasPrefix("OK") ? .green : .red)
                    }
                }
            }
            .formStyle(.grouped)

            Divider()
            HStack {
                Button {
                    Task { await testCurrentSettings() }
                } label: {
                    if isTesting {
                        ProgressView().controlSize(.small)
                    } else {
                        Label("action.test_connection", systemImage: "network")
                    }
                }
                .disabled(isTesting || incomingHost.isEmpty || smtpHost.isEmpty)

                Spacer()
                Button("action.cancel") { dismiss() }
                Button("action.save") {
                    Task { await saveAccount() }
                }
                .buttonStyle(.borderedProminent)
                .disabled(emailAddress.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(12)
        }
        .frame(width: 520, height: 600)
        .onAppear {
            if let acc = existingAccount {
                accountId = acc.id
                displayName = acc.displayName
                emailAddress = acc.emailAddress
                incomingProtocol = acc.incomingProtocol
                incomingHost = acc.incomingHost
                incomingPort = acc.incomingPort
                incomingTLS = acc.incomingTLS
                incomingUsername = acc.incomingUsername
                smtpHost = acc.smtpHost
                smtpPort = acc.smtpPort
                smtpTLS = acc.smtpTLS
                smtpUsername = acc.smtpUsername
                autoConvertToTickets = acc.autoConvertToTickets
                isDemo = acc.isDemo
                incomingPassword = (try? env.keychainService.loadPassword(accountId: acc.id, kind: .incoming)) ?? ""
                smtpPassword = (try? env.keychainService.loadPassword(accountId: acc.id, kind: .smtp)) ?? ""
            }
        }
    }

    private func buildAccountModel() -> Account {
        let base = existingAccount
        return Account(
            id: accountId,
            displayName: displayName.isEmpty ? emailAddress : displayName,
            emailAddress: emailAddress.trimmingCharacters(in: .whitespacesAndNewlines),
            incomingProtocol: incomingProtocol,
            incomingHost: incomingHost.trimmingCharacters(in: .whitespacesAndNewlines),
            incomingPort: incomingPort,
            incomingTLS: incomingTLS,
            incomingUsername: incomingUsername.isEmpty ? emailAddress : incomingUsername,
            smtpHost: smtpHost.trimmingCharacters(in: .whitespacesAndNewlines),
            smtpPort: smtpPort,
            smtpTLS: smtpTLS,
            smtpUsername: smtpUsername.isEmpty ? emailAddress : smtpUsername,
            pop3PollIntervalMinutes: base?.pop3PollIntervalMinutes ?? env.settingsStore.data.defaultPOP3PollIntervalMinutes,
            pop3DeletePolicy: base?.pop3DeletePolicy ?? env.settingsStore.data.defaultPOP3DeletePolicy,
            pop3DeleteAfterDays: base?.pop3DeleteAfterDays ?? env.settingsStore.data.defaultPOP3DeleteAfterDays,
            autoConvertToTickets: autoConvertToTickets,
            defaultMailSignatureId: base?.defaultMailSignatureId,
            defaultTicketSignatureId: base?.defaultTicketSignatureId,
            isEnabled: base?.isEnabled ?? true,
            isDemo: isDemo,
            lastSyncAt: base?.lastSyncAt,
            lastSyncError: base?.lastSyncError,
            createdAt: base?.createdAt ?? Date()
        )
    }

    private func testCurrentSettings() async {
        isTesting = true
        defer { isTesting = false }
        let model = buildAccountModel()
        do {
            try await SyncCoordinator.testAccountConnection(
                account: model,
                incomingPassword: incomingPassword,
                smtpPassword: smtpPassword
            )
            statusText = "OK — Incoming and SMTP servers verified."
        } catch {
            statusText = error.localizedDescription
        }
    }

    private func saveAccount() async {
        let model = buildAccountModel()
        do {
            if !incomingPassword.isEmpty {
                try env.keychainService.savePassword(incomingPassword, accountId: model.id, kind: .incoming)
            }
            if !smtpPassword.isEmpty {
                try env.keychainService.savePassword(smtpPassword, accountId: model.id, kind: .smtp)
            }
            try await env.accountRepository.save(model)
            _ = try await env.accountRepository.ensureDefaultFolders(for: model)
            onSaved()
            dismiss()
        } catch {
            statusText = error.localizedDescription
        }
    }
}
