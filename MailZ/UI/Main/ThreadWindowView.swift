import SwiftUI

struct ThreadWindowView: View {
    @Environment(AppEnvironment.self) private var env
    let context: ThreadWindowContext

    @State private var showInspector: Bool = true
    @State private var ticket: Ticket?
    @State private var account: Account?

    var body: some View {
        ThreadDetailView(
            threadId: context.threadId,
            ticketId: context.ticketId
        )
        .inspector(isPresented: $showInspector) {
            TicketInspectorView(
                ticket: ticket,
                threadId: context.threadId,
                account: account
            )
            .inspectorColumnWidth(min: 260, ideal: 300, max: 380)
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    showInspector.toggle()
                } label: {
                    Label("action.toggle_inspector", systemImage: "sidebar.right")
                }
            }
        }
        .frame(minWidth: 780, minHeight: 560)
        .task(id: "\(context.threadId.uuidString)-\(env.refreshToken.uuidString)") {
            ticket = try? await env.ticketRepository.fetchTicket(threadId: context.threadId)
            if let thread = try? await env.mailRepository.fetchThread(id: context.threadId) {
                account = try? await env.accountRepository.fetchAccount(id: thread.accountId)
            }
        }
    }
}
