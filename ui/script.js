const $ = (id) => document.getElementById(id);
const post = (name, data = {}) =>
  fetch(`https://${GetParentResourceName()}/${name}`, { method: 'POST', body: JSON.stringify(data) }).then((r) => r.json());
const money = (n) => '$' + Math.round(n).toLocaleString('en-US');

let st = null;
let spin = false;
let msgTimer = null;
let editTimer = null;
let busy = false;
let armed = null;

function say(text, ok) {
  const m = $('msg');
  m.textContent = text || '';
  m.className = ok ? 'ok' : 'err';
  clearTimeout(msgTimer);
  if (text) msgTimer = setTimeout(() => (m.textContent = ''), 4500);
}

// the menu cannot load http images, so previews are small data urls saved with the image
const PLACEHOLDER = 'data:image/svg+xml;utf8,' + encodeURIComponent('<svg xmlns="http://www.w3.org/2000/svg" width="64" height="64"><rect width="64" height="64" fill="#20242c"/><path d="M14 46l12-14 9 10 6-7 9 11z" fill="#4a5163"/><circle cx="24" cy="22" r="5" fill="#4a5163"/></svg>');
const src = (h) => (st.thumbs && st.thumbs[h]) || PLACEHOLDER;

function render(d) {
  st = d;
  $('cash').textContent = money(d.cash);
  $('bank').textContent = money(d.bank);
  $('total').textContent = money(d.total);
  $('save').textContent = d.total > 0 ? `Save ${money(d.total)}` : 'Save';
  $('count').textContent = `${d.stickers.length} / ${d.max}`;
  $('stage').classList.toggle('aim', d.placing || d.moving);

  const b = $('banner');
  b.classList.toggle('hidden', !(d.placing || d.moving));
  b.textContent = d.placing ? 'Click on the car to place the sticker' : 'Click on the car to move the sticker';

  const im = $('imgs');
  im.innerHTML = '';
  d.images.forEach((h) => {
    const el = document.createElement('div');
    el.className = 'im';
    el.innerHTML = `<img src="${src(h)}">${d.waiting && d.waiting[h] ? '<b class="wait" title="Waiting for a moderator, only you can see it">Pending</b>' : ''}<button class="x" title="Delete image">&times;</button>`;
    el.onclick = () => post('pick', { hash: h });
    const x = el.querySelector('.x');
    x.onclick = async (e) => {
      e.stopPropagation();
      if (armed !== h) {
        armed = h;
        x.classList.add('sure');
        x.textContent = 'Sure?';
        setTimeout(() => { if (armed === h) { armed = null; x.classList.remove('sure'); x.innerHTML = '&times;'; } }, 2500);
        return;
      }
      armed = null;
      const r = await post('delimg', { hash: h });
      say(r.ok ? 'Image deleted' : r.msg || 'Could not delete', !!r.ok);
    };
    im.appendChild(el);
  });
  if (!d.images.length) im.innerHTML = '<p class="note">No images yet.</p>';

  const list = $('list');
  list.innerHTML = '';
  d.stickers.forEach((s, i) => {
    const el = document.createElement('div');
    el.className = 'st' + (s.id === d.sel ? ' sel' : '');
    el.innerHTML = `<img src="${src(s.h)}"><span>Sticker ${i + 1}</span>${d.waiting && d.waiting[s.h] ? '<b class="wait">Pending</b>' : ''}${s.new ? `<em>${money(d.unit)}</em>` : ''}`;
    el.onclick = () => post('select', { id: s.id });
    list.appendChild(el);
  });
  if (!d.stickers.length) list.innerHTML = '<div class="none">Nothing yet. Pick an image above, then click the car.</div>';

  const sel = d.stickers.find((s) => s.id === d.sel);
  $('ctl').classList.toggle('hidden', !sel);
  if (sel) {
    if (document.activeElement !== $('size')) $('size').value = Math.round(((sel.s - d.minS) / (d.maxS - d.minS)) * 1000);
    if (document.activeElement !== $('rot')) $('rot').value = Math.round(sel.r);
    if (document.activeElement !== $('wid')) $('wid').value = Math.round(((sel.x - d.minX) / (d.maxX - d.minX)) * 1000);
    if (document.activeElement !== $('opa')) $('opa').value = Math.round(sel.o * 100);
    if (document.activeElement !== $('bri')) $('bri').value = Math.round(sel.br * 100);
    if (document.activeElement !== $('lft')) $('lft').value = Math.round(((sel.l - d.minL) / (d.maxL - d.minL)) * 1000);
    $('xv').textContent = Math.round(sel.x * 100) + '%';
    $('ov').textContent = Math.round(sel.o * 100) + '%';
    $('bv').textContent = Math.round(sel.br * 100) + '%';
    $('lv').textContent = (sel.l > 0 ? '+' : '') + Math.round(sel.l) + ' mm';
    $('flipv').classList.toggle('on', !!sel.fy);
    $('sv').textContent = Math.round(sel.s * 100) + ' cm';
    $('rv').textContent = Math.round(sel.r) + '\u00b0';
    $('flip').classList.toggle('on', !!sel.f);
    $('move').classList.toggle('on', !!d.moving);
  }
  if (d.msg) say(d.msg, d.ok);
}

function edit(patch) {
  const sel = st && st.stickers.find((s) => s.id === st.sel);
  if (!sel) return;
  clearTimeout(editTimer);
  editTimer = setTimeout(() => post('edit', Object.assign({ id: sel.id }, patch)), 60);
}
$('size').oninput = (e) => {
  const v = st.minS + (e.target.value / 1000) * (st.maxS - st.minS);
  $('sv').textContent = Math.round(v * 100) + ' cm';
  edit({ s: v });
};
$('rot').oninput = (e) => { $('rv').textContent = e.target.value + '\u00b0'; edit({ r: Number(e.target.value) }); };
$('wid').oninput = (e) => { const v = st.minX + (e.target.value / 1000) * (st.maxX - st.minX); $('xv').textContent = Math.round(v * 100) + '%'; edit({ x: v }); };
$('opa').oninput = (e) => { $('ov').textContent = e.target.value + '%'; edit({ o: e.target.value / 100 }); };
$('bri').oninput = (e) => { $('bv').textContent = e.target.value + '%'; edit({ br: e.target.value / 100 }); };
$('lft').oninput = (e) => { const v = Math.round(st.minL + (e.target.value / 1000) * (st.maxL - st.minL)); $('lv').textContent = (v > 0 ? '+' : '') + v + ' mm'; edit({ l: v }); };
$('flipv').onclick = () => {
  const sel = st.stickers.find((s) => s.id === st.sel);
  if (sel) post('edit', { id: sel.id, fy: !sel.fy });
};
$('dup').onclick = () => post('dup');
$('side').onclick = () => post('otherside');
$('flip').onclick = () => {
  const sel = st.stickers.find((s) => s.id === st.sel);
  if (sel) post('edit', { id: sel.id, f: !sel.f });
};
$('move').onclick = () => post('move');
$('del').onclick = () => { if (st.sel) post('delete', { id: st.sel }); };

// images in: file, drop, paste, link
function thumbOf(img) {
  const k = Math.min(1, 72 / Math.max(img.width, img.height));
  const c = document.createElement('canvas');
  c.width = Math.max(1, Math.round(img.width * k));
  c.height = Math.max(1, Math.round(img.height * k));
  c.getContext('2d').drawImage(img, 0, 0, c.width, c.height);
  let t = c.toDataURL('image/webp', 0.8);
  if (!t.startsWith('data:image/webp')) t = c.toDataURL('image/png');
  return t.length > 13000 ? c.toDataURL('image/jpeg', 0.6) : t;
}

function fitImg(img, keepGif, raw) {
  if (keepGif && raw.length < 480000) return { data: raw, thumb: thumbOf(img) };
  const k = Math.min(1, 512 / Math.max(img.width, img.height));
  const c = document.createElement('canvas');
  c.width = Math.max(1, Math.round(img.width * k));
  c.height = Math.max(1, Math.round(img.height * k));
  c.getContext('2d').drawImage(img, 0, 0, c.width, c.height);
  let out = c.toDataURL('image/png');
  if (out.length > 450000) out = c.toDataURL('image/webp', 0.85);
  if (out.length > 600000) throw 'That image is too detailed, try a smaller one';
  return { data: out, thumb: thumbOf(img) };
}

function fitImage(file) {
  return new Promise((resolve, reject) => {
    if (!file || !/^image\/(png|jpeg|webp|gif)$/.test(file.type)) return reject('Use a PNG, JPG, WebP or GIF');
    const fr = new FileReader();
    fr.onerror = () => reject('Could not read that file');
    fr.onload = () => {
      const img = new Image();
      img.onerror = () => reject('Could not read that image');
      img.onload = () => { try { resolve(fitImg(img, file.type === 'image/gif', fr.result)); } catch (e) { reject(e); } };
      img.src = fr.result;
    };
    fr.readAsDataURL(file);
  });
}

// try the link in the menu first so a preview can be made, the server downloads it if the site blocks that
function fitUrl(url) {
  return new Promise((resolve, reject) => {
    const img = new Image();
    img.crossOrigin = 'anonymous';
    img.onerror = () => reject('blocked');
    img.onload = () => { try { resolve(fitImg(img, false, '')); } catch (e) { reject(e); } };
    img.src = url;
  });
}

async function addFile(file) {
  if (busy) return;
  busy = true;
  say('Uploading...', true);
  try {
    const fit = await fitImage(file);
    const r = await post('upload', { data: fit.data });
    if (r.ok) { post('thumb', { hash: r.hash, data: fit.thumb }); say('Image added', true); post('pick', { hash: r.hash }); }
    else say(r.msg || 'Upload failed', false);
  } catch (e) {
    say(String(e), false);
  }
  busy = false;
}

$('file').onclick = () => $('fileinput').click();
$('fileinput').onchange = (e) => { if (e.target.files[0]) addFile(e.target.files[0]); e.target.value = ''; };
$('load').onclick = async () => {
  const url = $('url').value.trim();
  if (!url || busy) return;
  busy = true;
  say('Downloading...', true);
  let r;
  try {
    const fit = await fitUrl(url);
    r = await post('upload', { data: fit.data });
    if (r.ok) post('thumb', { hash: r.hash, data: fit.thumb });
  } catch (e) {
    r = await post('url', { url });
  }
  busy = false;
  if (r.ok) { $('url').value = ''; say('Image added', true); post('pick', { hash: r.hash }); }
  else say(r.msg || 'Failed', false);
};
$('url').addEventListener('keydown', (e) => { if (e.key === 'Enter') $('load').click(); e.stopPropagation(); });

window.addEventListener('dragover', (e) => { e.preventDefault(); $('drop').classList.remove('hidden'); });
window.addEventListener('dragleave', (e) => { if (!e.relatedTarget) $('drop').classList.add('hidden'); });
window.addEventListener('drop', (e) => {
  e.preventDefault();
  $('drop').classList.add('hidden');
  const f = e.dataTransfer && e.dataTransfer.files && e.dataTransfer.files[0];
  if (f) addFile(f);
  else {
    const u = e.dataTransfer && (e.dataTransfer.getData('text/uri-list') || e.dataTransfer.getData('text/plain'));
    if (u && /^https?:/.test(u)) { $('url').value = u.trim(); $('load').click(); }
  }
});
window.addEventListener('paste', (e) => {
  const items = (e.clipboardData && e.clipboardData.items) || [];
  for (const it of items) {
    if (it.type.startsWith('image/')) { addFile(it.getAsFile()); e.preventDefault(); return; }
  }
});

$('save').onclick = () => post('save', { method: $('method').value });
$('close').onclick = () => post('close');
$('spin').onclick = () => {
  spin = !spin;
  $('spin').textContent = spin ? 'Stop' : 'Spin';
  post('cam', { spin });
};

window.addEventListener('message', (e) => {
  const d = e.data;
  if (d.action === 'open') {
    spin = false;
    $('spin').textContent = 'Spin';
    $('model').textContent = d.model && d.model !== 'NULL' ? d.model : 'Stickers';
    $('plate').textContent = d.plate || '';
    $('msg').textContent = '';
    $('app').classList.remove('hidden');
  } else if (d.action === 'mkthumb') {
    const img = new Image();
    img.onload = () => post('thumb', { hash: d.hash, data: thumbOf(img) });
    img.onerror = () => post('thumb', { hash: d.hash, data: '' });
    img.src = d.data;
  } else if (d.action === 'state') {
    render(d);
  } else if (d.action === 'close') {
    $('app').classList.add('hidden');
  }
});

document.addEventListener('keydown', (e) => {
  if (e.key === 'Escape') post('close');
});

// drag to orbit, wheel to zoom, a short press with no movement is a click on the car
let drag = null;
let moved = 0;
let acc = { dx: 0, dy: 0, zoom: 0 };
let queued = false;
function flush() { queued = false; const a = acc; acc = { dx: 0, dy: 0, zoom: 0 }; post('cam', a); }
function queue() { if (!queued) { queued = true; requestAnimationFrame(flush); } }
$('stage').addEventListener('mousedown', (e) => { drag = e; moved = 0; $('stage').classList.add('drag'); });
window.addEventListener('mouseup', (e) => {
  if (drag && moved < 5 && e.target === $('stage')) post('click', { x: e.clientX / innerWidth, y: e.clientY / innerHeight });
  drag = null;
  $('stage').classList.remove('drag');
});
let hoverAt = 0;
window.addEventListener('mousemove', (e) => {
  if (!drag && st && (st.placing || st.moving) && e.target === $('stage') && Date.now() - hoverAt > 70) {
    hoverAt = Date.now();
    post('hover', { x: e.clientX / innerWidth, y: e.clientY / innerHeight });
  }
  if (!drag) return;
  moved += Math.abs(e.movementX) + Math.abs(e.movementY);
  acc.dx += e.movementX;
  acc.dy += e.movementY;
  queue();
});
window.addEventListener('wheel', (e) => { if (!e.target.closest('.scroll')) { acc.zoom += e.deltaY; queue(); } });
