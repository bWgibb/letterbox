// Runs in its own script world. Mail has no scripts and cannot reach this code.
(() => {
const post = (type, x = {}) => webkit.messageHandlers.mail.postMessage({ type, ...x });
const el = (tag, cls, text) => { const e = document.createElement(tag); if (cls) e.className = cls; if (text != null) e.textContent = text; return e; };
const KEEP = new Set('A ABBR ADDRESS ARTICLE ASIDE B BIG BLOCKQUOTE BR CAPTION CENTER CITE CODE COL COLGROUP DD DEL DETAILS DFN DIV DL DT EM FIGCAPTION FIGURE FONT FOOTER H1 H2 H3 H4 H5 H6 HEADER HR I IMG INS KBD LI MAIN MARK NAV OL P PRE Q S SAMP SECTION SMALL SPAN STRIKE STRONG STYLE SUB SUMMARY SUP TABLE TBODY TD TFOOT TH THEAD TR TT U UL VAR WBR'.split(' '));
const DROP = new Set('SCRIPT NOSCRIPT IFRAME FRAME FRAMESET OBJECT EMBED APPLET LINK META BASE TITLE TEMPLATE SVG MATH AUDIO VIDEO SOURCE TRACK CANVAS INPUT BUTTON SELECT TEXTAREA OPTION DIALOG PORTAL SLOT'.split(' '));
const ATTRS = new Set('style class id align valign bgcolor width height colspan rowspan border cellpadding cellspacing color face size dir alt title start type lang nowrap'.split(' '));
let key = null, open = {}, folds = {}, spread = {}, people = {}, current = null;

function clean(html, m) {
  const doc = new DOMParser().parseFromString(html, 'text/html');
  const root = document.createElement('div'); let blocked = 0, cut = 0;
  for (const a of ['style', 'bgcolor', 'class']) if (doc.body.hasAttribute(a)) root.setAttribute(a, doc.body.getAttribute(a));
  for (const s of doc.head.querySelectorAll('style')) root.append(s);
  root.append(...doc.body.childNodes);
  const list = [...root.querySelectorAll('*')];
  for (const n of list) {
    if (!root.contains(n)) continue;
    const tag = n.tagName.toUpperCase();
    if (DROP.has(tag)) { if (!/^(META|TITLE|LINK|BASE|TEMPLATE|SCRIPT|NOSCRIPT)$/.test(tag)) cut++; n.remove(); continue; }
    if (!KEEP.has(tag) || n.namespaceURI !== 'http://www.w3.org/1999/xhtml') { n.replaceWith(...n.childNodes); continue; }
    if (tag === 'STYLE') { n.textContent = n.textContent.replace(/@import[^;]*;?/gi, '').replace(/@font-face\s*{[^}]*}/gi, '').replace(/url\s*\([^)]*\)/gi, 'none').replace(/(^|[\s,}])(html|body)(?=[\s,{.:#>])/gi, '$1.mailbody'); for (const a of [...n.attributes]) if (a.name !== 'media') n.removeAttribute(a.name); continue; }
    const href = tag === 'A' && n.getAttribute('href'), src = tag === 'IMG' && (n.getAttribute('src') || '').trim();
    for (const a of [...n.attributes]) if (!ATTRS.has(a.name.toLowerCase())) n.removeAttribute(a.name);
    if (/url\s*\(|position|expression|image-set/i.test(n.getAttribute('style') || '')) {
      for (const p of [...n.style]) if (/url\(|image-set/i.test(n.style.getPropertyValue(p)) || p === 'position') n.style.removeProperty(p);
    }
    if (href && /^\s*(https?:|mailto:)/i.test(href)) { n.dataset.href = href.trim(); n.classList.add('mail-link'); }
    if (tag === 'IMG') {
      if (/^data:image\/(png|jpe?g|gif|webp);/i.test(src)) n.src = src;
      else if (/^cid:/i.test(src)) n.src = 'mailimg://cid/' + encodeURIComponent(m.id) + '/' + encodeURIComponent(decodeURIComponentSafe(src.slice(4)));
      else if (/^(https?:)?\/\//i.test(src)) {
        const w = parseInt(n.getAttribute('width')), h = parseInt(n.getAttribute('height'));
        if (w <= 2 || h <= 2) n.remove();               // tracking pixel, never loaded
        else if (m.images) n.src = 'mailimg://web/?m=' + encodeURIComponent(m.id) + '&u=' + encodeURIComponent(src.startsWith('//') ? 'https:' + src : src);
        else { blocked++; n.classList.add('mail-blocked'); }
      } else n.remove();
    }
  }
  root.classList.add('mailbody');
  return { root, blocked, cut };
}
function decodeURIComponentSafe(s) { try { return decodeURIComponent(s); } catch { return s; } }

// ---- fold quoted history and signatures
const QUOTE = '.gmail_quote_container,.gmail_quote,blockquote[type=cite],.yahoo_quoted,.protonmail_quote';
const REST = '#divRplyFwdMsg,#appendonsend,#x_divRplyFwdMsg,#OLK_SRC_BODY_SECTION,.moz-cite-prefix,div[style*="border-top:solid #E1E1E1" i],div[style*="border-top:solid #B5C4DF" i],div[style*="border-top: 1pt solid rgb(225, 225, 225)" i],div[style*="border-right:none" i][style*="border-top:solid" i]';
const SIG = '.gmail_signature,#Signature,#ms-outlook-mobile-signature,.gmail_signature_prefix';
function textBefore(root, n) { const r = document.createRange(); r.setStart(root, 0); r.setEndBefore(n); const f = r.cloneContents(); for (const s of f.querySelectorAll('style')) s.remove(); return f.textContent.trim(); }
// A separate part of the message is never folded away with the quoted text before it.
function hide(n) { if (n.nodeType === 1) { if (n.classList.contains('mail-part')) return; if (n.tagName !== 'STYLE') n.dataset.q = 1; } else if (n.nodeType === 3 && n.data.trim()) { const s = document.createElement('span'); s.dataset.q = 1; n.replaceWith(s); s.append(n); } }
function foldHTML(root, draft) {
  let did = false;
  // Everything in a draft is on view, except quoted mail at the very end, which is one click away.
  if (draft) { const q = root.querySelector('.gmail_quote_container,.gmail_quote'); if (!q || !textBefore(root, q)) return false; const r = document.createRange(); r.setStartAfter(q); r.setEndAfter(root.lastChild); if (r.toString().trim()) return false; hide(q); return true; }
  const rest = [...root.querySelectorAll(REST)].find(n => textBefore(root, n));
  if (rest) { for (let n = rest; n && n !== root; n = n.parentNode) { if (n === rest) hide(n); for (let s = n.nextSibling, t; s; s = t) { t = s.nextSibling; hide(s); } } did = true; }
  for (const q of root.querySelectorAll(QUOTE)) {
    if (q.closest('[data-q]') || /^\s*-{5,}\s*Forwarded message/i.test(q.textContent) || !textBefore(root, q)) continue;
    hide(q); did = true;
    const p = q.previousElementSibling; if (p && /(wrote|écrit)\s*:\s*$/i.test(p.textContent) && p.textContent.length < 300) hide(p);
  }
  for (const s of root.querySelectorAll(SIG)) if (!s.closest('[data-q]') && textBefore(root, s)) { hide(s); did = true; }
  return did;
}
function textBody(text, draft) {
  const root = el('div', 'mailbody plain'), lines = text.replace(/\r\n?/g, '\n').replace(/\s+$/, '').split('\n');
  let cut = lines.findIndex((l, i) => i > 0 && (/^-{3,}\s*Original Message/i.test(l) || /^_{20,}$/.test(l) || (/^From: /.test(l) && /^(Sent|Date|To): /m.test(lines.slice(i + 1, i + 4).join('\n'))) || (/^On .{5,}/.test(l) && /wrote:\s*$/.test(lines.slice(i, i + 3).join(' ').split('wrote:')[0] + (lines.slice(i, i + 3).join(' ').includes('wrote:') ? 'wrote:' : '')))));
  if (cut < 0) { let i = lines.length; while (i > 0 && (/^>/.test(lines[i - 1]) || !lines[i - 1].trim())) i--; if (i < lines.length && i > 0 && lines.slice(i).some(l => l[0] === '>')) cut = i; }
  if (cut > 0 && !lines.slice(0, cut).join('').trim()) cut = -1;
  if (draft && cut > 0 && lines.slice(cut).some(l => l.trim() && l[0] !== '>' && !/^On .{5,}|wrote:\s*$/.test(l))) cut = -1;
  const put = (s, q) => {
    const d = el('div'); if (q) d.dataset.q = 1; let last = 0;
    for (const m of s.matchAll(/\bhttps?:\/\/[^\s<>"]+[^\s<>".,;:!?)\]']/g)) { d.append(s.slice(last, m.index)); const a = el('a', 'mail-link', m[0]); a.dataset.href = m[0]; d.append(a); last = m.index + m[0].length; }
    d.append(s.slice(last)); root.append(d);
  };
  if (cut > 0) { put(lines.slice(0, cut).join('\n').replace(/\s+$/, '')); put(lines.slice(cut).join('\n'), true); } else put(lines.join('\n'));
  return { root, blocked: 0, folded: cut > 0 };
}

// ---- dark and light mode
const light = matchMedia('(prefers-color-scheme: light)');
const rgb = s => { const m = /rgba?\(([\d.]+),\s*([\d.]+),\s*([\d.]+)(?:,\s*([\d.]+))?/.exec(s); return m ? [+m[1], +m[2], +m[3], m[4] === undefined ? 1 : +m[4]] : [0, 0, 0, 0]; };
const hsl = ([r, g, b]) => { r /= 255; g /= 255; b /= 255; const x = Math.max(r, g, b), n = Math.min(r, g, b), d = x - n, l = (x + n) / 2; if (!d) return [0, 0, l]; const h = x === r ? ((g - b) / d + 6) % 6 : x === g ? (b - r) / d + 2 : (r - g) / d + 4; return [h * 60, d / (1 - Math.abs(2 * l - 1)), l]; };
function darken(host, root) {
  const all = [root, ...root.querySelectorAll('*')].filter(n => n.tagName !== 'STYLE').slice(0, 6000), width = host.clientWidth || 800;
  let painted = 0;
  for (const n of all) { if (n.closest('[data-q]')) continue; const c = rgb(getComputedStyle(n).backgroundColor); if (c[3] < .5) continue; const [, s, l] = hsl(c); if (l > .88 && s < .5 || l > .96) continue; const r = n.getBoundingClientRect(); if (r.width > width * .35 && r.height > 60) painted++; }
  if (painted) { host.classList.add('designed'); return; }
  if (light.matches) { brighten(host, all); return; }
  const marked = new Set();
  // Read every style first, then write, so the page is laid out once.
  const plan = all.map(n => { const s = getComputedStyle(n); return [n, rgb(s.color), rgb(s.backgroundColor)]; });
  for (const [n, c, b] of plan) {
    if (n.parentNode && marked.has(n.parentNode)) { marked.add(n); continue; }
    if (b[3] > .1) { const [, s, l] = hsl(b); if (s > .5 && l > .4 && l < .96) { n.style.setProperty('color', '#111', 'important'); marked.add(n); continue; } n.style.setProperty('background-color', 'transparent', 'important'); }
    if (n.classList.contains('mail-link')) continue;
    const [h, s, l] = hsl(c), grey = s < .25 || l < .12 || l > .92;
    n.style.setProperty('color', grey ? 'var(--text)' : `hsl(${h} ${Math.round(Math.min(s, .85) * 100)}% ${Math.round(Math.max(l, .68) * 100)}%)`, 'important');
  }
}
/// On a light page mail keeps its own colours. Only words that would disappear change, such as white ones written in a dark app.
function brighten(host, all) {
  const own = rgb(getComputedStyle(host).backgroundColor), page = own[3] > .5 ? own : [255, 255, 255, 1];
  const lum = c => { const [r, g, b] = c.map(v => (v /= 255) <= .03928 ? v / 12.92 : ((v + .055) / 1.055) ** 2.4); return .2126 * r + .7152 * g + .0722 * b; }, under = new Map();
  const plan = all.map(n => { const s = getComputedStyle(n), b = rgb(s.backgroundColor); under.set(n, b[3] > .5 ? b : under.get(n.parentNode) || page); return [n, s.color, parseFloat(s.fontSize)]; });
  // What's inside a changed part would take over its new colour, so it's given its own back.
  const changed = new Set();
  for (const [n, c, size] of plan) {
    const a = lum(under.get(n).slice(0, 3)), b = lum(rgb(c).slice(0, 3));
    if (size >= 6 && (Math.max(a, b) + .05) / (Math.min(a, b) + .05) < 2.5) { n.style.setProperty('color', a > .4 ? '#1d1f23' : '#fff', 'important'); changed.add(n); }
    else if (changed.has(n.parentNode)) n.style.setProperty('color', c, 'important');
  }
}
/// The system switched. Every card is built again, because its colours were worked out for the other one.
light.addEventListener('change', () => { const y = scrollY; for (const c of document.querySelectorAll('.card')) if (c.mail) redraw(c, c.mail); scrollTo(0, y); });
const SHADOW = `:host{display:block;color:var(--text)}:host(.designed){background:#fff;color:#222;border-radius:8px;padding:12px}
:host(:not(.designed)) .mailbody :not(pre,code,tt,kbd,samp){font-family:-apple-system,system-ui!important}.mailbody{font:13.5px/1.5 -apple-system,system-ui;overflow-wrap:break-word;min-width:0}:host(:not(.designed)) .mailbody{max-width:750px}.plain>div{white-space:pre-wrap}
:host(:not(.q)) [data-q]{display:none!important}img{max-width:100%;height:auto}.mail-blocked{display:inline-block;min-width:16px;min-height:16px;background:#8883;border-radius:4px}
.mail-link{color:var(--link)!important;text-decoration:underline;text-decoration-color:color-mix(in srgb,var(--link) 40%,transparent);cursor:pointer}:host(.designed) .mail-link{color:inherit!important}pre{white-space:pre-wrap}blockquote{margin-left:12px;padding-left:10px;border-left:2px solid var(--edge)}`;

// The files of an open email, on one row. What doesn't fit waits behind a button, which `fit` puts right once the row has a width.
function files(m) {
  const row = el('div', 'files'), rest = el('button', 'rest');
  for (const f of m.files) { const b = el('div', 'file'), s = el('button', '', '↓'); s.title = 'Save'; b.append(el('span', 'n', f.name), el('span', 's', f.size), s); b.title = f.name; b.onclick = e => post(e.target === s ? 'save' : 'preview', { id: m.id, part: f.part }); row.append(b); }
  rest.onclick = () => { spread[m.id] = !spread[m.id]; fit(row, m.id); };
  row.append(rest); return row;
}
function fit(row, id) {
  const all = [...row.querySelectorAll('.file')], rest = row.lastChild, gap = 8;
  // Wrapped, every file has its natural width.
  row.classList.add('all'); for (const f of all) f.hidden = false; rest.hidden = false; rest.textContent = `+${all.length - 1} more`;
  const room = row.clientWidth, wide = all.map(f => f.offsetWidth), button = rest.offsetWidth + gap;
  let used = wide.reduce((a, b) => a + b + gap, -gap), n = all.length;
  rest.hidden = used <= room || n < 2;
  if (rest.hidden) { row.classList.toggle('all', n < 2); return; }
  if (spread[id]) { rest.textContent = 'Show fewer'; return; }
  while (n > 1 && used + button > room) used -= wide[--n] + gap;
  all.forEach((f, i) => { f.hidden = i >= n; }); rest.textContent = `+${all.length - n} more`; row.classList.remove('all');
}
function fitAll() { for (const c of document.querySelectorAll('.card')) { const r = c.querySelector('.files'); if (r) fit(r, c.dataset.id); } }
// On a closed email, says how many files are inside. Clicking it opens the email with them in view.
function clip(m) { const b = el('button', 'clip', m.files.length); b.prepend(el('i')); b.title = m.files.map(f => f.name).join('\n'); return b; }
function toggle(c, m, e) { const on = c.classList.contains('closed'), n = (open[m.id] = on, redraw(c, m)); const f = e.target.closest('.clip') && n.querySelector('.files'); if (f && (n.getBoundingClientRect().top < 0 || f.getBoundingClientRect().bottom > innerHeight)) scrollTo(0, n.offsetTop - 12); }
function card(m) {
  const isOpen = open[m.id] ?? m.open, c = el('section', 'card' + (m.review ? ' review' : '') + (isOpen ? '' : ' closed') + (m.unread ? ' unread' : '')); c.dataset.id = m.id;
  c.mail = m; c.sig = sig(m, isOpen);
  const head = el('div', 'head'), face = el('div', 'face', m.initials); face.style.background = m.color;
  if (!isOpen && m.long) {
    const name = el('div', 'name', m.from), swap = el('div', 'swap'); name.title = m.from + ' to ' + m.to; c.classList.add('long');
    swap.append(el('div', 'first', m.snippet), el('div', 'told')); head.append(face, name, swap); if (m.files.length) head.append(clip(m)); head.append(el('div', 'when', m.when)); c.append(head); told(c, m.line);
    head.onclick = e => toggle(c, m, e);
    return c;
  }
  const who = el('div', 'who'); if (m.draft) { who.append(el('i', 'tag', m.tag || 'DRAFT')); if (m.due) who.append(el('span', '', 'for ' + m.due + (m.review ? '' : ', '))); } else who.append(el('b', '', m.from));
  // The bar under the email lists everyone a draft goes to.
  if (!(m.draft && m.review)) who.append(el('span', 'to', (m.draft ? 'to ' : ' to ') + m.to)); if (!isOpen) who.append(el('span', 'peek', m.snippet));
  head.append(face, who); if (!isOpen && m.files.length) head.append(clip(m)); head.append(el('div', 'when', m.when));
  head.onclick = e => { if (isOpen && e.target.closest('.face,.who b,.who .to')) addresses(); else if (!e.target.closest('.more')) toggle(c, m, e); };
  c.append(head);
  if (!isOpen) return c;
  if (!m.draft) for (const [k, t] of [['reply', 'Reply'], ['all', 'Reply all'], ['forward', 'Forward']]) { const b = el('button', 'more act ' + k); b.append(el('i')); b.title = t; b.ariaLabel = t; b.onclick = e => { e.stopPropagation(); post('write', { id: m.id, part: k }); }; head.append(b); }
  const more = el('button', 'more', '•••'); more.title = 'Show addresses'; head.append(more);
  if (m.exit) { const b = el('button', 'exit' + (m.exit.done ? ' done' : ''), m.exit.word); b.title = m.exit.tip; b.disabled = m.exit.off; b.onclick = e => { e.stopPropagation(); post('unsubscribe', { id: m.id }); }; who.after(b); }
  if (m.warning) c.append(el('div', 'warn', m.warning));
  const details = el('div', 'details'); details.hidden = !people[m.id]; for (const l of m.details) details.append(el('div', '', l)); c.append(details);
  const addresses = () => { people[m.id] = details.hidden; details.hidden = !details.hidden; };
  more.onclick = addresses; for (const n of head.querySelectorAll('.face,.who b,.who .to')) n.title = 'Show addresses';
  const row = m.files.length ? files(m) : null; if (row) c.append(row);
  const { root, blocked, folded, cut } = m.html ? clean(m.html, m) : textBody(m.text || '', m.draft);
  // Pictures in quoted mail are left out: they came with the conversation, and warning about them would bury the ones that are new.
  if (m.draft) post('draft', { id: m.id, cut: cut || 0, blocked: [...root.querySelectorAll('img.mail-blocked')].filter(n => !n.closest(QUOTE)).length });
  const hasFold = m.html ? foldHTML(root, m.draft) : folded;
  if (blocked) { const b = el('div', 'blocked'), one = el('button', '', 'Load pictures'), all = el('button', '', 'Always for this sender'); b.append(el('span', '', `${blocked} outside picture${blocked > 1 ? 's' : ''} blocked`), one, all); one.onclick = () => post('images', { id: m.id }); all.onclick = () => post('images', { id: m.id, always: true }); c.append(b); }
  // Styles in mail can change `host` itself, so the box that keeps mail in its place is the one around it.
  const frame = el('div', 'frame'), host = el('div', 'body'), shadow = host.attachShadow({ mode: 'open' }), st = el('style', '', SHADOW);
  shadow.append(st, root); if (folds[m.id]) host.classList.add('q'); frame.append(host); c.append(frame);
  if (hasFold) { const f = el('button', 'fold', '•••'); f.title = 'Show earlier messages and signature'; f.onclick = () => { folds[m.id] = host.classList.toggle('q'); }; c.append(f); }
  const over = e => e.composedPath().find(n => n.dataset && n.dataset.href);
  shadow.addEventListener('click', e => { const a = over(e); if (a) { e.preventDefault(); post('link', { url: a.dataset.href }); } });
  shadow.addEventListener('mouseover', e => post('hover', { url: over(e)?.dataset.href || '' })); host.addEventListener('mouseleave', () => post('hover', { url: '' }));
  c.paint = () => { if (row) fit(row, m.id); darken(host, root); };
  return c;
}
// Says whether a card has to be built again. A new line alone doesn't need that.
function sig(m, isOpen) { return JSON.stringify([{ ...m, line: null }, isOpen]); }
// Puts the line where the preview was. On a card already on screen, the styles fade from one to the other.
function told(c, line, wait = 0) {
  if (c.mail) c.mail.line = line; const t = c.querySelector('.told'); if (!t || !line || t.textContent === line) return;
  c.style.setProperty('--wait', wait + 's'); t.textContent = line; t.title = line; c.classList.add('lined');
}
function redraw(old, m) { const c = card(m); old.replaceWith(c); c.paint?.(); return c; }

globalThis.mailRender = d => {
  const main = document.getElementById('thread'), same = d.key === key, flipped = !!current && !!current.newestFirst !== !!d.newestFirst, y = scrollY;
  // What Alex is reading stays put when a message arrives above it.
  const anchor = same && !flipped && y > 0 ? [...main.children].find(c => c.getBoundingClientRect().bottom > 0) : null, at = anchor ? anchor.getBoundingClientRect().top : 0;
  if (!same) { key = d.key; open = {}; folds = {}; spread = {}; people = {}; }
  for (const [k, u] of Object.entries(d.icons ?? {})) document.documentElement.style.setProperty('--' + k, `url(${u})`);
  current = d; document.body.className = d.split ? 'split' : '';
  const had = new Map([...main.children].map(c => [c.dataset.id, c]));
  const cards = d.messages.map(m => { const o = same && had.get(m.id); if (o && o.sig === sig(m, open[m.id] ?? m.open)) { told(o, m.line); return o; } const c = card(m); c.fresh = true; return c; });
  main.replaceChildren(...(d.newestFirst ? [...cards].reverse() : cards));
  for (const c of cards) if (c.fresh) { c.fresh = false; c.paint?.(); }
  const still = anchor && cards.find(c => c.dataset.id === anchor.dataset.id);
  if (still) scrollTo(0, scrollY + still.getBoundingClientRect().top - at);
  else if (same && !flipped) scrollTo(0, y);
  else if (d.newestFirst) scrollTo(0, 0);
  else { const first = cards[d.messages.findIndex(m => m.unread && !m.draft)] || cards[cards.length - 1]; scrollTo(0, cards.indexOf(first) > 0 ? first.offsetTop - 12 : 0); }
  return cards.length;
};
globalThis.mailLines = lines => {
  let n = 0;
  for (const m of current?.messages || []) if (lines[m.id]) m.line = lines[m.id];
  for (const c of document.querySelectorAll('.card')) if (lines[c.dataset.id]) told(c, lines[c.dataset.id], Math.min(n++ * .035, .6));
};
// The editor below grows as Alex types. If the end of the thread was in view, it stays in view.
let tall = innerHeight;
addEventListener('resize', () => { fitAll(); const end = document.documentElement.scrollHeight; if (current && !current.newestFirst && tall + scrollY >= end - 2) scrollTo(0, end); tall = innerHeight; });
globalThis.mailScroll = f => scrollBy({ top: innerHeight * f, behavior: Math.abs(f) > .3 ? 'smooth' : 'auto' });
globalThis.mailExpand = () => { const all = current.messages.every(m => open[m.id] ?? m.open); for (const m of current.messages) open[m.id] = !all; mailRender(current); };
globalThis.mailBlockedID = () => { const c = [...document.querySelectorAll('.card')].find(c => c.querySelector('.blocked')); return c ? c.dataset.id : null; };
})();
