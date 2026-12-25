// Alex's words, and the quoted mail that goes with them. Everything that leaves here has been through clean().
(() => {
const post = (type, x = {}) => webkit.messageHandlers.mail.postMessage({ type, ...x });
const KEEP = new Set('A B BLOCKQUOTE BR CENTER CODE DEL DIV EM FONT H1 H2 H3 H4 H5 H6 HR I IMG LI OL P PRE S SPAN STRIKE STRONG SUB SUP TABLE TBODY TD TFOOT TH THEAD TR U UL'.split(' '));
const DROP = new Set('SCRIPT NOSCRIPT IFRAME FRAME FRAMESET OBJECT EMBED APPLET LINK META BASE TITLE TEMPLATE SVG MATH AUDIO VIDEO SOURCE TRACK CANVAS INPUT BUTTON SELECT TEXTAREA OPTION DIALOG PORTAL SLOT STYLE'.split(' '));
const ATTRS = new Set('align valign bgcolor width height colspan rowspan border cellpadding cellspacing color face size alt start type'.split(' '));
const PROPS = /^(color|background-color|font-(family|size|weight|style)|text-(align|indent|wrap-mode|decoration(-line|-color|-style)?)|line-height|white-space(-collapse)?|vertical-align|(margin|padding)-(top|right|bottom|left)|border-(top|right|bottom|left)-(width|style|color)|border-collapse|border-spacing|width|list-style-type|direction)$/;
const SIGNED = 'gmail_signature';
const own = document.getElementById('own'), fold = document.getElementById('fold'), frame = document.getElementById('frame'), shown = document.getElementById('shown').attachShadow({ mode: 'closed' });
let quote = { html: '', text: '' }, timer = 0;
const safe = s => { try { return decodeURIComponent(s); } catch { return s; } };
const esc = s => s.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;');
const lines = t => t.replace(/\r\n?/g, '\n').split('\n').map(l => `<div>${l.trim() ? esc(l).replace(/\t/g, '    ').replace(/ {2}/g, ' &nbsp;').replace(/^ /, '&nbsp;') : '<br>'}</div>`).join('');

/// A style sheet can't come along, so the paragraph spacing it gave is written onto each paragraph first.
function spacing(doc) {
  const sheets = [...doc.querySelectorAll('style')]; if (!sheets.length) return false;
  const host = document.createElement('div'), s = host.attachShadow({ mode: 'closed' }); host.style.cssText = 'position:absolute;left:-9999px;width:700px;contain:content;visibility:hidden';
  const copy = document.importNode(doc.body, true), box = document.createElement('div'); box.append(...copy.childNodes);
  for (const x of sheets) { const c = document.createElement('style'); c.textContent = x.textContent; s.append(c); }
  s.append(box); document.body.append(host);
  const a = doc.body.querySelectorAll('p,li,ul,ol'), b = box.querySelectorAll('p,li,ul,ol');
  if (a.length === b.length) a.forEach((n, i) => { const c = getComputedStyle(b[i]); for (const p of ['margin-top', 'margin-bottom']) if (!n.style.getPropertyValue(p)) n.style.setProperty(p, c.getPropertyValue(p)); });
  host.remove(); return true;
}
/// `web` keeps pictures that live on the web. `id` is the message its own pictures belong to.
function clean(nodes, id, web) {
  const root = document.createElement('div'), lost = new Set(); root.append(...nodes);
  for (const n of [...root.querySelectorAll('*')]) {
    if (!root.contains(n)) continue;
    const tag = n.tagName.toUpperCase();
    if (DROP.has(tag)) { if (!['META', 'TITLE', 'LINK', 'BASE', 'STYLE'].includes(tag)) lost.add('a form, video or other active part'); n.remove(); continue; }
    if (!KEEP.has(tag) || n.namespaceURI !== 'http://www.w3.org/1999/xhtml') { n.replaceWith(...n.childNodes); continue; }
    const href = n.getAttribute('href') || '', src = (n.getAttribute('src') || '').trim(), signed = n.classList.contains(SIGNED);
    for (const a of [...n.attributes]) if (a.name !== 'style' && !ATTRS.has(a.name.toLowerCase())) n.removeAttribute(a.name);
    if (signed) n.className = SIGNED;
    if (n.hasAttribute('style')) {
      const keep = []; for (const p of [...n.style]) { const v = n.style.getPropertyValue(p); if (PROPS.test(p) && !/url\(|image|expression|var\(|calc|(^|[^\w])-\d/i.test(v) && !(p === 'font-size' && /^0/.test(v))) keep.push([p, v]); }
      n.removeAttribute('style'); for (const [p, v] of keep) n.style.setProperty(p, v);
    }
    if (tag === 'A' && /^\s*(https?:|mailto:)/i.test(href)) n.setAttribute('href', href.trim());
    if (tag === 'IMG') {
      if (/^cid:/i.test(src) && id) { n.dataset.cid = safe(src.slice(4)); n.src = 'mailimg://cid/' + encodeURIComponent(id) + '/' + encodeURIComponent(n.dataset.cid); }
      else if (web && /^https?:\/\//i.test(src)) n.dataset.web = src;
      else { const alt = n.getAttribute('alt'); if (+n.getAttribute('width') > 2 || !n.hasAttribute('width')) lost.add('a picture'); n.replaceWith(alt ? `[${alt}]` : ''); }
    }
  }
  // Nobody sees a comment here, so none goes along.
  const all = document.createNodeIterator(root, NodeFilter.SHOW_COMMENT); for (let n; (n = all.nextNode());) n.remove();
  return { root, lost };
}
/// The signature keeps its mark, so Gmail and this app can tell it from the words. A quote loses every mark.
function out(root) {
  const c = root.cloneNode(true);
  for (const n of c.querySelectorAll('*')) { const signed = root === own && n.classList.contains(SIGNED); n.removeAttribute('class'); if (signed) n.className = SIGNED; if (n.dataset.cid) n.setAttribute('src', 'cid:' + n.dataset.cid); if (n.dataset.web) n.setAttribute('src', n.dataset.web); delete n.dataset.cid; delete n.dataset.web; }
  return c.innerHTML;
}
/// Dark text on a dark page can't be read, so it's shown light here, and the other way round on a light page. What is sent keeps its own colour.
function readable() {
  const painted = n => { for (; n && n !== own; n = n.parentElement) { const b = rgb(getComputedStyle(n).backgroundColor); if ((b[3] ?? 1) > .5 && Math.max(...b.slice(0, 3)) < 170) return true; } return false; };
  const rgb = s => (s.match(/[\d.]+/g) || []).map(Number), grey = ([r, g, b]) => Math.max(r, g, b) - Math.min(r, g, b) < 40;
  const plan = [];
  for (const n of own.querySelectorAll('*')) { const s = getComputedStyle(n), c = rgb(s.color), b = rgb(s.backgroundColor); if (grey(c) && c[0] < 110) n.classList.add('k'); if ((b[3] ?? 1) > .1 && grey(b) && b[0] > 225) n.classList.add('w'); if (grey(c) && c[0] > 170) plan.push([n, painted(n)]); }
  // Words on a dark box stay light, also when they only took that from text that's shown dark now.
  for (const [n, box] of plan) if (!box) n.classList.add('h'); else if (n.parentElement.closest('.h')) n.classList.add('p');
}
const words = n => { const h = document.createElement('div'); h.style.cssText = 'position:absolute;left:-9999px;width:700px;contain:content'; h.append(n.cloneNode(true)); document.body.append(h); const t = h.innerText; h.remove(); return t.replace(/ /g, ' ').replace(/\n{3,}/g, '\n\n').trim(); };
function setQuote(html, text) {
  quote = { html, text }; fold.hidden = !html; frame.hidden = true;
  const t = document.createElement('template'); t.innerHTML = html; for (const i of t.content.querySelectorAll('img')) { const s = i.getAttribute('src') || ''; i.removeAttribute('src'); if (current && /^cid:/.test(s)) i.setAttribute('src', 'mailimg://cid/' + encodeURIComponent(current) + '/' + encodeURIComponent(s.slice(4))); }
  const st = document.createElement('style'); st.textContent = '*{color:inherit!important;background:none!important;max-width:100%}'; shown.replaceChildren(st, t.content);
}
let current = '';
const value = () => ({ html: out(own), text: own.innerText.replace(/ /g, ' ').replace(/\n+$/, ''), quoteHTML: quote.html, quoteText: quote.text, said: said() });
/// Whether there's anything here besides the signature.
function said() { if (made && touchedUp(made)) return true; const c = own.cloneNode(true); c.querySelectorAll('.' + SIGNED).forEach(n => n.remove()); return !!c.textContent.trim() || !!c.querySelector('img,hr,table'); }
function signature(html) {
  if (!html) return null;
  const c = clean([...new DOMParser().parseFromString(html, 'text/html').body.childNodes], '', false).root; if (!c.textContent.trim()) return null;
  const d = document.createElement('div'); d.className = SIGNED; d.append(...c.childNodes); return d;
}
/// The signature as the app put it in. Alex can type in it, and then it's his work like any other words.
let made = null;
const signed = () => [...own.querySelectorAll('.' + SIGNED)];
/// Return inside a signature can leave two of them, so they count together.
function touchedUp(as) { const l = signed(), t = n => n.textContent.replace(/\s+/g, ' ').trim(), pics = n => n.querySelectorAll('img').length; return l.length > 0 && (l.map(t).join(' ').trim() !== (as ? t(as) : '') || l.reduce((a, n) => a + pics(n), 0) !== (as ? pics(as) : 0)); }
const gap = () => { const d = document.createElement('div'); d.append(document.createElement('br')); return d; };

const blank = n => n.nodeType === 8 || (!n.textContent.trim() && !(n.nodeType === 1 && (/^(IMG|HR|TABLE)$/.test(n.tagName) || n.querySelector('img,hr,table'))));
/// The "On ... wrote:" line just above a quote, or nothing.
function credit(q) {
  const lead = [];
  for (let n = q.previousSibling, t = ''; n && lead.length < 8; n = n.previousSibling) {
    lead.unshift(n); t = (n.textContent + t).trim();
    if (t && (t.length > 400 || !/(wrote|écrit)\s*:$/i.test(t))) break;
    if (/^(On|Le)\s[^]{5,}:$/.test(t)) return lead;
  }
  return null;
}
/// Separates Alex's words from the quoted mail at the end of a draft. Some tools put his signature below that quote. Here it goes back under his words, and `moved` says so.
function split(body) {
  // A quote can lose Gmail's mark when another editor saves it. The line above it still gives it away.
  const doc = body.ownerDocument, q = body.querySelector('.gmail_quote_container,.gmail_quote') || [...body.querySelectorAll('blockquote')].find(x => !x.parentElement.closest('blockquote') && credit(x)); if (!q) return {};
  const r = doc.createRange(); r.setStartAfter(q); r.setEndAfter(body.lastChild);
  const rest = r.cloneContents(), words = rest.textContent.trim(), moved = !!words || !!rest.querySelector('img');
  if (words) {
    const others = rest.cloneNode(true); others.querySelector('.gmail_signature')?.remove(); const t = others.textContent.trim();
    // Only a signature may follow: one Gmail marked, or a few words under two dashes. Anything else is Alex's, so nothing is folded.
    if (others.querySelector('img') || !(rest.querySelector('.gmail_signature') ? !t || t === '--' : /^--\s*\S/.test(t) && t.length < 200)) return { mixed: true };
    r.deleteContents();
  }
  const lead = credit(q), quote = doc.createElement('div');
  if (lead) { const d = doc.createElement('div'); d.append(...lead); quote.append(d); }
  if (q.tagName === 'BLOCKQUOTE') quote.append(q); else { quote.append(...q.childNodes); q.remove(); }
  while (body.lastChild && blank(body.lastChild)) body.lastChild.remove();
  if (words) {
    const trim = n => { while (n.firstChild && blank(n.firstChild)) n.firstChild.remove(); if (n.firstChild?.nodeType === 1) trim(n.firstChild); }; trim(rest);
    const gap = doc.createElement('div'); gap.append(doc.createElement('br')); body.append(gap, rest);
  }
  return { quote, moved };
}
/// Puts an agent's words in place of Alex's. A signature that's there already stays, all of it. `sign` is one to add.
function say(html, sign, none) {
  const had = signed().filter(n => !n.parentElement.closest('.' + SIGNED)), one = had.length ? null : signature(sign), s = none ? [] : had.length ? had : one ? [one] : [];
  own.replaceChildren(...clean([...new DOMParser().parseFromString(html, 'text/html').body.childNodes], '', false).root.childNodes);
  if (s.length) own.append(gap(), ...s); if (!own.firstChild) own.append(gap());
}
/// What would go with the old words though nobody asked for that. `mixed` means the quoted mail couldn't be told from them.
function atRisk(mixed) {
  const l = new Set(), c = own.cloneNode(true); c.querySelectorAll('.' + SIGNED).forEach(n => n.remove());
  if (c.querySelector('img')) l.add('a picture among the words'); if (mixed || /^\s*>/m.test(own.innerText)) l.add('quoted mail that is mixed with the words'); return l;
}
/// mode: 'new', 'edit' (an existing draft), 'reply' or 'forward'. Returns what can't be kept.
globalThis.composeOpen = d => {
  current = d.id || ''; let lost = new Set(), moved = false, mixed = false, kept = new Set();
  const doc = d.html != null ? new DOMParser().parseFromString(d.html, 'text/html') : null;
  if (d.mode === 'edit') {
    if (doc) {
      spacing(doc); const s = split(doc.body); moved = !!s.moved; mixed = !!s.mixed;
      if (s.quote) { const c = clean([...s.quote.childNodes], d.id, true), h = out(c.root).replace('<blockquote', '<blockquote class="gmail_quote"'); setQuote('<br><div class="gmail_quote">' + h + '</div>', d.quoteText || words(c.root)); } else setQuote('', '');
      // A style sheet inside the quoted mail only dresses the quote.
      if (doc.querySelector('style')) lost.add('a style sheet');
      // What the signature would lose matters also when the words around it are replaced.
      const g = [...doc.body.querySelectorAll('.' + SIGNED)]; kept = clean(g.map(n => n.cloneNode(true)), d.id, false).lost; if (g.length && lost.size) kept.add('a style sheet');
      const c = clean([...doc.body.childNodes], d.id, false); lost = new Set([...lost, ...c.lost]); own.replaceChildren(...c.root.childNodes);
    } else {
      const t = (d.text || '').replace(/\r\n?/g, '\n').replace(/\n+$/, ''), i = t.search(/^On .{5,200}wrote:\n>/ms), cut = i < 0 ? t.length : i;
      const say = t.slice(0, cut).replace(/\n+$/, ''), j = d.words == null || say.includes('\n>') ? -1 : say.search(/^-- ?$/m);
      // A signature in plain text has only its two dashes to tell it by.
      own.innerHTML = lines(j < 0 ? say : say.slice(0, j)); if (j >= 0) { const g = document.createElement('div'); g.className = SIGNED; g.innerHTML = lines(say.slice(j)); own.append(g); }
      if (i >= 0) setQuote('<div class="gmail_quote">' + lines(t.slice(cut)) + '</div>', t.slice(cut)); else setQuote('', '');
    }
    // What can't be kept of the old words doesn't matter once they're replaced. What was never only words does.
    if (d.words != null) { lost = new Set([...atRisk(mixed), ...(d.unsigned ? [] : kept)]); say(d.words, '', d.unsigned); }
  } else {
    if (d.mode === 'new' && d.text) own.innerHTML = lines(d.text.replace(/\s+$/, '')); else own.replaceChildren(gap());
    const s = signature(d.signature); if (s) { own.append(gap(), s); made = s.cloneNode(true); }
    if (d.words != null) say(d.words, d.signature);
    if (d.mode === 'new') setQuote('', '');
    else {
      let c; if (doc) { spacing(doc); c = clean([...doc.body.childNodes], d.id, d.mode === 'forward'); } else { const x = document.createElement('div'); x.innerHTML = lines(d.text || ''); c = { root: x }; }
      const inner = out(c.root), t = words(c.root);
      if (d.mode === 'forward') setQuote(`<div class="gmail_quote"><div class="gmail_attr">${d.head.map(esc).join('<br>')}<br><br></div>${inner}</div>`, d.head.join('\n') + '\n\n' + t);
      else setQuote(`<div class="gmail_quote"><div class="gmail_attr">${esc(d.head[0])}<br></div><blockquote class="gmail_quote" style="margin:0 0 0 .8ex;border-left:1px #ccc solid;padding-left:1ex">${inner}</blockquote></div>`, d.head[0] + '\n' + t.split('\n').map(l => '> ' + l).join('\n'));
    }
  }
  readable(); return { lost: [...lost], moved, ...value() };
};
globalThis.composeValue = value;
/// False when there's nothing more to scroll, so the email above can scroll instead.
globalThis.composeScroll = f => { const y = scrollY; scrollBy(0, innerHeight * f); return scrollY !== y; };
globalThis.composeFocus = () => { own.focus(); const r = document.createRange(); r.setStart(own.firstElementChild || own, 0); r.collapse(true); const s = getSelection(); s.removeAllRanges(); s.addRange(r); return true; };
/// The app hears at once that Alex has begun, so it doesn't put a newer draft in this one's place. The words follow when he pauses.
const tell = () => { if (timer) clearTimeout(timer); else post('touched'); timer = setTimeout(() => { timer = 0; post('changed', value()); }, 150); };
own.addEventListener('input', tell);
/// The editor is as tall as what's in it.
new ResizeObserver(() => post('height', { height: Math.ceil(document.body.getBoundingClientRect().height) })).observe(document.body);
fold.onclick = () => { frame.hidden = !frame.hidden; };

// ---- formatting. The buttons and boxes are outside the page, so the place Alex was at is remembered.
let place = null;
document.addEventListener('selectionchange', () => { const s = getSelection(); if (s.rangeCount && own.contains(s.anchorNode) && own.contains(s.focusNode)) { place = s.getRangeAt(0).cloneRange(); marks(); } });
function back() { own.focus(); if (!place || !own.contains(place.commonAncestorContainer)) return; const s = getSelection(); s.removeAllRanges(); s.addRange(place); }
const around = tag => { let n = place && place.commonAncestorContainer; if (n && n.nodeType !== 1) n = n.parentElement; n = n && n.closest(tag); return n && own.contains(n) && n !== own ? n : null; };
/// The link Alex is in, or has selected whole.
const linked = () => around('a') || (place && !place.collapsed && [...own.querySelectorAll('a')].find(a => place.intersectsNode(a) && a.textContent.trim() && a.textContent.trim() === place.toString().trim())) || null;
/// What's on where the cursor is, for the buttons.
let was = '';
function marks() {
  const on = ['bold', 'italic', 'underline'].filter(c => document.queryCommandState(c)), l = around('ol,ul'); if (l) on.push(l.tagName === 'UL' ? 'bullets' : 'numbers'); if (linked()) on.push('link');
  if (on.join() !== was) { was = on.join(); post('marks', { on }); }
}
const FORMAT = { bold: 'bold', italic: 'italic', underline: 'underline', bullets: 'insertUnorderedList', numbers: 'insertOrderedList' };
globalThis.composeFormat = c => { back(); document.execCommand(FORMAT[c]); marks(); tell(); return true; };
/// The address of the link Alex is in, and the words it would go on.
globalThis.composeLinked = () => ({ href: linked()?.getAttribute('href') || '', words: place ? place.toString() : '' });
/// An empty address takes the link away.
globalThis.composeLink = href => {
  back(); const a = linked(), s = getSelection();
  if (a && (!href || s.isCollapsed)) { if (href) { a.setAttribute('href', href); tell(); return true; } const r = document.createRange(); r.selectNodeContents(a); s.removeAllRanges(); s.addRange(r); document.execCommand('unlink'); }
  else if (href && (s.isCollapsed || !s.toString().trim())) document.execCommand('insertHTML', false, `<a href="${esc(href)}">${esc(href.replace(/^mailto:/, ''))}</a>&nbsp;`);
  else if (href) document.execCommand('createLink', false, href);
  marks(); tell(); return true;
};
/// A picture the app has already stored with the message.
globalThis.composePicture = (id, width) => { back(); document.execCommand('insertHTML', false, `<img data-cid="${esc(id)}" src="mailimg://cid/own/${encodeURIComponent(id)}" width="${width}" alt="picture">`); tell(); return value(); };
/// Changes the signature with the From address. With `add`, one goes in where there was none. One that Alex took out stays out.
/// One that Alex changed stays too, because the change is his. `was` is the signature the draft should have had.
globalThis.composeSignature = (html, add, was) => {
  const old = signed(), now = signature(html); if (old.length && touchedUp(made || signature(was))) return { ...value(), kept: true };
  if (old.length) { old.slice(1).forEach(n => n.remove()); if (now) old[0].replaceWith(now); else old[0].remove(); } else if (now && add) { if (!own.lastChild || !blank(own.lastChild)) own.append(gap()); own.append(now); }
  made = now && now.isConnected ? now.cloneNode(true) : null; readable(); return value();
};
/// Nothing can be changed while the message goes. Answers with what it says at that moment.
/// `quiet` leaves the keyboard where it is. Putting the cursor back would bring it here.
globalThis.composeFreeze = (on, quiet) => { own.contentEditable = on ? 'false' : 'true'; if (!on && !quiet && document.activeElement !== own) back(); return value(); };
own.addEventListener('keydown', e => {
  if (e.metaKey && !e.shiftKey && !e.altKey && !e.ctrlKey && 'biu'.includes(e.key)) { e.preventDefault(); composeFormat({ b: 'bold', i: 'italic', u: 'underline' }[e.key]); }
  // Tab moves a list item in or out, as in Gmail.
  if (e.key === 'Tab' && !e.metaKey && !e.altKey && !e.ctrlKey && around('li')) { e.preventDefault(); document.execCommand(e.shiftKey ? 'outdent' : 'indent'); tell(); }
});
/// Says whether a picture had to stay behind.
globalThis.composePaste = (html, text) => {
  const c = html ? clean([...new DOMParser().parseFromString(html, 'text/html').body.childNodes], '', false) : null, s = getSelection();
  if (/^https?:\/\/\S+$/i.test((text || '').trim()) && !s.isCollapsed && s.toString().trim() && own.contains(s.anchorNode)) document.execCommand('createLink', false, text.trim());
  else if (c && c.root.textContent.trim()) document.execCommand('insertHTML', false, out(c.root));
  else if (text) document.execCommand('insertHTML', false, text.includes('\n') ? lines(text) : esc(text));
  readable(); tell(); return !!c && c.lost.size > 0;
};
own.addEventListener('paste', e => {
  e.preventDefault(); const t = e.clipboardData, html = t.getData('text/html'), words = html && new DOMParser().parseFromString(html, 'text/html').body.textContent.trim();
  // A copied file or picture. The app reads it, because the page can't see where files are.
  if ([...t.items].some(i => i.kind === 'file') && !words) { post('files'); return; }
  if (composePaste(html, t.getData('text/plain'))) post('lost');
});
own.addEventListener('drop', e => { e.preventDefault(); const t = e.dataTransfer; if (t.getData('text/plain')) { own.focus(); composePaste(t.getData('text/html'), t.getData('text/plain')); } });
})();
