import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct ContactsListView: View {
    @Environment(AppEnvironment.self) private var env
    @Binding var selectedContactId: UUID?
    let searchQuery: String

    @State private var contacts: [Contact] = []
    @State private var vipOnly: Bool = false
    @State private var hasMoreContacts: Bool = false
    @State private var isLoadingMore: Bool = false
    @State private var totalContactCount: Int = 0
    @State private var lastFilterKey: String = ""
    private let pageSize: Int = 100

    private struct ContactsLoadTrigger: Equatable {
        let searchQuery: String
        let vipOnly: Bool
        let refreshToken: UUID
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Toggle("VIP Only", isOn: $vipOnly)
                    .toggleStyle(.checkbox)
                    .font(.caption)
                Spacer()
                Button {
                    Task { await addNewContact() }
                } label: {
                    Image(systemName: "plus")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("New Contact")

                Menu {
                    Button {
                        importVCF()
                    } label: {
                        Label("Import vCard (.vcf)...", systemImage: "square.and.arrow.down")
                    }
                    Button {
                        exportVCF()
                    } label: {
                        Label("Export vCard (.vcf)...", systemImage: "square.and.arrow.up")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.bar)

            Divider()

            List(selection: $selectedContactId) {
                ForEach(contacts) { contact in
                    HStack(spacing: 8) {
                        Image(systemName: contact.isVIP ? "star.circle.fill" : "person.crop.circle.fill")
                            .font(.title3)
                            .foregroundStyle(contact.isVIP ? .orange : .secondary)
                            .symbolRenderingMode(.hierarchical)

                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 4) {
                                Text(SearchHighlighter.highlighted(contact.effectiveName, query: searchQuery))
                                    .font(.subheadline.weight(.medium))
                                    .lineLimit(1)
                                if contact.autoCollected {
                                    Text("Auto")
                                        .font(.caption2)
                                        .padding(.horizontal, 4)
                                        .background(Color.secondary.opacity(0.15), in: Capsule())
                                }
                            }
                            Text(SearchHighlighter.highlighted(contact.email, query: searchQuery))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer()
                    }
                    .padding(.vertical, 2)
                    .tag(contact.id)
                    .contextMenu {
                        Button(role: .destructive) {
                            Task {
                                try? await env.contactRepository.delete(id: contact.id)
                                if selectedContactId == contact.id { selectedContactId = nil }
                                env.triggerRefresh([.sidebar, .contacts])
                            }
                        } label: {
                            Label("action.delete", systemImage: "trash")
                        }
                    }
                }

                if hasMoreContacts {
                    HStack {
                        Spacer()
                        if isLoadingMore {
                            ProgressView().controlSize(.small)
                        } else {
                            Button("Load More") {
                                Task { await loadMoreContacts() }
                            }
                            .buttonStyle(.borderless)
                            .font(.caption)
                        }
                        Spacer()
                    }
                    .padding(.vertical, 6)
                    .onAppear {
                        Task { await loadMoreContacts() }
                    }
                }
            }
            .listStyle(.inset)
        }
        .navigationTitle("Contacts")
        .task(id: ContactsLoadTrigger(
            searchQuery: searchQuery,
            vipOnly: vipOnly,
            refreshToken: env.contactsRefreshToken
        )) {
            await loadInitialContacts()
        }
    }

    private func loadInitialContacts() async {
        let key = "\(searchQuery)-\(vipOnly)"
        let filterChanged = key != lastFilterKey
        lastFilterKey = key
        let limit = filterChanged ? pageSize : min(1000, max(pageSize, contacts.count))

        totalContactCount = (try? await env.contactRepository.fetchCount()) ?? 0
        let fetched = (try? await env.contactRepository.fetchPage(
            query: searchQuery,
            vipOnly: vipOnly,
            limit: limit + 1,
            offset: 0
        )) ?? []
        hasMoreContacts = fetched.count > limit
        contacts = Array(fetched.prefix(limit))

        if selectedContactId == nil || !contacts.contains(where: { $0.id == selectedContactId }) {
            selectedContactId = contacts.first?.id
        }
    }

    private func loadMoreContacts() async {
        guard !isLoadingMore && hasMoreContacts else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }

        let fetched = (try? await env.contactRepository.fetchPage(
            query: searchQuery,
            vipOnly: vipOnly,
            limit: pageSize + 1,
            offset: contacts.count
        )) ?? []
        hasMoreContacts = fetched.count > pageSize
        let existingIds = Set(contacts.map(\.id))
        let page = fetched.prefix(pageSize).filter { !existingIds.contains($0.id) }
        contacts.append(contentsOf: page)
    }

    private func addNewContact() async {
        let newContact = Contact(
            firstName: "New",
            lastName: "Contact",
            displayName: "New Contact",
            email: "contact\(totalContactCount + 1)@example.com",
            autoCollected: false
        )
        try? await env.contactRepository.save(newContact)
        selectedContactId = newContact.id
        env.triggerRefresh([.sidebar, .contacts])
    }

    private func importVCF() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType.vCard, UTType(filenameExtension: "vcf") ?? .data]
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url,
           let raw = try? String(contentsOf: url, encoding: .utf8) {
            let parsed = VCardSerializer.importVCards(from: raw)
            Task {
                for contact in parsed {
                    if var existing = try? await env.contactRepository.find(email: contact.email) {
                        existing.firstName = contact.firstName.isEmpty ? existing.firstName : contact.firstName
                        existing.lastName = contact.lastName.isEmpty ? existing.lastName : contact.lastName
                        existing.displayName = contact.effectiveName
                        existing.company = contact.company.isEmpty ? existing.company : contact.company
                        existing.phone = contact.phone.isEmpty ? existing.phone : contact.phone
                        existing.autoCollected = false
                        try? await env.contactRepository.save(existing)
                    } else {
                        try? await env.contactRepository.save(contact)
                    }
                }
                env.statusBannerMessage = "Zaimportowano \(parsed.count) kontaktów."
                env.triggerRefresh([.sidebar, .contacts])
            }
        }
    }

    private func exportVCF() {
        Task {
            let exportList = (try? await env.contactRepository.fetchAll(vipOnly: vipOnly)) ?? contacts
            let panel = NSSavePanel()
            panel.allowedContentTypes = [UTType.vCard]
            panel.nameFieldStringValue = "MailZ-Contacts.vcf"
            if panel.runModal() == .OK, let url = panel.url {
                let text = VCardSerializer.exportVCard(contacts: exportList)
                try? text.write(to: url, atomically: true, encoding: .utf8)
                env.statusBannerMessage = "Wyeksportowano kontakty do \(url.lastPathComponent)."
            }
        }
    }
}

struct ContactDetailView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.openWindow) private var openWindow
    let contactId: UUID?

    @State private var contact: Contact?
    @State private var relatedThreads: [EmailThread] = []

    var body: some View {
        Group {
            if let contact {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        HStack(spacing: 12) {
                            Image(systemName: contact.isVIP ? "star.circle.fill" : "person.crop.circle.fill")
                                .font(.system(size: 40))
                                .foregroundStyle(contact.isVIP ? .orange : .secondary)
                                .symbolRenderingMode(.hierarchical)

                            VStack(alignment: .leading, spacing: 3) {
                                Text(contact.effectiveName)
                                    .font(.title2.weight(.semibold))
                                Text(contact.email)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()

                            Button {
                                openWindow(id: "composer", value: ComposerDraftContext(
                                    mode: .newEmail,
                                    initialBodyText: nil
                                ))
                            } label: {
                                Label("action.compose", systemImage: "square.and.pencil")
                            }
                            .buttonStyle(.borderedProminent)
                        }
                        .padding(14)
                        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))

                        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                            GridRow {
                                Text("Display Name")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 90, alignment: .trailing)
                                TextField("Display Name", text: binding(\.displayName))
                                    .textFieldStyle(.roundedBorder)
                            }
                            GridRow {
                                Text("First / Last")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 90, alignment: .trailing)
                                HStack(spacing: 8) {
                                    TextField("First Name", text: binding(\.firstName))
                                        .textFieldStyle(.roundedBorder)
                                    TextField("Last Name", text: binding(\.lastName))
                                        .textFieldStyle(.roundedBorder)
                                }
                            }
                            GridRow {
                                Text("Email")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 90, alignment: .trailing)
                                TextField("Email", text: binding(\.email))
                                    .textFieldStyle(.roundedBorder)
                            }
                            GridRow {
                                Text("Company")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 90, alignment: .trailing)
                                TextField("Company", text: binding(\.company))
                                    .textFieldStyle(.roundedBorder)
                            }
                            GridRow {
                                Text("Phone")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 90, alignment: .trailing)
                                TextField("Phone", text: binding(\.phone))
                                    .textFieldStyle(.roundedBorder)
                            }
                            GridRow {
                                Text("VIP")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 90, alignment: .trailing)
                                Toggle("Mark as VIP Contact", isOn: binding(\.isVIP))
                            }
                            GridRow(alignment: .top) {
                                Text("Notes")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 90, alignment: .trailing)
                                TextEditor(text: binding(\.notes))
                                    .font(.caption)
                                    .scrollContentBackground(.hidden)
                                    .padding(6)
                                    .frame(height: 88)
                                    .background(Color(nsColor: .textBackgroundColor))
                                    .clipShape(RoundedRectangle(cornerRadius: 6))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 6)
                                            .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
                                    )
                            }
                        }
                        .padding(14)
                        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))

                        HStack {
                            Spacer()
                            Button("action.save") {
                                var updated = contact
                                updated.autoCollected = false
                                Task {
                                    try? await env.contactRepository.save(updated)
                                    env.statusBannerMessage = "Kontakt został zapisany."
                                    env.triggerRefresh([.sidebar, .contacts])
                                }
                            }
                            .buttonStyle(.borderedProminent)
                        }

                        if !relatedThreads.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("Recent Conversations")
                                    .font(.headline)
                                ForEach(relatedThreads) { thread in
                                    Button {
                                        env.jumpToMailThread(threadId: thread.id)
                                    } label: {
                                        HStack {
                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(thread.displaySubject)
                                                    .font(.subheadline.weight(.medium))
                                                Text(thread.snippet)
                                                    .font(.caption)
                                                    .foregroundStyle(.secondary)
                                                    .lineLimit(1)
                                            }
                                            Spacer()
                                            Text(thread.lastMessageAt, format: .dateTime.day().month())
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                        }
                                        .padding(10)
                                        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                    .padding(18)
                }
            } else {
                ContentUnavailableView(
                    "Select a Contact",
                    systemImage: "person.crop.rectangle.stack",
                    description: Text("Manage contacts, VIP flags, and vCard imports/exports.")
                )
            }
        }
        .task(id: "\(contactId?.uuidString ?? "none")-\(env.refreshToken.uuidString)") {
            await loadContact()
        }
    }

    private func binding<T>(_ keyPath: WritableKeyPath<Contact, T>) -> Binding<T> {
        Binding(
            get: { contact![keyPath: keyPath] },
            set: { contact?[keyPath: keyPath] = $0 }
        )
    }

    private func loadContact() async {
        guard let contactId else {
            contact = nil
            relatedThreads = []
            return
        }
        let all = (try? await env.contactRepository.fetchAll()) ?? []
        contact = all.first(where: { $0.id == contactId })
        if let email = contact?.email {
            relatedThreads = (try? await env.mailRepository.fetchThreads(forContactEmail: email)) ?? []
        } else {
            relatedThreads = []
        }
    }
}
