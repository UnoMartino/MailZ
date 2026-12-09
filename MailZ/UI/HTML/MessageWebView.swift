import AppKit
import Foundation
import SwiftUI
import WebKit

nonisolated struct CIDAttachmentResource: Equatable, Sendable {
    var url: URL
    var mimeType: String
    var filename: String
}

private nonisolated final class CIDDataCache: @unchecked Sendable {
    static let shared = CIDDataCache()

    private let cache: NSCache<NSString, NSData> = {
        let c = NSCache<NSString, NSData>()
        c.totalCostLimit = 48 * 1024 * 1024
        c.countLimit = 300
        return c
    }()

    func data(for fileURL: URL) -> Data? {
        let key = fileURL.path as NSString
        if let cached = cache.object(forKey: key) {
            return cached as Data
        }
        guard let loaded = try? Data(contentsOf: fileURL) else {
            return nil
        }
        cache.setObject(loaded as NSData, forKey: key, cost: loaded.count)
        return loaded
    }

    func clear() {
        cache.removeAllObjects()
    }
}

final class CIDSchemeHandler: NSObject, WKURLSchemeHandler {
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
              let data = CIDDataCache.shared.data(for: resource.url) else {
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

private final class WeakScriptMessageProxy: NSObject, WKScriptMessageHandler {
    weak var target: (any WKScriptMessageHandler)?

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(userContentController, didReceive: message)
    }
}

@MainActor
private final class RemoteImageBlockerCache {
    static let shared = RemoteImageBlockerCache()

    private var cachedRuleList: WKContentRuleList?
    private var isCompiling = false
    private var pendingCallbacks: [(WKContentRuleList?) -> Void] = []

    func getRuleList(completion: @escaping (WKContentRuleList?) -> Void) {
        if let cachedRuleList {
            completion(cachedRuleList)
            return
        }
        pendingCallbacks.append(completion)
        guard !isCompiling else { return }
        isCompiling = true

        let store = WKContentRuleListStore.default()
        store?.lookUpContentRuleList(forIdentifier: "MailZRemoteBlock") { [weak self] existing, _ in
            Task { @MainActor in
                guard let self else { return }
                if let existing {
                    self.finishCompilation(with: existing)
                    return
                }
                let blockRules = """
                [
                  {
                    "trigger": { "url-filter": "^https?://.*" },
                    "action": { "type": "block" }
                  }
                ]
                """
                store?.compileContentRuleList(
                    forIdentifier: "MailZRemoteBlock",
                    encodedContentRuleList: blockRules
                ) { compiled, _ in
                    Task { @MainActor in
                        self.finishCompilation(with: compiled)
                    }
                }
            }
        }
    }

    private func finishCompilation(with ruleList: WKContentRuleList?) {
        cachedRuleList = ruleList
        isCompiling = false
        let callbacks = pendingCallbacks
        pendingCallbacks.removeAll()
        for cb in callbacks {
            cb(ruleList)
        }
    }
}

@MainActor
private final class MessageWebViewPool {
    static let shared = MessageWebViewPool()

    private let maxPoolSize = 16
    private var pool: [PassThroughWKWebView] = []
    private let sharedDataStore = WKWebsiteDataStore.nonPersistent()
    private lazy var helperUserScript = WKUserScript(
        source: Self.helperScriptSource,
        injectionTime: .atDocumentEnd,
        forMainFrameOnly: true
    )

    func dequeue() -> PassThroughWKWebView {
        if let reused = pool.popLast() {
            return reused
        }
        return makeFreshWebView()
    }

    func recycle(_ webView: PassThroughWKWebView) {
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.messageHandlerProxy?.target = nil
        webView.cidHandler?.attachmentsByCID = [:]
        webView.scrollTop = 0
        webView.scrollHeight = 0
        webView.clientHeight = 0
        webView.configuration.userContentController.removeAllContentRuleLists()
        webView.loadHTMLString("<html><body style='margin:0;background:transparent;'></body></html>", baseURL: nil)
        if pool.count < maxPoolSize {
            pool.append(webView)
        }
    }

    func clear() {
        for webView in pool {
            webView.stopLoading()
            webView.navigationDelegate = nil
            webView.messageHandlerProxy?.target = nil
            webView.cidHandler?.attachmentsByCID = [:]
            webView.configuration.userContentController.removeAllContentRuleLists()
        }
        pool.removeAll()
    }

    private func makeFreshWebView() -> PassThroughWKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = sharedDataStore

        let cidHandler = CIDSchemeHandler()
        config.setURLSchemeHandler(cidHandler, forURLScheme: "mailz-cid")

        let proxy = WeakScriptMessageProxy()
        let contentController = WKUserContentController()
        contentController.add(proxy, name: "mailzHeight")
        contentController.add(proxy, name: "mailzScrollMetrics")
        contentController.addUserScript(helperUserScript)
        config.userContentController = contentController

        let webView = PassThroughWKWebView(frame: .zero, configuration: config)
        webView.setValue(false, forKey: "drawsBackground")
        webView.cidHandler = cidHandler
        webView.messageHandlerProxy = proxy
        return webView
    }

    private static let helperScriptSource: String = """
    (function() {
        var rootResizeObserver = null;
        var lastReportedHeight = -1;
        var lastMetrics = { top: -1, sh: -1, ch: -1 };
        var scrollRafPending = false;
        var resizeDebounceTimer = null;

        function getContentRoot() {
            return document.getElementById('mailz-content-root') || document.body;
        }

        function reportHeight() {
            var root = getContentRoot();
            if (!root) return;
            var rectH = root.getBoundingClientRect ? root.getBoundingClientRect().height : 0;
            var h = Math.ceil(Math.max(rectH || 0, root.scrollHeight || 0));
            if (Math.abs(h - lastReportedHeight) <= 1) return;
            lastReportedHeight = h;
            window.webkit.messageHandlers.mailzHeight.postMessage(h);
        }

        function reportScrollMetricsNow() {
            scrollRafPending = false;
            var root = getContentRoot();
            var docEl = document.documentElement;
            var top = Math.round(window.scrollY || docEl.scrollTop || 0);
            var sh = Math.round(root ? (root.scrollHeight || 0) : (docEl.scrollHeight || 0));
            var ch = Math.round(window.innerHeight || docEl.clientHeight || 0);
            if (top === lastMetrics.top && sh === lastMetrics.sh && ch === lastMetrics.ch) return;
            lastMetrics.top = top;
            lastMetrics.sh = sh;
            lastMetrics.ch = ch;
            window.webkit.messageHandlers.mailzScrollMetrics.postMessage({ top: top, scrollHeight: sh, clientHeight: ch });
        }

        function scheduleScrollMetrics() {
            if (scrollRafPending) return;
            scrollRafPending = true;
            if (window.requestAnimationFrame) {
                window.requestAnimationFrame(reportScrollMetricsNow);
            } else {
                reportScrollMetricsNow();
            }
        }

        function bindImageListeners() {
            var imgs = document.querySelectorAll('img');
            for (var i = 0; i < imgs.length; i++) {
                var img = imgs[i];
                if (img.dataset.mailzBound === '1') continue;
                img.dataset.mailzBound = '1';
                img.addEventListener('load', function() {
                    reportHeight();
                    scheduleScrollMetrics();
                });
                img.addEventListener('error', function() {
                    reportHeight();
                    scheduleScrollMetrics();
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
            var root = getContentRoot();
            restoreOriginalStyles(root);
            if (document.documentElement.getAttribute('data-force-original') === '1') return;
            var dark = window.matchMedia && window.matchMedia('(prefers-color-scheme: dark)').matches;
            if (!dark || !root) return;

            var darkBase = { r: 30, g: 30, b: 30, y: 0.013 };
            var effBgCache = new WeakMap();
            effBgCache.set(root, darkBase);
            effBgCache.set(document.body, darkBase);
            effBgCache.set(document.documentElement, darkBase);

            var all = root.querySelectorAll('*');
            var borderSides = ['borderTopColor', 'borderRightColor', 'borderBottomColor', 'borderLeftColor'];
            var ops = [];

            // Pass 1: Read computed styles top-down without mutating DOM (avoids layout thrashing)
            for (var i = 0; i < all.length; i++) {
                var el = all[i];
                if (el.id === 'mailz-content-root') continue;
                var tag = el.tagName ? el.tagName.toLowerCase() : '';
                if (tag === 'img' || tag === 'svg' || tag === 'video' || tag === 'canvas' || tag === 'picture' || tag === 'style' || tag === 'script' || tag === 'br' || tag === 'wbr' || tag === 'meta' || tag === 'link' || tag === 'source' || (tag === 'mark' && el.classList && el.classList.contains('mailz-search-hit'))) {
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

            // Pass 2: Apply all planned DOM mutations in one tight write batch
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
            reportScrollMetricsNow();
        };

        window.addEventListener('load', function() {
            window.mailzMeasureNow();
        });
        window.addEventListener('scroll', scheduleScrollMetrics, { passive: true });
        if (window.matchMedia) {
            window.matchMedia('(prefers-color-scheme: dark)').addEventListener('change', function() {
                window.mailzApplyDarkColors();
            });
        }
        if (window.ResizeObserver) {
            var target = getContentRoot();
            if (target) {
                rootResizeObserver = new ResizeObserver(function() {
                    if (resizeDebounceTimer) clearTimeout(resizeDebounceTimer);
                    resizeDebounceTimer = setTimeout(function() {
                        resizeDebounceTimer = null;
                        reportHeight();
                        scheduleScrollMetrics();
                    }, 50);
                });
                rootResizeObserver.observe(target);
            }
        }
        bindImageListeners();
        setTimeout(function() { window.mailzMeasureNow(); }, 40);
        setTimeout(function() { reportHeight(); reportScrollMetricsNow(); }, 250);
    })();
    """
}

final class PassThroughWKWebView: WKWebView {
    var scrollTop: CGFloat = 0
    var scrollHeight: CGFloat = 0
    var clientHeight: CGFloat = 0
    var cidHandler: CIDSchemeHandler?
    fileprivate var messageHandlerProxy: WeakScriptMessageProxy?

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

nonisolated enum MessageHTMLRenderer {
    private static let remoteImageRegex = try! NSRegularExpression(
        pattern: "(?i)(?:src|poster|background)\\s*=\\s*[\"']?https?://|url\\([\"']?https?://",
        options: []
    )
    private static let scriptTagRegex = try! NSRegularExpression(
        pattern: "(?is)<script[^>]*>.*?</script>",
        options: []
    )
    private static let doubleOnAttrRegex = try! NSRegularExpression(
        pattern: "(?i)\\son[a-z]+\\s*=\\s*\"[^\"]*\"",
        options: []
    )
    private static let singleOnAttrRegex = try! NSRegularExpression(
        pattern: "(?i)\\son[a-z]+\\s*=\\s*'[^']*'",
        options: []
    )
    private static let cidQuotedRegex = try! NSRegularExpression(
        pattern: "(?i)(src|background)\\s*=\\s*([\"'])cid:([^\"']+)\\2",
        options: []
    )
    private static let cidUnquotedRegex = try! NSRegularExpression(
        pattern: "(?i)(src|background)\\s*=\\s*cid:([^\\s>\"']+)",
        options: []
    )
    private static let cidCSSRegex = try! NSRegularExpression(
        pattern: "(?i)url\\(\\s*([\"']?)cid:([^\"')]+)\\1\\s*\\)",
        options: []
    )
    private static let doctypeRegex = try! NSRegularExpression(pattern: "(?is)<!DOCTYPE[^>]*>", options: [])
    private static let htmlTagRegex = try! NSRegularExpression(pattern: "(?is)</?html\\b[^>]*>", options: [])
    private static let headTagRegex = try! NSRegularExpression(pattern: "(?is)</?head\\b[^>]*>", options: [])
    private static let metaTagRegex = try! NSRegularExpression(pattern: "(?is)<meta\\b[^>]*>", options: [])
    private static let titleTagRegex = try! NSRegularExpression(pattern: "(?is)<title\\b[^>]*>.*?</title>", options: [])
    private static let bodyTagRegex = try! NSRegularExpression(pattern: "(?is)</?body\\b[^>]*>", options: [])
    private static let cidAllowedCharacterSet = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))

    static func containsRemoteImageReferences(in html: String) -> Bool {
        guard !html.isEmpty else { return false }
        return remoteImageRegex.firstMatch(in: html, options: [], range: NSRange(location: 0, length: (html as NSString).length)) != nil
    }

    static func sanitizeAndRewriteCID(_ html: String) -> String {
        guard !html.isEmpty else { return html }
        let mutable = NSMutableString(string: html)
        scriptTagRegex.replaceMatches(in: mutable, options: [], range: NSRange(location: 0, length: mutable.length), withTemplate: "")
        doubleOnAttrRegex.replaceMatches(in: mutable, options: [], range: NSRange(location: 0, length: mutable.length), withTemplate: "")
        singleOnAttrRegex.replaceMatches(in: mutable, options: [], range: NSRange(location: 0, length: mutable.length), withTemplate: "")

        var result = mutable as String

        if result.range(of: "cid:", options: .caseInsensitive) != nil {
            result = rewriteCIDMatches(in: result, regex: cidQuotedRegex) { nsStr, match in
                let attr = nsStr.substring(with: match.range(at: 1))
                let quote = nsStr.substring(with: match.range(at: 2))
                let rawCID = nsStr.substring(with: match.range(at: 3))
                let encoded = encodeCIDPathComponent(rawCID)
                return "\(attr)=\(quote)mailz-cid://cid/\(encoded)\(quote)"
            }

            result = rewriteCIDMatches(in: result, regex: cidUnquotedRegex) { nsStr, match in
                let attr = nsStr.substring(with: match.range(at: 1))
                let rawCID = nsStr.substring(with: match.range(at: 2))
                let encoded = encodeCIDPathComponent(rawCID)
                return "\(attr)=\"mailz-cid://cid/\(encoded)\""
            }

            result = rewriteCIDMatches(in: result, regex: cidCSSRegex) { nsStr, match in
                let quote = nsStr.substring(with: match.range(at: 1))
                let rawCID = nsStr.substring(with: match.range(at: 2))
                let encoded = encodeCIDPathComponent(rawCID)
                return "url(\(quote)mailz-cid://cid/\(encoded)\(quote))"
            }
        }

        return stripOuterDocumentTags(result)
    }

    static func stripOuterDocumentTags(_ html: String) -> String {
        guard !html.isEmpty else { return html }
        let mutable = NSMutableString(string: html)
        doctypeRegex.replaceMatches(in: mutable, options: [], range: NSRange(location: 0, length: mutable.length), withTemplate: "")
        htmlTagRegex.replaceMatches(in: mutable, options: [], range: NSRange(location: 0, length: mutable.length), withTemplate: "")
        headTagRegex.replaceMatches(in: mutable, options: [], range: NSRange(location: 0, length: mutable.length), withTemplate: "")
        metaTagRegex.replaceMatches(in: mutable, options: [], range: NSRange(location: 0, length: mutable.length), withTemplate: "")
        titleTagRegex.replaceMatches(in: mutable, options: [], range: NSRange(location: 0, length: mutable.length), withTemplate: "")
        bodyTagRegex.replaceMatches(in: mutable, options: [], range: NSRange(location: 0, length: mutable.length), withTemplate: "")
        return mutable as String
    }

    static func wrapHTMLDocument(sanitizedBodyHTML: String, forceOriginalColors: Bool) -> String {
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
          p {
            margin: 0;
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
          <div id="mailz-content-root">\(sanitizedBodyHTML)</div>
          <style>
            html, body { height: auto !important; min-height: 0 !important; margin: 0 !important; }
            #mailz-content-root { display: flow-root; width: 100%; }
          </style>
        </body>
        </html>
        """
    }

    static func prepareHTMLDocument(bodyHTML: String, forceOriginalColors: Bool) -> String {
        let sanitized = sanitizeAndRewriteCID(bodyHTML)
        return wrapHTMLDocument(sanitizedBodyHTML: sanitized, forceOriginalColors: forceOriginalColors)
    }

    private static func encodeCIDPathComponent(_ rawCID: String) -> String {
        let cleaned = Attachment.normalizeContentId(rawCID) ?? rawCID.trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.addingPercentEncoding(withAllowedCharacters: cidAllowedCharacterSet) ?? cleaned
    }

    private static func rewriteCIDMatches(
        in input: String,
        regex: NSRegularExpression,
        replacementBuilder: (NSString, NSTextCheckingResult) -> String
    ) -> String {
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
}

struct MessageWebView: NSViewRepresentable {
    let htmlBody: String
    let attachmentsByCID: [String: CIDAttachmentResource]
    let allowRemoteImages: Bool
    var forceOriginalColors: Bool = false
    var highlightQuery: String = ""
    var preRenderedDocumentHTML: String? = nil
    var contentKey: String? = nil
    @Binding var contentHeight: CGFloat

    static func containsRemoteImageReferences(in html: String) -> Bool {
        MessageHTMLRenderer.containsRemoteImageReferences(in: html)
    }

    @MainActor
    static func clearCaches() {
        MessageWebViewPool.shared.clear()
        CIDDataCache.shared.clear()
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(contentHeightBinding: $contentHeight)
    }

    func makeNSView(context: Context) -> PassThroughWKWebView {
        let webView = MessageWebViewPool.shared.dequeue()
        webView.navigationDelegate = context.coordinator
        webView.messageHandlerProxy?.target = context.coordinator
        context.coordinator.cidHandler = webView.cidHandler
        context.coordinator.webView = webView
        return webView
    }

    static func dismantleNSView(_ webView: PassThroughWKWebView, coordinator: Coordinator) {
        coordinator.reset()
        MessageWebViewPool.shared.recycle(webView)
    }

    func updateNSView(_ webView: PassThroughWKWebView, context: Context) {
        context.coordinator.contentHeightBinding = $contentHeight
        context.coordinator.cidHandler?.attachmentsByCID = attachmentsByCID

        let unchanged: Bool
        if let contentKey {
            unchanged = context.coordinator.lastContentKey == contentKey
                && context.coordinator.lastAllowRemote == allowRemoteImages
                && context.coordinator.lastForceOriginal == forceOriginalColors
        } else {
            unchanged = context.coordinator.lastHTMLBody == htmlBody
                && context.coordinator.lastAllowRemote == allowRemoteImages
                && context.coordinator.lastForceOriginal == forceOriginalColors
                && context.coordinator.lastAttachmentsByCID == attachmentsByCID
        }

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

        context.coordinator.lastContentKey = contentKey
        context.coordinator.lastHTMLBody = contentKey == nil ? htmlBody : nil
        context.coordinator.lastAllowRemote = allowRemoteImages
        context.coordinator.lastForceOriginal = forceOriginalColors
        context.coordinator.lastAttachmentsByCID = contentKey == nil ? attachmentsByCID : nil
        context.coordinator.lastHighlightQuery = highlightQuery
        context.coordinator.pendingHighlightTokensJSON = tokensJSON
        context.coordinator.loadGeneration += 1
        let gen = context.coordinator.loadGeneration

        let wrapped = preRenderedDocumentHTML ?? MessageHTMLRenderer.prepareHTMLDocument(
            bodyHTML: htmlBody,
            forceOriginalColors: forceOriginalColors
        )

        let controller = webView.configuration.userContentController
        controller.removeAllContentRuleLists()

        if allowRemoteImages {
            webView.loadHTMLString(wrapped, baseURL: nil)
        } else {
            RemoteImageBlockerCache.shared.getRuleList { ruleList in
                guard context.coordinator.loadGeneration == gen,
                      context.coordinator.webView === webView else { return }
                if let ruleList {
                    controller.add(ruleList)
                }
                webView.loadHTMLString(wrapped, baseURL: nil)
            }
        }
    }

    private static func encodeHighlightTokensJSON(for query: String) -> String {
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return "[]"
        }
        let tokens = SearchHighlighter.tokens(from: query)
        if let data = try? JSONEncoder().encode(tokens),
           let json = String(data: data, encoding: .utf8) {
            return json
        }
        return "[]"
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        var contentHeightBinding: Binding<CGFloat>
        var cidHandler: CIDSchemeHandler?
        weak var webView: PassThroughWKWebView?
        var lastContentKey: String?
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

        func reset() {
            loadGeneration += 1
            webView = nil
            cidHandler = nil
            lastContentKey = nil
            lastHTMLBody = nil
            lastAllowRemote = nil
            lastForceOriginal = nil
            lastAttachmentsByCID = nil
            lastHighlightQuery = nil
            pendingHighlightTokensJSON = "[]"
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            if message.name == "mailzHeight", let num = message.body as? NSNumber {
                let measured = max(36, CGFloat(num.doubleValue) + 8)
                let current = contentHeightBinding.wrappedValue
                if abs(measured - current) > 1 {
                    Task { @MainActor in
                        self.contentHeightBinding.wrappedValue = measured
                    }
                }
            } else if message.name == "mailzScrollMetrics", let dict = message.body as? [String: Any] {
                let top = (dict["top"] as? NSNumber)?.doubleValue ?? 0
                let sh = (dict["scrollHeight"] as? NSNumber)?.doubleValue ?? 0
                let ch = (dict["clientHeight"] as? NSNumber)?.doubleValue ?? 0
                self.webView?.scrollTop = CGFloat(top)
                self.webView?.scrollHeight = CGFloat(sh)
                self.webView?.clientHeight = CGFloat(ch)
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
