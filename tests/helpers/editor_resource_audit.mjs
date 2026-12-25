/** Page-side audit of what the production editor bundle keeps alive: window and
 * document listeners, timers, animation frames, and DOM observers.
 *
 * `installResourceAudit` runs in the page before any editor code
 * (`page.addInitScript(installResourceAudit)`), so it must not refer to
 * anything outside itself. Every wrapped call is forwarded to the browser
 * unchanged; the audit only notes calls whose stack passes through
 * `/editor.js`. It replaces no behaviour, so it is not a mock.
 *
 * `window.__actualUiResources()` returns what is registered now, each entry
 * with the stack that registered it.
 */
export function installResourceAudit() {
  const registrations = [], pending = new Map(), observers = new Set();
  const production = stack => stack.includes('/editor.js');
  const capture = options => typeof options === 'boolean' ? options : !!options?.capture;
  const addEvent = EventTarget.prototype.addEventListener, removeEvent = EventTarget.prototype.removeEventListener;
  EventTarget.prototype.addEventListener = function (type, fn, options) {
    const stack = new Error().stack || '';
    if ((this === window || this === document) && production(stack) &&
        !registrations.some(r => r.target === this && r.type === type && r.fn === fn && r.capture === capture(options))) {
      registrations.push({target: this, type, fn, capture: capture(options), stack});
    }
    return addEvent.call(this, type, fn, options);
  };
  EventTarget.prototype.removeEventListener = function (type, fn, options) {
    const index = registrations.findIndex(r =>
      r.target === this && r.type === type && r.fn === fn && r.capture === capture(options));
    if (index >= 0) registrations.splice(index, 1);
    return removeEvent.call(this, type, fn, options);
  };
  for (const [schedule, cancel, repeat] of [
    ['setTimeout', 'clearTimeout', false],
    ['setInterval', 'clearInterval', true],
    ['requestAnimationFrame', 'cancelAnimationFrame', false],
  ]) {
    const native = window[schedule], clear = window[cancel];
    window[schedule] = function (callback, ...args) {
      const stack = new Error().stack || '';
      let id;
      const forwarded = typeof callback === 'function' ? function (...values) {
        if (!repeat) pending.delete(schedule + ':' + id);
        return callback.apply(this, values);
      } : callback;
      id = native.call(this, forwarded, ...args);
      if (production(stack)) pending.set(schedule + ':' + id, {schedule, stack});
      return id;
    };
    window[cancel] = function (id) {
      pending.delete(schedule + ':' + id);
      return clear.call(this, id);
    };
  }
  for (const name of ['MutationObserver', 'ResizeObserver']) {
    const Native = window[name];
    window[name] = class extends Native {
      constructor(callback) { super(callback); this.auditStack = new Error().stack || ''; }
      observe(...args) {
        if (production(this.auditStack)) observers.add(this);
        return super.observe(...args);
      }
      disconnect() { observers.delete(this); return super.disconnect(); }
    };
  }
  window.__actualUiResources = () => ({
    listeners: registrations.map(r => ({
      type: r.type, target: r.target === window ? 'window' : 'document', name: r.fn?.name || '', stack: r.stack,
    })),
    pending: [...pending.values()],
    observers: [...observers].map(o => ({type: o.constructor.name, stack: o.auditStack})),
  });
  // The popover widget's own document listeners, by the names it gives them.
  const listeners = new Set(), add = Document.prototype.addEventListener, remove = Document.prototype.removeEventListener;
  Document.prototype.addEventListener = function (type, fn, ...rest) {
    if ((type === 'keydown' && fn?.name === 'key') || (type === 'pointerdown' && fn?.name === 'pointer')) listeners.add(fn);
    return add.call(this, type, fn, ...rest);
  };
  Document.prototype.removeEventListener = function (type, fn, ...rest) {
    listeners.delete(fn);
    return remove.call(this, type, fn, ...rest);
  };
  window.__actualPopoverListenerCount = () => listeners.size;
}
