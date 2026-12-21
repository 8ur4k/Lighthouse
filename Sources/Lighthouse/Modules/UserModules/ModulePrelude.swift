/// The JavaScript every script module runs after: it builds `lh` from what the host (`__host`) offers and from the
/// module's permissions. Undeclared parts of `lh` still exist, but throw an error that says what to add to
/// module.json, so an AI writing a module learns the rule from the error itself.
enum ModulePrelude {
    static let source = #"""
(function () {
  'use strict';
  const host = globalThis.__host;
  delete globalThis.__host;
  const perms = JSON.parse(host.permissions());
  const callbacks = new Map();      // "<surface>:<n>" → function, replaced on every render of that surface
  const persistent = new Map();     // timers and pending requests
  let nextId = 1;
  let definition = null;
  let surface = 'main';

  function str(v) {
    if (typeof v === 'string') return v;
    if (v instanceof Error) return v.stack ? v.message + '\n' + v.stack : String(v.message);
    try { return JSON.stringify(v); } catch (e) { return String(v); }
  }
  const consoleObj = {};
  for (const level of ['log', 'info', 'warn', 'error', 'debug']) {
    consoleObj[level] = (...args) => host.log(level, args.map(str).join(' '));
  }
  globalThis.console = consoleObj;

  // A module may not turn text it got (from the internet, its storage, its program) into code: eval and every
  // Function constructor throw. Prototypes stay, so `instanceof Function` keeps working.
  function refuse(what) {
    const f = function () {
      host.codeRunBlocked();
      throw new Error(what + ' is not allowed in Lighthouse modules: a module may not run code it receives.');
    };
    return f;
  }
  const evalBlock = refuse('eval()');
  Object.defineProperty(globalThis, 'eval', { value: evalBlock, writable: false, configurable: false });
  for (const sample of [function () {}, async function () {}, function* () {}, async function* () {}]) {
    const proto = Object.getPrototypeOf(sample);
    const blocked = refuse('new Function()');
    blocked.prototype = proto;
    Object.defineProperty(proto, 'constructor', { value: blocked, writable: false, configurable: false });
    if (proto === Function.prototype) {
      Object.defineProperty(globalThis, 'Function', { value: blocked, writable: false, configurable: false });
    }
  }

  function needs(name, key, example) {
    return function () {
      throw new Error(name + ' needs permission "' + key + '" in module.json, e.g. "permissions": { ' + example + ' }');
    };
  }
  function cb(fn) {
    if (typeof fn !== 'function') return undefined;
    const id = surface + ':' + (nextId++);
    callbacks.set(id, fn);
    return id;
  }
  function keep(fn) {
    const id = 'p:' + (nextId++);
    persistent.set(id, fn);
    return id;
  }

  // ---- UI: plain objects the host draws with native controls ------------------------------------------------
  function isProps(x) { return x && typeof x === 'object' && !Array.isArray(x) && x.type === undefined; }
  function flat(list) {
    const out = [];
    for (const c of list) {
      if (c === null || c === undefined || c === false || c === true) continue;
      if (Array.isArray(c)) out.push(...flat(c));
      else if (typeof c === 'string' || typeof c === 'number') out.push({ type: 'text', text: String(c) });
      else out.push(c);
    }
    return out;
  }
  function container(type) {
    return function (...args) {
      const props = isProps(args[0]) ? args.shift() : {};
      return Object.assign({}, props, { type: type, children: flat(args) });
    };
  }
  const ui = {
    vstack: container('vstack'),
    hstack: container('hstack'),
    grid: container('grid'),
    section: container('section'),
    card: container('card'),
    text: (text, props) => Object.assign({}, props, { type: 'text', text: String(text) }),
    icon: (symbol, props) => Object.assign({}, props, { type: 'icon', symbol: String(symbol) }),
    badge: (text, props) => Object.assign({}, props, { type: 'badge', text: String(text) }),
    stat: (props) => Object.assign({}, props, { type: 'stat', value: props && props.value !== undefined ? String(props.value) : '' }),
    chart: (values, props) => Object.assign({}, props, { type: 'chart', values: (values || []).map(Number) }),
    progress: (value, props) => Object.assign({}, props, { type: 'progress', value: Number(value) || 0 }),
    divider: () => ({ type: 'divider' }),
    spacer: () => ({ type: 'spacer' }),
    empty: (text, props) => Object.assign({}, props, { type: 'empty', text: String(text || '') }),
    button: (label, onClick, props) => Object.assign({}, props, { type: 'button', label: String(label), action: cb(onClick) }),
    toggle: (label, value, onChange, props) => Object.assign({}, props, { type: 'toggle', label: String(label), value: !!value, action: cb(onChange) }),
    slider: (value, props, onChange) => Object.assign({}, props, { type: 'slider', value: Number(value) || 0, action: cb(onChange) }),
    picker: (options, value, onChange, props) => Object.assign({}, props, {
      type: 'picker', value: String(value),
      options: (options || []).map(o => typeof o === 'object' ? { value: String(o.value), label: String(o.label !== undefined ? o.label : o.value) } : { value: String(o), label: String(o) }),
      action: cb(onChange)
    }),
    textField: (value, props, onChange) => Object.assign({}, props, { type: 'textField', value: String(value === undefined ? '' : value), action: cb(onChange) }),
    list: (items, props) => Object.assign({}, props, {
      type: 'list',
      items: (items || []).map(i => Object.assign({}, i, { action: cb(i.onClick), onClick: undefined, trailing: i.trailing !== undefined ? String(i.trailing) : undefined }))
    }),
  };

  // ---- lh ---------------------------------------------------------------------------------------------------
  const lh = {
    sdk: 1,
    module: JSON.parse(host.manifest()),
    ui: ui,
    state: {},
    define(def) {
      if (!def || typeof def.render !== 'function') throw new Error('lh.define needs an object with a render() function');
      definition = def;
    },
    setState(patch) {
      Object.assign(lh.state, typeof patch === 'function' ? patch(lh.state) : patch);
      host.render();
    },
    refresh() { host.render(); },
    every(seconds, fn) {
      if (typeof fn !== 'function') throw new Error('lh.every(seconds, fn) needs a function');
      const id = keep(fn);
      host.timer(id, Math.max(1, Number(seconds) || 1), true);
      return id;
    },
    after(seconds, fn) {
      if (typeof fn !== 'function') throw new Error('lh.after(seconds, fn) needs a function');
      const id = keep(() => { persistent.delete(id); fn(); });
      host.timer(id, Math.max(0.05, Number(seconds) || 0), false);
      return id;
    },
    cancel(id) { if (persistent.delete(id)) host.cancelTimer(id); },
    format: {
      bytes: (n) => host.formatBytes(Number(n) || 0),
      percent: (n) => (Math.round((Number(n) || 0) * 10) / 10) + '%',
      duration: (s) => host.formatDuration(Number(s) || 0),
    },
  };

  lh.system = perms.system ? () => JSON.parse(host.system()) : needs('lh.system()', 'system', '"system": true');
  lh.processes = perms.processes ? () => JSON.parse(host.processes()) : needs('lh.processes()', 'processes', '"processes": true');
  lh.notify = perms.notifications ? (title, body) => host.notify(String(title), String(body === undefined ? '' : body))
                                  : needs('lh.notify()', 'notifications', '"notifications": true');
  if (perms.storage) {
    lh.storage = {
      get(key, fallback) { const v = host.storageGet(String(key)); return v === undefined || v === null ? fallback : JSON.parse(v); },
      set(key, value) { const ok = host.storageSet(String(key), JSON.stringify(value === undefined ? null : value)); if (!ok) throw new Error('lh.storage is full (5 MB)'); },
      remove(key) { host.storageRemove(String(key)); },
      keys() { return JSON.parse(host.storageKeys()); },
    };
  } else {
    const no = needs('lh.storage', 'storage', '"storage": true');
    lh.storage = { get: no, set: no, remove: no, keys: no };
  }
  if (perms.network && perms.network.length) {
    lh.fetch = function (url, options) {
      return new Promise((resolve, reject) => {
        const id = keep((ok, payload) => {
          persistent.delete(id);
          if (!ok) { reject(new Error(payload)); return; }
          const r = JSON.parse(payload);
          resolve({
            ok: r.status >= 200 && r.status < 300, status: r.status, headers: r.headers, url: r.url,
            text: () => Promise.resolve(r.body),
            json: () => new Promise((res, rej) => { try { res(JSON.parse(r.body)); } catch (e) { rej(e); } }),
          });
        });
        host.fetch(String(url), JSON.stringify(options || {}), id);
      });
    };
  } else {
    lh.fetch = needs('lh.fetch()', 'network', '"network": ["api.example.com"]');
  }
  const workerHandlers = new Map();
  if (perms.native) {
    lh.worker = Object.freeze({
      call(method, params) {
        return new Promise((resolve, reject) => {
          const id = keep((ok, payload) => {
            persistent.delete(id);
            if (!ok) { reject(new Error(payload)); return; }
            try { resolve(JSON.parse(payload)); } catch (e) { resolve(payload); }
          });
          host.workerCall(String(method), JSON.stringify(params === undefined ? {} : params), id);
        });
      },
      on(event, fn) {
        if (typeof fn !== 'function') throw new Error('lh.worker.on(event, fn) needs a function');
        workerHandlers.set(String(event), fn);
      },
      get running() { return host.workerRunning(); },
    });
  } else {
    const no = needs('lh.worker', 'native', '"native": true');
    lh.worker = { call: no, on: no, running: false };
  }
  Object.freeze(lh.ui);
  Object.freeze(lh.format);
  globalThis.lh = lh;

  // ---- Called by the host -----------------------------------------------------------------------------------
  globalThis.__lh = Object.freeze({
    start() {
      if (!definition) throw new Error('The module never called lh.define({ render() { … } })');
      if (typeof definition.start === 'function') definition.start();
    },
    stop() { if (definition && typeof definition.stop === 'function') definition.stop(); },
    hasOverview() { return !!(definition && typeof definition.overview === 'function'); },
    render(which) {
      if (!definition) return 'null';
      const fn = which === 'overview' ? definition.overview : definition.render;
      if (typeof fn !== 'function') return 'null';
      for (const k of Array.from(callbacks.keys())) if (k.startsWith(which + ':')) callbacks.delete(k);
      surface = which;
      try { return JSON.stringify(flat([fn.call(definition)])[0] || null); }
      finally { surface = 'main'; }
    },
    invoke(id, arg) {
      const f = callbacks.get(id) || persistent.get(id);
      if (!f) return false;
      f(arg);
      return true;
    },
    settle(id, ok, payload) { const f = persistent.get(id); if (f) f(ok, payload); },
    event(name, payload) {
      const f = workerHandlers.get(name);
      if (!f) return;
      let data = payload;
      try { data = JSON.parse(payload); } catch (e) {}
      f(data);
    },
  });
})();
"""#
}
