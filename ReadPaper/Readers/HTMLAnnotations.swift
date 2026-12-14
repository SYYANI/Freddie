import Foundation
import WebKit

/// Draws the reader's highlights, underlines and strikethroughs on a saved web page and
/// reports where the selection is so a new one can be anchored. Everything is painted with
/// the CSS Custom Highlight API: the DOM, and with it note anchors and find, stays as saved.
enum HTMLAnnotations {
    static let contextMessageHandlerName = "rpAnnotationContext"

    /// One registered highlight per kind and color, changed in place: WebKit does not
    /// repaint text a replaced or deleted highlight used to cover.
    static func highlightName(kind: PDFTextMarkupKind, color: PDFAnnotationColorPreset) -> String {
        "rp-annotation-\(kind.rawValue)-\(color.rawValue)"
    }

    private static var colorsJSON: String {
        let entries = PDFAnnotationColorPreset.allCases.map { preset -> String in
            let value = preset.color(for: .underline)
            let channels = [value.red, value.green, value.blue].map { String(Int(($0 * 255).rounded())) }
            return "\"\(preset.rawValue)\": [\(channels.joined(separator: ", "))]"
        }
        return "{\(entries.joined(separator: ", "))}"
    }

    static let script = #"""
    (() => {
        if (window.__rpAnnotationsInstalled) { return; }
        window.__rpAnnotationsInstalled = true;

        const colors = \#(colorsJSON);
        const kinds = ['highlight', 'underline', 'strikeOut'];
        const translationSelector = '.rp-translation-block,[data-rp-translation="true"]';
        const affixLength = \#(HTMLAnnotationRecord.affixLength);
        // How far up from the anchored element a passage is looked for, and the most text read.
        const maxLevels = 4;
        const contextLimit = 200000;
        const supported = !!window.CSS?.highlights && typeof Highlight !== 'undefined';
        const highlightName = (kind, color) => 'rp-annotation-' + kind + '-' + color;

        const ensureStyle = () => {
            if (document.getElementById('rp-annotation-style')) { return; }
            let css = '';
            for (const [name, rgb] of Object.entries(colors)) {
                const c = rgb.join(', ');
                css += `::highlight(${highlightName('highlight', name)}) { background-color: rgba(${c}, 0.34); }\n`;
                css += `::highlight(${highlightName('underline', name)}) { text-decoration: underline rgba(${c}, 0.95) 2px; }\n`;
                css += `::highlight(${highlightName('strikeOut', name)}) { text-decoration: line-through rgba(${c}, 0.95) 1.5px; }\n`;
            }
            const style = document.createElement('style');
            style.id = 'rp-annotation-style';
            style.textContent = css;
            (document.head || document.documentElement).appendChild(style);
        };

        const highlights = new Map();
        const highlightFor = (kind, color) => {
            const name = highlightName(kind, color);
            let highlight = highlights.get(name);
            if (!highlight) {
                highlight = new Highlight();
                // Below the live selection and the other reader marks.
                highlight.priority = -1;
                CSS.highlights.set(name, highlight);
                highlights.set(name, highlight);
            }
            return highlight;
        };

        const inTranslation = node => !!node?.parentElement?.closest?.(translationSelector);

        // The element's text with whitespace collapsed, and the text node and offset of
        // every character. Translations are left out.
        const textMap = element => {
            const walker = document.createTreeWalker(element, NodeFilter.SHOW_TEXT, {
                acceptNode: node => inTranslation(node) ? NodeFilter.FILTER_REJECT : NodeFilter.FILTER_ACCEPT
            });
            let text = '';
            const positions = [];
            let pendingSpace = null;
            while (walker.nextNode()) {
                const node = walker.currentNode;
                const value = node.nodeValue || '';
                for (let offset = 0; offset < value.length; offset += 1) {
                    if (/\s/.test(value[offset])) {
                        if (text && !pendingSpace) { pendingSpace = { node, offset }; }
                        continue;
                    }
                    if (pendingSpace) {
                        text += ' ';
                        positions.push(pendingSpace);
                        pendingSpace = null;
                    }
                    text += value[offset];
                    positions.push({ node, offset });
                }
            }
            return { text, positions };
        };

        const indexOfPosition = (map, position) => map.positions.findIndex(item =>
            item.node === position.node && item.offset === position.offset
        );

        // One range per text node, so text of translations between the ends is not painted.
        const rangesFor = (map, start, end) => {
            const ranges = [];
            let runStart = map.positions[start];
            let previous = runStart;
            const flush = () => {
                const range = document.createRange();
                range.setStart(runStart.node, runStart.offset);
                range.setEnd(previous.node, previous.offset + 1);
                ranges.push(range);
            };
            for (let index = start + 1; index <= end; index += 1) {
                const position = map.positions[index];
                if (position.node !== runStart.node) {
                    flush();
                    runStart = position;
                }
                previous = position;
            }
            flush();
            return ranges;
        };

        // The first and last visible character of a range.
        const characterBounds = range => {
            let root = range.commonAncestorContainer;
            if (root.nodeType === Node.TEXT_NODE) { root = root.parentNode; }
            if (!root) { return null; }
            const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT);
            let first = null;
            let last = null;
            while (walker.nextNode()) {
                const node = walker.currentNode;
                if (!range.intersectsNode(node)) { continue; }
                const value = node.nodeValue || '';
                const start = node === range.startContainer ? range.startOffset : 0;
                const end = node === range.endContainer ? range.endOffset : value.length;
                for (let offset = start; offset < end; offset += 1) {
                    if (/\s/.test(value[offset])) { continue; }
                    if (!first) { first = { node, offset }; }
                    last = { node, offset };
                }
            }
            return first ? { first, last } : null;
        };

        const scopesFrom = target => {
            const scopes = [];
            let scope = target;
            for (let level = 0; scope && level <= maxLevels; level += 1) {
                if ((scope.textContent || '').length > contextLimit) { break; }
                scopes.push(scope);
                if (scope === document.body) { break; }
                scope = scope.parentElement;
            }
            return scopes;
        };

        const selectionAnchor = () => {
            if (document.documentElement.getAttribute('\#(HTMLRegionVisibility.editingAttribute)') === 'true') { return null; }
            const selection = window.getSelection();
            if (!selection || selection.rangeCount === 0 || selection.isCollapsed) { return null; }
            const bounds = characterBounds(selection.getRangeAt(0));
            if (!bounds || inTranslation(bounds.first.node) || inTranslation(bounds.last.node)) { return null; }
            const target = window.__rpAnchorElementForSelection?.(bounds.first.node);
            const selector = target ? window.__rpBuildNoteAnchor?.(target) : null;
            if (!selector) { return null; }
            for (const scope of scopesFrom(target)) {
                const map = textMap(scope);
                const start = indexOfPosition(map, bounds.first);
                const end = indexOfPosition(map, bounds.last);
                if (start < 0 || end < start) { continue; }
                return {
                    selector,
                    quote: map.text.slice(start, end + 1),
                    prefix: map.text.slice(Math.max(0, start - affixLength), start),
                    suffix: map.text.slice(end + 1, end + 1 + affixLength)
                };
            }
            return null;
        };
        window.__rpAnnotationAnchorForSelection = selectionAnchor;

        const affixScore = (text, index, entry) => {
            const prefix = entry.prefix || '';
            const suffix = entry.suffix || '';
            let score = 0;
            for (let step = 1; step <= prefix.length && index - step >= 0; step += 1) {
                if (text[index - step] !== prefix[prefix.length - step]) { break; }
                score += 1;
            }
            const after = index + entry.quote.length;
            for (let step = 0; step < suffix.length; step += 1) {
                if (text[after + step] !== suffix[step]) { break; }
                score += 1;
            }
            return score;
        };

        // The passage starts inside the anchored element; among its occurrences the one
        // whose surroundings match best wins.
        const rangesForEntry = (entry, maps) => {
            const target = window.__rpResolveNoteAnchor?.(entry.htmlSelector);
            if (!target || !entry.quote) { return null; }
            for (const scope of scopesFrom(target)) {
                let map = maps.get(scope);
                if (!map) {
                    map = textMap(scope);
                    maps.set(scope, map);
                }
                let best = -1;
                let bestScore = -1;
                for (let index = map.text.indexOf(entry.quote); index >= 0; index = map.text.indexOf(entry.quote, index + 1)) {
                    if (!target.contains(map.positions[index].node)) { continue; }
                    const score = affixScore(map.text, index, entry);
                    if (score > bestScore) {
                        best = index;
                        bestScore = score;
                    }
                }
                if (best >= 0) { return rangesFor(map, best, best + entry.quote.length - 1); }
            }
            return null;
        };

        let annotations = [];
        window.__rpSetAnnotations = entries => {
            annotations = [];
            if (!supported) { return 0; }
            ensureStyle();
            highlights.forEach(highlight => highlight.clear());
            const maps = new Map();
            for (const entry of Array.isArray(entries) ? entries : []) {
                if (!kinds.includes(entry.kind) || !colors[entry.color]) { continue; }
                const ranges = rangesForEntry(entry, maps);
                if (!ranges) { continue; }
                const highlight = highlightFor(entry.kind, entry.color);
                ranges.forEach(range => highlight.add(range));
                annotations.push({ id: entry.id, ranges });
            }
            return annotations.length;
        };

        const annotationsAtPoint = (x, y) => annotations
            .filter(item => item.ranges.some(range => Array.from(range.getClientRects()).some(rect =>
                x >= rect.left && x <= rect.right && y >= rect.top && y <= rect.bottom
            )))
            .map(item => item.id);
        window.__rpAnnotationsAtPoint = annotationsAtPoint;

        // The context menu is built by the app right after this event, so it learns here
        // which annotations are under the pointer and whether the selection can be marked.
        document.addEventListener('contextmenu', event => {
            const selection = window.getSelection();
            const hasSelection = !!selection && !selection.isCollapsed && /\S/.test(selection.toString());
            window.webkit?.messageHandlers?.\#(contextMessageHandlerName)?.postMessage({
                ids: annotationsAtPoint(event.clientX, event.clientY),
                selectionAnnotatable: hasSelection ? !!selectionAnchor() : true
            });
        }, true);
    })();
    """#
}

#if os(macOS)
/// The reader's web view: adds annotation items to WebKit's context menu.
final class HTMLReaderWebView: WKWebView {
    var onWillOpenMenu: ((NSMenu) -> Void)?

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        onWillOpenMenu?(menu)
    }
}
#endif
