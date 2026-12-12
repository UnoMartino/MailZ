import SwiftUI

struct RMABridgeSettingsTab: View {
    @Environment(AppEnvironment.self) private var env

    @State private var apiToken: String = ""
    @State private var isTesting: Bool = false
    @State private var healthResult: RMABridgeHealth?
    @State private var testError: String?
    @State private var tokenSavedNotice: String?
    @State private var templates: [CannedResponse] = []

    var body: some View {
        @Bindable var store = env.settingsStore

        Form {
            Section("Windows Excel COM Bridge") {
                Toggle("Enable Excel RMA integration (SERWISOWY2026.xlsm)", isOn: $store.data.rmaBridgeEnabled)

                TextField("Server Base URL", text: $store.data.rmaBridgeBaseURL)
                    .textFieldStyle(.roundedBorder)

                HStack(spacing: 8) {
                    SecureField("API Bearer Token", text: $apiToken)
                        .textFieldStyle(.roundedBorder)
                    Button("Save Token") {
                        do {
                            try env.rmaBridge.saveToken(apiToken)
                            tokenSavedNotice = "Token saved in Keychain."
                        } catch {
                            testError = error.localizedDescription
                        }
                    }
                    .buttonStyle(.bordered)
                }

                if let tokenSavedNotice {
                    Text(tokenSavedNotice)
                        .font(.caption)
                        .foregroundStyle(.green)
                }

                Text("Connects over LAN to MailZ-RMA-Bridge running in Session 1 on the Windows host with SERWISOWY2026.xlsm and Numery_seryjne.xlsm open in Excel.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Connection Status") {
                HStack(spacing: 10) {
                    Button {
                        Task { await testConnection() }
                    } label: {
                        if isTesting {
                            ProgressView().controlSize(.small)
                        } else {
                            Label("Test Connection", systemImage: "antenna.radiowaves.left.and.right")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(isTesting)

                    if let health = healthResult {
                        Label(
                            health.status.uppercased(),
                            systemImage: health.serwisowyOpen ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
                        )
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(health.serwisowyOpen ? .green : .orange)
                    }
                }

                if let testError {
                    Text(testError)
                        .font(.caption)
                        .foregroundStyle(.red)
                }

                if let health = healthResult {
                    VStack(alignment: .leading, spacing: 6) {
                        statusRow("Excel COM", ok: health.excelConnected, detail: health.excelVersion.map { "v\($0)" } ?? "Disconnected")
                        statusRow(
                            "SERWISOWY2026.xlsm",
                            ok: health.serwisowyOpen,
                            detail: health.serwisowyOpen ? "\(health.rowCount) rows, AutoSave: \(health.serwisowyAutosave == true ? "On" : "Off")" : "Not open"
                        )
                        statusRow("Numery_seryjne.xlsm", ok: health.numerySeryjneOpen, detail: health.numerySeryjneOpen ? "Open" : "Not open")
                        statusRow("Numery seryjne_Stare.xls", ok: health.numerySeryjneStareOpen, detail: health.numerySeryjneStareOpen ? "Open" : "Optional / closed")
                        statusRow("CRS Folder (Z:\\SERWISOWE)", ok: health.crsDirAccessible && health.crsOutputAccessible, detail: health.crsOutputAccessible ? "Accessible" : "Unavailable")
                        if let err = health.error, !err.isEmpty {
                            Text(err)
                                .font(.caption)
                                .foregroundStyle(.red)
                        }
                    }
                    .padding(.top, 4)
                }
            }

            Section("Printing & Client Dispatch Profiles") {
                TextField("Default Windows Printer", text: $store.data.rmaDefaultPrinterName)
                    .textFieldStyle(.roundedBorder)

                if store.data.clientDispatchProfiles.isEmpty {
                    Text("Configure default CRS language, printer copies, email template, and ticket close behavior per client.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(store.data.clientDispatchProfiles) { profile in
                        let binding = profileBinding(for: profile)
                        let profileID = profile.id
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 8) {
                                TextField("Client name (e.g. Cloudferro)", text: binding.clientName)
                                    .textFieldStyle(.roundedBorder)

                                if !env.excelRMAController.distinctClients.isEmpty {
                                    Menu {
                                        ForEach(env.excelRMAController.distinctClients, id: \.self) { name in
                                            Button(name) {
                                                binding.clientName.wrappedValue = name
                                            }
                                        }
                                    } label: {
                                        Label("Pick", systemImage: "chevron.down.circle")
                                    }
                                    .menuStyle(.borderlessButton)
                                    .fixedSize()
                                }

                                Button(role: .destructive) {
                                    store.data.clientDispatchProfiles.removeAll { $0.id == profileID }
                                } label: {
                                    Image(systemName: "trash")
                                }
                                .buttonStyle(.borderless)
                                .help("Remove profile")
                            }

                            HStack(spacing: 12) {
                                Picker("CRS", selection: binding.crsMode) {
                                    ForEach(DispatchCRSMode.allCases) { mode in
                                        Text(mode.displayTitle).tag(mode)
                                    }
                                }
                                .frame(width: 170)

                                Picker("Mail Template", selection: binding.emailTemplateShortcut) {
                                    Text("Bez maila").tag("")
                                    ForEach(templates) { tpl in
                                        Text("\(tpl.shortcut) — \(tpl.title)").tag(tpl.shortcut)
                                    }
                                }
                            }

                            HStack(spacing: 16) {
                                Toggle("Print CRS", isOn: binding.autoPrintCRS)
                                    .toggleStyle(.checkbox)

                                Stepper("Copies: \(binding.wrappedValue.printCopies)", value: binding.printCopies, in: 1...10)
                                    .disabled(!binding.wrappedValue.autoPrintCRS)

                                Toggle("Sync SN", isOn: binding.syncSerialsOnClose)
                                    .toggleStyle(.checkbox)

                                Toggle("Close Tickets", isOn: binding.closeMailZTickets)
                                    .toggleStyle(.checkbox)
                            }
                            .font(.caption)
                        }
                        .padding(10)
                        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                    }
                }

                HStack {
                    Button {
                        store.data.clientDispatchProfiles.append(ClientDispatchProfile())
                    } label: {
                        Label("Add Client Profile", systemImage: "plus")
                    }
                    .controlSize(.regular)

                    Spacer()
                }
            }
        }
        .formStyle(.grouped)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task {
            apiToken = env.rmaBridge.loadToken()
            templates = (try? await env.assetRepository.fetchAllCannedResponses()) ?? []
        }
    }

    private func profileBinding(for profile: ClientDispatchProfile) -> Binding<ClientDispatchProfile> {
        let profileID = profile.id
        return Binding(
            get: {
                env.settingsStore.data.clientDispatchProfiles.first(where: { $0.id == profileID }) ?? profile
            },
            set: { updated in
                if let index = env.settingsStore.data.clientDispatchProfiles.firstIndex(where: { $0.id == profileID }) {
                    env.settingsStore.data.clientDispatchProfiles[index] = updated
                }
            }
        )
    }

    @ViewBuilder
    private func statusRow(_ label: String, ok: Bool, detail: String) -> some View {
        HStack {
            Image(systemName: ok ? "checkmark.circle.fill" : "xmark.circle.fill")
                .foregroundStyle(ok ? .green : .secondary)
                .font(.caption)
            Text(label)
                .font(.caption.weight(.medium))
            Spacer()
            Text(detail)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func testConnection() async {
        isTesting = true
        testError = nil
        tokenSavedNotice = nil
        defer { isTesting = false }

        let trimmed = apiToken.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            try? env.rmaBridge.saveToken(trimmed)
        }

        do {
            healthResult = try await env.rmaBridge.health(
                baseURL: env.settingsStore.data.rmaBridgeBaseURL,
                tokenOverride: trimmed
            )
        } catch {
            healthResult = nil
            testError = error.localizedDescription
        }
    }
}
