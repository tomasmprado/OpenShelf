/* OpenShelf — shared behaviour.
   Everything that moves does so on a spring that starts from where it is
   now and from how fast it's going, so any motion can be grabbed, reversed
   or redirected half-way. */
(function () {
  'use strict';

  var reduceMotion = window.matchMedia('(prefers-reduced-motion: reduce)');

  // ---------------------------------------------------------------- springs
  // Described the way Apple does: a damping ratio (1 = no overshoot, less =
  // a little bounce) and a response (roughly how long it takes, in seconds).
  var running = new Set();
  var last = 0;
  function frame(now) {
    var dt = last ? Math.min((now - last) / 1000, 1 / 30) : 1 / 60;
    last = now;
    running.forEach(function (spring) { spring._step(dt); });
    if (running.size) requestAnimationFrame(frame); else last = 0;
  }
  function wake() { if (running.size === 1) requestAnimationFrame(frame); }

  function Spring(value, options) {
    options = options || {};
    this.value = value || 0;
    this.velocity = 0;
    this.target = this.value;
    this.damping = options.damping != null ? options.damping : 1;
    this.response = options.response != null ? options.response : 0.4;
    this.precision = options.precision != null ? options.precision : 0.01;
    this.onChange = options.onChange || null;
    this._onRest = null;
  }
  Spring.prototype.isMoving = function () { return running.has(this); };
  /** Jumps straight to a value, stopping any motion. */
  Spring.prototype.set = function (value) {
    this.stop();
    this.value = this.target = value;
    this.velocity = 0;
    if (this.onChange) this.onChange(value);
  };
  /** Stops where it is now, keeping its speed for a later hand-off. */
  Spring.prototype.stop = function () {
    running.delete(this);
    this._onRest = null;
  };
  /** Heads for `target` from the current value and speed. A new target
      mid-flight carries the speed on, so there's never a jolt. */
  Spring.prototype.to = function (target, options) {
    options = options || {};
    this.target = target;
    if (options.velocity != null) this.velocity = options.velocity;
    if (options.damping != null) this.damping = options.damping;
    if (options.response != null) this.response = options.response;
    this._onRest = options.onRest || null;
    if (reduceMotion.matches && !options.always) {
      var rest = this._onRest;
      this.set(target);
      if (rest) rest();
      return this;
    }
    if (!running.has(this)) { running.add(this); wake(); }
    return this;
  };
  Spring.prototype._step = function (dt) {
    var stiffness = Math.pow(2 * Math.PI / this.response, 2);
    var friction = 4 * Math.PI * this.damping / this.response;
    var steps = Math.ceil(dt / (1 / 240));
    var h = dt / steps;
    for (var i = 0; i < steps; i++) {
      var force = -stiffness * (this.value - this.target) - friction * this.velocity;
      this.velocity += force * h;
      this.value += this.velocity * h;
    }
    if (Math.abs(this.value - this.target) < this.precision && Math.abs(this.velocity) < this.precision * 10) {
      this.value = this.target;
      this.velocity = 0;
      running.delete(this);
      if (this.onChange) this.onChange(this.value);
      var rest = this._onRest;
      this._onRest = null;
      if (rest) rest();
      return;
    }
    if (this.onChange) this.onChange(this.value);
  };

  // ---------------------------------------------------------------- gestures
  /** Remembers the last few pointer positions, for the speed at release. */
  function VelocityTracker() { this.points = []; }
  VelocityTracker.prototype.reset = function () { this.points = []; };
  VelocityTracker.prototype.add = function (x, y, t) {
    this.points.push({ x: x, y: y, t: t });
    while (this.points.length > 2 && t - this.points[0].t > 100) this.points.shift();
  };
  /** Pixels per second; nothing if the pointer stopped before letting go. */
  VelocityTracker.prototype.velocity = function (now) {
    var p = this.points;
    if (p.length < 2 || now - p[p.length - 1].t > 60) return { x: 0, y: 0 };
    var a = p[0], b = p[p.length - 1], dt = (b.t - a.t) / 1000;
    if (dt <= 0) return { x: 0, y: 0 };
    return { x: (b.x - a.x) / dt, y: (b.y - a.y) / dt };
  };

  /** Where a throw at this speed would come to rest (as scrolling slows). */
  function project(velocity, rate) {
    rate = rate || 0.998;
    return (velocity / 1000) * rate / (1 - rate);
  }

  /** Past an edge, things follow less the further you pull. */
  function rubberband(overshoot, dimension, constant) {
    constant = constant || 0.55;
    return (overshoot * dimension * constant) / (dimension + constant * Math.abs(overshoot));
  }

  window.Fluid = {
    Spring: Spring, VelocityTracker: VelocityTracker, project: project, rubberband: rubberband,
    reduceMotion: reduceMotion
  };

  // ---------------------------------------------------------------- the bar
  var bar = document.querySelector('.top');
  if (bar) {
    var onScroll = function () { bar.classList.toggle('is-scrolled', window.scrollY > 4); };
    window.addEventListener('scroll', onScroll, { passive: true });
    onScroll();
    setUpMenu(bar);
  }

  /** The phone menu: grows out of its button and shrinks back into it. */
  function setUpMenu(bar) {
    var nav = bar.querySelector('nav');
    if (!nav) return;
    var button = document.createElement('button');
    button.type = 'button';
    button.className = 'menu-button';
    button.setAttribute('aria-label', 'Menu');
    button.setAttribute('aria-expanded', 'false');
    button.innerHTML = '<svg viewBox="0 0 20 20" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round"><path d="M4 7h12M4 13h12"/></svg>';
    var menu = document.createElement('div');
    menu.className = 'menu';
    menu.id = 'site-menu';
    button.setAttribute('aria-controls', menu.id);
    nav.querySelectorAll('a:not(.cta-small)').forEach(function (a) {
      var copy = a.cloneNode(true);
      copy.removeAttribute('class');
      if (a.classList.contains('here')) copy.className = 'here';
      menu.appendChild(copy);
    });
    nav.after(button);
    button.after(menu);

    var open = false;
    var progress = new Spring(0, { damping: 1, response: 0.3, precision: 0.002 });
    progress.onChange = function (p) {
      menu.style.opacity = Math.min(1, p * 1.4);
      menu.style.transform = 'scale(' + (0.86 + 0.14 * p) + ')';
    };
    function setOpen(next, focusFirst) {
      if (next === open) return;
      open = next;
      button.setAttribute('aria-expanded', String(open));
      if (open) {
        menu.classList.add('is-open');
        progress.to(1, { onRest: null });
        if (focusFirst) { var first = menu.querySelector('a'); if (first) first.focus(); }
      } else {
        // Shrinks back into the button it came from; any time before it's
        // gone, opening again just turns it round.
        progress.to(0, { onRest: function () { menu.classList.remove('is-open'); } });
      }
    }
    button.addEventListener('click', function (e) { setOpen(!open, e.detail === 0); });
    document.addEventListener('pointerdown', function (e) {
      if (open && !menu.contains(e.target) && !button.contains(e.target)) setOpen(false);
    });
    document.addEventListener('keydown', function (e) {
      if (open && e.key === 'Escape') { setOpen(false); button.focus(); }
    });
    menu.addEventListener('click', function (e) { if (e.target.closest('a')) setOpen(false); });
  }

  // ---------------------------------------------------------------- copy
  var check = '<svg class="done" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round"><path d="M3.5 8.5l3 3 6-7"/></svg>';
  document.querySelectorAll('[data-copy]').forEach(function (button) {
    button.classList.add('copy');
    button.innerHTML = '<span class="idle">Copy</span>' + check + '<span class="done">Copied</span>';
    var timer;
    button.addEventListener('click', function () {
      var text = document.getElementById(button.dataset.copy).textContent;
      if (!navigator.clipboard) return;
      navigator.clipboard.writeText(text).then(function () {
        button.classList.add('is-done');
        clearTimeout(timer);
        timer = setTimeout(function () { button.classList.remove('is-done'); }, 1800);
      }, function () {});
    });
  });

  // ---------------------------------------------------------------- disclosures
  document.querySelectorAll('details.disclosure').forEach(function (details) {
    var summary = details.querySelector(':scope > summary');
    var body = document.createElement('div');
    body.className = 'body';
    while (summary.nextSibling) body.appendChild(summary.nextSibling);
    details.appendChild(body);
    details.dataset.open = String(details.open);

    var height = new Spring(0, { damping: 1, response: 0.35, precision: 0.5 });
    height.onChange = function (h) { body.style.height = h + 'px'; };

    summary.addEventListener('click', function (e) {
      e.preventDefault();
      var opening = details.dataset.open !== 'true';
      details.dataset.open = String(opening);
      // From the height it has right now, so a second click mid-way just
      // sends it back.
      var current = details.open ? body.getBoundingClientRect().height : 0;
      if (!height.isMoving()) height.set(current);
      if (opening) {
        details.open = true;
        body.style.height = 'auto';
        var full = body.scrollHeight;
        body.style.height = height.value + 'px';
        height.to(full, { onRest: function () { body.style.height = ''; } });
      } else {
        height.to(0, { onRest: function () { details.open = false; body.style.height = ''; } });
      }
    });
  });

  // ---------------------------------------------------------------- contents
  // The guide's and What's New's sidebar follows the section you're reading.
  (function () {
    var links = Array.prototype.slice.call(document.querySelectorAll('.toc a'));
    if (!('IntersectionObserver' in window) || !links.length) return;
    var byId = {};
    links.forEach(function (a) { byId[a.getAttribute('href').slice(1)] = a; });
    var observer = new IntersectionObserver(function (entries) {
      entries.forEach(function (entry) {
        if (!entry.isIntersecting) return;
        links.forEach(function (a) { a.classList.remove('on'); });
        var link = byId[entry.target.id];
        if (link) link.classList.add('on');
      });
    }, { rootMargin: '-80px 0px -70% 0px' });
    document.querySelectorAll('article section[id]').forEach(function (s) { observer.observe(s); });
    document.querySelectorAll('.toc-mobile a').forEach(function (a) {
      a.addEventListener('click', function () {
        var d = a.closest('details');
        if (d && d.dataset.open === 'true') d.querySelector('summary').click();
      });
    });
  })();
})();
