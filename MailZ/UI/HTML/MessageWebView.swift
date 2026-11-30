import AppKit
import Foundation
import SwiftUI
import WebKit

nonisolated struct CIDAttachmentResource: Equatable, Sendable {
    var url: URL
    var mimeType: String
    var filename: String
}

fileprivate final class CIDSchemeHandler: NSObject, WKURLSchemeHandler {
    var attachmentsByCID: [String: CIDAttachmentResource] = [:]

    func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url else {
            urlSchemeTask.didFailWithError(NSError(domain: "MailZ.CID", code: 404))
            return
        }

        let rawCID: String
        if url.host?.lowercased() == "cid" {
            let trimmedPath = url.path.hasPrefix("/") ? String(url.path.dropFirst()) : url.path
            rawCID = trimmedPath
        } else if let user = url.user, let host = url.host {
            rawCID = "\(user)@\(host)"
        } else {
            rawCID = url.host ?? url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        }

        guard let primaryKey = Attachment.normalizeContentId(rawCID)?.lowercased() else {
            urlSchemeTask.didFailWithError(NSError(domain: "MailZ.CID", code: 404))
            return
        }
        let decodedKey = primaryKey.removingPercentEncoding
            .flatMap { Attachment.normalizeContentId($0)?.lowercased() }

        let matchedResource = attachmentsByCID[primaryKey]
            ?? decodedKey.flatMap { attachmentsByCID[$0] }
            ?? attachmentsByCID.values.first(where: { res in
                let lowerName = res.filename.lowercased()
                return lowerName == primaryKey || (decodedKey != nil && lowerName == decodedKey!)
            })

        guard let resource = matchedResource,
              let data = try? Data(contentsOf: resource.url) else {
            urlSchemeTask.didFailWithError(NSError(domain: "MailZ.CID", code: 404))
            return
        }

        let cleanDeclaredMIME = resource.mimeType.trimmingCharacters(in: .whitespacesAndNewlines)
        let mimeType: String
        if !cleanDeclaredMIME.isEmpty && cleanDeclaredMIME.lowercased() != "application/octet-stream" {
            mimeType = cleanDeclaredMIME
        } else {
            mimeType = Self.mimeType(for: resource.url.pathExtension)
        }

        let response = URLResponse(
            url: url,
            mimeType: mimeType,
            expectedContentLength: data.count,
            textEncodingName: mimeType.hasPrefix("text/") ? "utf-8" : nil
        )
        urlSchemeTask.didReceive(response)
        urlSchemeTask.didReceive(data)
        urlSchemeTask.didFinish()
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {}

    private static func mimeType(for ext: String) -> String {
        switch ext.lowercased() {
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "gif": return "image/gif"
        case "webp": return "image/webp"
        case "svg": return "image/svg+xml"
        case "bmp": return "image/bmp"
        case "ico": return "image/x-icon"
        case "tiff", "tif": return "image/tiff"
        case "heic": return "image/heic"
        default: return "application/octet-stream"
        }
    }
}

final class PassThroughWKWebView: WKWebView {
    var scrollTop: CGFloat = 0
    var scrollHeight: CGFloat = 0
    var clientHeight: CGFloat = 0

    override func scrollWheel(with event: NSEvent) {
        let deltaY = event.scrollingDeltaY
        let hasHorizontal = abs(event.scrollingDeltaX) > abs(deltaY) && abs(event.scrollingDeltaX) > 0.5
        if hasHorizontal {
            super.scrollWheel(with: event)
            return
        }

        let maxScroll = max(0, scrollHeight - clientHeight)
        let fitsCompletely = maxScroll <= 2.0

        if fitsCompletely {
            nextResponder?.scrollWheel(with: event)
            return
        }

        // scrollingDeltaY < 0 means scrolling down towards bottom; > 0 means scrolling up towards top
        let atTop = scrollTop <= 1.0
        let atBottom = scrollTop >= (maxScroll - 1.0)

        if (deltaY > 0 && atTop) || (deltaY < 0 && atBottom) {
            nextResponder?.scrollWheel(with: event)
        } else {
            super.scrollWheel(with: event)
        }
    }
}

struct MessageWebView: NSViewRepresentable {
    let htmlBody: String
    let attachmentsByCID: [String: CIDAttachmentResource]
    let allowRemoteImages: Bool
    var forceOriginalColors: Bool = false
    var highlightQuery: String = ""
    @Binding var contentHeight: CGFloat

    func makeCoordinator() -> Coordinator {
        Coordinator(contentHeightBinding: $contentHeight)
    }

    func makeNSView(context: Context) -> PassThroughWKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()

        let cidHandler = CIDSchemeHandler()
        context.coordinator.cidHandler = cidHandler
        config.setURLSchemeHandler(cidHandler, forURLScheme: "mailz-cid")

        let contentController = WKUserContentController()
        contentController.add(context.coordinator, name: "mailzHeight")
        contentController.add(context.coordinator, name: "mailzScrollMetrics")

        let helperScript = """
        (function() {
            var rootResizeObserver = null;

            function getContentRoot() {
                return document.getElementById('mailz-content-root') || document.body;
            }

            function reportHeight() {
                var root = getContentRoot();
                if (root) {
                    var rectH = root.getBoundingClientRect ? root.getBoundingClientRect().height : 0;
                    var h = Math.ceil(Math.max(rectH || 0, root.scrollHeight || 0));
                    window.webkit.messageHandlers.mailzHeight.postMessage(h);
                }
            }

            function reportScrollMetrics() {
                var root = getContentRoot();
                var docEl = document.documentElement;
                var top = window.scrollY || docEl.scrollTop || 0;
                var sh = root ? (root.scrollHeight || 0) : (docEl.scrollHeight || 0);
                var ch = window.innerHeight || docEl.clientHeight || 0;
                window.webkit.messageHandlers.mailzScrollMetrics.postMessage({ top: top, scrollHeight: sh, clientHeight: ch });
            }

            function bindImageListeners() {
                var imgs = document.querySelectorAll('img');
                for (var i = 0; i < imgs.length; i++) {
                    var img = imgs[i];
                    if (img.dataset.mailzBound === '1') continue;
                    img.dataset.mailzBound = '1';
                    img.addEventListener('load', function() {
                        reportHeight();
                        reportScrollMetrics();
                    });
                    img.addEventListener('error', function() {
                        reportHeight();
                        reportScrollMetrics();
                    });
                }
            }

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

            window.mailzApplyDarkColors = function() {
                var root = getContentRoot();
                restoreOriginalStyles(root);
                if (document.documentElement.getAttribute('data-force-original') === '1') return;
                var dark = window.matchMedia && window.matchMedia('(prefers-color-scheme: dark)').matches;
                if (!dark || !root) return;

                var effBgCache = new WeakMap();
                var all = root.querySelectorAll('*');
                var borderSides = ['borderTopColor', 'borderRightColor', 'borderBottomColor', 'borderLeftColor'];

                for (var i = 0; i < all.length; i++) {
                    var el = all[i];
                    if (el.id === 'mailz-content-root') continue;
                    var tag = el.tagName ? el.tagName.toLowerCase() : '';
                    if (tag === 'img' || tag === 'svg' || tag === 'video' || tag === 'canvas' || tag === 'picture' || tag === 'style' || (tag === 'mark' && el.classList && el.classList.contains('mailz-search-hit'))) {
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

                    var effBg = getEffectiveBackground(el, root, effBgCache);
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
            };

            function escapeRegex(str) {
                return str.replace(/[.*+?^${}()|[\\]\\\\]/g, '\\\\$&');
            }

            function expandPolishDiacritics(str) {
                var map = {
                    'a': '[aą]', 'ą': '[aą]',
                    'c': '[cć]', 'ć': '[cć]',
                    'e': '[eę]', 'ę': '[eę]',
                    'l': '[lł]', 'ł': '[lł]',
                    'n': '[nń]', 'ń': '[nń]',
                    'o': '[oó]', 'ó': '[oó]',
                    's': '[sś]', 'ś': '[sś]',
                    'z': '[zźż]', 'ź': '[zźż]', 'ż': '[zźż]'
                };
                var out = '';
                for (var i = 0; i < str.length; i++) {
                    var ch = str.charAt(i);
                    var lower = ch.toLowerCase();
                    if (map[lower]) {
                        out += map[lower];
                    } else {
                        out += escapeRegex(ch);
                    }
                }
                return out;
            }

            window.mailzHighlightSearch = function(tokens) {
                var root = getContentRoot();
                if (!root) return;

                var existing = root.querySelectorAll('mark.mailz-search-hit');
                for (var i = 0; i < existing.length; i++) {
                    var mark = existing[i];
                    var parent = mark.parentNode;
                    if (parent) {
                        parent.replaceChild(document.createTextNode(mark.textContent || ''), mark);
                        parent.normalize();
                    }
                }

                if (!tokens || !tokens.length) return;
                var parts = [];
                for (var j = 0; j < tokens.length; j++) {
                    if (tokens[j] && tokens[j].length > 0) {
                        parts.push(expandPolishDiacritics(tokens[j]));
                    }
                }
                if (!parts.length) return;

                var regex = new RegExp('(' + parts.join('|') + ')', 'gi');
                var walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT, null);
                var textNodes = [];
                var currentNode;
                while ((currentNode = walker.nextNode())) {
                    var p = currentNode.parentNode;
                    if (!p) continue;
                    var pTag = p.nodeName ? p.nodeName.toUpperCase() : '';
                    if (pTag === 'SCRIPT' || pTag === 'STYLE' || pTag === 'NOSCRIPT' || pTag === 'TEXTAREA' || pTag === 'MARK') {
                        continue;
                    }
                    if (currentNode.nodeValue && regex.test(currentNode.nodeValue)) {
                        textNodes.push(currentNode);
                    }
                    regex.lastIndex = 0;
                }

                for (var k = 0; k < textNodes.length; k++) {
                    var tNode = textNodes[k];
                    var val = tNode.nodeValue;
                    if (!val) continue;
                    regex.lastIndex = 0;
                    var frag = document.createDocumentFragment();
                    var lastIdx = 0;
                    var m;
                    while ((m = regex.exec(val)) !== null) {
                        if (m[0].length === 0) {
                            regex.lastIndex++;
                            continue;
                        }
                        if (m.index > lastIdx) {
                            frag.appendChild(document.createTextNode(val.slice(lastIdx, m.index)));
                        }
                        var markEl = document.createElement('mark');
                        markEl.className = 'mailz-search-hit';
                        markEl.textContent = m[0];
                        frag.appendChild(markEl);
                        lastIdx = m.index + m[0].length;
                    }
                    if (lastIdx < val.length) {
                        frag.appendChild(document.createTextNode(val.slice(lastIdx)));
                    }
                    if (tNode.parentNode) {
                        tNode.parentNode.replaceChild(frag, tNode);
                    }
                }
            };

            window.mailzMeasureNow = function() {
                window.mailzApplyDarkColors();
                bindImageListeners();
                reportHeight();
                reportScrollMetrics();
            };

            window.addEventListener('load', function() {
                window.mailzMeasureNow();
            });
            window.addEventListener('scroll', reportScrollMetrics, { passive: true });
            if (window.matchMedia) {
                window.matchMedia('(prefers-color-scheme: dark)').addEventListener('change', function() {
                    window.mailzApplyDarkColors();
                });
            }
            if (window.ResizeObserver) {
                var target = getContentRoot();
                if (target) {
                    rootResizeObserver = new ResizeObserver(function() {
                        reportHeight();
                        reportScrollMetrics();
                    });
                    rootResizeObserver.observe(target);
                }
            }
            bindImageListeners();
            setTimeout(function() { window.mailzMeasureNow(); }, 40);
            setTimeout(function() { reportHeight(); reportScrollMetrics(); }, 250);
        })();
        """
        let userScript = WKUserScript(source: helperScript, injectionTime: .atDocumentEnd, forMainFrameOnly: true)
        contentController.addUserScript(userScript)
        config.userContentController = contentController

        let webView = PassThroughWKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.setValue(false, forKey: "drawsBackground")
        context.coordinator.webView = webView
        return webView
    }

    func updateNSView(_ webView: PassThroughWKWebView, context: Context) {
        context.coordinator.contentHeightBinding = $contentHeight
        context.coordinator.cidHandler?.attachmentsByCID = attachmentsByCID

        let unchanged = context.coordinator.lastHTMLBody == htmlBody
            && context.coordinator.lastAllowRemote == allowRemoteImages
            && context.coordinator.lastForceOriginal == forceOriginalColors
            && context.coordinator.lastAttachmentsByCID == attachmentsByCID
        let tokensJSON = Self.encodeHighlightTokensJSON(for: highlightQuery)

        if unchanged {
            if context.coordinator.lastHighlightQuery != highlightQuery {
                context.coordinator.lastHighlightQuery = highlightQuery
                context.coordinator.pendingHighlightTokensJSON = tokensJSON
                webView.evaluateJavaScript(
                    "if (window.mailzHighlightSearch) { window.mailzHighlightSearch(\(tokensJSON)); }",
                    completionHandler: nil
                )
            }
            return
        }

        context.coordinator.lastHTMLBody = htmlBody
        context.coordinator.lastAllowRemote = allowRemoteImages
        context.coordinator.lastForceOriginal = forceOriginalColors
        context.coordinator.lastAttachmentsByCID = attachmentsByCID
        context.coordinator.lastHighlightQuery = highlightQuery
        context.coordinator.pendingHighlightTokensJSON = tokensJSON
        context.coordinator.loadGeneration += 1
        let gen = context.coordinator.loadGeneration

        let sanitized = Self.sanitizeAndRewriteCID(htmlBody)
        let wrapped = Self.wrapHTMLDocument(bodyHTML: sanitized, forceOriginalColors: forceOriginalColors)

        let controller = webView.configuration.userContentController
        controller.removeAllContentRuleLists()

        if allowRemoteImages {
            webView.loadHTMLString(wrapped, baseURL: nil)
        } else {
            let blockRules = """
            [
              {
                "trigger": { "url-filter": "^https?://.*" },
                "action": { "type": "block" }
              }
            ]
            """
            WKContentRuleListStore.default().compileContentRuleList(
                forIdentifier: "MailZRemoteBlock",
                encodedContentRuleList: blockRules
            ) { ruleList, _ in
                Task { @MainActor in
                    guard context.coordinator.loadGeneration == gen else { return }
                    if let ruleList {
                        controller.add(ruleList)
                    }
                    webView.loadHTMLString(wrapped, baseURL: nil)
                }
            }
        }
    }

    private static func encodeHighlightTokensJSON(for query: String) -> String {
        let tokens = SearchHighlighter.tokens(from: query)
        if let data = try? JSONEncoder().encode(tokens),
           let json = String(data: data, encoding: .utf8) {
            return json
        }
        return "[]"
    }

    static func containsRemoteImageReferences(in html: String) -> Bool {
        let pattern = "(?i)(?:src|poster|background)\\s*=\\s*[\"']?https?://|url\\([\"']?https?://"
        return html.range(of: pattern, options: .regularExpression) != nil
    }

    private static let cidAllowedCharacterSet = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))

    private static func sanitizeAndRewriteCID(_ html: String) -> String {
        var result = html
            .replacingOccurrences(of: "(?is)<script[^>]*>.*?</script>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "(?i)\\son[a-z]+\\s*=\\s*\"[^\"]*\"", with: "", options: .regularExpression)
            .replacingOccurrences(of: "(?i)\\son[a-z]+\\s*=\\s*'[^']*'", with: "", options: .regularExpression)

        // 1. Quoted src="cid:..." / background="cid:..."
        result = rewriteCIDMatches(
            in: result,
            pattern: "(?i)(src|background)\\s*=\\s*([\"'])cid:([^\"']+)\\2"
        ) { nsStr, match in
            let attr = nsStr.substring(with: match.range(at: 1))
            let quote = nsStr.substring(with: match.range(at: 2))
            let rawCID = nsStr.substring(with: match.range(at: 3))
            let encoded = encodeCIDPathComponent(rawCID)
            return "\(attr)=\(quote)mailz-cid://cid/\(encoded)\(quote)"
        }

        // 2. Unquoted src=cid:... / background=cid:...
        result = rewriteCIDMatches(
            in: result,
            pattern: "(?i)(src|background)\\s*=\\s*cid:([^\\s>\"']+)"
        ) { nsStr, match in
            let attr = nsStr.substring(with: match.range(at: 1))
            let rawCID = nsStr.substring(with: match.range(at: 2))
            let encoded = encodeCIDPathComponent(rawCID)
            return "\(attr)=\"mailz-cid://cid/\(encoded)\""
        }

        // 3. CSS url(cid:...) / url("cid:...") / url('cid:...')
        result = rewriteCIDMatches(
            in: result,
            pattern: "(?i)url\\(\\s*([\"']?)cid:([^\"')]+)\\1\\s*\\)"
        ) { nsStr, match in
            let quote = nsStr.substring(with: match.range(at: 1))
            let rawCID = nsStr.substring(with: match.range(at: 2))
            let encoded = encodeCIDPathComponent(rawCID)
            return "url(\(quote)mailz-cid://cid/\(encoded)\(quote))"
        }

        return result
    }

    private static func encodeCIDPathComponent(_ rawCID: String) -> String {
        let cleaned = Attachment.normalizeContentId(rawCID) ?? rawCID.trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.addingPercentEncoding(withAllowedCharacters: cidAllowedCharacterSet) ?? cleaned
    }

    private static func rewriteCIDMatches(
        in input: String,
        pattern: String,
        replacementBuilder: (NSString, NSTextCheckingResult) -> String
    ) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else {
            return input
        }
        let nsStr = input as NSString
        let matches = regex.matches(in: input, range: NSRange(location: 0, length: nsStr.length))
        guard !matches.isEmpty else { return input }

        var output = input
        for match in matches.reversed() {
            guard let range = Range(match.range, in: output) else { continue }
            let replacement = replacementBuilder(nsStr, match)
            output.replaceSubrange(range, with: replacement)
        }
        return output
    }

    private static func stripOuterDocumentTags(_ html: String) -> String {
        html
            .replacingOccurrences(of: "(?is)<!DOCTYPE[^>]*>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "(?is)</?html\\b[^>]*>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "(?is)</?head\\b[^>]*>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "(?is)<meta\\b[^>]*>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "(?is)<title\\b[^>]*>.*?</title>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "(?is)</?body\\b[^>]*>", with: "", options: .regularExpression)
    }

    private static func wrapHTMLDocument(bodyHTML: String, forceOriginalColors: Bool) -> String {
        let cleanedBody = stripOuterDocumentTags(bodyHTML)
        let originalAttr = forceOriginalColors ? "data-force-original=\"1\"" : ""
        let originalStyle = forceOriginalColors ? """
          html, body {
            background: #ffffff !important;
            color: #1d1d1f !important;
            padding: 10px 12px !important;
            border-radius: 6px;
          }
          a { color: #0969da !important; }
        """ : """
          :root {
            color-scheme: light dark;
          }
          html, body {
            color: #1d1d1f;
            background: transparent;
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
        """

        return """
        <!DOCTYPE html>
        <html \(originalAttr)>
        <head>
        <meta charset="utf-8"/>
        <meta name="color-scheme" content="\(forceOriginalColors ? "light" : "light dark")"/>
        <style>
          html, body {
            margin: 0;
            padding: 0;
            height: auto !important;
            min-height: 0 !important;
            font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", Helvetica, Arial, sans-serif;
            font-size: 13.5px;
            line-height: 1.5;
            word-wrap: break-word;
            overflow-wrap: anywhere;
          }
          #mailz-content-root {
            display: flow-root;
            width: 100%;
            box-sizing: border-box;
          }
          \(originalStyle)
          img {
            max-width: 100%;
            height: auto;
          }
          blockquote {
            margin: 8px 0;
            padding: 0 12px;
            border-left: 3px solid #d0d7de;
          }
          pre, code {
            font-family: ui-monospace, SFMono-Regular, Menlo, monospace;
            font-size: 12px;
          }
          table {
            max-width: 100%;
            border-collapse: collapse;
          }
          mark.mailz-search-hit {
            background-color: #fde047 !important;
            color: #111111 !important;
            border-radius: 2px;
            padding: 0 1px;
          }
        </style>
        </head>
        <body>
          <div id="mailz-content-root">\(cleanedBody)</div>
          <style>
            html, body { height: auto !important; min-height: 0 !important; margin: 0 !important; }
            #mailz-content-root { display: flow-root; width: 100%; }
          </style>
        </body>
        </html>
        """
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        var contentHeightBinding: Binding<CGFloat>
        fileprivate var cidHandler: CIDSchemeHandler?
        weak var webView: PassThroughWKWebView?
        var lastHTMLBody: String?
        var lastAllowRemote: Bool?
        var lastForceOriginal: Bool?
        var lastAttachmentsByCID: [String: CIDAttachmentResource]?
        var lastHighlightQuery: String?
        var pendingHighlightTokensJSON: String = "[]"
        var loadGeneration: Int = 0

        init(contentHeightBinding: Binding<CGFloat>) {
            self.contentHeightBinding = contentHeightBinding
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            if message.name == "mailzHeight", let num = message.body as? NSNumber {
                let measured = max(36, CGFloat(num.doubleValue) + 8)
                let current = contentHeightBinding.wrappedValue
                if abs(measured - current) > 1 {
                    DispatchQueue.main.async {
                        self.contentHeightBinding.wrappedValue = measured
                    }
                }
            } else if message.name == "mailzScrollMetrics", let dict = message.body as? [String: Any] {
                let top = (dict["top"] as? NSNumber)?.doubleValue ?? 0
                let sh = (dict["scrollHeight"] as? NSNumber)?.doubleValue ?? 0
                let ch = (dict["clientHeight"] as? NSNumber)?.doubleValue ?? 0
                DispatchQueue.main.async {
                    self.webView?.scrollTop = CGFloat(top)
                    self.webView?.scrollHeight = CGFloat(sh)
                    self.webView?.clientHeight = CGFloat(ch)
                }
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            let tokensJSON = pendingHighlightTokensJSON
            webView.evaluateJavaScript(
                "if (window.mailzMeasureNow) { window.mailzMeasureNow(); } if (window.mailzHighlightSearch) { window.mailzHighlightSearch(\(tokensJSON)); }",
                completionHandler: nil
            )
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
    }
}
