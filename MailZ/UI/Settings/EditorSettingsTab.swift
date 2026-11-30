import SwiftUI

struct EditorSettingsTab: View {
    @Environment(AppEnvironment.self) private var env

    private let sizePresets: [Int] = [8, 9, 10, 11, 12, 13, 14, 16, 18, 20, 24, 28, 36]

    private let lineSpacingOptions: [(label: String, value: Double)] = [
        ("Compact (1.15)", 1.15),
        ("Snug (1.3)", 1.3),
        ("Normal (1.5)", 1.5),
        ("Relaxed (1.75)", 1.75)
    ]

    var body: some View {
        @Bindable var store = env.settingsStore

        Form {
            Section("Default Font & Typography") {
                LabeledContent("Default Font") {
                    Menu {
                        Button {
                            store.data.defaultEditorFontFamily = "System Font"
                        } label: {
                            fontMenuRow("System Font", selected: store.data.defaultEditorFontFamily == "System Font")
                        }

                        Divider()

                        ForEach(RichHTMLEditorController.pinnedFontFamilies, id: \.self) { family in
                            Button {
                                store.data.defaultEditorFontFamily = family
                            } label: {
                                fontMenuRow(
                                    family,
                                    selected: store.data.defaultEditorFontFamily.caseInsensitiveCompare(family) == .orderedSame
                                )
                            }
                        }

                        Divider()

                        ForEach(RichHTMLEditorController.systemFontFamilies, id: \.self) { family in
                            Button {
                                store.data.defaultEditorFontFamily = family
                            } label: {
                                fontMenuRow(
                                    family,
                                    selected: store.data.defaultEditorFontFamily.caseInsensitiveCompare(family) == .orderedSame
                                )
                            }
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Text(store.data.defaultEditorFontFamily)
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                }

                LabeledContent("Default Size") {
                    HStack(spacing: 4) {
                        Button {
                            let next = max(6.0, store.data.defaultEditorFontSizePt - 1.0)
                            store.data.defaultEditorFontSizePt = (next * 2).rounded() / 2
                        } label: {
                            Image(systemName: "minus")
                                .frame(width: 18, height: 18)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(store.data.defaultEditorFontSizePt <= 6.0)

                        Menu {
                            ForEach(sizePresets, id: \.self) { pt in
                                Button {
                                    store.data.defaultEditorFontSizePt = Double(pt)
                                } label: {
                                    fontMenuRow(
                                        "\(pt) pt",
                                        selected: abs(store.data.defaultEditorFontSizePt - Double(pt)) < 0.25
                                    )
                                }
                            }
                        } label: {
                            Text(AppSettingsData.formattedFontSizeLabel(store.data.defaultEditorFontSizePt))
                                .font(.body.monospacedDigit())
                                .frame(minWidth: 54)
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()

                        Button {
                            let next = min(72.0, store.data.defaultEditorFontSizePt + 1.0)
                            store.data.defaultEditorFontSizePt = (next * 2).rounded() / 2
                        } label: {
                            Image(systemName: "plus")
                                .frame(width: 18, height: 18)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(store.data.defaultEditorFontSizePt >= 72.0)
                    }
                }

                Picker("Line Spacing", selection: $store.data.defaultEditorLineHeight) {
                    ForEach(lineSpacingOptions, id: \.value) { option in
                        Text(option.label).tag(option.value)
                    }
                }

                Button("Reset to Default (Aptos, 12 pt)") {
                    store.data.defaultEditorFontFamily = "Aptos"
                    store.data.defaultEditorFontSizePt = 12.0
                    store.data.defaultEditorLineHeight = 1.5
                }
                .controlSize(.small)
            }

            Section("Editing Behavior") {
                Toggle("Check spelling while typing", isOn: $store.data.editorSpellCheckEnabled)
            }

            Section("Live Preview") {
                let sampleHTML = """
                <div style="\(store.data.editorBodyInlineStyle)">
                  <p style="margin: 0 0 8px 0;">Dzień dobry,</p>
                  <p style="margin: 0 0 8px 0;">Przesyłam podsumowanie ustaleń dla zgłoszenia #1042 wraz z załączonym harmonogramem wdrożenia.</p>
                  <p style="margin: 0;">Pozdrawiam,<br/>Zespół Wsparcia</p>
                </div>
                """
                HTMLPreviewWebView(htmlBody: sampleHTML)
                    .frame(height: 150)
                    .background(Color(nsColor: .textBackgroundColor))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(Color.secondary.opacity(0.2), lineWidth: 1)
                    )
            }
        }
        .formStyle(.grouped)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func fontMenuRow(_ title: String, selected: Bool) -> some View {
        HStack {
            Text(title)
            if selected {
                Spacer()
                Image(systemName: "checkmark")
            }
        }
    }
}
