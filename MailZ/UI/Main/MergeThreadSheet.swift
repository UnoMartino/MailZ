import SwiftUI

struct MergeThreadSheet: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss

    let sourceThreadId: UUID
    let sourceTitle: String
    let onMerged: (UUID) -> Void

    @State private var candidates: [ThreadListItem] = []
    @State private var searchText: String = ""
    @State private var selectedTargetThreadId: UUID?
    @State private var isMerging: Bool = false

    private var filteredCandidates: [ThreadListItem] {
        candidates
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Merge Thread / Ticket", systemImage: "arrow.triangle.merge")
                    .font(.headline)
                Spacer()
            }

            Text("Merge \"\(sourceTitle)\" into the selected target thread. All messages, attachments, labels, and notes will be combined.")
                .font(.caption)
                .foregroundStyle(.secondary)

            TextField("Search target thread or ticket code...", text: $searchText)
                .textFieldStyle(.roundedBorder)

            List(filteredCandidates, selection: $selectedTargetThreadId) { item in
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            if let ticket = item.ticket {
                                TicketStatusBadge(status: ticket.status, code: ticket.displayCode, compact: true)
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
            .frame(height: 260)

            HStack {
                Spacer()
                Button("action.cancel") { dismiss() }
                Button {
                    guard let targetId = selectedTargetThreadId else { return }
                    isMerging = true
                    Task {
                        try? await env.mergeSplitService.merge(
                            sourceThreadId: sourceThreadId,
                            into: targetId,
                            agentName: env.settingsStore.data.agentDisplayName
                        )
                        isMerging = false
                        onMerged(targetId)
                        env.triggerRefresh()
                        dismiss()
                    }
                } label: {
                    if isMerging {
                        ProgressView().controlSize(.small)
                    } else {
                        Label("Merge Into Selected", systemImage: "arrow.triangle.merge")
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(selectedTargetThreadId == nil || isMerging)
            }
        }
        .padding(16)
        .frame(width: 520)
        .task(id: searchText) {
            if !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                try? await Task.sleep(for: .milliseconds(180))
                if Task.isCancelled { return }
            }
            candidates = (try? await env.mailRepository.fetchAllThreadsForPicker(
                excludingThreadId: sourceThreadId,
                searchQuery: searchText,
                limit: 60
            )) ?? []
        }
    }
}
