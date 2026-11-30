import SwiftUI

struct CommandPaletteView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    @Binding var isPresented: Bool

    @State private var query: String = ""
    @State private var entries: [PaletteEntry] = []
    @State private var selectedIndex: Int = 0
    @FocusState private var isSearchFocused: Bool

    private struct PaletteEntry: Identifiable, Hashable {
        enum ActionKind: Hashable {
            case compose
            case sync
            case loadDemo
            case toggleInspector
            case applyRules
            case openSettings
            case openContacts
            case openTicket(ticketId: UUID, threadId: UUID)
            case openThread(threadId: UUID)
            case openContact(contactId: UUID)
            case openLabel(labelId: UUID)
        }

        let id: String
        let title: String
        let subtitle: String
        let systemImage: String
        let action: ActionKind
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.28)
                .ignoresSafeArea()
                .onTapGesture { isPresented = false }

            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField("Jump to ticket, thread, contact, label, or action...", text: $query)
                        .textFieldStyle(.plain)
                        .font(.title3)
                        .focused($isSearchFocused)
                        .onSubmit {
                            executeSelected()
                        }
                    Button {
                        isPresented = false
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
                .padding(14)

                Divider()

                if entries.isEmpty {
                    ContentUnavailableView("No Matching Commands", systemImage: "command")
                        .frame(height: 220)
                } else {
                    ScrollViewReader { proxy in
                        List(Array(entries.enumerated()), id: \.element.id) { idx, entry in
                            Button {
                                execute(entry)
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: entry.systemImage)
                                        .frame(width: 20)
                                        .foregroundStyle(idx == selectedIndex ? Color.white : Color.accentColor)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(SearchHighlighter.highlighted(entry.title, query: query))
                                            .font(.subheadline.weight(.medium))
                                            .lineLimit(1)
                                        Text(SearchHighlighter.highlighted(entry.subtitle, query: query))
                                            .font(.caption)
                                            .foregroundStyle(idx == selectedIndex ? Color.white.opacity(0.85) : Color.secondary)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(idx == selectedIndex ? Color.accentColor : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .id(entry.id)
                        }
                        .listStyle(.plain)
                        .frame(height: 280)
                        .onChange(of: selectedIndex) { _, newIdx in
                            if entries.indices.contains(newIdx) {
                                proxy.scrollTo(entries[newIdx].id, anchor: .center)
                            }
                        }
                    }
                }
            }
            .frame(width: 560)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            .overlay(
                RoundedRectangle(cornerRadius: 14)
                    .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
            )
            .shadow(radius: 20)
            .onKeyPress(.upArrow) {
                if selectedIndex > 0 { selectedIndex -= 1 }
                return .handled
            }
            .onKeyPress(.downArrow) {
                if selectedIndex + 1 < entries.count { selectedIndex += 1 }
                return .handled
            }
            .onKeyPress(.escape) {
                isPresented = false
                return .handled
            }
        }
        .onAppear {
            isSearchFocused = true
        }
        .task(id: query) {
            if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                try? await Task.sleep(for: .milliseconds(120))
                if Task.isCancelled { return }
            }
            await rebuildEntries()
        }
    }

    private func executeSelected() {
        guard entries.indices.contains(selectedIndex) else { return }
        execute(entries[selectedIndex])
    }

    private func execute(_ entry: PaletteEntry) {
        isPresented = false
        switch entry.action {
        case .compose:
            openWindow(id: "composer", value: ComposerDraftContext(mode: .newEmail))
        case .sync:
            Task { await env.syncCoordinator.syncAllAccounts() }
        case .loadDemo:
            Task { await env.loadDemoWorkspace() }
        case .toggleInspector:
            env.showTicketInspector.toggle()
        case .applyRules:
            Task { await env.runRulesOnExistingEmails() }
        case .openSettings:
            openSettings()
        case .openContacts:
            env.sidebarSelection = .contacts
        case .openTicket(let ticketId, let threadId):
            env.jumpToTicket(ticketId: ticketId, threadId: threadId)
        case .openThread(let threadId):
            env.jumpToMailThread(threadId: threadId)
        case .openContact:
            env.sidebarSelection = .contacts
        case .openLabel(let labelId):
            env.sidebarSelection = .label(labelId)
        }
    }

    private func rebuildEntries() async {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var list: [PaletteEntry] = []

        let staticActions: [PaletteEntry] = [
            PaletteEntry(id: "act-compose", title: AppLocalization.string("action.compose"), subtitle: "Action · Cmd+N", systemImage: "square.and.pencil", action: .compose),
            PaletteEntry(id: "act-sync", title: AppLocalization.string("action.sync"), subtitle: "Action · Cmd+Shift+N", systemImage: "arrow.triangle.2.circlepath", action: .sync),
            PaletteEntry(id: "act-contacts", title: "Contacts", subtitle: "Workspace", systemImage: "person.crop.rectangle.stack", action: .openContacts),
            PaletteEntry(id: "act-inspector", title: AppLocalization.string("action.toggle_inspector"), subtitle: "Action · Cmd+Opt+I", systemImage: "sidebar.right", action: .toggleInspector),
            PaletteEntry(id: "act-apply-rules", title: "Apply Rules to Existing Messages", subtitle: "Scan older emails and apply enabled automation rules · Cmd+Opt+L", systemImage: "gearshape.2", action: .applyRules),
            PaletteEntry(id: "act-settings", title: "Settings", subtitle: "Action · Cmd+,", systemImage: "gearshape", action: .openSettings),
            PaletteEntry(id: "act-demo", title: AppLocalization.string("action.load_demo"), subtitle: "Demo Workspace", systemImage: "sparkles.rectangle.stack", action: .loadDemo)
        ]

        for act in staticActions {
            if q.isEmpty || act.title.lowercased().contains(q) || act.subtitle.lowercased().contains(q) {
                list.append(act)
            }
        }

        let tickets = (try? await env.ticketRepository.fetchTicketListItems(searchQuery: q, limit: 8)) ?? []
        for t in tickets.prefix(8) {
            list.append(PaletteEntry(
                id: "tk-\(t.ticket.id)",
                title: "[\(t.ticket.displayCode)] \(t.ticket.subject)",
                subtitle: "Ticket · \(t.ticket.status.localizedTitle) · \(t.ticket.requesterEmail)",
                systemImage: t.ticket.status.systemImage,
                action: .openTicket(ticketId: t.ticket.id, threadId: t.ticket.threadId)
            ))
        }

        let threads = (try? await env.mailRepository.fetchThreadListItems(searchQuery: q, limit: 12)) ?? []
        for th in threads.prefix(8) where th.ticket == nil {
            list.append(PaletteEntry(
                id: "th-\(th.thread.id)",
                title: th.thread.displaySubject,
                subtitle: "Thread · \(th.thread.participantSummary)",
                systemImage: "envelope",
                action: .openThread(threadId: th.thread.id)
            ))
        }

        let contacts = (try? await env.contactRepository.search(query: q, limit: 6)) ?? []
        for c in contacts {
            list.append(PaletteEntry(
                id: "ct-\(c.id)",
                title: c.effectiveName,
                subtitle: "Contact · \(c.email)",
                systemImage: c.isVIP ? "star.fill" : "person.crop.circle",
                action: .openContact(contactId: c.id)
            ))
        }

        let labels = (try? await env.labelRepository.fetchAll()) ?? []
        for l in labels where q.isEmpty || l.name.lowercased().contains(q) {
            list.append(PaletteEntry(
                id: "lb-\(l.id)",
                title: l.name,
                subtitle: "Label Filter",
                systemImage: l.symbolName,
                action: .openLabel(labelId: l.id)
            ))
        }

        entries = list
        selectedIndex = 0
    }
}
