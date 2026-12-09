import SwiftUI

struct TicketRulesSettingsTab: View {
    @Environment(AppEnvironment.self) private var env
    @State private var newPresetName: String = ""
    @State private var newHolidayDate: Date = Date()

    private static let holidayISOFormatter: DateFormatter = {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = TimeZone.current
        df.dateFormat = "yyyy-MM-dd"
        return df
    }()

    private static let weekdayLabels: [(weekday: Int, title: String)] = [
        (2, "Mon"), (3, "Tue"), (4, "Wed"), (5, "Thu"), (6, "Fri"), (7, "Sat"), (1, "Sun")
    ]

    private static let startTimeQuarterHourSlots: [Int] = Array(stride(from: 0, through: 23 * 60 + 45, by: 15))
    private static let endTimeQuarterHourSlots: [Int] = Array(stride(from: 15, through: 24 * 60, by: 15))

    private static func formatMinutesOfDay(_ totalMinutes: Int) -> String {
        String(format: "%02d:%02d", totalMinutes / 60, totalMinutes % 60)
    }

    private var startMinutesBinding: Binding<Int> {
        Binding(
            get: {
                let raw = env.settingsStore.data.slaWorkStartHour * 60 + env.settingsStore.data.slaWorkStartMinute
                let clamped = min(max(0, raw), 23 * 60 + 45)
                return (clamped / 15) * 15
            },
            set: { newMinutes in
                let clamped = min(max(0, newMinutes), 23 * 60 + 45)
                env.settingsStore.data.slaWorkStartHour = clamped / 60
                env.settingsStore.data.slaWorkStartMinute = clamped % 60
            }
        )
    }

    private var endMinutesBinding: Binding<Int> {
        Binding(
            get: {
                let raw = env.settingsStore.data.slaWorkEndHour * 60 + env.settingsStore.data.slaWorkEndMinute
                let clamped = min(max(15, raw), 24 * 60)
                return (clamped / 15) * 15
            },
            set: { newMinutes in
                let clamped = min(max(15, newMinutes), 24 * 60)
                env.settingsStore.data.slaWorkEndHour = clamped / 60
                env.settingsStore.data.slaWorkEndMinute = clamped % 60
            }
        )
    }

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

            Section("SLA Business Hours & Holidays") {
                Toggle("Count SLA elapsed time only during business hours", isOn: $store.data.slaBusinessHoursEnabled)

                if store.data.slaBusinessHoursEnabled {
                    HStack(spacing: 6) {
                        Text("Workdays:")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        ForEach(Self.weekdayLabels, id: \.weekday) { day in
                            let isSelected = store.data.slaWorkDays.contains(day.weekday)
                            Button(day.title) {
                                if isSelected {
                                    store.data.slaWorkDays.removeAll { $0 == day.weekday }
                                } else {
                                    store.data.slaWorkDays.append(day.weekday)
                                }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .tint(isSelected ? .accentColor : .secondary)
                        }
                    }

                    HStack(spacing: 12) {
                        Picker("Start", selection: startMinutesBinding) {
                            ForEach(Self.startTimeQuarterHourSlots, id: \.self) { minutes in
                                Text(Self.formatMinutesOfDay(minutes)).tag(minutes)
                            }
                        }
                        .frame(width: 150)

                        Picker("End", selection: endMinutesBinding) {
                            ForEach(Self.endTimeQuarterHourSlots, id: \.self) { minutes in
                                Text(Self.formatMinutesOfDay(minutes)).tag(minutes)
                            }
                        }
                        .frame(width: 150)
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("Holidays (\(store.data.slaHolidays.count))")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("Add Polish Holidays (\(Calendar.current.component(.year, from: Date())))") {
                                let year = Calendar.current.component(.year, from: Date())
                                let merged = Set(store.data.slaHolidays).union(AppSettingsData.polishPublicHolidays(forYear: year))
                                store.data.slaHolidays = merged.sorted()
                            }
                            .controlSize(.small)
                        }

                        HStack(spacing: 8) {
                            DatePicker("Holiday Date", selection: $newHolidayDate, displayedComponents: .date)
                                .labelsHidden()
                            Button("Add Holiday") {
                                let iso = Self.holidayISOFormatter.string(from: newHolidayDate)
                                if !store.data.slaHolidays.contains(iso) {
                                    store.data.slaHolidays.append(iso)
                                    store.data.slaHolidays.sort()
                                }
                            }
                            .controlSize(.small)
                        }

                        if !store.data.slaHolidays.isEmpty {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 6) {
                                    ForEach(store.data.slaHolidays, id: \.self) { iso in
                                        HStack(spacing: 4) {
                                            Text(iso)
                                                .font(.caption.monospacedDigit())
                                            Button {
                                                store.data.slaHolidays.removeAll { $0 == iso }
                                            } label: {
                                                Image(systemName: "xmark.circle.fill")
                                                    .font(.caption2)
                                                    .foregroundStyle(.secondary)
                                            }
                                            .buttonStyle(.plain)
                                        }
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 3)
                                        .background(Color.secondary.opacity(0.12), in: Capsule())
                                    }
                                }
                            }
                        }
                    }
                }
            }

            Section("Ticket Reply & Linking Automation") {
                Toggle("Use Reply All by default when replying from a ticket", isOn: $store.data.ticketDefaultReplyAll)
                Picker("Default Status After Agent Reply", selection: $store.data.ticketReplyDefaultNextStatus) {
                    ForEach(TicketStatus.allCases, id: \.self) { status in
                        Label(status.localizedTitle, systemImage: status.systemImage).tag(status)
                    }
                }
                Toggle("Auto-link incoming threads matching a ticket Serial Number", isOn: $store.data.autoLinkBySerialNumberEnabled)
                Toggle("Warn before sending when attachment is mentioned but missing", isOn: $store.data.warnMissingAttachmentOnSend)
            }

            Section("Linked Thread Names") {
                if store.data.linkedThreadLabelPresets.isEmpty {
                    Text("No preset names configured.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(Array(store.data.linkedThreadLabelPresets.enumerated()), id: \.offset) { index, name in
                        HStack {
                            Text(name)
                            Spacer()
                            Button(role: .destructive) {
                                store.data.linkedThreadLabelPresets.remove(at: index)
                            } label: {
                                Image(systemName: "trash")
                                    .font(.caption)
                            }
                            .buttonStyle(.borderless)
                            .help("Remove preset")
                        }
                    }
                }

                HStack(spacing: 8) {
                    TextField("New preset name (e.g. Service, Warranty)", text: $newPresetName)
                        .onSubmit { addPresetName() }
                    Button("Add") {
                        addPresetName()
                    }
                    .disabled(newPresetName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                Button("Reset Defaults") {
                    store.data.linkedThreadLabelPresets = ["Vendor", "RMA", "Distributor", "Internal", "Logistics"]
                }
                .font(.caption)
            }
        }
        .formStyle(.grouped)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func addPresetName() {
        let trimmed = newPresetName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if !env.settingsStore.data.linkedThreadLabelPresets.contains(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            env.settingsStore.data.linkedThreadLabelPresets.append(trimmed)
        }
        newPresetName = ""
    }
}
