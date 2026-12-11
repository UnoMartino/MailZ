import AppKit
import Foundation
import SwiftUI
import WebKit

struct HTMLPreviewWebView: NSViewRepresentable {
    let htmlBody: String
    var forceOriginalColors: Bool = false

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
        context.coordinator.pendingForceOriginal = forceOriginalColors
        context.coordinator.lastAppliedForceOriginal = forceOriginalColors
        webView.loadHTMLString(Self.shellHTML(), baseURL: nil)
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        let sanitized = Self.sanitize(htmlBody)
        let htmlChanged = context.coordinator.lastAppliedHTML != sanitized
        let forceOriginalChanged = context.coordinator.lastAppliedForceOriginal != forceOriginalColors
        guard htmlChanged || forceOriginalChanged else { return }

        context.coordinator.lastAppliedHTML = sanitized
        context.coordinator.pendingHTML = sanitized
        context.coordinator.lastAppliedForceOriginal = forceOriginalColors
        context.coordinator.pendingForceOriginal = forceOriginalColors

        if context.coordinator.isShellLoaded {
            context.coordinator.applyPendingState(in: webView, htmlChanged: htmlChanged)
        }
    }

    private static func sanitize(_ html: String) -> String {
        let strippedScripts = html
            .replacingOccurrences(of: "(?is)<script[^>]*>.*?</script>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "(?i)\\son[a-z]+\\s*=\\s*\"[^\"]*\"", with: "", options: .regularExpression)
            .replacingOccurrences(of: "(?i)\\son[a-z]+\\s*=\\s*'[^']*'", with: "", options: .regularExpression)
        return MessageHTMLRenderer.stripOuterDocumentTags(strippedScripts)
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
            font-size: 12pt;
            line-height: 1.5;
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
            html:not([data-force-original="1"]),
            html:not([data-force-original="1"]) body {
              color: #e5e5e7;
            }
            html:not([data-force-original="1"]) a {
              color: #58a6ff;
            }
            html:not([data-force-original="1"]) blockquote {
              border-left-color: #484f58 !important;
              color: #9ba3b4 !important;
            }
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
          table {
            max-width: 100%;
            border-collapse: collapse;
          }
        </style>
        </head>
        <body>
        <div id="preview-root"></div>
        <script>
        (function() {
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

            function softenHighlightColor(bg, bgHsl) {
                var hueDeg = bgHsl.h * 360;
                if (hueDeg >= 48 && hueDeg <= 68 && bg.a >= 0.95) {
                    return { css: '#f5df4d', rgba: { r: 245, g: 223, b: 77, a: 1.0 } };
                }
                var nr = Math.round(bg.r * 0.84 + 30 * 0.16);
                var ng = Math.round(bg.g * 0.84 + 30 * 0.16);
                var nb = Math.round(bg.b * 0.84 + 30 * 0.16);
                var css = (bg.a < 0.99)
                    ? ('rgba(' + nr + ', ' + ng + ', ' + nb + ', ' + bg.a + ')')
                    : ('rgb(' + nr + ', ' + ng + ', ' + nb + ')');
                return { css: css, rgba: { r: nr, g: ng, b: nb, a: bg.a } };
            }

            function blendBg(fgBg, parentBg) {
                var a = fgBg.a !== undefined ? fgBg.a : 1.0;
                if (a >= 0.95) {
                    return { r: fgBg.r, g: fgBg.g, b: fgBg.b, y: relativeLuminance(fgBg.r, fgBg.g, fgBg.b) };
                }
                if (a <= 0.01) {
                    return parentBg;
                }
                var cr = fgBg.r * a + parentBg.r * (1 - a);
                var cg = fgBg.g * a + parentBg.g * (1 - a);
                var cb = fgBg.b * a + parentBg.b * (1 - a);
                return { r: cr, g: cg, b: cb, y: relativeLuminance(cr, cg, cb) };
            }

            window.mailzApplyDarkColors = function() {
                var root = document.getElementById('preview-root');
                if (!root) return;
                restoreOriginalStyles(root);
                if (document.documentElement.getAttribute('data-force-original') === '1') return;
                var dark = window.matchMedia && window.matchMedia('(prefers-color-scheme: dark)').matches;
                if (!dark) return;

                var darkBase = { r: 30, g: 30, b: 30, y: 0.013 };
                var effBgCache = new WeakMap();
                effBgCache.set(root, darkBase);
                effBgCache.set(document.body, darkBase);
                effBgCache.set(document.documentElement, darkBase);

                var all = root.querySelectorAll('*');
                var borderSides = ['borderTopColor', 'borderRightColor', 'borderBottomColor', 'borderLeftColor'];
                var ops = [];

                for (var i = 0; i < all.length; i++) {
                    var el = all[i];
                    var tag = el.tagName ? el.tagName.toLowerCase() : '';
                    if (tag === 'img' || tag === 'svg' || tag === 'video' || tag === 'canvas' || tag === 'picture' || tag === 'style' || tag === 'script' || tag === 'br' || tag === 'wbr' || tag === 'meta' || tag === 'link' || tag === 'source') {
                        continue;
                    }

                    var cs = window.getComputedStyle(el);
                    var bg = parseRGBA(cs.backgroundColor);
                    var parent = el.parentElement;
                    var parentEffBg = (parent && effBgCache.has(parent)) ? effBgCache.get(parent) : darkBase;
                    var plannedOwnBg = bg;
                    var op = null;

                    function queueOp() {
                        if (!op) {
                            op = {
                                el: el,
                                bgCss: null,
                                removeBgAttr: false,
                                borderRadius: null,
                                colorCss: null,
                                removeColorAttr: false,
                                borders: null
                            };
                            ops.push(op);
                        }
                        return op;
                    }

                    if (bg && bg.a > 0.05) {
                        var bgHsl = rgbToHsl(bg.r, bg.g, bg.b);
                        var bgY = relativeLuminance(bg.r, bg.g, bg.b);
                        var isInlineTag = (tag === 'span' || tag === 'mark' || tag === 'font' || tag === 'b' || tag === 'strong' || tag === 'i' || tag === 'em' || tag === 'u' || tag === 's' || tag === 'sub' || tag === 'sup' || tag === 'code' || tag === 'a');
                        var isInlineHighlight = (cs.display === 'inline' || cs.display === 'inline-block' || isInlineTag) && bgHsl.s >= 0.25;

                        if (bgHsl.l > 0.72 && bgHsl.s < 0.25) {
                            var o1 = queueOp();
                            o1.bgCss = 'transparent';
                            if (el.hasAttribute('bgcolor')) o1.removeBgAttr = true;
                            plannedOwnBg = { r: 0, g: 0, b: 0, a: 0 };
                        } else if (isInlineHighlight) {
                            if (bgY > 0.65 && bgHsl.s > 0.70) {
                                var softened = softenHighlightColor(bg, bgHsl);
                                var o2 = queueOp();
                                o2.bgCss = softened.css;
                                if (el.hasAttribute('bgcolor')) o2.removeBgAttr = true;
                                plannedOwnBg = softened.rgba;
                            }
                            if (cs.borderRadius === '0px') {
                                queueOp().borderRadius = '2px';
                            }
                        } else if (bgHsl.l > 0.58) {
                            var o3 = queueOp();
                            o3.bgCss = 'rgba(255, 255, 255, 0.07)';
                            if (el.hasAttribute('bgcolor')) o3.removeBgAttr = true;
                            plannedOwnBg = { r: 255, g: 255, b: 255, a: 0.07 };
                        } else if (bgY > 0.65 && bgHsl.s > 0.70) {
                            var softened2 = softenHighlightColor(bg, bgHsl);
                            var o4 = queueOp();
                            o4.bgCss = softened2.css;
                            if (el.hasAttribute('bgcolor')) o4.removeBgAttr = true;
                            plannedOwnBg = softened2.rgba;
                        }
                    } else if (el.hasAttribute('bgcolor')) {
                        var o5 = queueOp();
                        o5.bgCss = 'transparent';
                        o5.removeBgAttr = true;
                        plannedOwnBg = { r: 0, g: 0, b: 0, a: 0 };
                    }

                    var effBg = (plannedOwnBg && plannedOwnBg.a > 0.01) ? blendBg(plannedOwnBg, parentEffBg) : parentEffBg;
                    effBgCache.set(el, effBg);

                    var fg = parseRGBA(cs.color);
                    if (effBg.y > 0.32) {
                        var needsDarkText = !fg || fg.a <= 0.05;
                        if (!needsDarkText) {
                            var fgY = relativeLuminance(fg.r, fg.g, fg.b);
                            needsDarkText = contrastRatio(fgY, effBg.y) < 4.5;
                        }
                        if (needsDarkText) {
                            var oc1 = queueOp();
                            if (el.hasAttribute('color')) oc1.removeColorAttr = true;
                            oc1.colorCss = '#111111';
                        }
                    } else if (fg && fg.a > 0.05) {
                        var maxChan = Math.max(fg.r, fg.g, fg.b);
                        var fgHsl = rgbToHsl(fg.r, fg.g, fg.b);
                        var targetColor = null;
                        if ((maxChan < 72 && fgHsl.s < 0.20) || (fgHsl.l < 0.25 && fgHsl.s < 0.20)) {
                            targetColor = '#ffffff';
                        } else if (fgHsl.l < 0.52 && fgHsl.s < 0.15) {
                            targetColor = '#f2f2f7';
                        } else if (fgHsl.l < 0.58 && fgHsl.s >= 0.15) {
                            var newL = Math.max(0.62, Math.min(0.80, 0.90 - fgHsl.l * 0.45));
                            var newS = Math.min(Math.max(fgHsl.s, 0.50), 0.85);
                            targetColor = hslCss(fgHsl.h, newS, newL);
                        }
                        if (targetColor) {
                            var oc2 = queueOp();
                            if (el.hasAttribute('color')) oc2.removeColorAttr = true;
                            oc2.colorCss = targetColor;
                        }
                    } else if (el.hasAttribute('color')) {
                        var oc3 = queueOp();
                        oc3.removeColorAttr = true;
                        oc3.colorCss = '#ffffff';
                    }

                    for (var sIdx = 0; sIdx < borderSides.length; sIdx++) {
                        var side = borderSides[sIdx];
                        var bc = parseRGBA(cs[side]);
                        if (bc && bc.a > 0.1) {
                            var bcHsl = rgbToHsl(bc.r, bc.g, bc.b);
                            if (bcHsl.l < 0.35) {
                                var ob = queueOp();
                                if (!ob.borders) ob.borders = [];
                                ob.borders.push(side);
                            }
                        }
                    }
                }

                for (var j = 0; j < ops.length; j++) {
                    var item = ops[j];
                    var targetEl = item.el;
                    ensureOriginalsSaved(targetEl);
                    if (item.bgCss !== null) {
                        targetEl.style.setProperty('background-color', item.bgCss, 'important');
                    }
                    if (item.removeBgAttr) {
                        targetEl.removeAttribute('bgcolor');
                    }
                    if (item.borderRadius !== null) {
                        targetEl.style.borderRadius = item.borderRadius;
                    }
                    if (item.removeColorAttr) {
                        targetEl.removeAttribute('color');
                    }
                    if (item.colorCss !== null) {
                        targetEl.style.setProperty('color', item.colorCss, 'important');
                    }
                    if (item.borders) {
                        for (var bIdx = 0; bIdx < item.borders.length; bIdx++) {
                            targetEl.style[item.borders[bIdx]] = '#3f3f46';
                        }
                    }
                }
            };

            window.mailzApplyPreview = function(html, forceOriginal) {
                var r = document.getElementById('preview-root');
                if (!r) return;
                if (html !== null && html !== undefined) {
                    r.innerHTML = html;
                }
                if (forceOriginal) {
                    document.documentElement.setAttribute('data-force-original', '1');
                } else {
                    document.documentElement.setAttribute('data-force-original', '0');
                }
                window.mailzApplyDarkColors();
            };

            if (window.matchMedia) {
                var mq = window.matchMedia('(prefers-color-scheme: dark)');
                if (mq && mq.addEventListener) {
                    mq.addEventListener('change', function() {
                        window.mailzApplyDarkColors();
                    });
                }
            }
        })();
        </script>
        </body>
        </html>
        """
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        weak var webView: WKWebView?
        var isShellLoaded: Bool = false
        var pendingHTML: String = ""
        var lastAppliedHTML: String = ""
        var pendingForceOriginal: Bool = false
        var lastAppliedForceOriginal: Bool = false

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            isShellLoaded = true
            applyPendingState(in: webView, htmlChanged: true)
        }

        func applyPendingState(in webView: WKWebView, htmlChanged: Bool) {
            let htmlArg = htmlChanged ? Self.jsStringLiteral(pendingHTML) : "null"
            let forceOriginalFlag = pendingForceOriginal ? "true" : "false"
            let js = "if (window.mailzApplyPreview) { window.mailzApplyPreview(\(htmlArg), \(forceOriginalFlag)); }"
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
