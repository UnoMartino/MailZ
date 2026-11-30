import SwiftUI

struct RecipientTokenField: View {
    @Environment(AppEnvironment.self) private var env
    let labelKey: LocalizedStringKey
    @Binding var recipients: [EmailAddress]
    @State private var draftText: String = ""
    @State private var suggestions: [Contact] = []
    @State private var showSuggestions: Bool = false

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Text(labelKey)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(width: 52, alignment: .trailing)
                .padding(.top, 5)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(recipients) { recipient in
                        HStack(spacing: 4) {
                            Text(recipient.name?.isEmpty == false ? recipient.name! : recipient.email)
                                .font(.caption)
                                .lineLimit(1)
                            Button {
                                recipients.removeAll { $0.normalizedEmail == recipient.normalizedEmail }
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.accentColor.opacity(0.14), in: Capsule())
                        .help(recipient.formatted)
                    }

                    TextField("", text: $draftText, prompt: Text("name@domain.example"))
                        .textFieldStyle(.plain)
                        .font(.caption)
                        .frame(minWidth: 160)
                        .onSubmit {
                            if let first = suggestions.first,
                               !draftText.contains("@") && !draftText.trimmingCharacters(in: .whitespaces).isEmpty {
                                selectContact(first)
                            } else {
                                commitDraft()
                            }
                        }
                        .onChange(of: draftText) { _, newValue in
                            if newValue.contains(",") || newValue.contains(";") {
                                commitDraft()
                            } else {
                                Task { await refreshSuggestions(for: newValue) }
                            }
                        }
                        .popover(isPresented: $showSuggestions, arrowEdge: .bottom) {
                            VStack(alignment: .leading, spacing: 0) {
                                ForEach(suggestions) { contact in
                                    Button {
                                        selectContact(contact)
                                    } label: {
                                        HStack(spacing: 8) {
                                            Image(systemName: contact.isVIP ? "star.fill" : "person.crop.circle")
                                                .foregroundStyle(contact.isVIP ? .orange : .secondary)
                                                .font(.caption)
                                            VStack(alignment: .leading, spacing: 1) {
                                                Text(contact.effectiveName)
                                                    .font(.caption.weight(.medium))
                                                HStack(spacing: 4) {
                                                    Text(contact.email)
                                                    if !contact.company.isEmpty {
                                                        Text("· \(contact.company)")
                                                    }
                                                }
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                            }
                                            Spacer()
                                        }
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 6)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    Divider()
                                }
                            }
                            .frame(width: 300)
                        }
                }
                .padding(.vertical, 3)
            }
            .frame(minHeight: 24)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
    }

    private func refreshSuggestions(for query: String) async {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else {
            suggestions = []
            showSuggestions = false
            return
        }
        let found = (try? await env.contactRepository.search(query: trimmed, limit: 6)) ?? []
        let existingEmails = Set(recipients.map(\.normalizedEmail))
        suggestions = found.filter { !existingEmails.contains($0.email.lowercased()) }
        showSuggestions = !suggestions.isEmpty
    }

    private func selectContact(_ contact: Contact) {
        recipients = EmailAddress.deduplicated(recipients + [contact.emailAddress])
        draftText = ""
        suggestions = []
        showSuggestions = false
    }

    private func commitDraft() {
        let cleaned = draftText
            .replacingOccurrences(of: ";", with: ",")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        let parsed = EmailAddress.parseList(cleaned)
        if !parsed.isEmpty {
            recipients = EmailAddress.deduplicated(recipients + parsed)
            draftText = ""
            suggestions = []
            showSuggestions = false
        }
    }
}
