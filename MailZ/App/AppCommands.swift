import AppKit
import SwiftUI

struct AppCommands: Commands {
    let env: AppEnvironment
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button("About MailZ") {
                var options: [NSApplication.AboutPanelOptionKey: Any] = [:]
                if let icon = MailZApp.loadAppIcon() ?? NSApp.applicationIconImage {
                    options[.applicationIcon] = icon
                }
                NSApp.orderFrontStandardAboutPanel(options: options)
            }
        }

        CommandGroup(replacing: .newItem) {
            Button("action.compose") {
                openWindow(id: "composer", value: ComposerDraftContext(mode: .newEmail))
            }
            .keyboardShortcut("n", modifiers: .command)

            Button("action.sync") {
                Task { await env.syncCoordinator.syncAllAccounts() }
            }
            .keyboardShortcut("n", modifiers: [.command, .shift])

            Divider()

            Button("Command Palette") {
                env.showCommandPalette.toggle()
            }
            .keyboardShortcut("k", modifiers: .command)
        }

        CommandGroup(after: .toolbar) {
            Divider()
            Button("Mail") {
                env.activeModule = .mail
            }
            .keyboardShortcut("1", modifiers: .command)

            Button("Table") {
                env.activeModule = .excelRMA
            }
            .keyboardShortcut("2", modifiers: .command)

            Divider()
            Button("Reload App & UI") {
                Task { await env.reloadApplication() }
            }
            .keyboardShortcut("r", modifiers: [.command, .shift])
            .disabled(env.isReloadingApp || env.isSwitchingDatabase)
        }

        CommandMenu("Message") {
            Button("action.reply") {
                openComposerForSelection(mode: .reply)
            }
            .keyboardShortcut("r", modifiers: .command)
            .disabled(env.selectedThreadId == nil)

            Button("action.reply_all") {
                openComposerForSelection(mode: .replyAll)
            }
            .keyboardShortcut("r", modifiers: [.command, .option])
            .disabled(env.selectedThreadId == nil)

            Button("action.forward") {
                openComposerForSelection(mode: .forward)
            }
            .keyboardShortcut("f", modifiers: [.command, .shift])
            .disabled(env.selectedThreadId == nil)

            Button("Forward with Attachments") {
                openComposerForSelection(mode: .forward, includeAttachments: true)
            }
            .keyboardShortcut("f", modifiers: [.command, .option])
            .disabled(env.selectedThreadId == nil)

            Divider()

            Button("Open Thread in New Window") {
                if let threadId = env.selectedThreadId {
                    openWindow(id: "thread-window", value: ThreadWindowContext(
                        threadId: threadId,
                        ticketId: env.selectedTicketId
                    ))
                }
            }
            .keyboardShortcut("o", modifiers: [.command, .shift])
            .disabled(env.selectedThreadId == nil)

            Divider()

            Button("action.create_ticket") {
                Task { await convertSelectedThreadToTicket() }
            }
            .keyboardShortcut("k", modifiers: [.command, .shift])
            .disabled(env.selectedThreadId == nil)

            Button("action.toggle_inspector") {
                env.showTicketInspector.toggle()
            }
            .keyboardShortcut("i", modifiers: [.command, .option])

            Divider()

            Button("Apply Rules to Existing Messages") {
                Task { await env.runRulesOnExistingEmails() }
            }
            .keyboardShortcut("l", modifiers: [.command, .option])
            .disabled(env.isApplyingRules)
        }

        if env.isDemoMode {
            CommandMenu("Helpdesk Demo") {
                Button("action.load_demo") {
                    Task { await env.loadDemoWorkspace() }
                }
                Button("demo.simulate.client_reopen") {
                    Task { await env.runDemoClientReopen() }
                }
                Button("demo.simulate.external_client") {
                    Task { await env.runDemoExternalClientSync() }
                }
                Button("demo.simulate.auto_cc_echo") {
                    Task { await env.runDemoAutoCCEcho() }
                }
            }
        }
    }

    private func openComposerForSelection(mode: ComposerMode, includeAttachments: Bool = false) {
        guard let threadId = env.selectedThreadId else { return }
        Task { @MainActor in
            guard let thread = try? await env.mailRepository.fetchThread(id: threadId) else { return }
            let messages = (try? await env.mailRepository.fetchMessages(threadId: threadId)) ?? []
            let newest = messages.max(by: { $0.date < $1.date })
            let ticket = try? await env.ticketRepository.fetchTicket(threadId: threadId)
            let effectiveMode: ComposerMode = (mode == .replyAll && ticket != nil) ? .ticketReply : mode
            openWindow(id: "composer", value: ComposerDraftContext(
                mode: effectiveMode,
                accountId: thread.accountId,
                threadId: thread.id,
                referenceMessageId: newest?.id,
                ticketId: ticket?.id,
                includeAttachments: includeAttachments
            ))
        }
    }

    private func convertSelectedThreadToTicket() async {
        guard let threadId = env.selectedThreadId,
              let thread = try? await env.mailRepository.fetchThread(id: threadId),
              let account = try? await env.accountRepository.fetchAccount(id: thread.accountId) else {
            return
        }
        if let ticket = try? await env.ticketWorkflow.convertThreadToTicketManually(
            threadId: threadId,
            account: account,
            settings: env.settingsStore.data
        ) {
            env.selectedTicketId = ticket.id
            env.showTicketInspector = true
            env.triggerRefresh()
        }
    }
}
