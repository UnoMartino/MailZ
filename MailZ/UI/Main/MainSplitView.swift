import SwiftUI

struct MainSplitView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.openWindow) private var openWindow
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @State private var hasDemoAccounts: Bool = false
    @State private var selectedContactId: UUID?

    var body: some View {
        @Bindable var bindableEnv = env

        NavigationSplitView(columnVisibility: $columnVisibility) {
            SidebarView(selection: $bindableEnv.sidebarSelection)
                .navigationSplitViewColumnWidth(min: 210, ideal: 240, max: 320)
        } content: {
            if env.sidebarSelection == .contacts {
                ContactsListView(
                    selectedContactId: $selectedContactId,
                    searchQuery: env.debouncedSearchQuery
                )
                .navigationSplitViewColumnWidth(min: 280, ideal: 340, max: 460)
            } else {
                ConversationListView(
                    selection: env.sidebarSelection,
                    selectedThreadId: $bindableEnv.selectedThreadId,
                    selectedTicketId: $bindableEnv.selectedTicketId,
                    searchQuery: env.debouncedSearchQuery
                )
                .navigationSplitViewColumnWidth(min: 280, ideal: 340, max: 460)
            }
        } detail: {
            if env.sidebarSelection == .contacts {
                ContactDetailView(contactId: selectedContactId)
            } else {
                ThreadDetailView(
                    threadId: env.selectedThreadId,
                    ticketId: env.selectedTicketId,
                    searchQuery: env.debouncedSearchQuery
                )
            }
        }
        .inspector(isPresented: Binding(
            get: { env.showTicketInspector && env.sidebarSelection != .contacts },
            set: { env.showTicketInspector = $0 }
        )) {
            InspectorHostView(
                threadId: env.selectedThreadId,
                ticketId: env.selectedTicketId
            )
            .inspectorColumnWidth(min: 260, ideal: 300, max: 380)
        }
        .searchable(text: $bindableEnv.searchQuery, placement: .toolbar, prompt: Text("Search mail, tickets, or contacts"))
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    openWindow(id: "composer", value: ComposerDraftContext(mode: .newEmail))
                } label: {
                    Label("action.compose", systemImage: "square.and.pencil")
                }
                .help("action.compose")

                Button {
                    Task { await env.syncCoordinator.syncAllAccounts() }
                } label: {
                    Label("action.sync", systemImage: "arrow.triangle.2.circlepath")
                }
                .help("action.sync")

                Button {
                    env.showCommandPalette = true
                } label: {
                    Label("Command Palette", systemImage: "command")
                }
                .help("Quick Command Palette (Cmd+K)")

                if env.isDemoMode || hasDemoAccounts {
                    Menu {
                        Button {
                            Task { await env.runDemoClientReopen() }
                        } label: {
                            Label("demo.simulate.client_reopen", systemImage: "arrow.uturn.backward.circle")
                        }
                        Button {
                            Task { await env.runDemoExternalClientSync() }
                        } label: {
                            Label("demo.simulate.external_client", systemImage: "iphone.and.arrow.forward")
                        }
                        Button {
                            Task { await env.runDemoAutoCCEcho() }
                        } label: {
                            Label("demo.simulate.auto_cc_echo", systemImage: "doc.on.doc")
                        }
                        Divider()
                        Button {
                            Task { await env.resetDemoWorkspace() }
                        } label: {
                            Label("Reset Demo Database", systemImage: "arrow.counterclockwise")
                        }
                        if env.isDemoMode {
                            Button {
                                Task { await env.setDemoMode(false) }
                            } label: {
                                Label("Switch to Production Database", systemImage: "cylinder.fill")
                            }
                        }
                    } label: {
                        Label(
                            env.isDemoMode ? "Demo DB" : "Demo",
                            systemImage: env.isDemoMode ? "cylinder.split.1x2.fill" : "sparkles.rectangle.stack"
                        )
                        .foregroundStyle(env.isDemoMode ? Color.orange : Color.primary)
                    }
                }

                Button {
                    env.showTicketInspector.toggle()
                } label: {
                    Label("action.toggle_inspector", systemImage: "sidebar.right")
                }
                .help("action.toggle_inspector")
            }
        }
        .overlay(alignment: .bottom) {
            VStack(spacing: 8) {
                if let pending = env.pendingUndoSend {
                    HStack(spacing: 10) {
                        ProgressView()
                            .controlSize(.small)
                        Text("Sending \"\(pending.request.subject)\" in \(pending.remainingSeconds)s...")
                            .font(.caption.weight(.medium))
                        Button("Undo Send") {
                            if let reopenCtx = env.undoPendingSend() {
                                openWindow(id: "composer", value: reopenCtx)
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.regularMaterial, in: Capsule())
                    .shadow(radius: 6)
                }

                if let banner = env.statusBannerMessage {
                    HStack(spacing: 8) {
                        Image(systemName: "info.circle.fill")
                            .foregroundStyle(Color.accentColor)
                        Text(banner)
                            .font(.caption)
                        Button {
                            env.statusBannerMessage = nil
                        } label: {
                            Image(systemName: "xmark")
                                .font(.caption2)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(.regularMaterial, in: Capsule())
                    .shadow(radius: 4)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .padding(.bottom, 14)
            .animation(.easeInOut(duration: 0.2), value: env.statusBannerMessage)
        }
        .overlay {
            if env.showCommandPalette {
                CommandPaletteView(isPresented: $bindableEnv.showCommandPalette)
                    .environment(env)
            }
        }
        .task(id: env.refreshToken) {
            let accounts = (try? await env.accountRepository.fetchAll()) ?? []
            hasDemoAccounts = accounts.contains(where: \.isDemo)
        }
    }
}

private struct InspectorHostView: View {
    @Environment(AppEnvironment.self) private var env
    let threadId: UUID?
    let ticketId: UUID?

    @State private var ticket: Ticket?
    @State private var account: Account?

    var body: some View {
        TicketInspectorView(
            ticket: ticket,
            threadId: threadId,
            account: account
        )
        .task(id: "\(threadId?.uuidString ?? "none")-\(ticketId?.uuidString ?? "none")-\(env.inspectorRefreshToken.uuidString)") {
            if let ticketId {
                ticket = try? await env.ticketRepository.fetchTicket(id: ticketId)
            } else if let threadId {
                ticket = try? await env.ticketRepository.fetchTicket(threadId: threadId)
            } else {
                ticket = nil
            }
            if let threadId, let thread = try? await env.mailRepository.fetchThread(id: threadId) {
                account = try? await env.accountRepository.fetchAccount(id: thread.accountId)
            } else if let ticket {
                account = try? await env.accountRepository.fetchAccount(id: ticket.accountId)
            } else {
                account = nil
            }
        }
    }
}
