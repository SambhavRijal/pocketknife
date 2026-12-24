import Foundation

/// What runs inside a web page: it finds the page's own text, hands it over a sentence at a time,
/// and puts the translations in its place. Only text that is shown is touched, never what someone
/// types or a form sends, and everything goes back as it was when translating stops.
enum PageScript {
    /// Calls one of its functions, after putting it into the page if it isn't there yet.
    static func call(_ function: String) -> String {
        "(()=>{const K='__pocketknifeTranslate';if(!window[K]||!window[K].take){\(source)}return window[K].\(function)})()"
    }

    static let source = #"""
    const SKIP = new Set(['SCRIPT','STYLE','NOSCRIPT','TEMPLATE','TEXTAREA','INPUT','SELECT','OPTION','CODE','PRE','KBD','SAMP','RT','RP','CANVAS','VIDEO','AUDIO','OBJECT','EMBED','MATH','HEAD']);
    // Signs that only say where a line may break. In the middle of a word they hide what it is.
    const UNSEEN = /[\u00ad\u200b\u2060\ufeff]/g;
    const LETTER = /\p{L}/u, token = Math.random().toString(36).slice(2);
    let next = 1, peeking = false, stopped = false, alive = Date.now();
    const segs = new Map(), owner = new WeakMap(), known = new Map(), roots = new WeakSet(), looks = new Map();
    let dirty = new Set();

    // "Do not translate" is kept for names and icon fonts, not for text in another script: whoever
    // switched this on wants to read it.
    const marked = new WeakMap();
    function isName(e) {
        if (e.getAttribute('translate') !== 'no' && !e.classList.contains('notranslate')) return false;
        if (!marked.has(e)) marked.set(e, !/[\u0370-\u1fff\u3040-\u9fff\uac00-\ud7af]/.test(e.textContent.slice(0, 60000)));
        return marked.get(e);
    }
    // Code editors draw their text apart from what they store, and are typed in.
    const EDITOR = '.monaco-editor,.ace_editor,.CodeMirror,.cm-editor,[role=textbox]';
    const isOff = e => SKIP.has(e.tagName) || e.isContentEditable || e.matches(EDITOR) || isName(e);
    const isWithinOff = n => { for (let e = n.nodeType === 1 ? n : n.parentElement; e; e = e.parentElement) if (isOff(e)) return true; return false; };

    const LOOK = ['color', 'fontWeight', 'fontStyle', 'fontSize', 'textDecorationLine', 'backgroundColor', 'verticalAlign', 'fontFamily'];
    const isBare = s => s.backgroundColor === 'rgba(0, 0, 0, 0)' && s.backgroundImage === 'none' && !parseFloat(s.paddingLeft) && !parseFloat(s.paddingRight) && !parseFloat(s.borderLeftWidth) && !parseFloat(s.marginLeft) && !parseFloat(s.marginRight);
    // A span that only keeps a few letters on one line. It says nothing about the words in it.
    function isPlain(e, s) {
        if (e.tagName !== 'SPAN' || e.id || e.getAttribute('role') || !isBare(s)) return false;
        const p = getComputedStyle(e.parentElement);
        return LOOK.every(k => s[k] === p[k]);
    }
    // Nothing to see: a place where a line may break, or a break that is switched off.
    const isFiller = e => e.tagName === 'WBR' || (e.tagName === 'BR' || !e.firstChild && e.tagName === 'SPAN') && (getComputedStyle(e).display === 'none' || e.tagName === 'SPAN' && !e.getClientRects().length)
        || e.tagName === 'SPAN' && !e.firstChild && !e.offsetWidth;

    // The only text inside an element that flows with the sentence, like a link or a bold word.
    function lone(e) {
        const own = getComputedStyle(e);
        if (isOff(e) || e.shadowRoot || own.display !== 'inline' && !(own.display === 'inline-block' && isPlain(e, own))) return null;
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
        let run = [];
        const flush = () => { if (run.length) add(root, run); run = []; };
        for (const c of [...root.childNodes]) {
            if (c.nodeType === 3) { if (c.data.trim() || run.length) run.push({ top: c, node: c }); continue; }
            if (c.nodeType === 8) continue;
            if (c.nodeType !== 1) continue;
            if (c.tagName === 'IFRAME') { flush(); frame(c); continue; }
            if (c.placeholder && LETTER.test(c.placeholder) && !c.isContentEditable) addPlaceholder(c);
            if (isOff(c)) { flush(); continue; }
            if (run.length && isFiller(c)) { run.push({ top: c, filler: true }); continue; }
            const text = lone(c);
            if (text) { run.push({ top: c, node: text, isPlain: isPlain(c, getComputedStyle(c)) }); continue; }
            flush();
            if (c.shadowRoot) watch(c.shadowRoot);
            scan(c);
        }
        flush();
    }

    const frames = new WeakSet();
    function frame(e) {
        const look = () => { try { if (e.contentDocument?.body) watch(e.contentDocument); } catch {} };
        // It can load another page later.
        if (!frames.has(e)) { frames.add(e); e.addEventListener('load', () => { if (!stopped) quietly(look); }); }
        look();
    }

    function add(parent, all) {
        while (all.length && (all[all.length - 1].filler || all[all.length - 1].top.nodeType === 3 && !all[all.length - 1].node.data.trim())) all.pop();
        const run = all.filter(r => !r.filler);
        if (!run.length || run.some(r => owner.has(r.node))) return;
        const pieces = run.map((r, i) => [r.top.nodeType === 1 && !r.isPlain ? i : -1, r.node.data.replace(UNSEEN, '').replace(/\s+/g, ' ')]);
        const text = pieces.map(p => p[1]).join('');
        // A full stop on its own, after a footnote, still has to go with the language.
        if (!LETTER.test(text) && !/^\s*[\u3001\u3002\uff08\uff09\uff0c\uff0e\uff1a\uff1b]+\s*$/.test(text)) return;
        const seg = { id: next++, parent, run, order: all.map(r => r.top), pieces, values: run.map(r => r.node.data), state: 0, out: null, added: [], key: JSON.stringify(pieces) };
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
        // Comments in between are no reason to move anything.
        const after = n => { let x = n.nextSibling; while (x && x !== end && x.nodeType === 8) x = x.nextSibling; return x; };
        let before = end;
        for (const n of list.slice().reverse()) { if (n.parentNode !== parent || n.nextSibling !== before && after(n) !== before) parent.insertBefore(n, before); before = n; }
    }

    const isBlock = e => !getComputedStyle(e).display.startsWith('inline');
    const BIG = /[\u3040-\u30ff\u3400-\u9fff\uac00-\ud7af]/, WORD = /[\p{L}\p{N}]/u;

    // The letter right before or after a text in the same line, when no space is between them.
    function beside(node, isBefore) {
        const to = isBefore ? 'previousSibling' : 'nextSibling';
        let n = node, isInside = false;
        for (let i = 0; i < 40; i++) {
            while (!n[to]) {
                n = n.parentNode;
                if (!n || n.nodeType !== 1) return null;
                const s = getComputedStyle(n);
                if (!s.display.startsWith('inline') || !isBare(s) || /^SU[BP]$/.test(n.tagName) || s.verticalAlign === 'super') return null;
                if (s.display !== 'inline') isInside = true;
            }
            n = n[to];
            if (n.nodeType === 8) continue;
            if (n.nodeType === 1) {
                if (n.tagName === 'WBR') continue;
                const s = getComputedStyle(n);
                if (s.display === 'none') continue;
                if (n.tagName === 'BR' || !s.display.startsWith('inline') || !isBare(s) || SKIP.has(n.tagName) || n.tagName === 'IMG' || n.tagName === 'svg') return null;
            }
            const text = n.textContent;
            if (!text) continue;
            const c = isBefore ? text.at(-1) : text[0];
            return /\s/.test(c) ? null : { c, isInside, node: n };
        }
        return null;
    }

    function show(seg) {
        if (seg.isShown || !seg.out) return;
        if (seg.isPlaceholder) { seg.shown = seg.out.map(p => p[1]).join(''); seg.parent.placeholder = seg.shown; seg.isShown = true; return; }
        measure(seg);
        const spare = seg.run.filter(r => r.top.nodeType === 3), list = [], end = seg.order[seg.order.length - 1].nextSibling;
        const whole = seg.out.map(p => p[1]).join('').trim(), a = whole[0] || '', z = whole.at(-1) || '';
        let lead = /^\s/.test(seg.values[0]) ? ' ' : '', trail = /\s$/.test(seg.values[seg.values.length - 1]) ? ' ' : '';
        if (!lead && (WORD.test(a) || a === '(') && !BIG.test(a)) {
            const b = beside(seg.order[0], true);
            if (b && (WORD.test(b.c) || '.,!?:;)]\u3002\u3001'.includes(b.c))) lead = b.isInside ? '\u00a0' : ' ';
        }
        if (!trail && (WORD.test(z) || '.,!?:;)'.includes(z)) && !BIG.test(z)) {
            const b = beside(seg.order[seg.order.length - 1], false);
            // A text of ours sees to its own space.
            if (b && WORD.test(b.c) && !BIG.test(b.c)) { let t = b.node; while (t && t.nodeType === 1) t = t.firstChild; if (!t || !owner.has(t)) trail = b.isInside ? '\u00a0' : ' '; }
        }
        seg.added = [];
        seg.out.forEach(([id, text], i) => {
            if (i === 0) text = lead + text;
            if (i === seg.out.length - 1) text += trail;
            if (id >= 0) { const r = seg.run[id]; r.node.data = r.shown = text; list.push(r.top); return; }
            const r = spare.shift();
            if (r) { r.node.data = r.shown = text; list.push(r.top); }
            else { const n = seg.parent.ownerDocument.createTextNode(text); owner.set(n, seg); seg.added.push(n); list.push(n); }
        });
        const used = new Set(list);
        for (const r of seg.run) if (!used.has(r.top)) { r.node.data = r.shown = ''; }
        for (const n of seg.order) if (!used.has(n)) list.push(n);
        arrange(seg.parent, list, end);
        // Empty pieces that pull a Japanese full stop into the margin would put our lines off centre.
        for (const n of seg.order) if (n.nodeType === 1 && !n.firstChild && n.tagName === 'SPAN') { const m = getComputedStyle(n); if (parseFloat(m.marginLeft) || parseFloat(m.marginRight)) style(n, 'display', 'none'); }
        const s = getComputedStyle(seg.parent);
        // Pages in languages without spaces often let a line end anywhere, even inside a word.
        if (s.wordBreak === 'break-all') { style(seg.parent, 'wordBreak', 'normal'); style(seg.parent, 'overflowWrap', 'anywhere'); }
        // Words that were kept on one line are longer now.
        if (seg.run.length > 1 && s.whiteSpace !== 'nowrap') for (const r of seg.run) if (r.top.nodeType === 1 && getComputedStyle(r.top).whiteSpace === 'nowrap') { style(r.top, 'whiteSpace', 'normal'); if (r.isPlain) style(r.top, 'display', 'inline'); }
        seg.isShown = true;
    }

    function hide(seg) {
        if (!seg.isShown) return;
        mend(seg, true);
        seg.isShown = false;
        if (seg.isPlaceholder) { if (seg.parent.placeholder === seg.shown) seg.parent.placeholder = seg.values[0]; return; }
        const tops = seg.order.filter(n => n.parentNode === seg.parent);
        const all = new Set([...tops, ...seg.added.filter(n => n.parentNode === seg.parent)]);
        let end = null;
        for (const n of all) if (!all.has(n.nextSibling)) { end = n.nextSibling; break; }
        seg.run.forEach((r, i) => { if (r.node.data === r.shown) r.node.data = seg.values[i]; });
        if (tops.length > 1) arrange(seg.parent, tops, end);
        for (const n of seg.added) n.remove();
        seg.added = [];
        unstyle(seg.parent);
        for (const n of seg.order) if (n.nodeType === 1) unstyle(n);
        for (const b of seg.boxes || []) unstyle(b);
    }

    // Styles of ours, each with what the page had.
    function style(e, key, value) {
        if (!looks.has(e)) looks.set(e, { all: e.getAttribute('style'), was: {} });
        const look = looks.get(e), was = look.was;
        if (!(key in was)) was[key] = [e.style[key], value];
        e.style[key] = value;
        was[key][1] = e.style[key];
        look.now = e.getAttribute('style');
    }
    function unstyle(e) {
        const look = looks.get(e);
        if (!look) return;
        looks.delete(e);
        if (e.getAttribute('style') === look.now) { if (look.all === null) e.removeAttribute('style'); else e.setAttribute('style', look.all); return; }
        for (const [k, [old, ours]] of Object.entries(look.was)) if (e.style[k] === ours) e.style[k] = old;
    }

    // Translations can be longer than what they replace. Where that would push a headline into the
    // picture above, or cut a button's label, the letters get a little smaller.
    let before = new Map();
    function size(b) { const s = getComputedStyle(b); return { h: b.offsetHeight, wide: b.clientWidth > 0 && b.scrollWidth > b.clientWidth + 1, tall: s.overflowY !== 'visible' && b.scrollHeight > b.clientHeight + 2, font: parseFloat(s.fontSize), s }; }
    function measure(seg) {
        if (seg.isPlaceholder) return;
        if (!seg.boxes) {
            let b = seg.parent;
            while (b.parentElement && getComputedStyle(b).display === 'inline') b = b.parentElement;
            seg.boxes = [b];
            for (let p = b.parentElement, i = 0; p && i < 5; p = p.parentElement, i++) if (getComputedStyle(p).overflowX === 'hidden' && p.offsetHeight < 120) { seg.boxes.push(p); break; }
        }
        for (const b of seg.boxes) if (!before.has(b)) before.set(b, { ...size(b), text: seg.boxes[0] });
    }
    function fit() {
        let left = [...before].filter(([b, m]) => m.h > 0 && b.isConnected);
        before = new Map();
        for (const k of [0.92, 0.85, 0.78, 0.72, 0]) {
            left = left.filter(([b, m]) => {
                const now = size(b);
                if (now.s.textOverflow === 'ellipsis' || now.s.webkitLineClamp !== 'none') return false;
                return m.font >= 26 && now.h > m.h * 1.15 || now.wide && !m.wide || now.tall && !m.tall && m.h < 120;
            });
            if (!left.length) return;
            for (const [b, m] of left) {
                if (k) style(b, 'fontSize', m.font * k + 'px');
                else if (m.tall !== true && m.h < m.font * 2.4 && getComputedStyle(b).overflowY !== 'visible') {
                    // One line, and the rest would be cut off below it.
                    const t = m.text;
                    style(b, 'fontSize', m.font + 'px'); style(t, 'whiteSpace', 'nowrap'); style(t, 'textOverflow', 'ellipsis');
                    if (isBlock(t)) style(t, 'overflow', 'hidden');
                } else if (getComputedStyle(b).overflowX === 'hidden' && isBlock(b)) style(b, 'textOverflow', 'ellipsis');
            }
        }
    }

    function drop(seg) {
        if (!segs.delete(seg.id)) return;
        if (seg.isShown) isLost = true;
        hide(seg);
        for (const r of seg.run) owner.delete(r.node);
        if (seg.isPlaceholder) owner.delete(seg.parent);
    }

    // A page that writes a text again gets its translation back before the next picture is drawn.
    let isLost = false, isComing = false;
    const observer = new MutationObserver(records => {
        note(records);
        if (!isLost || isComing || stopped || peeking) return;
        isComing = true;
        requestAnimationFrame(() => { isComing = isLost = false; if (!stopped && !peeking) quietly(() => { clean(); fit(); }); });
    });
    const options = { subtree: true, childList: true, characterData: true, attributes: true, attributeFilter: ['placeholder', 'contenteditable'] };
    // Pages put a marker into the text when it is clicked or copied and take it out again, which
    // leaves our text in two halves. It is kept and put together again, or it would have to be
    // translated once more. nil: something else happened to the text.
    function halves(seg, r) {
        const start = r.node.data;
        if (!r.shown || !r.shown.startsWith(start) || r.node.parentNode === null) return null;
        let all = start, rest = [], isApart = false;
        for (let n = r.node.nextSibling; n && all.length < r.shown.length; n = n.nextSibling) {
            if (n.nodeType === 1 && !n.textContent && !owner.has(n)) { isApart = true; continue; }
            if (n.nodeType !== 3 || owner.has(n) && !(owner.get(n) === seg && !seg.added.includes(n) && !seg.run.some(x => x.node === n))) return null;
            rest.push([n, all.length]); all += n.data;
        }
        return all === r.shown && rest.length ? { rest, isApart } : null;
    }
    function mend(seg, isForced) {
        if (!seg.isShown || seg.isPlaceholder) return;
        for (const r of seg.run) {
            if (r.node.data === r.shown) continue;
            const found = halves(seg, r);
            if (!found) continue;
            // Nobody else is to take the second half for a new text.
            for (const [n] of found.rest) owner.set(n, seg);
            if (found.isApart && !isForced) continue;
            const s = r.node.ownerDocument.getSelection(), at = s && s.rangeCount ? [s.anchorNode, s.anchorOffset, s.focusNode, s.focusOffset] : null;
            const isIn = at && [0, 2].some(i => at[i] === r.node || found.rest.some(x => x[0] === at[i]));
            r.node.data = r.shown;
            for (const [n, from] of found.rest) { owner.delete(n); n.remove(); if (at) for (const i of [0, 2]) if (at[i] === n) { at[i] = r.node; at[i + 1] += from; } }
            try { if (isIn && at[0].isConnected && at[2].isConnected) s.setBaseAndExtent(...at); } catch {}
        }
    }
    const isKept = seg => isSame(seg) || seg.isShown && !seg.isPlaceholder && seg.parent.isConnected
        && seg.run.every(r => r.top.parentNode === seg.parent && (r.node.data === r.shown || halves(seg, r)));
    function note(records) {
        const halved = new Set();
        for (const r of records) if (r.type === 'childList' && r.target.isConnected) for (const c of r.target.childNodes) { const seg = owner.get(c); if (seg && seg.isShown && !halved.has(seg) && !isSame(seg)) { halved.add(seg); mend(seg); } }
        for (const r of records) {
            const t = r.target;
            if (r.attributeName === 'contenteditable') { if (t.isContentEditable) release(t); else dirty.add(t); continue; }
            if (r.type === 'childList') {
                for (const n of r.removedNodes) { const seg = owner.get(n); if (!seg || n.parentNode === seg.parent) continue; if (!(seg.added || []).includes(n) && isKept(seg)) { if (!seg.run.some(x => x.top === n)) owner.delete(n); } else { drop(seg); dirty.add(t); } }
                if (r.addedNodes.length) { const seg = [...t.childNodes].map(c => owner.get(c)).find(Boolean); if (seg && seg.isShown && !isKept(seg)) drop(seg); dirty.add(t); }
                continue;
            }
            const seg = owner.get(t);
            if (seg) { if (isKept(seg)) continue; drop(seg); dirty.add(seg.parent); }
            else dirty.add(t.nodeType === 3 ? t.parentNode : t);
        }
    }
    // What someone is about to type in has to be the page's own text.
    function release(e) { for (const seg of [...segs.values()]) if (e.contains(seg.parent) || seg.run.some(r => e.contains(r.node))) drop(seg); }
    function guard(event) {
        const e = event.composedPath()[0], doc = e?.ownerDocument || e;
        if (doc?.designMode === 'on') { if (doc.documentElement) quietly(() => release(doc.documentElement)); }
        else if (e?.isContentEditable) { let top = e; while (top.parentElement?.isContentEditable) top = top.parentElement; quietly(() => release(top)); }
    }
    // A page may read a text when it is clicked, to put it in a field or save it. It gets its own
    // text to read, and the translation is back before anything is drawn.
    function lend(event) {
        if (stopped || peeking) return;
        const isClick = ['click', 'dblclick', 'submit'].includes(event.type);
        let e = event.composedPath()[0], near = [];
        if (event.type === 'keydown' && (event.metaKey || event.ctrlKey || event.isComposing || !(event.key.length === 1 || event.key === 'Enter' || event.key === 'F2') || event.key === ' ' || e?.isContentEditable || /^(INPUT|TEXTAREA|SELECT)$/.test(e?.tagName))) return;
        if (e?.nodeType === 3) e = e.parentElement;
        if (!e || e.nodeType !== 1) return;
        const doc = e.ownerDocument, picked = doc.getSelection(), hasPicked = !!picked && picked.rangeCount > 0 && !picked.isCollapsed;
        // Someone is only selecting words: nothing in the page reads them, and they must stay still.
        if (['pointerdown', 'mousedown', 'mouseup', 'contextmenu'].includes(event.type) || event.type === 'click' && hasPicked) {
            const cursor = (doc.defaultView || window).getComputedStyle(e).cursor;
            if ((cursor === 'auto' || cursor === 'text') && !e.closest('a,button,label,summary,[onclick],[draggable=true],[role=button],[role=link],[role=option],[role=menuitem],[role=tab]')) return;
        }
        const shown = [...segs.values()].filter(s => s.isShown);
        // A button can read a text far away from it, so all are given back where that is quick.
        if (shown.length <= (isClick ? 1500 : 500)) near = shown;
        else for (let up = e, i = 0; up && i < 12; up = up.parentElement || up.getRootNode().host, i++) {
            const inside = shown.filter(s => up.contains(s.parent) || s.run.some(r => up.contains(r.node)));
            near = [...new Set([...near, ...inside])];
            if (inside.length > 200) break;
        }
        if (!near.length) return;
        const selection = picked, at = hasPicked ? [selection.anchorNode, selection.anchorOffset, selection.focusNode, selection.focusOffset] : null;
        quietly(() => near.forEach(hide));
        let isBack = false;
        const back = () => {
            if (isBack || stopped || peeking) return;
            isBack = true;
            quietly(() => {
                const again = near.filter(s => {
                    if (!segs.has(s.id) || s.isShown) return false;
                    if (isSame(s) && !isWithinOff(s.parent)) return true;
                    const p = s.parent; drop(s); dirty.add(p); return false;
                });
                present(again);
            });
            try { if (at && at[0].isConnected && at[2].isConnected) selection.setBaseAndExtent(...at); } catch {}
        };
        // Where a press decides what gets selected, the translation has to be back before that.
        if (!isClick) (e.ownerDocument.defaultView || window).addEventListener(event.type, back, { once: true });
        // Right after the page's own handlers, and at the latest before the next picture is drawn.
        const next = new MessageChannel();
        next.port1.onmessage = () => { next.port1.close(); back(); };
        next.port2.postMessage(0);
        (e.ownerDocument.defaultView || window).requestAnimationFrame(back);
    }
    function listen(doc) {
        for (const kind of ['focusin', 'keydown', 'beforeinput', 'paste', 'drop']) doc.addEventListener(kind, guard, true);
        for (const kind of ['click', 'dblclick', 'submit', 'pointerdown', 'mousedown', 'mouseup', 'contextmenu', 'keydown']) (doc.defaultView || doc).addEventListener(kind, lend, true);
    }

    // The page's own changes are looked at first, then ours are not reported.
    function quietly(work) { note(observer.takeRecords()); try { work(); } finally { observer.takeRecords(); } }
    function watch(root) { if (roots.has(root)) return; roots.add(root); if (root.nodeType === 9) listen(root); observer.observe(root, options); scan(root.body || root); }

    function clean() {
        const now = [...dirty]; dirty = new Set();
        for (const n of now) {
            if (!n || !n.isConnected) continue;
            // An inline element belongs to the sentence around it.
            let e = n;
            while (e.nodeType === 1 && e.parentNode?.nodeType === 1 && getComputedStyle(e).display === 'inline') e = e.parentNode;
            for (const c of e.childNodes) { const seg = owner.get(c); if (seg && !isKept(seg)) drop(seg); }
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

    function present(all) { const now = [...all].filter(s => s.out && !s.isShown); now.forEach(measure); now.forEach(show); fit(); }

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
        take(limit, page) {
            alive = Date.now(); if (stopped) { stopped = false; quietly(() => present(segs.values())); }
            // Whoever asks doesn't know this page (any more), so nothing is on its way.
            if (page !== token) for (const s of segs.values()) if (s.state === 1) s.state = 0;
            if (document.designMode === 'on') quietly(() => release(document.documentElement));
            else quietly(() => { clean(); fit(); });
            const open = [...segs.values()].filter(s => s.state === 0).map(s => [place(s), s]).sort((a, b) => a[0] - b[0]);
            const now = open.slice(0, limit);
            for (const [, s] of now) s.state = 1;
            return JSON.stringify({ page: token, origin: location.origin === 'null' ? location.href : location.origin, language: language(), left: open.length - now.length,
                visible: [...segs.values()].filter(s => s.state === 1 && place(s) < 1).length, isHidden: document.hidden,
                items: now.map(([at, s]) => ({ id: s.id, isVisible: at < 1, pieces: s.pieces.map(p => ({ id: p[0], text: p[1] })) })) });
        },
        // answers: [[id, [[piece, text], …] or null], …]
        put(page, answers) {
            alive = Date.now();
            if (page !== token) return 'other';
            quietly(() => {
                // Everything is measured first, so the page is laid out once and not for every text.
                if (!peeking) for (const [id, out] of answers) { const seg = segs.get(id); if (seg && out && !seg.isShown) measure(seg); }
                for (const [id, out] of answers) {
                const seg = segs.get(id); if (!seg) continue;
                if (known.size > 20000) known.clear();
                known.set(seg.key, out); seg.state = 2;
                if (!isSame(seg)) { const p = seg.parent; drop(seg); dirty.add(p); continue; }
                hide(seg); seg.out = out; if (out && !peeking) show(seg);
                }
                fit();
            });
            return 'ok';
        },
        peek(on) { alive = Date.now(); peeking = on; quietly(() => on ? segs.forEach(hide) : present(segs.values())); return 'ok'; },
        stop() {
            stopped = true;
            quietly(() => { segs.forEach(hide); for (const e of [...looks.keys()]) unstyle(e); before.clear(); });
            return 'ok';
        },
    };
    // Left alone (another tab, translating switched off, or Pocketknife quit): show the original.
    setInterval(() => { if (!stopped && Date.now() - alive > 4000) window[K].stop(); }, 1000);
    watch(document);
    """#
}
