import SwiftUI

struct RMABridgeSettingsTab: View {
    @Environment(AppEnvironment.self) private var env

    @State private var apiToken: String = ""
    @State private var isTesting: Bool = false
    @State private var healthResult: RMABridgeHealth?
    @State private var testError: String?
    @State private var tokenSavedNotice: String?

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
        }
        .formStyle(.grouped)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task {
            apiToken = env.rmaBridge.loadToken()
        }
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
