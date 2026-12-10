import SwiftUI

struct TemplateVariablesSheet: View {
    @Environment(\.dismiss) private var dismiss

    let template: CannedResponse
    let variables: [String]
    let ticket: Ticket?
    let onApply: (_ renderOverrides: [String: String], _ enteredValues: [String: String], _ saveToTicket: Bool) -> Void

    @State private var valuesByToken: [String: String] = [:]
    @State private var saveCustomFieldsToTicket: Bool = true

    private var hasTicketCustomFieldTokens: Bool {
        guard ticket != nil else { return false }
        return variables.contains { Self.customFieldKind(for: $0) != nil }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: "text.badge.plus")
                    .font(.title3)
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Fill Template Variables")
                        .font(.headline)
                    Text(template.title)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(variables, id: \.self) { token in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Text(Self.displayTitle(for: token))
                                    .font(.caption.weight(.semibold))
                                Text(token)
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                            }
                            TextField(
                                "Enter \(Self.displayTitle(for: token).lowercased()) (empty -> XXX)...",
                                text: Binding(
                                    get: { valuesByToken[token] ?? "" },
                                    set: { valuesByToken[token] = $0 }
                                )
                            )
                            .textFieldStyle(.roundedBorder)
                            .onSubmit {
                                submit()
                            }
                        }
                    }

                    if let ticket, hasTicketCustomFieldTokens {
                        Toggle("Save custom fields to ticket \(ticket.displayCode)", isOn: $saveCustomFieldsToTicket)
                            .toggleStyle(.checkbox)
                            .font(.caption)
                            .padding(.top, 4)
                    }
                }
            }
            .frame(maxHeight: 280)

            Divider()

            HStack {
                Spacer()
                Button("action.cancel") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                Button("Insert Template") {
                    submit()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(width: 440)
    }

    private func submit() {
        var renderOverrides: [String: String] = [:]
        var enteredValues: [String: String] = [:]
        for token in variables {
            let trimmed = (valuesByToken[token] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                renderOverrides[token] = "XXX"
            } else {
                renderOverrides[token] = trimmed
                enteredValues[token] = trimmed
            }
        }
        onApply(renderOverrides, enteredValues, hasTicketCustomFieldTokens && saveCustomFieldsToTicket)
        dismiss()
    }

    enum CustomFieldKind {
        case serialNumber
        case partNumber
        case customer
        case rmaNumber
    }

    static func customFieldKind(for token: String) -> CustomFieldKind? {
        let key = token
            .replacingOccurrences(of: "{{", with: "")
            .replacingOccurrences(of: "}}", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        switch key {
        case "serial_number", "sn", "custom.serial_number", "custom.sn", "serial":
            return .serialNumber
        case "part_number", "pn", "custom.part_number", "custom.pn":
            return .partNumber
        case "customer", "customer_name", "custom.customer":
            return .customer
        case "rma_number", "rma", "custom.rma_number", "custom.rma":
            return .rmaNumber
        default:
            return nil
        }
    }

    static func displayTitle(for token: String) -> String {
        let key = token
            .replacingOccurrences(of: "{{", with: "")
            .replacingOccurrences(of: "}}", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        switch key.lowercased() {
        case "serial_number", "sn", "custom.serial_number", "custom.sn", "serial":
            return "Serial Number"
        case "part_number", "pn", "custom.part_number", "custom.pn":
            return "Part Number"
        case "customer", "customer_name", "custom.customer":
            return "Customer"
        case "rma_number", "rma", "custom.rma_number", "custom.rma":
            return "RMA Number"
        case "ticket_id":
            return "Ticket ID"
        case "tracking_number", "tracking":
            return "Tracking Number"
        case "pickup_date":
            return "Pickup Date"
        default:
            let cleaned = key
                .replacingOccurrences(of: "custom.", with: "")
                .replacingOccurrences(of: "_", with: " ")
                .replacingOccurrences(of: "-", with: " ")
            return cleaned.capitalized
        }
    }
}
