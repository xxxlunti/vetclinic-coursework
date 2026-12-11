(function () {
  'use strict';
  var root = document.documentElement, calm = matchMedia('(prefers-reduced-motion: reduce)').matches;
  var $$ = function (q, el) { return Array.prototype.slice.call((el || document).querySelectorAll(q)); };
  function el(tag, cls, parent) { var e = document.createElement(tag); e.className = cls; if (parent) parent.appendChild(e); return e; }

  // тема
  var tb = document.getElementById('themeBtn');
  function paint() {
    var dark = root.dataset.theme === 'dark';
    tb.firstElementChild.className = 'bi ' + (dark ? 'bi-sun-fill' : 'bi-moon-stars-fill');
    tb.title = dark ? 'Світла тема' : 'Темна тема'; tb.setAttribute('aria-label', 'Увімкнути: ' + tb.title);
  }
  paint();
  tb.addEventListener('click', function () {
    root.dataset.theme = root.dataset.theme === 'dark' ? 'light' : 'dark';
    try { localStorage.setItem('vc-theme', root.dataset.theme); } catch (e) { }
    paint();
  });

  // лічильники: наприкінці повертаємо точний початковий текст
  if (!calm) $$('.stat .value').forEach(function (v) {
    var text = v.textContent, m = text.match(/^([\d\s\u00a0\u202f]+)(,\d+)?(.*)$/); if (!m) return;
    var n = +m[1].replace(/\D/g, ''); if (!n) return;
    var t0 = performance.now();
    (function step(t) {
      var k = Math.min(1, Math.max(0, (t - t0) / 900));
      if (k === 1) { v.textContent = text; return; }
      v.textContent = Math.round(n * (1 - Math.pow(1 - k, 3))).toLocaleString('uk-UA') + (m[2] ? ',00' : '') + m[3];
      requestAnimationFrame(step);
    })(t0);
    setTimeout(function () { v.textContent = text; }, 1200);
  });

  // підказка
  var tip;
  function showTip(text, x, y, ms) {
    if (tip) tip.remove(); var t = tip = el('div', 'tip', document.body); t.textContent = text;
    var half = t.offsetWidth / 2 + 6;
    t.style.left = Math.min(innerWidth - half, Math.max(half, x)) + 'px'; t.style.top = Math.max(44, y) + 'px';
    if (ms) setTimeout(function () { t.remove(); }, ms);
  }

  // тварини: стежать за курсором і відповідають на клік
  var pupils = $$('.hero .pupil');
  if (pupils.length && !calm) document.addEventListener('mousemove', function (e) {
    pupils.forEach(function (p) {
      var r = p.getBoundingClientRect(), dx = e.clientX - r.left - r.width / 2, dy = e.clientY - r.top - r.height / 2, d = Math.hypot(dx, dy) || 1, k = Math.min(4, d / 30) / d;
      p.style.transform = 'translate(' + dx * k + 'px,' + dy * k + 'px)';
    });
  }, { passive: true });
  $$('.pet').forEach(function (p) {
    var i = 0, say = p.dataset.say.split('|');
    p.addEventListener('click', function (e) {
      var r = p.getBoundingClientRect(); showTip(say[i++ % say.length], r.left + r.width / 2, r.top - 4, 1800);
      p.classList.remove('hop'); void p.getBoundingClientRect(); p.classList.add('hop');
      if (calm || !document.body.animate) return;
      for (var k = 0; k < 7; k++) (function (a) {
        var q = el('i', 'paw-pop', document.body); q.style.left = e.clientX + 'px'; q.style.top = e.clientY + 'px';
        q.animate([{ opacity: 1, transform: 'scale(.4)' }, { opacity: 0, transform: 'translate(' + Math.cos(a) * 80 + 'px,' + Math.sin(a) * 80 + 'px) rotate(50deg)' }], 800).onfinish = function () { q.remove(); };
      })(k / 7 * Math.PI * 2);
    });
  });

  // графік
  $$('.bar-col[title]').forEach(function (b) {
    var text = b.title; b.removeAttribute('title'); b.setAttribute('aria-label', text);
    b.addEventListener('mouseenter', function () { var r = b.querySelector('.bar').getBoundingClientRect(); showTip(text, r.left + r.width / 2, r.top - 22); });
    b.addEventListener('mouseleave', function () { if (tip) tip.remove(); });
  });

  // сповіщення: успіх зникає сам, помилка лишається
  var alerts = $$('main > .alert-dismissible');
  if (alerts.length) {
    var box = el('div', 'toasts', document.body); box.setAttribute('role', 'status');
    alerts.forEach(function (a) {
      box.appendChild(a);
      if (a.classList.contains('alert-success')) setTimeout(function () { if (a.isConnected) bootstrap.Alert.getOrCreateInstance(a).close(); }, 6000);
    });
  }

  // таблиці: сортування і швидкий фільтр
  function key(s) {
    s = s.trim(); var m;
    if ((m = s.match(/^(\d\d)\.(\d\d)\.(\d{4})/))) return +(m[3] + m[2] + m[1]);
    var y = s.match(/(\d+)\s*р\./), mo = s.match(/(\d+)\s*міс/);
    if (/^\d+\s*(р\.|міс)/.test(s)) return (y ? y[1] * 12 : 0) + (mo ? +mo[1] : 0);
    if (/^-?[\d\s\u00a0\u202f]+(,\d+)?\s*₴?$/.test(s)) return parseFloat(s.replace(/[^\d,-]/g, '').replace(',', '.'));
    return s.toLowerCase();
  }
  $$('main table').forEach(function (table) {
    var body = table.tBodies[0], rows = $$('tr', body); if (rows.length < 8) return;
    rows.forEach(function (r, i) { r._i = i; r._t = r.textContent.toLowerCase(); });
    $$('thead th', table).forEach(function (th, c) {
      if (!th.textContent.trim()) return;
      th.classList.add('sortable'); th.tabIndex = 0;
      var natural = th.textContent.trim() === 'Дата'; // рядки з сервера вже впорядковані за датою
      function go() {
        var dir = th.getAttribute('aria-sort') === 'ascending' ? -1 : 1;
        $$('th', table.tHead).forEach(function (x) { x.removeAttribute('aria-sort'); });
        th.setAttribute('aria-sort', dir === 1 ? 'ascending' : 'descending');
        rows.sort(function (a, b) {
          if (natural) return (a._i - b._i) * dir;
          var x = key(a.cells[c].textContent), y = key(b.cells[c].textContent);
          var r = typeof x === 'number' && typeof y === 'number' ? x - y : String(x).localeCompare(String(y), 'uk');
          return r * dir || a._i - b._i;
        }).forEach(function (r) { body.appendChild(r); });
      }
      th.addEventListener('click', go);
      th.addEventListener('keydown', function (e) { if (e.key === 'Enter' || e.key === ' ') { e.preventDefault(); go(); } });
    });
    if (table.tFoot || rows.length < 12) return; // під таблицею з підсумком фільтр не ставимо
    var q = el('div', 'quick'), inp = el('input', 'form-control', q), out = el('span', '', q);
    inp.type = 'search'; inp.placeholder = 'Швидкий фільтр'; inp.setAttribute('aria-label', 'Швидкий фільтр таблиці');
    table.parentNode.insertBefore(q, table);
    function run() {
      var w = inp.value.trim().toLowerCase(), n = 0;
      rows.forEach(function (r) { var ok = r._t.indexOf(w) >= 0; r.hidden = !ok; if (ok) n++; });
      out.textContent = w ? (n ? 'Знайдено: ' + n + ' з ' + rows.length : 'Нічого не знайдено') : 'Рядків: ' + rows.length;
    }
    inp.addEventListener('input', run); run();
  });

  // лапка «вгору»
  var up = el('button', 'to-top', document.body); up.type = 'button'; up.title = 'Вгору'; up.setAttribute('aria-label', 'Вгору');
  up.addEventListener('click', function () { scrollTo({ top: 0, behavior: calm ? 'auto' : 'smooth' }); });
  addEventListener('scroll', function () { up.classList.toggle('on', scrollY > 500); }, { passive: true });
})();
