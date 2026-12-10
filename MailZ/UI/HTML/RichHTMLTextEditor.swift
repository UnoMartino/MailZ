import AppKit
import Foundation
import Observation
import SwiftUI
import WebKit

nonisolated struct EditorSelectionState: Equatable, Sendable {
    var fontFamily: String = "Aptos"
    var fontSizePt: Double = 12.0
    var textStyle: String = "p"
    var isBold: Bool = false
    var isItalic: Bool = false
    var isUnderline: Bool = false
    var isStrikethrough: Bool = false
    var alignment: String = "left"
    var isUnorderedList: Bool = false
    var isOrderedList: Bool = false

    var formattedFontSizePt: String {
        AppSettingsData.formattedFontSizeLabel(fontSizePt)
    }
}

@Observable
@MainActor
final class RichHTMLEditorController {
    static let pinnedFontFamilies: [String] = [
        "Aptos",
        "Helvetica Neue",
        "Arial",
        "Georgia",
        "Times New Roman",
        "Verdana",
        "Courier New",
        "Menlo"
    ]

    static let systemFontFamilies: [String] = {
        NSFontManager.shared.availableFontFamilies
            .filter { !$0.hasPrefix(".") }
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }()

    weak var webView: WKWebView?
    var isReady: Bool = false
    var activeSlashQuery: String?
    var selectionState = EditorSelectionState()
    var onRequestTemplatePicker: (() -> Void)?

    func execFormat(_ command: String, value: String? = nil) {
        guard let webView else { return }
        let escapedCmd = Self.jsStringLiteral(command)
        let escapedVal = value.map(Self.jsStringLiteral) ?? "null"
        let js = """
        (function() {
            var editor = document.getElementById('mailz-editor');
            if (editor) { editor.focus({ preventScroll: true }); }
            if (window.mailzRestoreSelectionIfNeeded) { window.mailzRestoreSelectionIfNeeded(); }
            if (window.mailzRestoreOriginalStyles) { window.mailzRestoreOriginalStyles(); }
            document.execCommand(\(escapedCmd), false, \(escapedVal));
            if (window.mailzApplyDarkColors) { window.mailzApplyDarkColors(); }
            if (window.mailzNotifyChange) { window.mailzNotifyChange(); }
            if (window.mailzReportSelectionState) { window.mailzReportSelectionState(true); }
        })();
        """
        webView.evaluateJavaScript(js, completionHandler: nil)
    }

    func setFontFamily(_ family: String) {
        execFormat("fontName", value: AppSettingsData.cssFontFamily(for: family))
    }

    func setFontSize(_ htmlSize: String) {
        execFormat("fontSize", value: htmlSize)
    }

    func setFontSizePoints(_ pt: Double) {
        let clamped = min(max(pt, 6), 144)
        let rounded = (clamped * 2).rounded() / 2
        selectionState.fontSizePt = rounded
        let ptStr = rounded.truncatingRemainder(dividingBy: 1) == 0
            ? "\(Int(rounded))"
            : String(format: "%.1f", rounded)
        guard let webView else { return }
        let js = """
        (function() {
            var editor = document.getElementById('mailz-editor');
            if (editor) { editor.focus({ preventScroll: true }); }
            if (window.mailzRestoreSelectionIfNeeded) { window.mailzRestoreSelectionIfNeeded(); }
            if (window.mailzRestoreOriginalStyles) { window.mailzRestoreOriginalStyles(); }
            if (window.mailzSetFontSizePt) { window.mailzSetFontSizePt(\(Self.jsStringLiteral(ptStr))); }
            if (window.mailzApplyDarkColors) { window.mailzApplyDarkColors(); }
            if (window.mailzNotifyChange) { window.mailzNotifyChange(); }
            if (window.mailzReportSelectionState) { window.mailzReportSelectionState(true); }
        })();
        """
        webView.evaluateJavaScript(js, completionHandler: nil)
    }

    func stepFontSize(by delta: Double) {
        setFontSizePoints(selectionState.fontSizePt + delta)
    }

    func setTextStyle(_ blockTag: String) {
        execFormat("formatBlock", value: blockTag)
    }

    func toggleStrikethrough() {
        execFormat("strikeThrough")
    }

    func setForeColor(_ hexColor: String) {
        execFormat("foreColor", value: hexColor)
    }

    func setHighlightColor(_ hexColor: String) {
        execFormat("hiliteColor", value: hexColor)
    }

    func setAlignment(_ justifyCommand: String) {
        execFormat(justifyCommand)
    }

    func pasteWithFormatting() {
        let pb = NSPasteboard.general
        if let rawHTML = pb.string(forType: .html), !rawHTML.isEmpty {
            let cleaned = Self.sanitizePastedHTML(rawHTML)
            if !cleaned.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                insertHTMLAtCursor(cleaned, replacingSlashToken: false)
                return
            }
        }
        if let rtfData = pb.data(forType: .rtf),
           let attrStr = try? NSAttributedString(
               data: rtfData,
               options: [.documentType: NSAttributedString.DocumentType.rtf],
               documentAttributes: nil
           ),
           let htmlData = try? attrStr.data(
               from: NSRange(location: 0, length: attrStr.length),
               documentAttributes: [.documentType: NSAttributedString.DocumentType.html]
           ),
           let rawHTML = String(data: htmlData, encoding: .utf8) {
            let cleaned = Self.sanitizePastedHTML(rawHTML)
            if !cleaned.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                insertHTMLAtCursor(cleaned, replacingSlashToken: false)
                return
            }
        }
        if let image = NSImage(pasteboard: pb),
           let tiff = image.tiffRepresentation,
           let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            let dataURL = "data:image/png;base64,\(png.base64EncodedString())"
            insertImageDataURL(dataURL)
            return
        }
        pasteWithoutFormatting()
    }

    func pasteWithoutFormatting() {
        guard let plain = NSPasteboard.general.string(forType: .string), !plain.isEmpty else { return }
        let normalized = plain
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        execFormat("insertText", value: normalized)
    }

    func pasteAsQuotation() {
        let pb = NSPasteboard.general
        if let rawHTML = pb.string(forType: .html), !rawHTML.isEmpty {
            let cleaned = Self.sanitizePastedHTML(rawHTML)
            if !cleaned.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                insertHTMLAtCursor("<blockquote>\(cleaned)</blockquote><p><br/></p>", replacingSlashToken: false)
                return
            }
        }
        if let plain = pb.string(forType: .string), !plain.isEmpty {
            let escaped = AttributionBuilder.escapeHTML(
                plain
                    .replacingOccurrences(of: "\r\n", with: "\n")
                    .replacingOccurrences(of: "\r", with: "\n")
            ).replacingOccurrences(of: "\n", with: "<br/>")
            insertHTMLAtCursor("<blockquote>\(escaped)</blockquote><p><br/></p>", replacingSlashToken: false)
        }
    }

    private static func sanitizePastedHTML(_ html: String) -> String {
        var result = html
            .replacingOccurrences(of: "(?is)<script[^>]*>.*?</script>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "(?is)<style[^>]*>.*?</style>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "(?i)\\son[a-z]+\\s*=\\s*\"[^\"]*\"", with: "", options: .regularExpression)
            .replacingOccurrences(of: "(?i)\\son[a-z]+\\s*=\\s*'[^']*'", with: "", options: .regularExpression)
            .replacingOccurrences(of: "(?is)<!DOCTYPE[^>]*>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "(?is)</?html\\b[^>]*>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "(?is)<head\\b[^>]*>.*?</head>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "(?is)</?head\\b[^>]*>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "(?is)<meta\\b[^>]*>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "(?is)<title\\b[^>]*>.*?</title>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "(?is)</?body\\b[^>]*>", with: "", options: .regularExpression)
        if let startMarker = result.range(of: "<!--StartFragment-->"),
           let endMarker = result.range(of: "<!--EndFragment-->"),
           startMarker.upperBound <= endMarker.lowerBound {
            result = String(result[startMarker.upperBound..<endMarker.lowerBound])
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func insertImageDataURL(_ dataURL: String) {
        let escaped = AttributionBuilder.escapeHTML(dataURL)
        insertHTMLAtCursor("<img src=\"\(escaped)\" style=\"max-width:100%; height:auto;\"/>", replacingSlashToken: false)
    }

    func replaceFullHTML(_ html: String) {
        guard let webView else { return }
        let literal = Self.jsStringLiteral(html)
        let js = """
        (function() {
            var editor = document.getElementById('mailz-editor');
            if (editor) {
                editor.innerHTML = \(literal);
                if (window.mailzApplyDarkColors) { window.mailzApplyDarkColors(); }
                if (window.mailzNotifyChange) { window.mailzNotifyChange(); }
            }
        })();
        """
        webView.evaluateJavaScript(js, completionHandler: nil)
    }

    func insertLink(url: String) {
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        execFormat("createLink", value: trimmed)
    }

    func insertHTMLAtCursor(_ html: String, replacingSlashToken: Bool) {
        guard let webView else { return }
        let literal = Self.jsStringLiteral(html)
        let replaceFlag = replacingSlashToken ? "true" : "false"
        let js = """
        (function() {
            var editor = document.getElementById('mailz-editor');
            if (!editor) return;
            editor.focus();
            var sel = window.getSelection();
            if (\(replaceFlag) && sel && sel.rangeCount > 0) {
                var range = sel.getRangeAt(0);
                var node = range.startContainer;
                if (node && node.nodeType === Node.TEXT_NODE) {
                    var before = node.textContent.slice(0, range.startOffset);
                    var match = before.match(/(?:^|\\s)(\\/[a-zA-Z0-9_-]*)$/);
                    if (match) {
                        var tokenLen = match[1].length;
                        var newRange = document.createRange();
                        newRange.setStart(node, range.startOffset - tokenLen);
                        newRange.setEnd(node, range.startOffset);
                        sel.removeAllRanges();
                        sel.addRange(newRange);
                    }
                }
            }
            document.execCommand('insertHTML', false, \(literal));
            if (window.mailzApplyDarkColors) { window.mailzApplyDarkColors(); }
            if (window.mailzNotifyChange) { window.mailzNotifyChange(); }
            if (window.webkit && window.webkit.messageHandlers.mailzSlashTrigger) {
                window.webkit.messageHandlers.mailzSlashTrigger.postMessage(null);
            }
        })();
        """
        webView.evaluateJavaScript(js, completionHandler: nil)
        activeSlashQuery = nil
    }

    func updateSignatureHTML(_ signatureHTML: String) {
        guard let webView else { return }
        let literal = Self.jsStringLiteral(signatureHTML)
        let js = """
        (function() {
            var editor = document.getElementById('mailz-editor');
            if (!editor) return;
            var existing = document.getElementById('mailz-signature');
            var html = \(literal);
            if (!html || html.trim() === '') {
                if (existing) { existing.remove(); }
            } else {
                if (!existing) {
                    existing = document.createElement('div');
                    existing.id = 'mailz-signature';
                    existing.setAttribute('data-mailz-signature', 'true');
                    var quote = document.getElementById('mailz-quote');
                    if (quote && quote.parentNode === editor) {
                        editor.insertBefore(existing, quote);
                    } else {
                        editor.appendChild(existing);
                    }
                }
                existing.innerHTML = html;
            }
            if (window.mailzApplyDarkColors) { window.mailzApplyDarkColors(); }
            if (window.mailzNotifyChange) { window.mailzNotifyChange(); }
        })();
        """
        webView.evaluateJavaScript(js, completionHandler: nil)
    }

    func updateQuoteHTML(_ quoteInnerHTML: String) {
        guard let webView else { return }
        let literal = Self.jsStringLiteral(quoteInnerHTML)
        let js = """
        (function() {
            var editor = document.getElementById('mailz-editor');
            if (!editor) return;
            var existing = document.getElementById('mailz-quote');
            var html = \(literal);
            if (!html || html.trim() === '') {
                if (existing) { existing.remove(); }
            } else {
                if (!existing) {
                    existing = document.createElement('div');
                    existing.id = 'mailz-quote';
                    existing.setAttribute('data-mailz-quote', 'true');
                    editor.appendChild(existing);
                }
                existing.innerHTML = '<br/>' + html;
            }
            if (window.mailzApplyDarkColors) { window.mailzApplyDarkColors(); }
            if (window.mailzNotifyChange) { window.mailzNotifyChange(); }
        })();
        """
        webView.evaluateJavaScript(js, completionHandler: nil)
    }

    func requestCurrentContent() async -> (html: String, plain: String) {
        guard let webView else { return ("", "") }
        let js = """
        (function() {
            var editor = document.getElementById('mailz-editor');
            if (!editor) return { html: '', plain: '' };
            var cleanHTML = window.mailzGetCleanHTML ? window.mailzGetCleanHTML() : editor.innerHTML;
            return { html: cleanHTML, plain: editor.innerText };
        })();
        """
        return await withCheckedContinuation { continuation in
            webView.evaluateJavaScript(js) { result, _ in
                if let dict = result as? [String: Any] {
                    let html = dict["html"] as? String ?? ""
                    let plain = dict["plain"] as? String ?? ""
                    continuation.resume(returning: (html, plain))
                } else {
                    continuation.resume(returning: ("", ""))
                }
            }
        }
    }

    static func jsStringLiteral(_ string: String) -> String {
        if let data = try? JSONEncoder().encode(string),
           let json = String(data: data, encoding: .utf8) {
            return json
        }
        return "\"\""
    }
}

final class EditorWKWebView: WKWebView {
    var onInsertTemplateRequested: (() -> Void)?
    var onPasteWithFormattingRequested: (() -> Void)?
    var onPasteWithoutFormattingRequested: (() -> Void)?
    var onPasteAsQuotationRequested: (() -> Void)?

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)

        let templateItem = NSMenuItem(
            title: AppLocalization.string("composer.insert_template"),
            action: #selector(handleInsertTemplateMenu),
            keyEquivalent: ""
        )
        templateItem.target = self

        let pasteFormattedItem = NSMenuItem(
            title: "Paste with Formatting",
            action: #selector(handlePasteWithFormattingMenu),
            keyEquivalent: ""
        )
        pasteFormattedItem.target = self

        let pastePlainItem = NSMenuItem(
            title: "Paste without Formatting",
            action: #selector(handlePasteWithoutFormattingMenu),
            keyEquivalent: ""
        )
        pastePlainItem.target = self

        let pasteQuoteItem = NSMenuItem(
            title: "Paste as Quotation",
            action: #selector(handlePasteAsQuotationMenu),
            keyEquivalent: ""
        )
        pasteQuoteItem.target = self

        menu.insertItem(NSMenuItem.separator(), at: 0)
        menu.insertItem(pasteQuoteItem, at: 0)
        menu.insertItem(pastePlainItem, at: 0)
        menu.insertItem(pasteFormattedItem, at: 0)
        menu.insertItem(NSMenuItem.separator(), at: 0)
        menu.insertItem(templateItem, at: 0)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.type == .keyDown {
            let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
            if (flags == [.command, .shift] || flags == [.command, .shift, .option]),
               event.charactersIgnoringModifiers?.lowercased() == "v" {
                onPasteWithoutFormattingRequested?()
                return true
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    @objc private func handleInsertTemplateMenu() {
        onInsertTemplateRequested?()
    }

    @objc private func handlePasteWithFormattingMenu() {
        onPasteWithFormattingRequested?()
    }

    @objc private func handlePasteWithoutFormattingMenu() {
        onPasteWithoutFormattingRequested?()
    }

    @objc private func handlePasteAsQuotationMenu() {
        onPasteAsQuotationRequested?()
    }
}

struct RichHTMLTextEditor: NSViewRepresentable {
    let controller: RichHTMLEditorController
    let initialHTML: String
    let seedToken: UUID
    var forceOriginalColors: Bool = false
    var defaultFontFamily: String = "Aptos"
    var defaultFontSizePt: Double = 12.0
    var defaultLineHeight: Double = 1.5
    var spellCheckEnabled: Bool = true
    @Binding var htmlOutput: String

    func makeCoordinator() -> Coordinator {
        Coordinator(controller: controller, htmlOutput: $htmlOutput)
    }

    func makeNSView(context: Context) -> EditorWKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()

        let userContent = WKUserContentController()
        userContent.add(context.coordinator, name: "mailzEditorChange")
        userContent.add(context.coordinator, name: "mailzSlashTrigger")
        userContent.add(context.coordinator, name: "mailzSelectionState")
        config.userContentController = userContent

        let webView = EditorWKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.setValue(false, forKey: "drawsBackground")
        webView.wantsLayer = true
        webView.layer?.masksToBounds = true
        wireCallbacks(for: webView)
        controller.webView = webView
        return webView
    }

    func updateNSView(_ webView: EditorWKWebView, context: Context) {
        controller.webView = webView
        wireCallbacks(for: webView)

        if context.coordinator.loadedSeedToken != seedToken {
            context.coordinator.loadedSeedToken = seedToken
            context.coordinator.lastForceOriginalColors = forceOriginalColors
            context.coordinator.lastDefaultFontFamily = defaultFontFamily
            context.coordinator.lastDefaultFontSizePt = defaultFontSizePt
            context.coordinator.lastDefaultLineHeight = defaultLineHeight
            context.coordinator.lastSpellCheckEnabled = spellCheckEnabled
            controller.selectionState.fontFamily = defaultFontFamily
            controller.selectionState.fontSizePt = defaultFontSizePt
            let document = Self.buildEditorDocument(
                initialInnerHTML: initialHTML,
                forceOriginalColors: forceOriginalColors,
                defaultFontFamily: defaultFontFamily,
                defaultFontSizePt: defaultFontSizePt,
                defaultLineHeight: defaultLineHeight,
                spellCheckEnabled: spellCheckEnabled
            )
            webView.loadHTMLString(document, baseURL: nil)
            return
        }

        if context.coordinator.lastForceOriginalColors != forceOriginalColors {
            context.coordinator.lastForceOriginalColors = forceOriginalColors
            let js = forceOriginalColors
                ? """
                  (function() {
                    document.documentElement.setAttribute('data-force-original', '1');
                    var meta = document.querySelector('meta[name="color-scheme"]');
                    if (meta) meta.setAttribute('content', 'light');
                    if (window.mailzApplyDarkColors) window.mailzApplyDarkColors();
                  })();
                  """
                : """
                  (function() {
                    document.documentElement.removeAttribute('data-force-original');
                    var meta = document.querySelector('meta[name="color-scheme"]');
                    if (meta) meta.setAttribute('content', 'light dark');
                    if (window.mailzApplyDarkColors) window.mailzApplyDarkColors();
                  })();
                  """
            webView.evaluateJavaScript(js, completionHandler: nil)
        }

        if context.coordinator.lastDefaultFontFamily != defaultFontFamily ||
            context.coordinator.lastDefaultFontSizePt != defaultFontSizePt ||
            context.coordinator.lastDefaultLineHeight != defaultLineHeight ||
            context.coordinator.lastSpellCheckEnabled != spellCheckEnabled {
            context.coordinator.lastDefaultFontFamily = defaultFontFamily
            context.coordinator.lastDefaultFontSizePt = defaultFontSizePt
            context.coordinator.lastDefaultLineHeight = defaultLineHeight
            context.coordinator.lastSpellCheckEnabled = spellCheckEnabled
            let cssFam = RichHTMLEditorController.jsStringLiteral(AppSettingsData.cssFontFamily(for: defaultFontFamily))
            let cssSize = RichHTMLEditorController.jsStringLiteral(AppSettingsData.cssFontSizePt(defaultFontSizePt))
            let cssLH = RichHTMLEditorController.jsStringLiteral(AppSettingsData.cssLineHeight(defaultLineHeight))
            let spellAttr = RichHTMLEditorController.jsStringLiteral(spellCheckEnabled ? "true" : "false")
            let js = """
            (function() {
                document.documentElement.style.fontFamily = \(cssFam);
                document.documentElement.style.fontSize = \(cssSize);
                document.documentElement.style.lineHeight = \(cssLH);
                if (document.body) {
                    document.body.style.fontFamily = \(cssFam);
                    document.body.style.fontSize = \(cssSize);
                    document.body.style.lineHeight = \(cssLH);
                }
                var editor = document.getElementById('mailz-editor');
                if (editor) {
                    editor.setAttribute('spellcheck', \(spellAttr));
                }
                var mailzBodies = document.querySelectorAll('[id="mailz-body"]');
                for (var bIdx = 0; bIdx < mailzBodies.length; bIdx++) {
                    var mb = mailzBodies[bIdx];
                    mb.style.fontFamily = \(cssFam);
                    mb.style.fontSize = \(cssSize);
                    mb.style.lineHeight = \(cssLH);
                }
                if (window.mailzNotifyChange) { window.mailzNotifyChange(); }
                if (window.mailzReportSelectionState) { window.mailzReportSelectionState(true); }
            })();
            """
            webView.evaluateJavaScript(js, completionHandler: nil)
        }
    }

    private func wireCallbacks(for webView: EditorWKWebView) {
        webView.onInsertTemplateRequested = { [weak controller] in
            controller?.onRequestTemplatePicker?()
        }
        webView.onPasteWithFormattingRequested = { [weak controller] in
            controller?.pasteWithFormatting()
        }
        webView.onPasteWithoutFormattingRequested = { [weak controller] in
            controller?.pasteWithoutFormatting()
        }
        webView.onPasteAsQuotationRequested = { [weak controller] in
            controller?.pasteAsQuotation()
        }
    }

    private static func buildEditorDocument(
        initialInnerHTML: String,
        forceOriginalColors: Bool,
        defaultFontFamily: String,
        defaultFontSizePt: Double,
        defaultLineHeight: Double,
        spellCheckEnabled: Bool
    ) -> String {
        let originalAttr = forceOriginalColors ? "data-force-original=\"1\"" : ""
        let colorSchemeContent = forceOriginalColors ? "light" : "light dark"
        let cssFontFamily = AppSettingsData.cssFontFamily(for: defaultFontFamily)
        let cssFontSize = AppSettingsData.cssFontSizePt(defaultFontSizePt)
        let cssLineHeight = AppSettingsData.cssLineHeight(defaultLineHeight)
        let spellcheckAttr = spellCheckEnabled ? "true" : "false"
        return """
        <!DOCTYPE html>
        <html \(originalAttr)>
        <head>
        <meta charset="utf-8"/>
        <meta name="color-scheme" content="\(colorSchemeContent)"/>
        <style>
          :root {
            color-scheme: light dark;
          }
          html, body {
            margin: 0;
            padding: 0;
            height: 100%;
            font-family: \(cssFontFamily);
            font-size: \(cssFontSize);
            line-height: \(cssLineHeight);
            color: #1d1d1f;
            background: transparent;
          }
          html[data-force-original="1"],
          html[data-force-original="1"] body {
            color-scheme: light;
            background: #ffffff !important;
            color: #1d1d1f !important;
          }
          html[data-force-original="1"] a {
            color: #0969da !important;
          }
          @media (prefers-color-scheme: dark) {
            html:not([data-force-original="1"]),
            html:not([data-force-original="1"]) body {
              color: #ffffff;
            }
            html:not([data-force-original="1"]) a {
              color: #58a6ff;
            }
            html:not([data-force-original="1"]) blockquote {
              border-left-color: #484f58 !important;
              color: #9ba3b4 !important;
            }
          }
          #mailz-editor {
            min-height: 100%;
            padding: 12px 14px;
            box-sizing: border-box;
            outline: none;
          }
          #mailz-editor p {
            margin: 0;
          }
          img {
            max-width: 100%;
            height: auto;
          }
          blockquote {
            margin: 8px 0;
            padding: 0 12px;
            border-left: 3px solid #d0d7de;
          }
        </style>
        </head>
        <body>
          <div id="mailz-editor" contenteditable="true" spellcheck="\(spellcheckAttr)">\(initialInnerHTML)</div>
          <script>
            (function() {
              var editor = document.getElementById('mailz-editor');

              function ensureOriginalsSaved(el) {
                if (el.hasAttribute('data-mailz-dm-applied')) return;
                el.setAttribute('data-mailz-dm-applied', '1');
                el.setAttribute('data-mailz-orig-style', el.hasAttribute('style') ? el.getAttribute('style') : '__NONE__');
                if (el.hasAttribute('color')) {
                  el.setAttribute('data-mailz-orig-color', el.getAttribute('color'));
                }
                if (el.hasAttribute('bgcolor')) {
                  el.setAttribute('data-mailz-orig-bgcolor', el.getAttribute('bgcolor'));
                }
              }

              function restoreOriginalStyles(root) {
                if (!root) return;
                var modified = root.querySelectorAll('[data-mailz-dm-applied]');
                for (var i = 0; i < modified.length; i++) {
                  var el = modified[i];
                  if (el.hasAttribute('data-mailz-orig-style')) {
                    var origStyle = el.getAttribute('data-mailz-orig-style');
                    if (origStyle === '__NONE__') {
                      el.removeAttribute('style');
                    } else {
                      el.setAttribute('style', origStyle);
                    }
                    el.removeAttribute('data-mailz-orig-style');
                  }
                  if (el.hasAttribute('data-mailz-orig-color')) {
                    el.setAttribute('color', el.getAttribute('data-mailz-orig-color'));
                    el.removeAttribute('data-mailz-orig-color');
                  }
                  if (el.hasAttribute('data-mailz-orig-bgcolor')) {
                    el.setAttribute('bgcolor', el.getAttribute('data-mailz-orig-bgcolor'));
                    el.removeAttribute('data-mailz-orig-bgcolor');
                  }
                  el.removeAttribute('data-mailz-dm-applied');
                }
              }

              function parseRGBA(str) {
                if (!str) return null;
                var m = str.match(/rgba?\\(\\s*([\\d.]+)[,\\s]+([\\d.]+)[,\\s]+([\\d.]+)(?:\\s*[,/]\\s*([\\d.]+))?\\s*\\)/i);
                if (m) {
                  var a = m[4] !== undefined ? parseFloat(m[4]) : 1.0;
                  return { r: parseFloat(m[1]), g: parseFloat(m[2]), b: parseFloat(m[3]), a: a };
                }
                var mc = str.match(/color\\(\\s*(?:srgb|display-p3|a98-rgb|prophoto-rgb|rec2020)\\s+([\\d.eE+-]+)\\s+([\\d.eE+-]+)\\s+([\\d.eE+-]+)(?:\\s*\\/\\s*([\\d.]+%?))?\\s*\\)/i);
                if (mc) {
                  var alpha = 1.0;
                  if (mc[4] !== undefined) {
                    alpha = mc[4].indexOf('%') !== -1 ? parseFloat(mc[4]) / 100.0 : parseFloat(mc[4]);
                  }
                  return {
                    r: Math.max(0, Math.min(255, Math.round(parseFloat(mc[1]) * 255))),
                    g: Math.max(0, Math.min(255, Math.round(parseFloat(mc[2]) * 255))),
                    b: Math.max(0, Math.min(255, Math.round(parseFloat(mc[3]) * 255))),
                    a: alpha
                  };
                }
                return null;
              }

              function rgbToHsl(r, g, b) {
                r /= 255; g /= 255; b /= 255;
                var max = Math.max(r, g, b), min = Math.min(r, g, b);
                var h = 0, s = 0, l = (max + min) / 2;
                if (max !== min) {
                  var d = max - min;
                  s = l > 0.5 ? d / (2 - max - min) : d / (max + min);
                  switch (max) {
                    case r: h = (g - b) / d + (g < b ? 6 : 0); break;
                    case g: h = (b - r) / d + 2; break;
                    case b: h = (r - g) / d + 4; break;
                  }
                  h /= 6;
                }
                return { h: h, s: s, l: l };
              }

              function hslCss(h, s, l) {
                return 'hsl(' + Math.round(h * 360) + ', ' + Math.round(s * 100) + '%, ' + Math.round(l * 100) + '%)';
              }

              function srgbToLinear(c) {
                c = Math.max(0, Math.min(255, c)) / 255.0;
                return c <= 0.04045 ? c / 12.92 : Math.pow((c + 0.055) / 1.055, 2.4);
              }

              function relativeLuminance(r, g, b) {
                return 0.2126 * srgbToLinear(r) + 0.7152 * srgbToLinear(g) + 0.0722 * srgbToLinear(b);
              }

              function contrastRatio(l1, l2) {
                var lighter = Math.max(l1, l2);
                var darker = Math.min(l1, l2);
                return (lighter + 0.05) / (darker + 0.05);
              }

              function softenHighlightColor(bg, bgHsl, bgY) {
                var hueDeg = bgHsl.h * 360;
                if (hueDeg >= 48 && hueDeg <= 68 && bg.a >= 0.95) {
                  return '#f5df4d';
                }
                var nr = Math.round(bg.r * 0.84 + 30 * 0.16);
                var ng = Math.round(bg.g * 0.84 + 30 * 0.16);
                var nb = Math.round(bg.b * 0.84 + 30 * 0.16);
                if (bg.a < 0.99) {
                  return 'rgba(' + nr + ', ' + ng + ', ' + nb + ', ' + bg.a + ')';
                }
                return 'rgb(' + nr + ', ' + ng + ', ' + nb + ')';
              }

              function getEffectiveBackground(el, stopRoot, effBgCache) {
                var darkBase = { r: 30, g: 30, b: 30, y: 0.013 };
                if (!el || el === document || el === document.documentElement || el === document.body || el === stopRoot) {
                  return darkBase;
                }
                if (effBgCache.has(el)) {
                  return effBgCache.get(el);
                }
                var cs = window.getComputedStyle(el);
                var bg = parseRGBA(cs.backgroundColor);
                var ownAlpha = (bg && bg.a > 0.01) ? bg.a : 0;
                var result;
                if (ownAlpha >= 0.95) {
                  result = { r: bg.r, g: bg.g, b: bg.b, y: relativeLuminance(bg.r, bg.g, bg.b) };
                } else {
                  var parentBg = el.parentElement
                    ? getEffectiveBackground(el.parentElement, stopRoot, effBgCache)
                    : darkBase;
                  if (ownAlpha > 0.01) {
                    var cr = bg.r * ownAlpha + parentBg.r * (1 - ownAlpha);
                    var cg = bg.g * ownAlpha + parentBg.g * (1 - ownAlpha);
                    var cb = bg.b * ownAlpha + parentBg.b * (1 - ownAlpha);
                    result = { r: cr, g: cg, b: cb, y: relativeLuminance(cr, cg, cb) };
                  } else {
                    result = parentBg;
                  }
                }
                effBgCache.set(el, result);
                return result;
              }

              function adaptDarkColorsOnElements(elements) {
                if (document.documentElement.getAttribute('data-force-original') === '1') return;
                var dark = window.matchMedia && window.matchMedia('(prefers-color-scheme: dark)').matches;
                if (!dark) return;

                var effBgCache = new WeakMap();
                var borderSides = ['borderTopColor', 'borderRightColor', 'borderBottomColor', 'borderLeftColor'];
                for (var i = 0; i < elements.length; i++) {
                  var el = elements[i];
                  var tag = el.tagName ? el.tagName.toLowerCase() : '';
                  if (tag === 'img' || tag === 'svg' || tag === 'video' || tag === 'canvas' || tag === 'picture' || tag === 'style') {
                    continue;
                  }
                  var cs = window.getComputedStyle(el);

                  var bg = parseRGBA(cs.backgroundColor);
                  if (bg && bg.a > 0.05) {
                    var bgHsl = rgbToHsl(bg.r, bg.g, bg.b);
                    var bgY = relativeLuminance(bg.r, bg.g, bg.b);
                    var isInlineTag = (tag === 'span' || tag === 'mark' || tag === 'font' || tag === 'b' || tag === 'strong' || tag === 'i' || tag === 'em' || tag === 'u' || tag === 's' || tag === 'sub' || tag === 'sup' || tag === 'code' || tag === 'a');
                    var isInlineHighlight = (cs.display === 'inline' || cs.display === 'inline-block' || isInlineTag) && bgHsl.s >= 0.25;

                    if (bgHsl.l > 0.72 && bgHsl.s < 0.25) {
                      ensureOriginalsSaved(el);
                      el.style.setProperty('background-color', 'transparent', 'important');
                      if (el.hasAttribute('bgcolor')) el.removeAttribute('bgcolor');
                    } else if (isInlineHighlight) {
                      if (bgY > 0.65 && bgHsl.s > 0.70) {
                        ensureOriginalsSaved(el);
                        el.style.setProperty('background-color', softenHighlightColor(bg, bgHsl, bgY), 'important');
                        if (el.hasAttribute('bgcolor')) el.removeAttribute('bgcolor');
                      }
                      if (cs.borderRadius === '0px') {
                        ensureOriginalsSaved(el);
                        el.style.borderRadius = '2px';
                      }
                    } else if (bgHsl.l > 0.58) {
                      ensureOriginalsSaved(el);
                      el.style.setProperty('background-color', 'rgba(255, 255, 255, 0.07)', 'important');
                      if (el.hasAttribute('bgcolor')) el.removeAttribute('bgcolor');
                    } else if (bgY > 0.65 && bgHsl.s > 0.70) {
                      ensureOriginalsSaved(el);
                      el.style.setProperty('background-color', softenHighlightColor(bg, bgHsl, bgY), 'important');
                      if (el.hasAttribute('bgcolor')) el.removeAttribute('bgcolor');
                    }
                  } else if (el.hasAttribute('bgcolor')) {
                    ensureOriginalsSaved(el);
                    el.style.setProperty('background-color', 'transparent', 'important');
                    el.removeAttribute('bgcolor');
                  }

                  var effBg = getEffectiveBackground(el, editor, effBgCache);
                  var fg = parseRGBA(cs.color);
                  if (effBg.y > 0.32) {
                    var needsDarkText = !fg || fg.a <= 0.05;
                    if (!needsDarkText) {
                      var fgY = relativeLuminance(fg.r, fg.g, fg.b);
                      needsDarkText = contrastRatio(fgY, effBg.y) < 4.5;
                    }
                    if (needsDarkText) {
                      ensureOriginalsSaved(el);
                      if (el.hasAttribute('color')) el.removeAttribute('color');
                      el.style.setProperty('color', '#111111', 'important');
                    }
                  } else if (fg && fg.a > 0.05) {
                    var maxChan = Math.max(fg.r, fg.g, fg.b);
                    var fgHsl = rgbToHsl(fg.r, fg.g, fg.b);
                    var targetColor = null;
                    if (maxChan < 72 || (fgHsl.l < 0.25 && fgHsl.s < 0.20)) {
                      targetColor = '#ffffff';
                    } else if (fgHsl.l < 0.52 && fgHsl.s < 0.15) {
                      targetColor = '#f2f2f7';
                    } else if (fgHsl.l < 0.50) {
                      var newL = Math.max(0.80, Math.min(0.94, 1.0 - fgHsl.l * 0.55));
                      var newS = fgHsl.s < 0.12 ? fgHsl.s : Math.min(fgHsl.s, 0.75);
                      targetColor = hslCss(fgHsl.h, newS, newL);
                    }
                    if (targetColor) {
                      ensureOriginalsSaved(el);
                      if (el.hasAttribute('color')) el.removeAttribute('color');
                      el.style.setProperty('color', targetColor, 'important');
                    }
                  } else if (el.hasAttribute('color')) {
                    ensureOriginalsSaved(el);
                    el.removeAttribute('color');
                    el.style.setProperty('color', '#ffffff', 'important');
                  }

                  for (var sIdx = 0; sIdx < borderSides.length; sIdx++) {
                    var side = borderSides[sIdx];
                    var bc = parseRGBA(cs[side]);
                    if (bc && bc.a > 0.1) {
                      var bcHsl = rgbToHsl(bc.r, bc.g, bc.b);
                      if (bcHsl.l < 0.35) {
                        ensureOriginalsSaved(el);
                        el.style[side] = '#3f3f46';
                      }
                    }
                  }
                }
              }

              window.mailzRestoreOriginalStyles = function() {
                restoreOriginalStyles(editor);
              };

              window.mailzApplyDarkColors = function() {
                if (!editor) return;
                restoreOriginalStyles(editor);
                adaptDarkColorsOnElements(editor.querySelectorAll('*'));
              };

              window.mailzAdaptNewDarkNodes = function() {
                if (!editor) return;
                adaptDarkColorsOnElements(editor.querySelectorAll('*:not([data-mailz-dm-applied])'));
              };

              window.mailzGetCleanHTML = function() {
                if (!editor) return '';
                var clone = editor.cloneNode(true);
                restoreOriginalStyles(clone);
                var caretSpans = clone.querySelectorAll('[data-mailz-caret-size]');
                for (var c = 0; c < caretSpans.length; c++) {
                  var csEl = caretSpans[c];
                  csEl.removeAttribute('data-mailz-caret-size');
                  var walker = document.createTreeWalker(csEl, NodeFilter.SHOW_TEXT, null);
                  var tn;
                  while ((tn = walker.nextNode())) {
                    if (tn.nodeValue && tn.nodeValue.indexOf('\\u200B') !== -1) {
                      tn.nodeValue = tn.nodeValue.replace(/\\u200B/g, '');
                    }
                  }
                  if (!csEl.textContent && csEl.children.length === 0) {
                    csEl.parentNode.removeChild(csEl);
                  }
                }
                var authoredParagraphs = clone.querySelectorAll('p');
                for (var pIdx = 0; pIdx < authoredParagraphs.length; pIdx++) {
                  var pEl = authoredParagraphs[pIdx];
                  if (pEl.closest && (pEl.closest('[data-mailz-quote]') || pEl.closest('[data-mailz-signature]'))) {
                    continue;
                  }
                  if (!pEl.style.margin && !pEl.style.marginTop && !pEl.style.marginBottom) {
                    pEl.style.margin = '0';
                  }
                }
                var bodyBlocks = clone.querySelectorAll('[id="mailz-body"]');
                for (var bIdx = 0; bIdx < bodyBlocks.length; bIdx++) {
                  var bEl = bodyBlocks[bIdx];
                  if (bEl.closest && (bEl.closest('[data-mailz-quote]') || bEl.closest('[data-mailz-signature]'))) {
                    continue;
                  }
                  if (bIdx > 0) {
                    bEl.removeAttribute('id');
                  }
                  if (!bEl.style.fontSize && document.body && document.body.style.fontSize) {
                    bEl.style.fontSize = document.body.style.fontSize;
                  }
                  if (!bEl.style.fontFamily && document.body && document.body.style.fontFamily) {
                    bEl.style.fontFamily = document.body.style.fontFamily;
                  }
                }
                return clone.innerHTML;
              };

              window.mailzNotifyChange = function() {
                if (window.webkit && window.webkit.messageHandlers.mailzEditorChange) {
                  window.webkit.messageHandlers.mailzEditorChange.postMessage(window.mailzGetCleanHTML());
                }
              };

              var lastValidRange = null;
              var lastReportedStateJson = '';

              function isNodeInsideEditor(node) {
                return !!(node && editor && (node === editor || editor.contains(node)));
              }

              function mailzSaveSelection() {
                var sel = window.getSelection();
                if (!sel || sel.rangeCount === 0) return;
                var range = sel.getRangeAt(0);
                if (isNodeInsideEditor(range.commonAncestorContainer)) {
                  lastValidRange = range.cloneRange();
                }
              }

              window.mailzRestoreSelectionIfNeeded = function() {
                var sel = window.getSelection();
                if (sel && sel.rangeCount > 0) {
                  var cur = sel.getRangeAt(0);
                  if (isNodeInsideEditor(cur.commonAncestorContainer)) {
                    return;
                  }
                }
                if (lastValidRange && isNodeInsideEditor(lastValidRange.commonAncestorContainer)) {
                  if (sel) {
                    sel.removeAllRanges();
                    sel.addRange(lastValidRange.cloneRange());
                  }
                }
              };

              window.mailzSetFontSizePt = function(ptStr) {
                if (!editor) return;
                var sel = window.getSelection();
                if (!sel || sel.rangeCount === 0 || !isNodeInsideEditor(sel.getRangeAt(0).commonAncestorContainer)) {
                  window.mailzRestoreSelectionIfNeeded();
                  sel = window.getSelection();
                }
                if (!sel || sel.rangeCount === 0) return;
                var range = sel.getRangeAt(0);
                var ptValue = ptStr + 'pt';

                if (range.collapsed) {
                  var container = range.startContainer;
                  var el = container.nodeType === Node.TEXT_NODE ? container.parentElement : container;
                  var existingCaret = el && el.closest ? el.closest('[data-mailz-caret-size]') : null;
                  if (existingCaret && isNodeInsideEditor(existingCaret)) {
                    var cleanedText = (existingCaret.textContent || '').replace(/\\u200B/g, '');
                    if (cleanedText.length === 0) {
                      existingCaret.style.fontSize = ptValue;
                      mailzSaveSelection();
                      return;
                    }
                  }
                  var span = document.createElement('span');
                  span.setAttribute('data-mailz-caret-size', '1');
                  span.style.fontSize = ptValue;
                  var zwsp = document.createTextNode('\\u200B');
                  span.appendChild(zwsp);
                  range.insertNode(span);
                  var newRange = document.createRange();
                  newRange.setStart(zwsp, 1);
                  newRange.collapse(true);
                  sel.removeAllRanges();
                  sel.addRange(newRange);
                  lastValidRange = newRange.cloneRange();
                  return;
                }

                var preFonts = editor.querySelectorAll('font[size="7"]');
                for (var p = 0; p < preFonts.length; p++) {
                  preFonts[p].setAttribute('data-mailz-pre7', '1');
                }
                var allBefore = editor.querySelectorAll('*');
                for (var a = 0; a < allBefore.length; a++) {
                  if (allBefore[a].style && (allBefore[a].style.fontSize === '-webkit-xxx-large' || allBefore[a].style.fontSize === 'xxx-large')) {
                    allBefore[a].setAttribute('data-mailz-pre3x', '1');
                  }
                }

                document.execCommand('fontSize', false, '7');

                var created = [];
                var newFonts = editor.querySelectorAll('font[size="7"]:not([data-mailz-pre7])');
                for (var nf = 0; nf < newFonts.length; nf++) {
                  created.push(newFonts[nf]);
                }
                var allAfter = editor.querySelectorAll('*');
                for (var aa = 0; aa < allAfter.length; aa++) {
                  var node = allAfter[aa];
                  if (!node.hasAttribute('data-mailz-pre3x') && node.style && (node.style.fontSize === '-webkit-xxx-large' || node.style.fontSize === 'xxx-large')) {
                    created.push(node);
                  }
                }

                for (var p2 = 0; p2 < preFonts.length; p2++) {
                  preFonts[p2].removeAttribute('data-mailz-pre7');
                }
                for (var a2 = 0; a2 < allBefore.length; a2++) {
                  allBefore[a2].removeAttribute('data-mailz-pre3x');
                }

                var replacementNodes = [];
                for (var ci = 0; ci < created.length; ci++) {
                  var target = created[ci];
                  if (!target.parentNode) continue;
                  var nestedStyled = target.querySelectorAll('[style*="font-size"], font[size]');
                  for (var ns = 0; ns < nestedStyled.length; ns++) {
                    var childEl = nestedStyled[ns];
                    if (childEl.style) childEl.style.fontSize = '';
                    if (childEl.tagName === 'FONT') childEl.removeAttribute('size');
                  }
                  if (target.tagName === 'FONT') {
                    var newSpan = document.createElement('span');
                    newSpan.style.fontSize = ptValue;
                    if (target.hasAttribute('face')) newSpan.style.fontFamily = target.getAttribute('face');
                    if (target.hasAttribute('color')) newSpan.style.color = target.getAttribute('color');
                    while (target.firstChild) {
                      newSpan.appendChild(target.firstChild);
                    }
                    target.parentNode.replaceChild(newSpan, target);
                    replacementNodes.push(newSpan);
                  } else {
                    target.style.fontSize = ptValue;
                    replacementNodes.push(target);
                  }
                }

                if (replacementNodes.length > 0) {
                  var selRange = document.createRange();
                  selRange.setStartBefore(replacementNodes[0]);
                  selRange.setEndAfter(replacementNodes[replacementNodes.length - 1]);
                  sel.removeAllRanges();
                  sel.addRange(selRange);
                  lastValidRange = selRange.cloneRange();
                }
              };

              function parseFontFamily(rawFamily, el) {
                var check = el;
                while (check && check !== editor.parentElement) {
                  var inlineFam = check.style && check.style.fontFamily ? check.style.fontFamily : (check.tagName === 'FONT' ? check.getAttribute('face') || '' : '');
                  if (inlineFam) {
                    var inlineFirst = inlineFam.split(',')[0].trim().replace(/^["']|["']$/g, '');
                    var inlineLower = inlineFirst.toLowerCase();
                    if (!inlineFirst || inlineLower === '-apple-system' || inlineLower === 'blinkmacsystemfont' || inlineLower === 'system-ui' || inlineLower === '.applesystemuifont' || inlineLower === '.sf ns text' || inlineLower === 'sf pro text' || inlineLower === 'sf pro' || inlineLower === 'ui-sans-serif') {
                      return 'System Font';
                    }
                    return inlineFirst;
                  }
                  check = check.parentElement;
                }
                if (!rawFamily) return 'System Font';
                var first = rawFamily.split(',')[0].trim().replace(/^["']|["']$/g, '');
                var lower = first.toLowerCase();
                if (!first || lower === '-apple-system' || lower === 'blinkmacsystemfont' || lower === 'system-ui' || lower === '.applesystemuifont' || lower === '.sf ns text' || lower === 'sf pro text' || lower === 'sf pro' || lower === 'ui-sans-serif') {
                  return 'System Font';
                }
                return first;
              }

              function detectTextStyle(el) {
                var cur = el;
                while (cur && cur !== editor) {
                  var t = (cur.tagName || '').toLowerCase();
                  if (t === 'h1' || t === 'h2' || t === 'h3' || t === 'blockquote' || t === 'pre') {
                    return t;
                  }
                  if (t === 'p') return 'p';
                  cur = cur.parentElement;
                }
                return 'p';
              }

              function normalizeAlignment(textAlign) {
                var a = (textAlign || '').toLowerCase();
                if (a.indexOf('center') !== -1) return 'center';
                if (a.indexOf('right') !== -1 || a === 'end') return 'right';
                if (a.indexOf('justify') !== -1) return 'justify';
                return 'left';
              }

              window.mailzReportSelectionState = function(force) {
                if (!editor || !window.webkit || !window.webkit.messageHandlers.mailzSelectionState) return;
                var sel = window.getSelection();
                var range = null;
                if (sel && sel.rangeCount > 0 && isNodeInsideEditor(sel.getRangeAt(0).commonAncestorContainer)) {
                  range = sel.getRangeAt(0);
                  lastValidRange = range.cloneRange();
                } else if (lastValidRange && isNodeInsideEditor(lastValidRange.commonAncestorContainer)) {
                  range = lastValidRange;
                }

                var targetNode = range ? range.startContainer : editor;
                var el = targetNode && targetNode.nodeType === Node.TEXT_NODE ? targetNode.parentElement : targetNode;
                if (!el || !isNodeInsideEditor(el)) el = editor;

                var cs = window.getComputedStyle(el);
                var fontFamily = parseFontFamily(cs.fontFamily, el);
                var px = parseFloat(cs.fontSize);
                var fontSizePt = isNaN(px) ? 10 : (Math.round(px * 0.75 * 2) / 2);
                var textStyle = detectTextStyle(el);
                var alignment = normalizeAlignment(cs.textAlign);

                var isBold = false;
                var isItalic = false;
                var isUnderline = false;
                var isStrikethrough = false;
                var isUnorderedList = false;
                var isOrderedList = false;
                try {
                  isBold = !!document.queryCommandState('bold');
                  isItalic = !!document.queryCommandState('italic');
                  isUnderline = !!document.queryCommandState('underline');
                  isStrikethrough = !!document.queryCommandState('strikeThrough');
                  isUnorderedList = !!document.queryCommandState('insertUnorderedList');
                  isOrderedList = !!document.queryCommandState('insertOrderedList');
                } catch (e) {}

                var state = {
                  fontFamily: fontFamily,
                  fontSizePt: fontSizePt,
                  textStyle: textStyle,
                  isBold: isBold,
                  isItalic: isItalic,
                  isUnderline: isUnderline,
                  isStrikethrough: isStrikethrough,
                  alignment: alignment,
                  isUnorderedList: isUnorderedList,
                  isOrderedList: isOrderedList
                };
                var serialized = JSON.stringify(state);
                if (!force && serialized === lastReportedStateJson) return;
                lastReportedStateJson = serialized;
                window.webkit.messageHandlers.mailzSelectionState.postMessage(state);
              };

              document.addEventListener('selectionchange', function() {
                var sel = window.getSelection();
                if (sel && sel.rangeCount > 0 && isNodeInsideEditor(sel.getRangeAt(0).commonAncestorContainer)) {
                  mailzSaveSelection();
                  window.mailzReportSelectionState(false);
                }
              });

              editor.addEventListener('mouseup', function() {
                mailzSaveSelection();
                window.mailzReportSelectionState(true);
              });

              editor.addEventListener('focus', function() {
                window.mailzReportSelectionState(true);
              });

              function checkSlashTrigger() {
                var sel = window.getSelection();
                if (!sel || sel.rangeCount === 0) {
                  window.webkit.messageHandlers.mailzSlashTrigger.postMessage(null);
                  return;
                }
                var range = sel.getRangeAt(0);
                var node = range.startContainer;
                if (node && node.nodeType === Node.TEXT_NODE) {
                  var before = node.textContent.slice(0, range.startOffset);
                  var match = before.match(/(?:^|\\s)(\\/[a-zA-Z0-9_-]*)$/);
                  if (match) {
                    window.webkit.messageHandlers.mailzSlashTrigger.postMessage(match[1]);
                    return;
                  }
                }
                window.webkit.messageHandlers.mailzSlashTrigger.postMessage(null);
              }

              editor.addEventListener('paste', function(e) {
                var clipboard = e.clipboardData;
                if (clipboard && clipboard.items) {
                  for (var i = 0; i < clipboard.items.length; i++) {
                    var item = clipboard.items[i];
                    if (item.type && item.type.indexOf('image/') === 0) {
                      var file = item.getAsFile();
                      if (!file) continue;
                      e.preventDefault();
                      var reader = new FileReader();
                      reader.onload = function(evt) {
                        var dataUrl = evt.target.result;
                        if (dataUrl) {
                          document.execCommand('insertHTML', false, '<img src="' + dataUrl + '" style="max-width:100%; height:auto;"/>');
                          window.mailzApplyDarkColors();
                          window.mailzNotifyChange();
                        }
                      };
                      reader.readAsDataURL(file);
                      return;
                    }
                  }
                }
                setTimeout(function() {
                  window.mailzApplyDarkColors();
                  window.mailzNotifyChange();
                }, 20);
              });

              editor.addEventListener('input', function() {
                window.mailzAdaptNewDarkNodes();
                window.mailzNotifyChange();
                checkSlashTrigger();
                window.mailzReportSelectionState(false);
              });
              editor.addEventListener('keyup', function(e) {
                if (e.key === 'Escape') {
                  window.webkit.messageHandlers.mailzSlashTrigger.postMessage(null);
                } else {
                  checkSlashTrigger();
                }
                window.mailzReportSelectionState(false);
              });

              if (window.matchMedia) {
                window.matchMedia('(prefers-color-scheme: dark)').addEventListener('change', function() {
                  window.mailzApplyDarkColors();
                });
              }
              setTimeout(function() { window.mailzApplyDarkColors(); }, 40);
              setTimeout(function() { window.mailzApplyDarkColors(); }, 250);
            })();
          </script>
        </body>
        </html>
        """
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        let controller: RichHTMLEditorController
        @Binding var htmlOutput: String
        var loadedSeedToken: UUID?
        var lastForceOriginalColors: Bool = false
        var lastDefaultFontFamily: String = "Aptos"
        var lastDefaultFontSizePt: Double = 12.0
        var lastDefaultLineHeight: Double = 1.5
        var lastSpellCheckEnabled: Bool = true

        init(controller: RichHTMLEditorController, htmlOutput: Binding<String>) {
            self.controller = controller
            self._htmlOutput = htmlOutput
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            controller.isReady = true
            webView.evaluateJavaScript("if (window.mailzApplyDarkColors) { window.mailzApplyDarkColors(); } document.getElementById('mailz-editor')?.focus(); if (window.mailzReportSelectionState) { window.mailzReportSelectionState(true); }", completionHandler: nil)
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            if message.name == "mailzEditorChange", let html = message.body as? String {
                DispatchQueue.main.async {
                    self.htmlOutput = html
                }
            } else if message.name == "mailzSlashTrigger" {
                let token = message.body as? String
                DispatchQueue.main.async {
                    self.controller.activeSlashQuery = token
                }
            } else if message.name == "mailzSelectionState", let dict = message.body as? [String: Any] {
                let state = EditorSelectionState(
                    fontFamily: (dict["fontFamily"] as? String) ?? "System Font",
                    fontSizePt: (dict["fontSizePt"] as? NSNumber)?.doubleValue ?? 10.0,
                    textStyle: (dict["textStyle"] as? String) ?? "p",
                    isBold: (dict["isBold"] as? Bool) ?? false,
                    isItalic: (dict["isItalic"] as? Bool) ?? false,
                    isUnderline: (dict["isUnderline"] as? Bool) ?? false,
                    isStrikethrough: (dict["isStrikethrough"] as? Bool) ?? false,
                    alignment: (dict["alignment"] as? String) ?? "left",
                    isUnorderedList: (dict["isUnorderedList"] as? Bool) ?? false,
                    isOrderedList: (dict["isOrderedList"] as? Bool) ?? false
                )
                DispatchQueue.main.async {
                    self.controller.selectionState = state
                }
            }
        }
    }
}
