const $ = (s, r = document) => r.querySelector(s), $$ = (s, r = document) => [...r.querySelectorAll(s)];
const calm = matchMedia('(prefers-reduced-motion: reduce)').matches;

// Things that open when they come into view
const seen = new IntersectionObserver(es => es.forEach(e => {
  if (e.isIntersecting) { e.target.classList.add('in'); seen.unobserve(e.target); }
}), { threshold: .25 });
$$('h2, .unfold').forEach(e => seen.observe(e));

// Four views: the new panel swings in on the hinge, over the old one
const views = {
  list: ['view-list', 'side', 'The left panel showing files as a list'],
  tree: ['view-tree', 'side', 'The left panel showing folders as a tree'],
  icons: ['view-icons', 'side', 'The left panel showing photos as icons'],
  preview: ['view-preview', 'side-preview', 'The left panel showing the photo selected on the right'],
};
function swing(side, name, alt) {
  side.dataset.want = name;
  if (side.lastElementChild.getAttribute('src') === `img/${name}.webp`) return;
  const img = new Image(1100, 953);
  img.alt = alt;
  img.src = `img/${name}.webp`;
  img.className = 'swing';
  img.decode().catch(() => {}).then(() => {
    if (side.dataset.want !== name) return;
    side.append(img);
    setTimeout(() => { while (side.contains(img) && side.firstElementChild !== img) side.firstElementChild.remove(); }, calm ? 0 : 760);
  });
}
$$('[data-view]').forEach(b => b.addEventListener('click', () => {
  $$('[data-view]').forEach(o => o.setAttribute('aria-pressed', o === b));
  const [left, right, alt] = views[b.dataset.view];
  swing($('.side.left'), left, alt);
  swing($('.side.right'), right, 'The right panel with a list of files');
}));
$('#views').addEventListener('pointerenter', () => Object.values(views).flatMap(v => v.slice(0, 2)).forEach(n => { new Image().src = `img/${n}.webp`; }), { once: true });

// The rename rules of the app (NameMask in TransferPlan.swift)
const esc = c => c.replace(/[.*+?^${}()|[\]\\\/]/g, '\\$&');
function toRegex(s) {
  let out = '^', braces = 0;
  for (let i = 0; i < s.length;) {
    const c = s[i++], end = s.indexOf(']', i + 1);
    if (c === '*') out += '(.*)';
    else if (c === '?') out += '(.)';
    else if (c === '[' && end > 0) {
      out += `([${s.slice(i, end).replace(/\\/g, '\\\\').replace(/\[/g, '\\[').replace(/^!/, '^')}])`;
      i = end + 1;
    }
    else if (c === '{' && s.includes('}', i)) { out += '('; braces++; }
    else if (c === '}' && braces) { out += ')'; braces--; }
    else if (c === ',' && braces) out += '|';
    else if (c === '\\' && i < s.length) out += esc(s[i++]);
    else out += esc(c);
  }
  return new RegExp(out + '$', 's');
}
function rename(name, re, to) {
  const m = re.exec(name);
  if (!m) return null;
  let out = '', next = 0, run = '', one = '';
  const add = s => {
    for (const ch of s ?? '') {
      const k = one || run;
      one = '';
      out += k === 'u' ? ch.toUpperCase() : k === 'l' ? ch.toLowerCase() : ch;
    }
  };
  for (let i = 0; i < to.length;) {
    const c = to[i++];
    if (c === '\\' && i < to.length) {
      const e = to[i++];
      if (e === 'u' || e === 'l') one = e;
      else if (e === 'U' || e === 'L') run = e.toLowerCase();
      else if (e === 'E') run = one = '';
      else if (/\d/.test(e)) add(m[+e]);
      else add(e);
    }
    else if (c === '*' || c === '?') add(m[++next]);
    else add(c);
  }
  return out;
}
function problem(re, to) {
  const groups = new RegExp(re.source + '|').exec('').length - 1;
  let stars = 0;
  for (let i = 0; i < to.length; i++) {
    if (to[i] === '\\') {
      const n = to[++i];
      if (/^\d$/.test(n) && +n > groups) return `\\${n}: the source mask has only ${groups} group${groups === 1 ? '' : 's'}`;
    }
    else if (to[i] === '*' || to[i] === '?') stars++;
  }
  return stars > groups ? 'The destination has more wildcards than the source mask' : '';
}
const files = ['release-1.0.tgz', 'release-1.1.tgz', 'IMG_2041.JPG', 'IMG_2042.JPG', 'IMG_2043.JPG', 'summer-2026.md', 'notes.txt'];
const src = $('#src'), dst = $('#dst');
const rows = files.map(name => {
  const tr = document.createElement('tr'), a = document.createElement('td'), b = document.createElement('td'), out = document.createElement('i');
  a.textContent = name;
  b.append(out);
  tr.append(a, b);
  $('.mask tbody').append(tr);
  return { name, tr, out };
});
function update() {
  let re, error = '';
  try { re = toRegex(src.value || '*'); error = problem(re, dst.value); }
  catch { error = `The source mask “${src.value}” isn’t a valid pattern`; }
  if (!error && !dst.value) error = 'Enter a destination';
  $('.mask .error').textContent = error;
  for (const { name, tr, out } of rows) {
    const n = error ? null : rename(name, re, dst.value), text = error ? '' : n ?? 'not copied';
    tr.className = n === null ? 'miss' : 'hit';
    if (out.textContent === text) continue;
    out.textContent = text;
    out.classList.remove('flip');
    void out.offsetWidth;
    out.classList.add('flip');
  }
}
$('.mask form').addEventListener('submit', e => e.preventDefault());
[src, dst].forEach(e => e.addEventListener('input', update));
$$('.presets button').forEach(b => b.addEventListener('click', () => { src.value = b.dataset.src; dst.value = b.dataset.dst; update(); }));
update();

// ⌃O: plays once by itself, then it's the visitor's
const stage = $('.stage'), toggle = $('.toggle');
let played = calm;
function panels(small = !stage.classList.contains('small')) {
  played = true;
  stage.classList.toggle('small', small);
  toggle.setAttribute('aria-pressed', small);
  $('span', toggle).textContent = small ? 'Bring the panels back' : 'Give the terminal more room';
}
toggle.addEventListener('click', () => panels());
new IntersectionObserver((es, o) => es.forEach(e => {
  if (!e.isIntersecting) return;
  o.disconnect();
  setTimeout(() => { if (!played) panels(true); }, 900);
}), { threshold: .6 }).observe(stage);

// Skins: four strips of the same window, the chosen one opens wide
const strips = $$('.strips img'), names = $$('.names button');
let skin = null, edges = [];
function show(n) {
  skin = n;
  const w = strips.map((_, i) => i === n ? 7 : 1), sum = w.reduce((a, b) => a + b);
  let x = 0;
  edges = strips.map((s, i) => {
    s.style.setProperty('--from', x / sum * 100 + '%');
    x += w[i];
    s.style.setProperty('--to', x / sum * 100 + '%');
    return x / sum;
  });
  $('.names').style.gridTemplateColumns = w.map(v => v + 'fr').join(' ');
  names.forEach((b, i) => b.setAttribute('aria-pressed', i === n));
}
show(null);
names.forEach((b, i) => b.addEventListener('click', () => show(skin === i ? null : i)));
$('.strips').addEventListener('click', e => {
  const r = e.currentTarget.getBoundingClientRect(), n = edges.findIndex(x => (e.clientX - r.left) / r.width < x);
  show(skin === n ? null : n);
});

// The bar at the bottom: 1 to 8, as in the app
const links = $$('.fbar a'), parts = links.map(a => $(a.hash));
addEventListener('keydown', e => {
  if (e.target.matches('input')) return;
  if (e.ctrlKey && !e.metaKey && !e.altKey && e.key.toLowerCase() === 'o') { e.preventDefault(); panels(); return; }
  if (e.metaKey || e.ctrlKey || e.altKey) return;
  const f = /^F(\d+)$/.exec(e.key), k = f && $$('.fkeys kbd')[f[1] - 1];
  if (k) { k.classList.add('down'); setTimeout(() => k.classList.remove('down'), 220); }
  else links[e.key - 1]?.click();
});
function mark() {
  const end = innerHeight + scrollY >= document.documentElement.scrollHeight - 4;
  const n = end ? parts.length - 1 : parts.findLastIndex(p => p.getBoundingClientRect().top <= innerHeight * .4);
  links.forEach((a, i) => { a.classList.toggle('here', i === n); a.toggleAttribute('aria-current', i === n); });
}
addEventListener('scroll', mark, { passive: true });
addEventListener('resize', mark);
mark();
