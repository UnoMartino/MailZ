import SwiftUI

struct AttributionSettingsTab: View {
    @Environment(AppEnvironment.self) private var env

    private static let sampleDate = Date()

    private let customVariables: [String] = [
        "{{sender_name}}",
        "{{sender_email}}",
        "{{to}}",
        "{{cc}}",
        "{{date}}",
        "{{subject}}",
        "{{ticket_id}}"
    ]

    var body: some View {
        @Bindable var store = env.settingsStore

        Form {
            Section("Reply & Forward Attribution Style") {
                Picker("Style", selection: $store.data.attributionStyle) {
                    ForEach(AttributionStyle.allCases, id: \.self) { style in
                        Text(style.localizedTitle).tag(style)
                    }
                }
                .pickerStyle(.segmented)
            }

            if store.data.attributionStyle == .custom {
                Section("Custom Attribution Template") {
                    TextEditor(text: $store.data.customAttributionTemplate)
                        .font(.system(.caption, design: .monospaced))
                        .scrollContentBackground(.hidden)
                        .padding(6)
                        .frame(height: 76)
                        .background(Color(nsColor: .textBackgroundColor))
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6)
                                .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
                        )

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(customVariables, id: \.self) { token in
                                Button(token) {
                                    store.data.customAttributionTemplate += token
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                            }
                        }
                    }
                }
            }

            Section("Live Preview") {
                let sampleContext = AttributionContext(
                    senderName: "Anna Nowak",
                    senderEmail: "anna.nowak@client.example",
                    toList: "Acme Support <support@acme.example>",
                    ccList: "it-ops@client.example",
                    date: Self.sampleDate,
                    subject: "Błąd certyfikatu TLS na bramce EU-West-2",
                    ticketId: "TICKET - 001"
                )
                let preview = AttributionBuilder.build(
                    style: store.data.attributionStyle,
                    customTemplate: store.data.customAttributionTemplate,
                    context: sampleContext
                )

                HTMLPreviewWebView(
                    htmlBody: preview.html + "<p>Dzień dobry, przesyłam raport diagnostyczny...</p>"
                )
                .frame(height: 165)
                .background(Color(nsColor: .textBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(Color.secondary.opacity(0.2), lineWidth: 1)
                )
            }
        }
        .formStyle(.grouped)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
