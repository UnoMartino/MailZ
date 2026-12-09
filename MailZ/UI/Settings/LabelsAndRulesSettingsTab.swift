import SwiftUI

struct LabelsAndRulesSettingsTab: View {
    @Environment(AppEnvironment.self) private var env

    enum SubTab: String, CaseIterable {
        case labels = "Labels"
        case rules = "Automation Rules"
    }

    @State private var subTab: SubTab = .labels

    @State private var labels: [MailLabel] = []
    @State private var selectedLabelId: UUID?

    @State private var rules: [AutomationRule] = []
    @State private var selectedRuleId: UUID?

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            Picker("", selection: $subTab) {
                ForEach(SubTab.allCases, id: \.self) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 280)
            .padding(10)

            Divider()

            if subTab == .labels {
                labelsSplitView
            } else {
                rulesSplitView
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: env.refreshToken) {
            await reloadAll()
        }
    }

    // MARK: - Labels Editor

    private var labelsSplitView: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                List(labels, selection: $selectedLabelId) { lbl in
                    HStack(spacing: 8) {
                        Image(systemName: lbl.symbolName)
                            .foregroundStyle(Color(hexString: lbl.colorHex))
                        Text(lbl.name)
                            .font(.subheadline.weight(.medium))
                            .lineLimit(1)
                    }
                    .tag(lbl.id)
                }
                .listStyle(.inset)

                Divider()
                HStack(spacing: 8) {
                    Button {
                        Task { await createLabel() }
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 12, weight: .medium))
                            .frame(width: 14, height: 14)
                    }
                    .controlSize(.small)
                    Button {
                        if let id = selectedLabelId {
                            Task {
                                try? await env.labelRepository.delete(id: id)
                                await reloadAll()
                                env.triggerRefresh()
                            }
                        }
                    } label: {
                        Image(systemName: "minus")
                            .font(.system(size: 12, weight: .medium))
                            .frame(width: 14, height: 14)
                    }
                    .controlSize(.small)
                    .disabled(selectedLabelId == nil)
                    Spacer()
                }
                .padding(8)
                .background(.bar, ignoresSafeAreaEdges: [])
            }
            .frame(width: 235)

            Divider()

            Group {
                if let index = labels.firstIndex(where: { $0.id == selectedLabelId }) {
                    labelEditor(label: $labels[index])
                } else {
                    ContentUnavailableView(
                        "Select a Label",
                        systemImage: "tag",
                        description: Text("Create colored SF Symbol labels for organizing tickets and email threads.")
                    )
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private func labelEditor(label: Binding<MailLabel>) -> some View {
        VStack(spacing: 0) {
            Form {
                Section("Label Properties") {
                    TextField("Label Name", text: label.name)

                    ColorPicker("Color", selection: Binding(
                        get: { Color(hexString: label.wrappedValue.colorHex) },
                        set: { label.wrappedValue.colorHex = $0.toHexString() }
                    ), supportsOpacity: false)

                    Picker("Icon (SF Symbol)", selection: label.symbolName) {
                        ForEach(MailLabel.curatedSymbols, id: \.self) { sym in
                            Label(sym, systemImage: sym).tag(sym)
                        }
                    }

                    LabeledContent("Preview") {
                        MailLabelPill(label: label.wrappedValue)
                    }
                }
            }
            .formStyle(.grouped)
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()

            HStack {
                Spacer()
                Button("action.save") {
                    Task {
                        try? await env.labelRepository.save(label.wrappedValue)
                        await reloadAll()
                        env.triggerRefresh()
                    }
                }
                .buttonStyle(.borderedProminent)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(.bar, ignoresSafeAreaEdges: [])
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Automation Rules Editor

    private var rulesSplitView: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                List(rules, selection: $selectedRuleId) { rule in
                    HStack(spacing: 8) {
                        Image(systemName: rule.isEnabled ? "checkmark.circle.fill" : "pause.circle")
                            .foregroundStyle(rule.isEnabled ? .green : .secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(rule.name)
                                .font(.subheadline.weight(.medium))
                                .lineLimit(1)
                            Text(rule.summaryDescription)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .tag(rule.id)
                }
                .listStyle(.inset)

                Divider()
                HStack(spacing: 8) {
                    Button {
                        Task { await createRule() }
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 12, weight: .medium))
                            .frame(width: 14, height: 14)
                    }
                    .controlSize(.small)
                    Button {
                        if let id = selectedRuleId {
                            Task {
                                try? await env.ruleRepository.delete(id: id)
                                await reloadAll()
                                env.triggerRefresh()
                            }
                        }
                    } label: {
                        Image(systemName: "minus")
                            .font(.system(size: 12, weight: .medium))
                            .frame(width: 14, height: 14)
                    }
                    .controlSize(.small)
                    .disabled(selectedRuleId == nil)
                    Spacer()
                    if env.isApplyingRules {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Button {
                            Task { await env.runRulesOnExistingEmails() }
                        } label: {
                            Label("Run Rules Now", systemImage: "play.fill")
                                .font(.caption)
                        }
                        .controlSize(.small)
                        .disabled(rules.allSatisfy { !$0.isEnabled })
                        .help("Scan older emails and apply enabled automation rules")
                    }
                }
                .padding(8)
                .background(.bar, ignoresSafeAreaEdges: [])
            }
            .frame(width: 235)

            Divider()

            Group {
                if let index = rules.firstIndex(where: { $0.id == selectedRuleId }) {
                    ruleEditor(rule: $rules[index])
                } else {
                    ContentUnavailableView(
                        "Select an Automation Rule",
                        systemImage: "gearshape.2",
                        description: Text("Automatically classify, prioritize, label, or convert incoming emails.")
                    )
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private func ruleEditor(rule: Binding<AutomationRule>) -> some View {
        VStack(spacing: 0) {
            Form {
                Section("Rule Details") {
                    TextField("Rule Name", text: rule.name)
                    Toggle("Rule Enabled", isOn: rule.isEnabled)
                }

                Section("Conditions") {
                    let conditions = rule.wrappedValue.conditions
                    HStack(spacing: 6) {
                        Text("Match")
                            .font(.subheadline)
                        Picker("", selection: rule.matchMode) {
                            ForEach(RuleMatchMode.allCases, id: \.self) { mode in
                                Text(mode.shortTitle).tag(mode)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 85)
                        Text("of the following rules:")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Spacer()
                    }

                    ForEach(conditions) { cond in
                        HStack(spacing: 6) {
                            Picker("", selection: conditionFieldBinding(rule: rule, conditionId: cond.id)) {
                                ForEach(RuleMatchField.allCases, id: \.self) { field in
                                    Text(field.displayTitle).tag(field)
                                }
                            }
                            .labelsHidden()
                            .frame(width: 125)

                            Picker("", selection: conditionOperatorBinding(rule: rule, conditionId: cond.id)) {
                                ForEach(RuleMatchOperator.allCases, id: \.self) { op in
                                    Text(op.displayTitle).tag(op)
                                }
                            }
                            .labelsHidden()
                            .frame(width: 135)

                            TextField("Value", text: conditionValueBinding(rule: rule, conditionId: cond.id))
                                .textFieldStyle(.roundedBorder)

                            Button {
                                removeCondition(conditionId: cond.id, in: rule)
                            } label: {
                                Image(systemName: "minus.circle")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.borderless)
                            .disabled(conditions.count <= 1)
                            .help("Remove condition")

                            Button {
                                insertCondition(after: cond.id, in: rule)
                            } label: {
                                Image(systemName: "plus.circle")
                                    .foregroundStyle(Color.accentColor)
                            }
                            .buttonStyle(.borderless)
                            .help("Add condition")
                        }
                    }
                }

                Section("Actions") {
                    Toggle("Convert to Ticket automatically", isOn: rule.actionCreateTicket)

                    Picker("Set Ticket Priority", selection: rule.actionSetPriority) {
                        Text("No change").tag(Optional<TicketPriority>.none)
                        ForEach(TicketPriority.allCases, id: \.self) { p in
                            Label(p.localizedTitle, systemImage: p.systemImage).tag(Optional(p))
                        }
                    }

                    Picker("Assign Label", selection: rule.actionAssignLabelId) {
                        Text("None").tag(Optional<UUID>.none)
                        ForEach(labels) { lbl in
                            Label(lbl.name, systemImage: lbl.symbolName).tag(Optional(lbl.id))
                        }
                    }

                    Picker("Move to Folder", selection: rule.actionMoveToFolderRole) {
                        Text("Keep in Inbox").tag(Optional<FolderRole>.none)
                        Text("Archive").tag(Optional(FolderRole.archive))
                        Text("Junk").tag(Optional(FolderRole.spam))
                        Text("Trash").tag(Optional(FolderRole.trash))
                    }

                    Toggle("Mark as Read", isOn: rule.actionMarkRead)
                }
            }
            .formStyle(.grouped)
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()

            HStack {
                Spacer()
                Button("action.save") {
                    Task {
                        try? await env.ruleRepository.save(rule.wrappedValue)
                        await reloadAll()
                        env.triggerRefresh()
                    }
                }
                .buttonStyle(.borderedProminent)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(.bar, ignoresSafeAreaEdges: [])
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func reloadAll() async {
        labels = (try? await env.labelRepository.fetchAll()) ?? []
        if selectedLabelId == nil || !labels.contains(where: { $0.id == selectedLabelId }) {
            selectedLabelId = labels.first?.id
        }
        rules = (try? await env.ruleRepository.fetchAll()) ?? []
        if selectedRuleId == nil || !rules.contains(where: { $0.id == selectedRuleId }) {
            selectedRuleId = rules.first?.id
        }
    }

    private func createLabel() async {
        let lbl = MailLabel(
            name: "New Label",
            colorHex: "#0969DA",
            symbolName: "tag.fill",
            sortOrder: labels.count
        )
        try? await env.labelRepository.save(lbl)
        await reloadAll()
        selectedLabelId = lbl.id
        env.triggerRefresh()
    }

    private func conditionFieldBinding(rule: Binding<AutomationRule>, conditionId: UUID) -> Binding<RuleMatchField> {
        Binding(
            get: {
                rule.wrappedValue.conditions.first(where: { $0.id == conditionId })?.field ?? .subject
            },
            set: { newField in
                var list = rule.wrappedValue.conditions
                if let idx = list.firstIndex(where: { $0.id == conditionId }) {
                    list[idx].field = newField
                    rule.wrappedValue.conditions = list
                }
            }
        )
    }

    private func conditionOperatorBinding(rule: Binding<AutomationRule>, conditionId: UUID) -> Binding<RuleMatchOperator> {
        Binding(
            get: {
                rule.wrappedValue.conditions.first(where: { $0.id == conditionId })?.matchOperator ?? .contains
            },
            set: { newOp in
                var list = rule.wrappedValue.conditions
                if let idx = list.firstIndex(where: { $0.id == conditionId }) {
                    list[idx].matchOperator = newOp
                    rule.wrappedValue.conditions = list
                }
            }
        )
    }

    private func conditionValueBinding(rule: Binding<AutomationRule>, conditionId: UUID) -> Binding<String> {
        Binding(
            get: {
                rule.wrappedValue.conditions.first(where: { $0.id == conditionId })?.value ?? ""
            },
            set: { newVal in
                var list = rule.wrappedValue.conditions
                if let idx = list.firstIndex(where: { $0.id == conditionId }) {
                    list[idx].value = newVal
                    rule.wrappedValue.conditions = list
                }
            }
        )
    }

    private func insertCondition(after conditionId: UUID, in rule: Binding<AutomationRule>) {
        var list = rule.wrappedValue.conditions
        let newCondition = RuleCondition(field: .subject, matchOperator: .contains, value: "")
        if let idx = list.firstIndex(where: { $0.id == conditionId }) {
            list.insert(newCondition, at: idx + 1)
        } else {
            list.append(newCondition)
        }
        rule.wrappedValue.conditions = list
    }

    private func removeCondition(conditionId: UUID, in rule: Binding<AutomationRule>) {
        var list = rule.wrappedValue.conditions
        guard list.count > 1 else { return }
        list.removeAll { $0.id == conditionId }
        rule.wrappedValue.conditions = list
    }

    private func createRule() async {
        var rule = AutomationRule(
            name: "New Rule",
            isEnabled: true,
            priorityOrder: rules.count,
            matchField: .subject,
            matchOperator: .contains,
            matchValue: "urgent",
            matchMode: .all
        )
        rule.conditions = [RuleCondition(field: .subject, matchOperator: .contains, value: "urgent")]
        try? await env.ruleRepository.save(rule)
        await reloadAll()
        selectedRuleId = rule.id
        env.triggerRefresh()
    }
}
