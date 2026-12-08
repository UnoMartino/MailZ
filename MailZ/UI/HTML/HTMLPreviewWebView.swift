import AppKit
import Foundation
import SwiftUI
import WebKit

struct HTMLPreviewWebView: NSViewRepresentable {
    let htmlBody: String

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.setValue(false, forKey: "drawsBackground")
        webView.wantsLayer = true
        webView.layer?.masksToBounds = true
        context.coordinator.webView = webView

        let initialSanitized = Self.sanitize(htmlBody)
        context.coordinator.pendingHTML = initialSanitized
        context.coordinator.lastAppliedHTML = initialSanitized
        webView.loadHTMLString(Self.shellHTML(), baseURL: nil)
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        let sanitized = Self.sanitize(htmlBody)
        guard context.coordinator.lastAppliedHTML != sanitized else { return }
        context.coordinator.lastAppliedHTML = sanitized
        context.coordinator.pendingHTML = sanitized

        if context.coordinator.isShellLoaded {
            context.coordinator.applyPendingHTML(in: webView)
        }
    }

    private static func sanitize(_ html: String) -> String {
        html
            .replacingOccurrences(of: "(?is)<script[^>]*>.*?</script>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "(?i)\\son[a-z]+\\s*=\\s*\"[^\"]*\"", with: "", options: .regularExpression)
            .replacingOccurrences(of: "(?i)\\son[a-z]+\\s*=\\s*'[^']*'", with: "", options: .regularExpression)
    }

    private static func shellHTML() -> String {
        """
        <!DOCTYPE html>
        <html>
        <head>
        <meta charset="utf-8"/>
        <meta name="color-scheme" content="light dark"/>
        <style>
          :root {
            color-scheme: light dark;
          }
          html, body {
            margin: 0;
            padding: 0;
            font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", Helvetica, Arial, sans-serif;
            font-size: 13px;
            line-height: 1.48;
            color: #1d1d1f;
            background: transparent;
            word-wrap: break-word;
            overflow-wrap: anywhere;
          }
          #preview-root {
            padding: 10px 12px;
          }
          p {
            margin: 0;
          }
          @media (prefers-color-scheme: dark) {
            html, body {
              color: #e5e5e7;
            }
            a {
              color: #58a6ff;
            }
            blockquote {
              border-left-color: #484f58 !important;
              color: #9ba3b4 !important;
            }
          }
          img {
            max-width: 100%;
            height: auto;
          }
          blockquote {
            margin: 8px 0;
            padding: 0 12px;
            border-left: 3px solid #d0d7de;
            color: #57606a;
          }
        </style>
        </head>
        <body><div id="preview-root"></div></body>
        </html>
        """
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        weak var webView: WKWebView?
        var isShellLoaded: Bool = false
        var pendingHTML: String = ""
        var lastAppliedHTML: String = ""

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            isShellLoaded = true
            applyPendingHTML(in: webView)
        }

        func applyPendingHTML(in webView: WKWebView) {
            let literal = Self.jsStringLiteral(pendingHTML)
            let js = """
            (function() {
                var r = document.getElementById('preview-root');
                if (!r) return;
                r.innerHTML = \(literal);
                var dark = window.matchMedia && window.matchMedia('(prefers-color-scheme: dark)').matches;
                if (!dark) return;
                var all = r.querySelectorAll('*');
                for (var i = 0; i < all.length; i++) {
                    var el = all[i];
                    var tag = el.tagName ? el.tagName.toLowerCase() : '';
                    if (tag === 'img' || tag === 'svg') continue;
                    var cs = window.getComputedStyle(el);
                    var mBg = cs.backgroundColor.match(/rgba?\\((\\d+),\\s*(\\d+),\\s*(\\d+)(?:,\\s*([\\d.]+))?\\)/i);
                    if (mBg) {
                        var a = mBg[4] !== undefined ? parseFloat(mBg[4]) : 1.0;
                        var lum = (parseInt(mBg[1],10)*299 + parseInt(mBg[2],10)*587 + parseInt(mBg[3],10)*114)/255000;
                        if (a > 0.05 && lum > 0.72) { el.style.setProperty('background-color', 'transparent', 'important'); }
                    }
                    var mFg = cs.color.match(/rgba?\\((\\d+),\\s*(\\d+),\\s*(\\d+)/i);
                    if (mFg) {
                        var fl = (parseInt(mFg[1],10)*299 + parseInt(mFg[2],10)*587 + parseInt(mFg[3],10)*114)/255000;
                        if (fl < 0.48) { el.style.setProperty('color', '#e5e5e7', 'important'); }
                    }
                }
            })();
            """
            webView.evaluateJavaScript(js, completionHandler: nil)
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            if navigationAction.navigationType == .linkActivated, let url = navigationAction.request.url {
                let scheme = url.scheme?.lowercased() ?? ""
                if scheme == "http" || scheme == "https" || scheme == "mailto" {
                    NSWorkspace.shared.open(url)
                    decisionHandler(.cancel)
                    return
                }
            }
            decisionHandler(.allow)
        }

        private static func jsStringLiteral(_ string: String) -> String {
            if let data = try? JSONEncoder().encode(string),
               let json = String(data: data, encoding: .utf8) {
                return json
            }
            return "\"\""
        }
    }
}
