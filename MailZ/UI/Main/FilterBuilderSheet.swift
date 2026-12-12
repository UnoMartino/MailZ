import SwiftUI

struct FilterBuilderSheet: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss

    @State private var workingSpec: ConversationFilterSpec
    @State private var accounts: [Account] = []
    @State private var labels: [MailLabel] = []

    @State private var saveAsView: Bool
    @State private var savedFilterId: UUID?
    @State private var viewName: String
    @State private var viewIcon: String
    @State private var viewColorHex: String

    let isEditingSavedFilter: Bool
    let onApply: (ConversationFilterSpec) -> Void
    let onSaved: ((SavedFilter) -> Void)?

    private let colorPalette: [String] = [
        "#2563EB", "#16A34A", "#EA580C", "#DC2626", "#9333EA", "#0D9488", "#CA8A04", "#475569"
    ]

    init(
        initialSpec: ConversationFilterSpec,
        editingSavedFilter: SavedFilter? = nil,
        defaultSaveAsView: Bool = false,
        onApply: @escaping (ConversationFilterSpec) -> Void,
        onSaved: ((SavedFilter) -> Void)? = nil
    ) {
        if let editingSavedFilter {
            self._workingSpec = State(initialValue: editingSavedFilter.filterSpec)
            self._savedFilterId = State(initialValue: editingSavedFilter.id)
            self._saveAsView = State(initialValue: true)
            self._viewName = State(initialValue: editingSavedFilter.name)
            self._viewIcon = State(initialValue: editingSavedFilter.iconName)
            self._viewColorHex = State(initialValue: editingSavedFilter.colorHex)
            self.isEditingSavedFilter = true
        } else {
            var seededSpec = initialSpec
            if seededSpec.conditions.isEmpty {
                seededSpec.conditions = [FilterCondition(field: .date, matchOperator: .inLastDays, intValue: 30)]
            }
            self._workingSpec = State(initialValue: seededSpec)
            self._savedFilterId = State(initialValue: nil)
            self._saveAsView = State(initialValue: defaultSaveAsView)
            self._viewName = State(initialValue: "")
            self._viewIcon = State(initialValue: "line.3.horizontal.decrease.circle")
            self._viewColorHex = State(initialValue: "#2563EB")
            self.isEditingSavedFilter = false
        }
        self.onApply = onApply
        self.onSaved = onSaved
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "line.3.horizontal.decrease.circle")
                    .foregroundStyle(Color.accentColor)
                Text(isEditingSavedFilter ? "Edit Saved View" : "Sort & Filter Conversations")
                    .font(.headline)
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(.bar)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    sortSection
                    Divider()
                    conditionsSection
                    if saveAsView || isEditingSavedFilter {
                        Divider()
                        savedViewDetailsSection
                    }
                }
                .padding(16)
            }

            Divider()

            HStack {
                if !isEditingSavedFilter {
                    Toggle("Save as View in Sidebar", isOn: $saveAsView)
                        .toggleStyle(.checkbox)
                        .font(.caption)
                }

                Spacer()

                Button("Reset") {
                    workingSpec = ConversationFilterSpec(
                        matchMode: .all,
                        conditions: [FilterCondition(field: .date, matchOperator: .inLastDays, intValue: 30)],
                        sortField: .date,
                        sortAscending: false
                    )
                }

                Button("action.cancel") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                if saveAsView || isEditingSavedFilter {
                    Button(isEditingSavedFilter ? "Save View" : "Save & Open View") {
                        Task { await saveFilterView() }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(viewName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                } else {
                    Button("Apply Filter") {
                        onApply(workingSpec)
                        dismiss()
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.bar)
        }
        .frame(width: 680, height: 500)
        .task {
            accounts = (try? await env.accountRepository.fetchAll()) ?? []
            labels = (try? await env.labelRepository.fetchAll()) ?? []
        }
    }

    private var sortSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Sort Order")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            HStack(spacing: 12) {
                Picker("Sort by", selection: Binding(
                    get: { workingSpec.sortField },
                    set: { nextField in
                        workingSpec.sortField = nextField
                        workingSpec.sortAscending = nextField.defaultAscending()
                    }
                )) {
                    ForEach(ConversationSortField.allCases, id: \.self) { field in
                        Label(field.displayTitle, systemImage: field.systemImage).tag(field)
                    }
                }
                .frame(width: 220)

                Picker("Direction", selection: $workingSpec.sortAscending) {
                    Text(directionLabel(ascending: false, field: workingSpec.sortField)).tag(false)
                    Text(directionLabel(ascending: true, field: workingSpec.sortField)).tag(true)
                }
                .frame(width: 210)
            }
        }
    }

    private var conditionsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text("Match")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Picker("", selection: $workingSpec.matchMode) {
                    ForEach(RuleMatchMode.allCases, id: \.self) { mode in
                        Text(mode.shortTitle).tag(mode)
                    }
                }
                .labelsHidden()
                .frame(width: 82)
                Text("of the following conditions:")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    workingSpec.conditions.append(FilterCondition(field: .anyText))
                } label: {
                    Label("Add Condition", systemImage: "plus.circle")
                        .font(.caption)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            if workingSpec.conditions.isEmpty {
                Text("No filter conditions active — only sorting will be applied.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 6)
            } else {
                ForEach($workingSpec.conditions) { $condition in
                    let conditionID = condition.id
                    FilterConditionRowView(
                        condition: $condition,
                        accounts: accounts,
                        labels: labels,
                        onAdd: {
                            workingSpec.conditions.append(FilterCondition(field: .anyText))
                        },
                        onRemove: {
                            workingSpec.conditions.removeAll { $0.id == conditionID }
                        }
                    )
                }
            }
        }
    }

    private var savedViewDetailsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Saved Sidebar View")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            HStack(spacing: 10) {
                TextField("View Name (e.g. Unread Last 7 Days)", text: $viewName)
                    .textFieldStyle(.roundedBorder)

                Picker("Icon", selection: $viewIcon) {
                    ForEach(SavedFilter.availableIcons, id: \.self) { icon in
                        Image(systemName: icon).tag(icon)
                    }
                }
                .frame(width: 110)
            }

            HStack(spacing: 8) {
                Text("Color:")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                ForEach(colorPalette, id: \.self) { hex in
                    Circle()
                        .fill(Color(hexString: hex))
                        .frame(width: 18, height: 18)
                        .overlay {
                            if viewColorHex.caseInsensitiveCompare(hex) == .orderedSame {
                                Image(systemName: "checkmark")
                                    .font(.caption2.bold())
                                    .foregroundStyle(.white)
                            }
                        }
                        .onTapGesture {
                            viewColorHex = hex
                        }
                }
            }
        }
    }

    private func directionLabel(ascending: Bool, field: ConversationSortField) -> String {
        switch field {
        case .date:
            return ascending ? "Oldest First" : "Newest First"
        case .sender, .subject:
            return ascending ? "A -> Z" : "Z -> A"
        case .unread:
            return ascending ? "Read First" : "Unread First"
        case .attachments:
            return ascending ? "Without Attachments First" : "With Attachments First"
        case .priority:
            return ascending ? "Lowest First" : "Highest First"
        }
    }

    private func saveFilterView() async {
        let trimmed = viewName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        var record: SavedFilter
        if let savedFilterId, var existing = try? await env.savedFilterRepository.fetch(id: savedFilterId) {
            existing.name = trimmed
            existing.iconName = viewIcon
            existing.colorHex = viewColorHex
            existing.filterSpec = workingSpec
            existing.updatedAt = Date()
            record = existing
        } else {
            let count = (try? await env.savedFilterRepository.fetchAll().count) ?? 0
            record = SavedFilter(
                name: trimmed,
                iconName: viewIcon,
                colorHex: viewColorHex,
                spec: workingSpec,
                sortOrder: count
            )
        }

        try? await env.savedFilterRepository.save(record)
        env.triggerRefresh([.sidebar, .list])
        onSaved?(record)
        dismiss()
    }
}

private struct FilterConditionRowView: View {
    @Binding var condition: FilterCondition
    let accounts: [Account]
    let labels: [MailLabel]
    let onAdd: () -> Void
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Picker("", selection: Binding(
                get: { condition.field },
                set: { newField in
                    condition.field = newField
                    let validOps = FilterConditionOperator.operators(for: newField)
                    if !validOps.contains(condition.matchOperator) {
                        condition.matchOperator = validOps.first ?? .contains
                    }
                    seedDefaultValue(for: newField)
                }
            )) {
                ForEach(FilterConditionField.allCases, id: \.self) { field in
                    Text(field.displayTitle).tag(field)
                }
            }
            .labelsHidden()
            .frame(width: 145)

            Picker("", selection: $condition.matchOperator) {
                ForEach(FilterConditionOperator.operators(for: condition.field), id: \.self) { op in
                    Text(op.displayTitle).tag(op)
                }
            }
            .labelsHidden()
            .frame(width: 135)

            valueInput

            Spacer(minLength: 0)

            Button(action: onRemove) {
                Image(systemName: "minus.circle")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .help("Remove Condition")

            Button(action: onAdd) {
                Image(systemName: "plus.circle")
                    .foregroundStyle(Color.accentColor)
            }
            .buttonStyle(.borderless)
            .help("Add Condition")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
    }

    @ViewBuilder
    private var valueInput: some View {
        switch condition.field.valueKind {
        case .text:
            TextField("Match value...", text: $condition.value)
                .textFieldStyle(.roundedBorder)
                .frame(minWidth: 160)

        case .date:
            if condition.matchOperator == .inLastDays {
                HStack(spacing: 6) {
                    Stepper("\(condition.intValue) days", value: $condition.intValue, in: 1...3650)
                }
            } else if condition.matchOperator == .between {
                HStack(spacing: 4) {
                    DatePicker("", selection: $condition.dateValue, displayedComponents: .date)
                        .labelsHidden()
                    Text("to")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    DatePicker("", selection: $condition.dateEndValue, displayedComponents: .date)
                        .labelsHidden()
                }
            } else {
                DatePicker("", selection: $condition.dateValue, displayedComponents: .date)
                    .labelsHidden()
            }

        case .account:
            Picker("", selection: $condition.value) {
                if accounts.isEmpty {
                    Text("No Accounts").tag("")
                } else {
                    ForEach(accounts) { acc in
                        Text(acc.displayName).tag(acc.id.uuidString)
                    }
                }
            }
            .labelsHidden()
            .frame(minWidth: 150)

        case .label:
            Picker("", selection: $condition.value) {
                if labels.isEmpty {
                    Text("No Labels").tag("")
                } else {
                    ForEach(labels) { lbl in
                        Text(lbl.name).tag(lbl.id.uuidString)
                    }
                }
            }
            .labelsHidden()
            .frame(minWidth: 150)

        case .folderRole:
            Picker("", selection: $condition.value) {
                ForEach(FolderRole.allCases.filter { $0 != .custom }, id: \.self) { role in
                    Text(role.localizedName).tag(role.rawValue)
                }
            }
            .labelsHidden()
            .frame(minWidth: 140)

        case .boolean:
            Picker("", selection: $condition.value) {
                Text("Yes").tag("true")
                Text("No").tag("false")
            }
            .labelsHidden()
            .frame(width: 90)

        case .ticketStatus:
            Picker("", selection: $condition.value) {
                ForEach(TicketStatus.allCases, id: \.self) { status in
                    Text(status.localizedTitle).tag(status.rawValue)
                }
            }
            .labelsHidden()
            .frame(minWidth: 140)

        case .ticketPriority:
            Picker("", selection: $condition.value) {
                ForEach(TicketPriority.allCases, id: \.self) { priority in
                    Text(priority.localizedTitle).tag(priority.rawValue)
                }
            }
            .labelsHidden()
            .frame(minWidth: 140)
        }
    }

    private func seedDefaultValue(for field: FilterConditionField) {
        switch field.valueKind {
        case .text:
            break
        case .date:
            break
        case .account:
            if UUID(uuidString: condition.value) == nil, let first = accounts.first {
                condition.value = first.id.uuidString
            }
        case .label:
            if UUID(uuidString: condition.value) == nil, let first = labels.first {
                condition.value = first.id.uuidString
            }
        case .folderRole:
            if FolderRole(rawValue: condition.value) == nil {
                condition.value = FolderRole.inbox.rawValue
            }
        case .boolean:
            if condition.value != "true" && condition.value != "false" {
                condition.value = "true"
            }
        case .ticketStatus:
            if TicketStatus(rawValue: condition.value) == nil {
                condition.value = TicketStatus.open.rawValue
            }
        case .ticketPriority:
            if TicketPriority(rawValue: condition.value) == nil {
                condition.value = TicketPriority.high.rawValue
            }
        }
    }
}
