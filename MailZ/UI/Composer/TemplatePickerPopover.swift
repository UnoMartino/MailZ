import SwiftUI

struct TemplatePickerPopover: View {
    @Environment(AppEnvironment.self) private var env
    @Binding var searchText: String
    let templateContext: TemplateContext
    let onSelect: (CannedResponse, String) -> Void
    var onSelectWithUnresolved: ((CannedResponse, [String]) -> Void)? = nil

    @State private var responses: [CannedResponse] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: "text.badge.plus")
                    .foregroundStyle(Color.accentColor)
                Text("composer.insert_template")
                    .font(.headline)
                Spacer()
            }

            TextField("Filter by /shortcut or title", text: $searchText)
                .textFieldStyle(.roundedBorder)

            if responses.isEmpty {
                ContentUnavailableView(
                    "No Templates",
                    systemImage: "doc.text",
                    description: Text("Add canned responses in Settings.")
                )
                .frame(height: 180)
            } else {
                List(responses) { item in
                    Button {
                        let unresolved = TemplateRenderer.unresolvedVariables(in: item.htmlContent, context: templateContext)
                        if !unresolved.isEmpty, let onSelectWithUnresolved {
                            onSelectWithUnresolved(item, unresolved)
                        } else {
                            let renderedHTML = TemplateRenderer.renderHTML(item.htmlContent, context: templateContext)
                            onSelect(item, renderedHTML)
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text(item.title)
                                    .font(.subheadline.weight(.semibold))
                                Spacer()
                                Text(item.shortcut)
                                    .font(.caption.monospaced())
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.accentColor.opacity(0.14), in: Capsule())
                            }
                            Text(item.category)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 2)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .listStyle(.plain)
                .frame(height: 220)
            }
        }
        .padding(12)
        .frame(width: 340)
        .task(id: searchText) {
            responses = (try? await env.assetRepository.searchCannedResponses(prefix: searchText)) ?? []
        }
    }
}
