import SwiftUI

struct SettingsView: View {
    @Environment(AppEnvironment.self) private var env

    var body: some View {
        TabView {
            AccountsSettingsTab()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .tabItem {
                    Label("settings.tab.accounts", systemImage: "person.2")
                }

            SyncSettingsTab()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .tabItem {
                    Label("settings.tab.sync", systemImage: "arrow.triangle.2.circlepath")
                }

            EditorSettingsTab()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .tabItem {
                    Label("settings.tab.editor", systemImage: "textformat")
                }

            SignaturesSettingsTab()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .tabItem {
                    Label("settings.tab.signatures", systemImage: "signature")
                }

            TemplatesSettingsTab()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .tabItem {
                    Label("settings.tab.templates", systemImage: "text.badge.plus")
                }

            AttributionSettingsTab()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .tabItem {
                    Label("settings.tab.attribution", systemImage: "text.quote")
                }

            TicketRulesSettingsTab()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .tabItem {
                    Label("settings.tab.ticket_rules", systemImage: "ticket")
                }

            LabelsAndRulesSettingsTab()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .tabItem {
                    Label("settings.tab.labels_rules", systemImage: "tag")
                }

            StorageAndBackupSettingsTab()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .tabItem {
                    Label("Storage & Backup", systemImage: "externaldrive")
                }

            RMABridgeSettingsTab()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .tabItem {
                    Label("RMA Bridge", systemImage: "tablecells.badge.ellipsis")
                }
        }
        .frame(width: 980, height: 670)
        .environment(env)
    }
}
