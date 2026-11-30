import SwiftUI

struct TicketRulesSettingsTab: View {
    @Environment(AppEnvironment.self) private var env

    var body: some View {
        @Bindable var store = env.settingsStore

        Form {
            Section("Subject Ticket Tagging") {
                Toggle("Append ticket identifier [PREFIX - XXX] to outgoing ticket subjects", isOn: $store.data.ticketTaggingEnabled)

                TextField("Team / Workstation Prefix", text: $store.data.ticketTagPrefix)
                    .disabled(!store.data.ticketTaggingEnabled)

                TextField("Separator", text: $store.data.ticketTagSeparator)
                    .disabled(!store.data.ticketTaggingEnabled)

                Stepper("Digits: \(store.data.ticketTagDigits)", value: $store.data.ticketTagDigits, in: 2...8)
                    .disabled(!store.data.ticketTaggingEnabled)

                Picker("Tag Position", selection: $store.data.ticketTagPosition) {
                    Text("Prefix ([TAG] Subject)").tag(TicketTagPosition.prefix)
                    Text("Suffix (Subject [TAG])").tag(TicketTagPosition.suffix)
                }
                .disabled(!store.data.ticketTaggingEnabled)

                let sampleCode = TicketNumberFormatter.formatDisplayCode(sequenceNumber: 42, settings: store.data)
                let sampleSubject = TicketNumberFormatter.applyTagToSubject(
                    "Re: TLS Handshake Failure",
                    displayCode: sampleCode,
                    settings: store.data
                )
                LabeledContent("Preview Subject", value: sampleSubject)
                    .font(.caption.monospaced())

                if !store.data.ticketTaggingEnabled {
                    Text("When disabled, MailZ identifies threads via X-MailZ-Ticket-ID, In-Reply-To, References, and content heuristics without modifying the email subject.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section("Automatic Support CC (Auto-DW)") {
                Toggle("Automatically add service/support address to CC on ticket replies", isOn: $store.data.autoCCEnabled)
                TextField("Support / Service Email Address", text: $store.data.autoCCAddress)
                    .disabled(!store.data.autoCCEnabled)
                Text("Always sent in CC (even if matching the From address). Incoming copies with the same Message-ID are automatically deduplicated to prevent ticket loops.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("SLA Response Target") {
                Stepper(
                    "Global SLA Threshold: \(SLAEvaluation.formatDuration(minutes: store.data.defaultSLAMinutes))",
                    value: $store.data.defaultSLAMinutes,
                    in: 15...4320,
                    step: 30
                )
                Text("Tickets awaiting an agent response beyond this threshold are highlighted in Helpdesk and in Needs Attention (SLA). Can also be overridden per ticket.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Ticket Reply Defaults") {
                Toggle("Use Reply All by default when replying from a ticket", isOn: $store.data.ticketDefaultReplyAll)
                Picker("Default Status After Agent Reply", selection: $store.data.ticketReplyDefaultNextStatus) {
                    ForEach(TicketStatus.allCases, id: \.self) { status in
                        Label(status.localizedTitle, systemImage: status.systemImage).tag(status)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
