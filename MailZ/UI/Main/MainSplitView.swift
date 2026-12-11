import SwiftUI

struct MainSplitView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.openWindow) private var openWindow
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @State private var hasDemoAccounts: Bool = false
    @State private var selectedContactId: UUID?

    var body: some View {
        @Bindable var bindableEnv = env

        Group {
            if env.activeModule == .mail {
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
            } else {
                ExcelRMAModuleView()
                    .environment(env)
                    .navigationTitle("")
            }
        }
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Picker("Workspace", selection: $bindableEnv.activeModule) {
                    ForEach(AppWorkspaceModule.allCases) { module in
                        Text(module.displayTitle).tag(module)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }

            ToolbarItemGroup(placement: .primaryAction) {
                if env.activeModule == .mail {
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
                } else if env.settingsStore.data.rmaBridgeEnabled {
                    let rmaController = env.excelRMAController
                    let selectedRecord = rmaController.primarySelectedRecord
                    let clientTarget = rmaController.effectiveClientTarget

                    Button {
                        rmaController.showCreateSheet = true
                    } label: {
                        Label("Wstaw nr RMA", systemImage: "plus.rectangle")
                    }
                    .help("Wstaw nr RMA")

                    Button {
                        rmaController.showReceiveScanSheet = true
                    } label: {
                        Label("Przyjmij", systemImage: "tray.and.arrow.down")
                    }
                    .help("Przyjmij do serwisu")

                    Button {
                        rmaController.showReceiveExternalScanSheet = true
                    } label: {
                        Label("RMA zewn.", systemImage: "arrow.uturn.backward.circle")
                    }
                    .help("Przyjmij z RMA zewnętrznego")
                    .disabled(rmaController.isMutating)

                    Button {
                        Task { await rmaController.lookupMissingPNs(env: env) }
                    } label: {
                        Label("Szukaj PN", systemImage: "magnifyingglass.circle")
                    }
                    .help("Wyszukaj brakujące Part Number")
                    .disabled(rmaController.isMutating)

                    Button {
                        Task { await rmaController.syncExchangesForSelection(env: env) }
                    } label: {
                        Label("Aktualizuj SN", systemImage: "arrow.triangle.2.circlepath")
                    }
                    .help("Aktualizuj Numery Seryjne")
                    .disabled(rmaController.isMutating)

                    Button {
                        let readySelection = rmaController.selectedRecords
                            .filter { $0.status == "Gotowe do odbioru" }
                            .map(\.rmaNumber)
                        openWindow(
                            id: "dispatch-rma",
                            value: DispatchWindowContext(
                                clientName: clientTarget,
                                preselectedRmaNumbers: readySelection
                            )
                        )
                    } label: {
                        Label("Wydanie", systemImage: "shippingbox")
                    }
                    .help("Otwórz kreator Wydanie / Wysyłka (CRS, wydruk RICOH, list przewozowy, mail)")

                    Button {
                        if let clientTarget {
                            rmaController.crsClientTarget = clientTarget
                        }
                    } label: {
                        Label("Rozliczenie CRS", systemImage: "doc.text")
                    }
                    .help("Generuj Rozliczenie CRS")
                    .disabled(clientTarget == nil)

                    Button {
                        if let clientTarget {
                            rmaController.closeClientTarget = clientTarget
                        }
                    } label: {
                        Label("Zamknij pozycje", systemImage: "checkmark.circle")
                    }
                    .help("Zamknij pozycje klienta")
                    .disabled(clientTarget == nil)

                    Button {
                        if let rec = selectedRecord {
                            rmaController.editingRowRecord = rec
                        }
                    } label: {
                        Label("Edytuj", systemImage: "pencil")
                    }
                    .help("Edytuj wszystkie pola wybranego wiersza")
                    .disabled(selectedRecord == nil)

                    Button {
                        if let rec = selectedRecord {
                            rmaController.txtRecord = rec
                        }
                    } label: {
                        Label("[TXT]", systemImage: "doc.plaintext")
                    }
                    .help("Załącznik [TXT] dla wybranego wiersza")
                    .disabled(selectedRecord == nil)

                    Button {
                        Task { await rmaController.undo(env: env) }
                    } label: {
                        Label("Cofnij", systemImage: "arrow.uturn.backward")
                    }
                    .help(rmaController.undoActionTitle.map { "Cofnij: \($0) (Cmd+Z)" } ?? "Cofnij (Cmd+Z)")
                    .disabled(!rmaController.canUndo)

                    Button {
                        Task { await rmaController.reloadData(env: env, fresh: true) }
                    } label: {
                        if rmaController.isLoading || rmaController.isMutating {
                            ProgressView().controlSize(.small)
                        } else {
                            Label("Odśwież", systemImage: "arrow.clockwise")
                        }
                    }
                    .help("Odśwież dane z SERWISOWY2026.xlsm")
                    .disabled(rmaController.isLoading)
                }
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
            account: account,
            onTicketUpdated: { updated in
                self.ticket = updated
            }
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
