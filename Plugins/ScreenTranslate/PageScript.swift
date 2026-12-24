import Foundation

/// What runs inside a web page: it finds the page's own text, hands it over a sentence at a time,
/// and puts the translations in its place. Only text that is shown is touched, never what someone
/// types or a form sends, and everything goes back as it was when translating stops.
enum PageScript {
    /// Calls one of its functions, after putting it into the page if it isn't there yet.
    static func call(_ function: String) -> String {
        "(()=>{const K='__pocketknifeTranslate';if(!window[K]){\(source)}return window[K].\(function)})()"
    }

    static let source = #"""
    const SKIP = new Set(['SCRIPT','STYLE','NOSCRIPT','TEMPLATE','TEXTAREA','INPUT','SELECT','OPTION','CODE','PRE','KBD','SAMP','RT','RP','CANVAS','VIDEO','AUDIO','OBJECT','EMBED','MATH','HEAD']);
    const LETTER = /\p{L}/u, token = Math.random().toString(36).slice(2);
    let next = 1, peeking = false, stopped = false, alive = Date.now();
    const segs = new Map(), owner = new WeakMap(), known = new Map(), roots = new Set(), looks = new Map();
    let dirty = new Set();

    const isOff = e => SKIP.has(e.tagName) || e.isContentEditable || e.getAttribute('translate') === 'no' || e.classList.contains('notranslate');
    const isWithinOff = n => { for (let e = n.nodeType === 1 ? n : n.parentElement; e; e = e.parentElement) if (isOff(e)) return true; return false; };

    // The only text inside an element that flows with the sentence, like a link or a bold word.
    function lone(e) {
        if (isOff(e) || e.shadowRoot || getComputedStyle(e).display !== 'inline') return null;
        let found = null;
        const walk = n => {
            for (const c of n.childNodes) {
                if (c.nodeType === 3) { if (c.data.trim()) { if (found) return false; found = c; } }
                else if (c.nodeType === 1) {
                    if (isOff(c) || c.shadowRoot || ['IMG','SVG','svg','BR','IFRAME','BUTTON','PICTURE'].includes(c.tagName) || getComputedStyle(c).display !== 'inline' || !walk(c)) return false;
                }
            }
            return true;
        };
        return walk(e) ? found : null;
    }

    function scan(root) {
        if (root.nodeType === 3) root = root.parentNode;
        if (!root || !root.isConnected || (root.nodeType === 1 && isWithinOff(root))) return;
        let run = [], isAfterInline = false;
        const flush = (isInline) => { if (run.length) add(root, run, isInline, isAfterInline); run = []; isAfterInline = !!isInline; };
        for (const c of [...root.childNodes]) {
            if (c.nodeType === 3) { if (c.data.trim() || run.length) run.push({ top: c, node: c }); continue; }
            if (c.nodeType === 8) continue;
            if (c.nodeType !== 1) continue;
            if (c.tagName === 'IFRAME') { flush(); try { if (c.contentDocument?.body) watch(c.contentDocument); } catch {} continue; }
            if (c.placeholder && LETTER.test(c.placeholder) && !c.isContentEditable) addPlaceholder(c);
            if (isOff(c)) { flush(); continue; }
            const text = lone(c);
            if (text) { run.push({ top: c, node: text }); continue; }
            flush(getComputedStyle(c).display.startsWith('inline'));
            if (c.shadowRoot) watch(c.shadowRoot);
            scan(c);
        }
        flush();
    }

    function add(parent, run, isBeforeInline, isAfterInline) {
        while (run.length && run[run.length - 1].top.nodeType === 3 && !run[run.length - 1].node.data.trim()) run.pop();
        if (!run.length || run.some(r => owner.has(r.node))) return;
        const pieces = run.map((r, i) => [r.top.nodeType === 1 ? i : -1, r.node.data.replace(/\s+/g, ' ')]);
        if (!LETTER.test(pieces.map(p => p[1]).join(''))) return;
        const seg = { id: next++, parent, run, pieces, values: run.map(r => r.node.data), state: 0, out: null, added: [], isBeforeInline, isAfterInline,
                      key: JSON.stringify(pieces), from: run[0].top, to: run[run.length - 1].top };
        for (const r of run) owner.set(r.node, seg);
        segs.set(seg.id, seg);
        if (known.has(seg.key)) { seg.state = 2; seg.out = known.get(seg.key); if (seg.out && !peeking) show(seg); }
    }

    function addPlaceholder(e) {
        if (owner.has(e)) return;
        const seg = { id: next++, parent: e, run: [], pieces: [[-1, e.placeholder]], values: [e.placeholder], state: 0, out: null, key: JSON.stringify([[-1, e.placeholder]]), isPlaceholder: true };
        owner.set(e, seg); segs.set(seg.id, seg);
        if (known.has(seg.key)) { seg.state = 2; seg.out = known.get(seg.key); if (seg.out && !peeking) show(seg); }
    }

    // Is it still what was read?
    const isSame = seg => seg.isPlaceholder ? seg.parent.isConnected && seg.parent.placeholder === (seg.isShown ? seg.shown : seg.values[0])
        : seg.parent.isConnected && seg.run.every((r, i) => r.top.parentNode === seg.parent && r.node.data === (seg.isShown ? r.shown : seg.values[i]));

    function arrange(parent, list, end) {
        let before = end;
        for (const n of list.slice().reverse()) { if (n.nextSibling !== before || n.parentNode !== parent) parent.insertBefore(n, before); before = n; }
    }

    function show(seg) {
        if (seg.isShown || !seg.out) return;
        if (seg.isPlaceholder) { seg.shown = seg.out.map(p => p[1]).join(''); seg.parent.placeholder = seg.shown; seg.isShown = true; return; }
        const spare = seg.run.filter(r => r.top.nodeType === 3), list = [], end = seg.run[seg.run.length - 1].top.nextSibling;
        const lead = /^\s/.test(seg.values[0]) || seg.isAfterInline ? ' ' : '', trail = /\s$/.test(seg.values[seg.values.length - 1]) || seg.isBeforeInline ? ' ' : '';
        seg.added = [];
        seg.out.forEach(([id, text], i) => {
            if (i === 0) text = lead + text;
            if (i === seg.out.length - 1) text += trail;
            if (id >= 0) { const r = seg.run[id]; r.node.data = r.shown = text; list.push(r.top); return; }
            const r = spare.shift();
            if (r) { r.node.data = r.shown = text; list.push(r.top); }
            else { const n = seg.parent.ownerDocument.createTextNode(text); owner.set(n, seg); seg.added.push(n); list.push(n); }
        });
        for (const r of spare) { r.node.data = r.shown = ''; list.push(r.top); }
        arrange(seg.parent, list, end);
        const s = getComputedStyle(seg.parent);
        // Pages in languages without spaces often let a line end anywhere, even inside a word.
        if (s.wordBreak === 'break-all' && !looks.has(seg.parent)) {
            looks.set(seg.parent, [seg.parent.style.wordBreak, seg.parent.style.overflowWrap]);
            seg.parent.style.wordBreak = 'normal'; seg.parent.style.overflowWrap = 'anywhere';
        }
        seg.isShown = true;
    }

    function hide(seg) {
        if (!seg.isShown) return;
        seg.isShown = false;
        if (seg.isPlaceholder) { if (seg.parent.placeholder === seg.shown) seg.parent.placeholder = seg.values[0]; return; }
        const tops = seg.run.map(r => r.top).filter(n => n.parentNode === seg.parent);
        const all = new Set([...tops, ...seg.added.filter(n => n.parentNode === seg.parent)]);
        let end = null;
        for (const n of all) if (!all.has(n.nextSibling)) { end = n.nextSibling; break; }
        seg.run.forEach((r, i) => { if (r.node.data === r.shown) r.node.data = seg.values[i]; });
        if (tops.length > 1) arrange(seg.parent, tops, end);
        for (const n of seg.added) n.remove();
        seg.added = [];
    }

    function drop(seg) {
        if (!segs.delete(seg.id)) return;
        hide(seg);
        for (const r of seg.run) owner.delete(r.node);
        if (seg.isPlaceholder) owner.delete(seg.parent);
    }

    const observer = new MutationObserver(note);
    const options = { subtree: true, childList: true, characterData: true, attributes: true, attributeFilter: ['placeholder'] };
    function note(records) {
        for (const r of records) {
            const t = r.target;
            if (r.type === 'childList') {
                for (const n of r.removedNodes) { const seg = owner.get(n); if (seg && n.parentNode !== seg.parent) { drop(seg); dirty.add(t); } }
                if (r.addedNodes.length) { const seg = [...t.childNodes].map(c => owner.get(c)).find(Boolean); if (seg && seg.isShown && !isSame(seg)) drop(seg); dirty.add(t); }
                continue;
            }
            const seg = owner.get(t);
            if (seg) { if (isSame(seg)) continue; drop(seg); dirty.add(seg.parent); }
            else dirty.add(t.nodeType === 3 ? t.parentNode : t);
        }
    }
    // The page's own changes are looked at first, then ours are not reported.
    function quietly(work) { note(observer.takeRecords()); try { work(); } finally { observer.takeRecords(); } }
    function watch(root) { if (roots.has(root)) return; roots.add(root); observer.observe(root, options); scan(root.body || root); }

    function clean() {
        const now = [...dirty]; dirty = new Set();
        for (const n of now) {
            if (!n || !n.isConnected) continue;
            // An inline element belongs to the sentence around it.
            let e = n;
            while (e.nodeType === 1 && e.parentNode?.nodeType === 1 && getComputedStyle(e).display === 'inline') e = e.parentNode;
            for (const c of e.childNodes) { const seg = owner.get(c); if (seg && !isSame(seg)) drop(seg); }
            scan(e);
        }
        if (segs.size > 4000) for (const seg of [...segs.values()]) if (!seg.parent.isConnected) drop(seg);
    }

    // Kana anywhere means Japanese, whatever the page says about itself.
    let spoken = null;
    function language() {
        if (spoken === null || spoken === '') spoken = /[\u3041-\u30fa]/.test(document.title + (document.body?.textContent || '').slice(0, 60000)) ? 'ja' : document.documentElement.lang || '';
        return spoken;
    }

    const height = () => window.innerHeight || 800;
    function place(seg) {
        const r = seg.parent.getBoundingClientRect(), h = height();
        if (!r.width && !r.height) return 9e6;
        if (r.bottom > 0 && r.top < h) {
            // A closed menu, or a slide that is not showing yet.
            const isSeen = r.right > 0 && r.left < window.innerWidth && (!seg.parent.checkVisibility || seg.parent.checkVisibility({ opacityProperty: true, visibilityProperty: true }));
            return isSeen ? Math.max(0, r.top) / 1e4 : 1 + h / 2;
        }
        return r.top >= h ? 1 + r.top - h : 5e4 - r.bottom;
    }

    window[K] = {
        // New texts, those on screen first, and then what comes next when scrolling down.
        take(limit) {
            alive = Date.now(); if (stopped) { stopped = false; quietly(() => segs.forEach(show)); }
            quietly(clean);
            const open = [...segs.values()].filter(s => s.state === 0).map(s => [place(s), s]).sort((a, b) => a[0] - b[0]);
            const now = open.slice(0, limit);
            for (const [, s] of now) s.state = 1;
            return JSON.stringify({ page: token, language: language(), left: open.length - now.length,
                visible: [...segs.values()].filter(s => s.state === 1 && place(s) < 1).length, isHidden: document.hidden,
                items: now.map(([at, s]) => ({ id: s.id, isVisible: at < 1, pieces: s.pieces.map(p => ({ id: p[0], text: p[1] })) })) });
        },
        // answers: [[id, [[piece, text], …] or null], …]
        put(page, answers) {
            alive = Date.now();
            if (page !== token) return 'other';
            quietly(() => { for (const [id, out] of answers) {
                const seg = segs.get(id); if (!seg) continue;
                if (known.size > 20000) known.clear();
                known.set(seg.key, out); seg.state = 2;
                if (!isSame(seg)) { const p = seg.parent; drop(seg); dirty.add(p); continue; }
                hide(seg); seg.out = out; if (out && !peeking) show(seg);
            } });
            return 'ok';
        },
        peek(on) { alive = Date.now(); peeking = on; quietly(() => segs.forEach(on ? hide : show)); return 'ok'; },
        stop() {
            stopped = true;
            quietly(() => { segs.forEach(hide); for (const [e, [a, b]] of looks) { e.style.wordBreak = a; e.style.overflowWrap = b; } looks.clear(); });
            return 'ok';
        },
    };
    // Left alone (another tab, translating switched off, or Pocketknife quit): show the original.
    setInterval(() => { if (!stopped && Date.now() - alive > 4000) window[K].stop(); }, 1000);
    watch(document);
    """#
}
