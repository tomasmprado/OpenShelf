/* The home page's two hands-on pieces: a Discover deck you can drag, throw
   and catch again, and a bookcase you can slide along and pull books from.
   Both follow the finger one to one, keep its speed when you let go, and
   can be grabbed again at any moment. */
(function () {
  'use strict';
  var F = window.Fluid;
  if (!F) return;

  function clamp(v, lo, hi) { return Math.max(lo, Math.min(hi, v)); }
  function el(tag, cls, html) {
    var n = document.createElement(tag);
    if (cls) n.className = cls;
    if (html != null) n.innerHTML = html;
    return n;
  }
  function esc(s) { return String(s).replace(/[&<>"]/g, function (c) { return { '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' }[c]; }); }

  // ================================================================ Discover
  var BOOKS = [
    { t: 'North and South', a: 'Elizabeth Gaskell', r: '4.14', p: 521, why: 'Because you loved Middlemarch', c1: '#4b7a63', c2: '#21413a' },
    { t: 'The Age of Innocence', a: 'Edith Wharton', r: '3.98', p: 365, why: 'Readers of Persuasion loved it', c1: '#3b5390', c2: '#1b2853' },
    { t: 'Kokoro', a: 'Natsume Sōseki', r: '4.06', p: 248, why: 'A country you haven’t read yet', c1: '#9a3f32', c2: '#521e17' },
    { t: 'Os Maias', a: 'Eça de Queirós', r: '4.05', p: 712, why: 'Ana gave it five stars', c1: '#b38a3e', c2: '#6c4c18' },
    { t: 'The Leopard', a: 'Giuseppe Tomasi di Lampedusa', r: '4.12', p: 320, why: 'Like the books you rated 5★', c1: '#6b4b80', c2: '#38244a' },
    { t: 'Villette', a: 'Charlotte Brontë', r: '3.80', p: 573, why: 'Something different', c1: '#2f6f7a', c2: '#163a41' },
    { t: 'Our Mutual Friend', a: 'Charles Dickens', r: '4.04', p: 880, why: 'More from an author you love', c1: '#7a5a3a', c2: '#3e2b19' },
    { t: 'The Master and Margarita', a: 'Mikhail Bulgakov', r: '4.30', p: 384, why: 'Popular with your friends', c1: '#2b2b2b', c2: '#7a2a2a' }
  ];

  var deck = document.querySelector('.deck');
  if (deck) setUpDeck(deck);

  function setUpDeck(deck) {
    var area = deck.closest('.deck-area');
    var passButton = area.querySelector('[data-act="pass"]');
    var wantButton = area.querySelector('[data-act="want"]');
    var undoButton = area.querySelector('[data-act="undo"]');
    var tally = area.querySelector('.tally b');
    var live = area.querySelector('[aria-live]');
    var empty = deck.querySelector('.deck-empty');
    var tracker = new F.VelocityTracker();

    var queue = [];     // cards still to decide, the top one first
    var flying = [];    // cards on their way out, still catchable
    var gone = [];      // decided cards, the latest last, for Undo
    var all = {};       // book index -> card
    var wanted = 0;
    var held = null;

    var bump = new F.Spring(1, { damping: 0.55, response: 0.35, precision: 0.001 });
    bump.onChange = function (s) { tally.style.transform = 'scale(' + s + ')'; };

    function card(i) {
      if (all[i]) return all[i];
      var b = BOOKS[i];
      var node = el('article', 'card',
        '<div class="cv"><b>' + esc(b.t) + '</b><span>' + esc(b.a) + '</span></div>' +
        '<div class="info"><h3>' + esc(b.t) + '</h3>' +
        '<p class="meta"><span class="star">★</span> ' + b.r + ' · ' + b.p + ' pages</p>' +
        '<p class="why">' + esc(b.why) + '</p></div>' +
        '<span class="stamp want">Want to Read</span><span class="stamp pass">Not for me</span>');
      node.style.setProperty('--c1', b.c1);
      node.style.setProperty('--c2', b.c2);
      var c = {
        i: i, node: node, sign: 1, dir: 0,
        want: node.querySelector('.stamp.want'), pass: node.querySelector('.stamp.pass'),
        x: new F.Spring(0, { precision: 0.1 }),
        y: new F.Spring(0, { precision: 0.1 }),
        depth: new F.Spring(3, { precision: 0.001 })
      };
      c.x.onChange = c.y.onChange = c.depth.onChange = layout;
      all[i] = c;
      return c;
    }

    // How far the top card has gone towards leaving, 0 to 1: the cards
    // underneath come forward with it, so you can see what's next.
    function lean() {
      var top = queue[0];
      return top ? clamp(Math.abs(top.x.value) / (deck.clientWidth * 0.55), 0, 1) : 0;
    }

    function place(c, d, z) {
      var w = deck.clientWidth;
      var x = c.x.value, y = c.y.value;
      var turn = (x / w) * 13 * c.sign;
      var scale = 1 - 0.05 * Math.max(0, d);
      c.node.style.transform = 'translate3d(' + x + 'px,' + (y + 16 * Math.max(0, d)) + 'px,0) rotate(' + turn + 'deg) scale(' + scale + ')';
      c.node.style.opacity = clamp(3 - d, 0, 1);
      c.node.style.zIndex = z;
      c.want.style.opacity = clamp(x / (w * 0.35), 0, 1);
      c.pass.style.opacity = clamp(-x / (w * 0.35), 0, 1);
    }

    function layout() {
      var p = lean();
      queue.forEach(function (c, k) {
        if (!c.node.isConnected) deck.appendChild(c.node);
        place(c, k === 0 ? c.depth.value : c.depth.value - p, 50 - k);
        c.node.setAttribute('aria-hidden', k === 0 ? 'false' : 'true');
        c.node.style.visibility = k < 4 ? 'visible' : 'hidden';
      });
      flying.forEach(function (c) { place(c, 0, 60); c.node.setAttribute('aria-hidden', 'true'); });
      empty.hidden = queue.length > 0 || flying.length > 0;
      undoButton.disabled = gone.length === 0 && flying.length === 0;
      passButton.disabled = wantButton.disabled = queue.length === 0;
    }

    /** Every card in the queue heads for its new place in the stack, from
        where it shows now and at the speed it already has. */
    function restack() {
      queue.forEach(function (c, k) { c.depth.to(k, { damping: 1, response: 0.4 }); });
    }

    function say(text) { live.textContent = text; }

    function decide(c, dir, v) {
      if (queue[0] !== c) return;
      var shownBefore = lean();
      queue.shift();
      // The ones underneath pick up from where the lean had brought them.
      queue.forEach(function (q) { q.depth.value -= shownBefore; });
      restack();
      flying.push(c);
      c.dir = dir;
      gone.push(c);
      if (dir > 0) {
        wanted += 1;
        tally.textContent = wanted;
        bump.to(1, { velocity: 5 });
      }
      say((dir > 0 ? 'Added ' : 'Passed on ') + BOOKS[c.i].t + (dir > 0 ? ' to Want to Read.' : '.'));
      var rect = deck.getBoundingClientRect();
      var off = dir > 0 ? window.innerWidth - rect.left + 80 : -rect.left - rect.width - 80;
      var vx = dir * Math.max(Math.abs(v.x), 900);
      c.x.to(off, { velocity: vx, damping: 1, response: 0.5, onRest: function () { land(c); } });
      c.y.to(c.y.value + F.project(v.y, 0.99), { velocity: v.y, damping: 1, response: 0.5 });
      layout();
    }

    function land(c) {
      var at = flying.indexOf(c);
      if (at < 0) return;
      flying.splice(at, 1);
      c.node.remove();
      layout();
    }

    /** Puts a card back on top. A card still in the air turns round from
        where it is; one that's gone comes back along the way it left. */
    function bringBack(c) {
      var at = flying.indexOf(c);
      if (at >= 0) flying.splice(at, 1);
      var g = gone.indexOf(c);
      if (g >= 0) gone.splice(g, 1);
      if (c.dir > 0) { wanted -= 1; tally.textContent = wanted; }
      var p = lean();
      queue.forEach(function (q, k) { if (k > 0) q.depth.value -= p; });
      queue.unshift(c);
      c.depth.set(0);
      restack();
      if (!c.node.isConnected) deck.appendChild(c.node);
    }

    function undo() {
      var c = flying.length ? flying[flying.length - 1] : gone[gone.length - 1];
      if (!c) return;
      bringBack(c);
      c.x.to(0, { damping: 0.85, response: 0.45 });
      c.y.to(0, { damping: 0.85, response: 0.45 });
      say('Brought back ' + BOOKS[c.i].t + '.');
      layout();
    }

    function settle(c, v) {
      // Not far or fast enough: back to the middle, keeping the throw's
      // speed, with a little give because it was thrown.
      c.x.to(0, { velocity: v.x, damping: 0.8, response: 0.4 });
      c.y.to(0, { velocity: v.y, damping: 0.8, response: 0.4 });
    }

    // ---- the hand
    deck.addEventListener('pointerdown', function (e) {
      if (e.button !== 0 || held) return;
      var node = e.target.closest('.card');
      if (!node) return;
      var c = null;
      queue.concat(flying).forEach(function (x) { if (x.node === node) c = x; });
      if (!c) return;
      if (flying.indexOf(c) >= 0) bringBack(c);   // caught in mid-air
      else if (queue[0] !== c) return;
      c.x.stop(); c.y.stop();
      var box = deck.getBoundingClientRect();
      // Held near the top, it tips like a card held there; near the bottom, the other way.
      c.sign = e.clientY - box.top - c.y.value < box.height / 2 ? 1 : -1;
      held = { c: c, id: e.pointerId, gx: e.clientX - c.x.value, gy: e.clientY - c.y.value };
      try { node.setPointerCapture(e.pointerId); } catch (_) {}
      node.classList.add('is-held');
      tracker.reset();
      tracker.add(e.clientX, e.clientY, e.timeStamp);
      layout();
    });
    deck.addEventListener('pointermove', function (e) {
      if (!held || e.pointerId !== held.id) return;
      tracker.add(e.clientX, e.clientY, e.timeStamp);
      held.c.x.set(e.clientX - held.gx);
      held.c.y.set(F.rubberband(e.clientY - held.gy, deck.clientHeight));
    });
    function release(e) {
      if (!held || e.pointerId !== held.id) return;
      var c = held.c;
      held = null;
      c.node.classList.remove('is-held');
      var v = e.type === 'pointercancel' ? { x: 0, y: 0 } : tracker.velocity(e.timeStamp);
      var x = c.x.value;
      var landing = x + F.project(v.x);
      if (Math.abs(landing) > deck.clientWidth * 0.5 && (x === 0 || Math.sign(landing) === Math.sign(x))) {
        decide(c, Math.sign(landing), v);
      } else {
        settle(c, v);
      }
    }
    deck.addEventListener('pointerup', release);
    deck.addEventListener('pointercancel', release);

    // ---- buttons and keys
    function throwTop(dir) {
      var c = queue[0];
      if (!c) return;
      c.sign = 1;
      decide(c, dir, { x: dir * 1400, y: -120 });
    }
    passButton.addEventListener('click', function () { throwTop(-1); });
    wantButton.addEventListener('click', function () { throwTop(1); });
    undoButton.addEventListener('click', undo);
    deck.addEventListener('keydown', function (e) {
      if (e.key === 'ArrowRight') { e.preventDefault(); throwTop(1); }
      else if (e.key === 'ArrowLeft') { e.preventDefault(); throwTop(-1); }
      else if (e.key === 'Backspace' || e.key === 'z') { e.preventDefault(); undo(); }
    });
    area.querySelector('[data-act="again"]').addEventListener('click', function () { start(); });

    function start() {
      flying.forEach(function (c) { c.node.remove(); });
      flying = []; gone = []; queue = [];
      wanted = 0; tally.textContent = '0';
      BOOKS.forEach(function (_, i) {
        var c = card(i);
        c.x.set(0); c.y.set(0); c.sign = 1; c.dir = 0;
        queue.push(c);
      });
      // They deal in from behind, one after another.
      queue.forEach(function (c, k) { c.depth.set(3 + k * 0.6); c.depth.to(k, { damping: 1, response: 0.5 + k * 0.05 }); });
      layout();
    }
    window.addEventListener('resize', layout);
    start();
  }

  // ================================================================ bookcase
  var SHELF = [
    ['Middlemarch', 'George Eliot', 2026, 5, 880, '#365e52', 'A whole town’s hopes and mistakes, and the best last paragraph in English.'],
    ['Persuasion', 'Jane Austen', 2025, 5, 249, '#8a5a6b', 'Eight years later, a second chance — and a letter.'],
    ['The Odyssey', 'Homer', 2026, 4, 541, '#2f4a7a', 'The long way home, told around a fire.'],
    ['Moby-Dick', 'Herman Melville', 2026, 4, 720, '#5a2a24', 'A whale, a captain, and everything there is to know about both.'],
    ['Os Maias', 'Eça de Queirós', 2025, 5, 712, '#9a7a3a', 'Lisbon, a family, and a secret that undoes them.'],
    ['Kokoro', 'Natsume Sōseki', 2025, 4, 248, '#7a2e2a', 'A student, his teacher, and what the teacher never said.'],
    ['Anna Karenina', 'Leo Tolstoy', 2024, 5, 864, '#3c5a3a', 'Two marriages, one train, and the whole of Russia around them.'],
    ['Emma', 'Jane Austen', 2024, 4, 474, '#b07a52', 'A matchmaker who sees everyone clearly except herself.'],
    ['Dubliners', 'James Joyce', 2024, 4, 224, '#44505e', 'Fifteen evenings in one city, each ending in a small revelation.'],
    ['Ensaio sobre a Cegueira', 'José Saramago', 2025, 5, 310, '#c0a04a', 'A city goes blind, and finds out what it is.'],
    ['The Leopard', 'Lampedusa', 2023, 5, 320, '#6a4a7d', 'A prince watches his world change so that it can stay the same.'],
    ['Jane Eyre', 'Charlotte Brontë', 2023, 4, 532, '#4a2f2a', 'A governess who will not be anyone’s but her own.'],
    ['Bleak House', 'Charles Dickens', 2023, 4, 1017, '#2e3e4e', 'A lawsuit so long nobody remembers what it was about.'],
    ['Mrs Dalloway', 'Virginia Woolf', 2024, 4, 194, '#8aa0a0', 'One June day in London, from the inside.'],
    ['Pride and Prejudice', 'Jane Austen', 2022, 5, 480, '#6a4a7d', 'First impressions, and why you shouldn’t trust them.'],
    ['Crime and Punishment', 'Fyodor Dostoevsky', 2022, 5, 671, '#3a3a3a', 'A murder in the first part; everything else is the cost.'],
    ['O Primo Basílio', 'Eça de Queirós', 2022, 4, 420, '#7a5030', 'A bored marriage, a cousin back from Brazil, a maid who knows.'],
    ['Madame Bovary', 'Gustave Flaubert', 2021, 4, 329, '#9a4a5a', 'Novels promised her a life the provinces couldn’t give.'],
    ['Wuthering Heights', 'Emily Brontë', 2021, 3, 416, '#3e4a3a', 'Love as weather, out on the moors.'],
    ['The Remains of the Day', 'Kazuo Ishiguro', 2023, 5, 258, '#5a6a8a', 'A butler’s road trip, and everything he isn’t saying.'],
    ['Stoner', 'John Williams', 2024, 5, 288, '#7a6a4a', 'An ordinary life, looked at closely enough to break your heart.'],
    ['Things Fall Apart', 'Chinua Achebe', 2022, 4, 209, '#8a4a2a', 'A strong man, and the arrival of a world he can’t fight.'],
    ['One Hundred Years of Solitude', 'Gabriel García Márquez', 2021, 5, 417, '#2a6a5a', 'Seven generations, one town, and the rain that won’t stop.'],
    ['Middlesex', 'Jeffrey Eugenides', 2021, 4, 529, '#a0703a', 'A family history told by the person it all led to.'],
    ['Beloved', 'Toni Morrison', 2022, 5, 324, '#5a2a3a', 'A house, a ghost, and a past that will not stay past.'],
    ['Persepolis', 'Marjane Satrapi', 2023, 4, 341, '#222222', 'Growing up in Tehran, in black and white.'],
    ['Lolly Willowes', 'Sylvia Townsend Warner', 2024, 4, 222, '#4a6a3a', 'An aunt leaves the family for the woods, and is delighted.'],
    ['The Hearing Trumpet', 'Leonora Carrington', 2025, 4, 192, '#7a5a8a', 'A ninety-two-year-old in a very strange home.']
  ];

  var view = document.querySelector('.case-view');
  if (view) setUpCase(view);

  function setUpCase(view) {
    var track = view.querySelector('.case-track');
    var info = document.querySelector('.case-info');
    var sw = info.querySelector('.sw'), title = info.querySelector('h3'), by = info.querySelector('.by'),
        meta = info.querySelector('.meta'), moreText = info.querySelector('.more-text'), moreP = moreText.querySelector('p'),
        plus = info.querySelector('.plus');
    var tracker = new F.VelocityTracker();
    var spines = [];

    SHELF.forEach(function (b, i) {
      var w = clamp(Math.round(24 + b[4] / 28), 28, 58);
      var h = 176 + ((i * 37) % 5) * 13 + (b[4] > 600 ? 12 : 0);
      var node = el('button', 'spine', '<span class="st">' + esc(b[0]) + '</span><span class="sa">' + esc(b[1].split(' ').pop()) + '</span>');
      node.type = 'button';
      node.tabIndex = -1;
      node.style.width = w + 'px';
      node.style.height = h + 'px';
      node.style.setProperty('--s', b[5]);
      node.setAttribute('aria-label', b[0] + ', ' + b[1]);
      var lift = new F.Spring(0, { precision: 0.05 });
      lift.onChange = function (y) { node.style.transform = 'translateY(' + y + 'px)'; };
      track.appendChild(node);
      spines.push({ node: node, lift: lift });
    });

    var sx = new F.Spring(0, { precision: 0.1 });
    sx.onChange = function (x) { track.style.transform = 'translate3d(' + x + 'px,0,0)'; };
    function lowest() { return Math.min(0, view.clientWidth - track.scrollWidth); }

    /** Past either end the shelf follows less and less, then springs back. */
    function soft(x) {
      var lo = lowest(), w = view.clientWidth;
      if (x > 0) return F.rubberband(x, w);
      if (x < lo) return lo + F.rubberband(x - lo, w);
      return x;
    }

    // ---- choosing a book
    var chosen = -1;
    var open = false;
    var more = new F.Spring(0, { precision: 0.5 });
    more.onChange = function (h) { moreText.style.height = h + 'px'; };

    function choose(i, scroll) {
      if (i < 0 || i >= SHELF.length) return;
      if (chosen >= 0) {
        spines[chosen].node.classList.remove('is-on');
        spines[chosen].lift.to(0, { damping: 1, response: 0.35 });
      }
      chosen = i;
      var s = spines[i];
      s.node.classList.add('is-on');
      // Pulled out a little, the way you'd tip a book towards you.
      s.lift.to(-20, { damping: 0.8, response: 0.35 });
      var b = SHELF[i];
      sw.style.setProperty('--s', b[5]);
      title.textContent = b[0];
      by.textContent = b[1];
      meta.textContent = 'Read in ' + b[2] + ' · ' + '★★★★★'.slice(0, b[3]) + ' · ' + b[4] + ' pages';
      moreP.textContent = b[6];
      if (open) { more.stop(); moreText.style.height = 'auto'; more.set(moreText.scrollHeight); }
      if (scroll) reveal(i);
    }

    function reveal(i) {
      var n = spines[i].node, pad = 24, x = sx.value, w = view.clientWidth;
      var left = n.offsetLeft + x, right = left + n.offsetWidth;
      var target = x;
      if (left < pad) target = x + (pad - left);
      else if (right > w - pad) target = x - (right - (w - pad));
      target = clamp(target, lowest(), 0);
      if (target !== x) sx.to(target, { damping: 1, response: 0.4 });
    }

    plus.addEventListener('click', function () {
      open = !open;
      plus.setAttribute('aria-expanded', String(open));
      if (!more.isMoving()) more.set(moreText.getBoundingClientRect().height);
      if (open) {
        moreText.style.height = 'auto';
        var full = moreText.scrollHeight;
        moreText.style.height = more.value + 'px';
        more.to(full, { damping: 1, response: 0.35 });
      } else {
        more.to(0, { damping: 1, response: 0.35 });
      }
    });

    // ---- the hand
    var held = null;
    view.addEventListener('pointerdown', function (e) {
      if (e.button !== 0 || held) return;
      sx.stop();   // catches a sliding shelf where it is
      held = { id: e.pointerId, x0: e.clientX, gx: e.clientX - sx.value, moved: false, spine: e.target.closest('.spine') };
      try { view.setPointerCapture(e.pointerId); } catch (_) {}
      tracker.reset();
      tracker.add(e.clientX, 0, e.timeStamp);
    });
    view.addEventListener('pointermove', function (e) {
      if (!held || e.pointerId !== held.id) return;
      tracker.add(e.clientX, 0, e.timeStamp);
      if (!held.moved) {
        if (Math.abs(e.clientX - held.x0) < 8) return;   // still a tap
        held.moved = true;
        held.gx = e.clientX - sx.value;
        view.classList.add('is-held');
      }
      sx.set(soft(e.clientX - held.gx));
    });
    function release(e) {
      if (!held || e.pointerId !== held.id) return;
      var h = held;
      held = null;
      view.classList.remove('is-held');
      if (!h.moved) {
        if (h.spine && e.type === 'pointerup') choose(spines.findIndex(function (s) { return s.node === h.spine; }), true);
        else if (sx.value > 0 || sx.value < lowest()) sx.to(clamp(sx.value, lowest(), 0));
        return;
      }
      var v = e.type === 'pointercancel' ? 0 : tracker.velocity(e.timeStamp).x;
      var lo = lowest(), x = sx.value;
      if (x > 0 || x < lo) {
        sx.to(clamp(x, lo, 0), { velocity: v, damping: 1, response: 0.45 });
        return;
      }
      // Thrown: work out where it would stop, then settle on the nearest
      // book edge to there, carrying the hand's speed into the spring.
      var resting = x + F.project(v);
      var target = clamp(resting, lo, 0);
      if (target > lo && target < 0) {
        var best = target, gap = Infinity;
        spines.forEach(function (s) {
          var edge = clamp(24 - s.node.offsetLeft, lo, 0);
          if (Math.abs(edge - target) < gap) { gap = Math.abs(edge - target); best = edge; }
        });
        target = best;
      }
      var bounced = resting !== target && (resting > 0 || resting < lo);
      sx.to(target, { velocity: v, damping: bounced ? 0.85 : 1, response: 0.55 });
    }
    view.addEventListener('pointerup', release);
    view.addEventListener('pointercancel', release);

    // A trackpad's sideways swipe slides it too; up and down still scroll the page.
    view.addEventListener('wheel', function (e) {
      if (Math.abs(e.deltaX) <= Math.abs(e.deltaY)) return;
      e.preventDefault();
      sx.stop();
      sx.set(clamp(sx.value - e.deltaX, lowest(), 0));
    }, { passive: false });

    view.addEventListener('keydown', function (e) {
      if (e.key === 'ArrowRight') { e.preventDefault(); choose(Math.min(SHELF.length - 1, chosen + 1), true); }
      else if (e.key === 'ArrowLeft') { e.preventDefault(); choose(Math.max(0, chosen - 1), true); }
      else if (e.key === 'Enter' || e.key === ' ') { e.preventDefault(); plus.click(); }
    });
    window.addEventListener('resize', function () { sx.set(clamp(sx.value, lowest(), 0)); });

    choose(0, false);
  }
})();
