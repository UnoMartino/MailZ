import SwiftUI

struct LinkThreadToTicketSheet: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss

    let ticket: Ticket
    let existingLinkedThreadIds: Set<UUID>
    let onLinked: (TicketLinkedThread) -> Void

    @State private var candidates: [ThreadListItem] = []
    @State private var searchText: String = ""
    @State private var selectedThreadId: UUID?
    @State private var labelText: String = ""
    @State private var isLinking: Bool = false

    private var filteredCandidates: [ThreadListItem] {
        candidates.filter { !existingLinkedThreadIds.contains($0.thread.id) }
    }

    private var resolvedLabel: String {
        let trimmed = labelText.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Linked" : trimmed
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Link Thread to \(ticket.displayCode)", systemImage: "link.badge.plus")
                    .font(.headline)
                Spacer()
            }

            Text("Attach an external conversation (e.g. vendor support, RMA, distributor) to this ticket without mixing customer replies.")
                .font(.caption)
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 6) {
                Text("Link Label")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)

                if !env.settingsStore.data.linkedThreadLabelPresets.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(env.settingsStore.data.linkedThreadLabelPresets, id: \.self) { preset in
                                let isSelected = labelText.caseInsensitiveCompare(preset) == .orderedSame
                                Button(preset) {
                                    labelText = preset
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .tint(isSelected ? .accentColor : .secondary)
                            }
                        }
                    }
                }

                TextField("Custom label (e.g. Vendor, RMA, Logistics)", text: $labelText)
                    .textFieldStyle(.roundedBorder)
            }

            TextField("Search thread subject, sender, or ticket code...", text: $searchText)
                .textFieldStyle(.roundedBorder)

            List(filteredCandidates, selection: $selectedThreadId) { item in
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            if let linkedTicket = item.ticket {
                                TicketStatusBadge(status: linkedTicket.status, code: linkedTicket.displayCode, compact: true)
                            }
                            Text(item.thread.displaySubject)
                                .font(.subheadline.weight(.medium))
                                .lineLimit(1)
                        }
                        Text("\(item.thread.participantSummary) · \(item.thread.messageCount) messages")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .tag(item.thread.id)
            }
            .listStyle(.inset)
            .frame(height: 240)

            HStack {
                Spacer()
                Button("action.cancel") { dismiss() }
                Button {
                    guard let threadId = selectedThreadId else { return }
                    isLinking = true
                    Task {
                        if let created = try? await env.ticketWorkflow.linkThreadToTicket(
                            ticketId: ticket.id,
                            threadId: threadId,
                            label: resolvedLabel
                        ) {
                            onLinked(created)
                            env.triggerRefresh()
                        }
                        isLinking = false
                        dismiss()
                    }
                } label: {
                    if isLinking {
                        ProgressView().controlSize(.small)
                    } else {
                        Label("Link Thread", systemImage: "link")
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(selectedThreadId == nil || isLinking)
            }
        }
        .padding(16)
        .frame(width: 540)
        .onAppear {
            if labelText.isEmpty {
                labelText = env.settingsStore.data.linkedThreadLabelPresets.first ?? "Vendor"
            }
        }
        .task(id: searchText) {
            if !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                try? await Task.sleep(for: .milliseconds(180))
                if Task.isCancelled { return }
            }
            candidates = (try? await env.mailRepository.fetchAllThreadsForPicker(
                excludingThreadId: ticket.threadId,
                searchQuery: searchText,
                limit: 60
            )) ?? []
        }
    }
}
