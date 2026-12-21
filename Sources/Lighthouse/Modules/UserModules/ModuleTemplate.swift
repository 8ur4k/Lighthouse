import Foundation

/// The files of a new module: a working example plus everything an author (or an AI agent opening the folder) needs
/// to know: `CLAUDE.md` / `AGENTS.md` (the rules), `lighthouse.d.ts` (the whole API with types), `module.schema.json`
/// (module.json is checked while typing) and `jsconfig.json` (editors type-check main.js).
enum ModuleTemplate {
    static func slug(_ name: String) -> String {
        let folded = name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US")).lowercased()
        let s = folded.map { $0.isLetter || $0.isNumber ? $0 : "-" }
        let joined = String(s).split(separator: "-").joined(separator: "-")
        return joined.isEmpty ? "module" : String(joined.prefix(40))
    }

    static func write(to folder: URL, id: String, name: String, category: ModuleKind = .tools) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let manifest = """
        {
          "$schema": "./module.schema.json",
          "id": "\(id)",
          "name": "\(name.replacingOccurrences(of: "\"", with: "'"))",
          "version": "1.0.0",
          "description": "What this module does, in one sentence.",
          "author": "\(NSFullUserName().replacingOccurrences(of: "\"", with: "'"))",
          "icon": "sparkles",
          "color": "teal",
          "category": "\(category.rawValue)",
          "main": "main.js",
          "lighthouse": 1,
          "permissions": {
            "system": true,
            "processes": true,
            "storage": true,
            "notifications": true
          }
        }

        """
        let files: [(String, String)] = [
            ("module.json", manifest),
            ("main.js", mainJS),
            ("lighthouse.d.ts", dts),
            ("module.schema.json", schema),
            ("jsconfig.json", jsconfig),
            ("CLAUDE.md", guide),
            ("AGENTS.md", guide),
            ("README.md", readme(name)),
            (".gitignore", ".DS_Store\n.build/\n"),
        ]
        for (n, text) in files {
            try text.write(to: folder.appendingPathComponent(n), atomically: true, encoding: .utf8)
        }
    }

    /// Only the documentation files (to refresh an old module folder with a newer SDK's docs).
    static let docFiles: [(String, String)] = [("lighthouse.d.ts", dts), ("module.schema.json", schema), ("CLAUDE.md", guide), ("AGENTS.md", guide)]

    static func readme(_ name: String) -> String {
        """
        # \(name)

        A [Lighthouse](https://github.com/8ur4k/Lighthouse) module.

        - `module.json` — name, version and permissions.
        - `main.js` — the module. Saving it reloads the module in Lighthouse at once.
        - `CLAUDE.md` / `AGENTS.md` — how a Lighthouse module works (read by AI agents automatically).
        - `lighthouse.d.ts` — every function of `lh` with its types.

        Share it: Lighthouse › Modules › your module › Export (a `.lhmodule` file).

        """
    }

    // MARK: main.js

    static let mainJS = #"""
// @ts-check
/// <reference path="./lighthouse.d.ts" />
//
// A Lighthouse module. Read CLAUDE.md first: this is NOT a web page or a Node.js script.
// There is no DOM, no `window`, no `require`/`import`, no npm. Everything goes through `lh`.
// Saving this file reloads the module in Lighthouse immediately; errors appear in its Console.

const { ui } = lh;

lh.define({
  // Runs once when the module starts (Lighthouse launch, install, or every save in development).
  start() {
    lh.state.history = [];
    lh.state.opened = (lh.storage.get('opened', 0)) + 1;
    lh.storage.set('opened', lh.state.opened);
    lh.state.warn = lh.storage.get('warn', true);

    // Sample the system every 2 seconds; setState draws the screen again.
    lh.every(2, () => {
      const s = lh.system();
      const history = [...lh.state.history, s.cpu].slice(-60);
      lh.setState({ cpu: s.cpu, memUsed: s.memoryUsed, memTotal: s.memoryTotal, history });
      if (lh.state.warn && s.cpu > 90) lh.notify('CPU is very busy', `${lh.format.percent(s.cpu)} of the whole Mac`);
    });
  },

  // The module's screen. Return a tree of lh.ui elements; called again after every state change or user action.
  render() {
    const st = lh.state;
    const top = lh.processes().slice(0, 5);
    return ui.vstack({ spacing: 16 },
      ui.grid({ columns: 2 },
        ui.stat({ title: 'CPU', value: lh.format.percent(st.cpu || 0), icon: 'cpu', color: 'orange', history: st.history }),
        ui.stat({ title: 'Memory', value: lh.format.bytes(st.memUsed || 0),
                  subtitle: 'of ' + lh.format.bytes(st.memTotal || 0), icon: 'memorychip', color: 'green' }),
      ),
      ui.card({ title: 'Busiest apps', icon: 'flame.fill', color: 'red' },
        ui.list(top.map(p => ({ title: p.name, subtitle: lh.format.bytes(p.memory), trailing: lh.format.percent(p.cpu), icon: 'app.fill' }))),
      ),
      ui.card({ title: 'Settings', icon: 'gearshape.fill' },
        ui.toggle('Notify me when the CPU is above 90 %', st.warn, (on) => {
          lh.storage.set('warn', on);
          lh.setState({ warn: on });
        }),
        ui.text(`This module was started ${st.opened} times.`, { style: 'caption', color: 'secondary' }),
      ),
    );
  },

  // Optional: a small card on Lighthouse's Overview.
  overview() {
    return ui.stat({ title: lh.module.name, value: lh.format.percent(lh.state.cpu || 0), subtitle: 'CPU now',
                     icon: 'sparkles', color: 'teal', history: lh.state.history });
  },
});
"""#

    // MARK: lighthouse.d.ts

    static let dts = #"""
// Lighthouse module SDK 1 — the complete API. A module is plain JavaScript (ES2023) run by JavaScriptCore inside
// Lighthouse, in a sandbox: only `lh`, `console` and the JavaScript language itself exist.
// Not available: DOM, window, document, fetch (use lh.fetch), setTimeout/setInterval (use lh.after/lh.every),
// require, import/export, process, fs, Buffer, npm packages.

/** A colour name. */
type LHColor = 'blue' | 'green' | 'red' | 'orange' | 'yellow' | 'purple' | 'pink' | 'teal' | 'cyan' | 'mint' | 'indigo' |
  'brown' | 'gray' | 'secondary' | 'primary' | 'accent';

/** An SF Symbols name, e.g. "cpu", "bolt.fill", "network", "battery.100percent". */
type LHSymbol = string;

/** One element of the module's screen. Create them with lh.ui; never build them by hand. */
interface LHNode { readonly type: string }
type LHChild = LHNode | string | number | null | undefined | false | LHChild[];

interface LHStackProps { spacing?: number; align?: 'leading' | 'center' | 'trailing' }
interface LHTextProps { style?: 'largeTitle' | 'title' | 'headline' | 'body' | 'callout' | 'caption' | 'mono'; color?: LHColor; bold?: boolean }

interface LHUI {
  /** Children top to bottom. The first argument may be props. */
  vstack(props: LHStackProps, ...children: LHChild[]): LHNode;
  vstack(...children: LHChild[]): LHNode;
  /** Children side by side. */
  hstack(props: LHStackProps, ...children: LHChild[]): LHNode;
  hstack(...children: LHChild[]): LHNode;
  /** A grid with `columns` equal columns (default 2). */
  grid(props: { columns?: number; spacing?: number }, ...children: LHChild[]): LHNode;
  /** A rounded card like Lighthouse's own, with an optional header. */
  card(props: { title?: string; subtitle?: string; icon?: LHSymbol; color?: LHColor }, ...children: LHChild[]): LHNode;
  card(...children: LHChild[]): LHNode;
  /** A titled group without a card background. */
  section(props: { title?: string }, ...children: LHChild[]): LHNode;
  text(text: string | number, props?: LHTextProps): LHNode;
  icon(symbol: LHSymbol, props?: { color?: LHColor; size?: number }): LHNode;
  badge(text: string, props?: { color?: LHColor; icon?: LHSymbol }): LHNode;
  /** A figure tile: title, big value, optional subtitle and a small chart of `history`. */
  stat(props: { title: string; value: string | number; subtitle?: string; icon?: LHSymbol; color?: LHColor; history?: number[] }): LHNode;
  /** A small line chart. `max` fixes the top of the scale (default: the largest value). */
  chart(values: number[], props?: { color?: LHColor; max?: number; height?: number }): LHNode;
  /** A bar from 0 to 1. */
  progress(value: number, props?: { color?: LHColor; label?: string }): LHNode;
  divider(): LHNode;
  spacer(): LHNode;
  /** A quiet placeholder ("Nothing here yet"). */
  empty(text: string, props?: { icon?: LHSymbol }): LHNode;
  button(label: string, onClick: () => void, props?: { style?: 'primary' | 'secondary' | 'destructive'; icon?: LHSymbol }): LHNode;
  toggle(label: string, value: boolean, onChange: (value: boolean) => void): LHNode;
  slider(value: number, props: { min?: number; max?: number; step?: number; label?: string }, onChange: (value: number) => void): LHNode;
  /** Segmented choice. */
  picker(options: (string | { value: string; label?: string })[], value: string, onChange: (value: string) => void): LHNode;
  /** A text field. `onChange` runs when the user presses Return or leaves the field (not on every key). */
  textField(value: string, props: { placeholder?: string; label?: string }, onChange: (value: string) => void): LHNode;
  /** Rows with an optional icon, subtitle, trailing text and click action. */
  list(items: { title: string; subtitle?: string; icon?: LHSymbol; color?: LHColor; trailing?: string | number; onClick?: () => void }[]): LHNode;
}

interface LHSystem {
  /** Share of the whole Mac's CPU, 0–100 (100 = every core busy). */
  cpu: number; cpuPerformance: number; cpuEfficiency: number; cores: number;
  /** Bytes. */
  memoryUsed: number; memoryTotal: number; swapUsed: number;
  memoryPressure: string;
  /** GPU use 0–100. */
  gpu: number; gpuModel: string;
  /** Bytes free / total on the startup disk; bytes per second read / written. */
  diskFree: number; diskTotal: number; diskRead: number; diskWrite: number;
  battery: null | { percent: number; charging: boolean; health: number; cycles: number };
  /** Seconds since the Mac started. */
  uptime: number;
  chip: string; os: string;
  thermal: 'nominal' | 'fair' | 'serious' | 'critical';
}

interface LHProcess {
  /** An app with all its processes (helpers included). */
  name: string; bundleId: string | null;
  /** Share of the whole Mac's CPU, 0–100. */
  cpu: number;
  /** Bytes. */
  memory: number;
  /** Milliwatts (estimate). */
  energy: number;
  processes: number;
}

interface LHResponse {
  ok: boolean; status: number; url: string; headers: Record<string, string>;
  text(): Promise<string>;
  json(): Promise<any>;
}

interface LHModuleDefinition {
  /** Runs once when the module starts. Set up lh.state and timers here. */
  start?(): void;
  /** Returns the module's screen. Called after every lh.setState / user action. Must be fast and have no side effects. */
  render(): LHNode;
  /** Optional small card for Lighthouse's Overview (one stat, a short list…). */
  overview?(): LHNode;
  /** Runs when the module stops (removed, reloaded, Lighthouse quits). Timers are cancelled by Lighthouse. */
  stop?(): void;
}

interface LH {
  /** SDK version (1). */
  readonly sdk: number;
  /** This module's module.json. */
  readonly module: { id: string; name: string; version: string; description?: string; author?: string; permissions?: object };
  readonly ui: LHUI;
  /** The module's state. Change it with setState (or directly inside a UI callback, which redraws anyway). */
  state: Record<string, any>;
  /** Registers the module. Call exactly once, at the top level of main.js. */
  define(definition: LHModuleDefinition): void;
  /** Merges into lh.state and redraws. */
  setState(patch: Record<string, any> | ((state: Record<string, any>) => Record<string, any>)): void;
  /** Redraws without changing state. */
  refresh(): void;
  /** Runs `fn` every `seconds` (minimum 1). Returns an id for lh.cancel. */
  every(seconds: number, fn: () => void): string;
  /** Runs `fn` once after `seconds`. */
  after(seconds: number, fn: () => void): string;
  cancel(id: string): void;
  readonly format: { bytes(n: number): string; percent(n: number): string; duration(seconds: number): string };

  /** Needs "system": true. A snapshot refreshed once a second. */
  system(): LHSystem;
  /** Needs "processes": true. Apps sorted by CPU, at most 200. */
  processes(): LHProcess[];
  /** Needs "notifications": true. At most one every 10 seconds; the title is prefixed with the module's name. */
  notify(title: string, body?: string): void;
  /** Needs "storage": true. JSON values, 5 MB in all, kept between launches. */
  readonly storage: {
    get<T = any>(key: string, fallback?: T): T;
    set(key: string, value: any): void;
    remove(key: string): void;
    keys(): string[];
  };
  /** Needs "network": ["host", …]. HTTPS only, only to the listed hosts and their subdomains (redirects too);
   *  20 s timeout, request body ≤ 1 MB, answer ≤ 5 MB. No cookies are kept. */
  fetch(url: string, options?: { method?: 'GET' | 'POST' | 'PUT' | 'PATCH' | 'DELETE' | 'HEAD'; headers?: Record<string, string>; body?: string }): Promise<LHResponse>;
  /** Needs "native": true and native/main.swift. The module's own Swift program (see CLAUDE.md › Native part). */
  readonly worker: {
    /** Calls `Lighthouse.handle(method)` in the program; resolves with what it returned (30 s timeout). */
    call<T = any>(method: string, params?: Record<string, any>): Promise<T>;
    /** Receives `Lighthouse.emit(event, data)` from the program; the screen is redrawn after the handler. */
    on(event: string, fn: (data: any) => void): void;
    /** The program is running now. */
    readonly running: boolean;
  };
}

declare const lh: LH;
declare const console: { log(...a: any[]): void; info(...a: any[]): void; warn(...a: any[]): void; error(...a: any[]): void; debug(...a: any[]): void };
"""#

    // MARK: module.schema.json

    static let schema = #"""
{
  "$schema": "http://json-schema.org/draft-07/schema#",
  "title": "Lighthouse module",
  "type": "object",
  "required": ["id", "name", "version", "category"],
  "additionalProperties": false,
  "properties": {
    "$schema": { "type": "string" },
    "id": { "type": "string", "pattern": "^[a-z0-9]+(\\.[a-z0-9][a-z0-9-]*)+$", "description": "Reverse-DNS id, e.g. com.yourname.battery-guard. Never change it after sharing: updates are matched by id." },
    "name": { "type": "string", "minLength": 1, "description": "Shown in the sidebar." },
    "version": { "type": "string", "pattern": "^\\d+(\\.\\d+){0,3}$", "description": "Raise it for every shared update (1.0.0 → 1.0.1)." },
    "description": { "type": "string" },
    "author": { "type": "string" },
    "homepage": { "type": "string" },
    "icon": { "type": "string", "description": "SF Symbols name, e.g. bolt.fill." },
    "color": { "enum": ["blue", "green", "red", "orange", "yellow", "purple", "pink", "teal", "cyan", "mint", "indigo", "brown", "gray", "accent"] },
    "category": { "enum": ["security", "network", "tools", "other"], "description": "Required. Where the module is listed and which sidebar category it joins when added." },
    "main": { "type": "string", "default": "main.js" },
    "lighthouse": { "type": "integer", "enum": [1], "description": "SDK version the module is written for." },
    "permissions": {
      "type": "object",
      "additionalProperties": false,
      "properties": {
        "system": { "type": "boolean", "description": "lh.system(): CPU, memory, GPU, disk, battery." },
        "processes": { "type": "boolean", "description": "lh.processes(): running apps with CPU/memory." },
        "notifications": { "type": "boolean", "description": "lh.notify()." },
        "storage": { "type": "boolean", "description": "lh.storage: 5 MB kept between launches." },
        "network": { "type": "array", "items": { "type": "string", "pattern": "^([a-zA-Z0-9-]+\\.)+[a-zA-Z]{2,}$" }, "description": "Hosts lh.fetch may reach (HTTPS). Every other address is blocked." },
        "native": { "type": "boolean", "description": "The module has a native part: native/*.swift (entry native/main.swift), built by Lighthouse and reached with lh.worker. It runs unconfined, users see a warning." }
      }
    }
  }
}
"""#

    static let jsconfig = #"""
{
  "compilerOptions": { "checkJs": true, "target": "ES2022", "lib": ["ES2023"], "noEmit": true },
  "include": ["*.js", "lighthouse.d.ts"]
}
"""#

    // MARK: CLAUDE.md / AGENTS.md

    static let guide = #"""
# This folder is a Lighthouse module

Lighthouse is a macOS app (a "control tower" for the Mac). This folder is a **module** for it: a small JavaScript
program that Lighthouse runs **inside itself**, in a sandbox, and shows as its own section in Lighthouse's sidebar.
It is **not** a web page, not a Node.js project and not a browser extension. Read this whole file before writing code.

## Files
- `module.json` — id, name, version, icon, colour, **category** (required: `security`, `network`, `tools` or `other`)
  and **permissions** (checked against `module.schema.json`).
- `main.js` — the module (the file named by `"main"`). One file is best; there is no `import`/`require`.
- `lighthouse.d.ts` — the complete API (`lh`) with types and comments. **It is the reference: use only what it declares.**
- `jsconfig.json` — lets editors type-check main.js against lighthouse.d.ts. Keep `// @ts-check` at the top of main.js.

## How it runs
- JavaScriptCore (ES2023): the JavaScript language and `lh`, `console`. Nothing else exists: no DOM, `window`,
  `document`, `fetch`, `setTimeout`, `setInterval`, `require`, `import`, `process`, `fs`, `Buffer`, npm packages.
  Use `lh.fetch`, `lh.every`, `lh.after` instead.
- `main.js` must call `lh.define({ start?, render, overview?, stop? })` once, at the top level.
- `render()` returns a tree built with `lh.ui` (vstack, hstack, grid, card, text, stat, chart, list, button, toggle,
  slider, picker, textField, progress, badge, icon, divider, spacer, empty). Lighthouse draws it with native macOS
  controls in its own style, so the module always looks like part of Lighthouse. No HTML, no CSS, no colours in hex.
- `render()` is called again after `lh.setState(...)`, after every user action (button, toggle…) and after a
  `lh.fetch` answer. Keep it fast and free of side effects (no timers, no requests, no storage writes in render).
- State: `lh.state` (memory, lost on reload) and `lh.storage` (kept, 5 MB, needs permission).
- Timers: `lh.every(seconds, fn)` (≥ 1 s) and `lh.after(seconds, fn)`. Lighthouse cancels them when the module stops.
- One call into the module may run at most **2 seconds**; a longer one (an endless loop) stops the module.
- `overview()` (optional) returns a small card shown on Lighthouse's Overview screen.

## Permissions (module.json → "permissions")
Only what is declared exists. Calling something undeclared throws an error naming the permission to add.

| Permission | Gives | Notes |
|---|---|---|
| `"system": true` | `lh.system()` | CPU, memory, GPU, disk, battery, uptime. Read only. |
| `"processes": true` | `lh.processes()` | Running apps with CPU/memory/energy. Read only. |
| `"notifications": true` | `lh.notify(title, body)` | At most one every 10 s. |
| `"storage": true` | `lh.storage` | 5 MB JSON store. |
| `"network": ["api.example.com"]` | `lh.fetch(url, options)` | HTTPS only, only these hosts (+ subdomains), redirects too. |

Everything the module keeps belongs in its data folder (`lh.storage`, and the working folder of its native program):
that folder is its vault. When the user removes the module, Lighthouse asks whether to keep what is in it; a module
that writes elsewhere leaves files the user cannot find. Keep only what the user would want back.

Ask for as little as possible: users see every permission as a tag before they add a module, and **sending data to
the internet is what they look at most**. Never send personal data anywhere the module's description does not say.
Do not download code or instructions and act on them (no `eval`, no `new Function`): such a module is treated as unsafe.

## Native part (only when JavaScript cannot do it)
Some things need macOS itself: screen or audio capture, Core Audio, Bluetooth, files outside the module, other system
frameworks. For those a module can have its own **Swift program**:
- Add `"native": true` to `permissions` and write `native/main.swift` (more `native/*.swift` files are fine; no
  packages, only Apple's frameworks). Lighthouse builds them on this Mac with Apple's Command Line Tools
  (`xcode-select --install` once) into `.build/` and rebuilds whenever a `.swift` file changes. Build errors appear in
  the Console with their file and line.
- Lighthouse adds its worker SDK when building (do not write it yourself):
  ```swift
  // native/main.swift
  import Foundation
  Lighthouse.handle("battery") { params in            // answers lh.worker.call('battery', {...}) in main.js
      return ["percent": 80, "charging": true]        // String, numbers, Bool, arrays, dictionaries, nil
  }
  Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { _ in
      Lighthouse.emit("tick", ["at": Date()])         // → lh.worker.on('tick', fn) in main.js
  }
  Lighthouse.log("ready")                             // a Console line; print() works too
  Lighthouse.run()                                    // LAST line: never returns
  ```
  `Lighthouse.dataFolder` is the module's private folder (also the current directory). Handlers may be `async` and may
  `throw` (the JavaScript promise is rejected with the error).
- In main.js: `const r = await lh.worker.call('battery')`, `lh.worker.on('tick', d => lh.setState({ t: d.at }))`.
- The program starts with the module and stops with it (Lighthouse closes its input; then it exits). If it crashes it is
  started again (at most 3 times a minute). Its memory and CPU are shown on the module and in Self Control.
- It is **not confined** like the JavaScript: it can do what any app can, with Lighthouse's permissions. Users get a
  clear warning before installing such a module, so use a native part only when it is really needed, and keep the
  user's data on the Mac unless the module's description says otherwise.

## Development loop
- Lighthouse watches this folder: **saving any file reloads the module at once**. Errors and `console.log` output
  appear in the module's **Console** in Lighthouse (the terminal icon at the top of its screen).
- After changing `module.json` (permissions, name), saving is enough as well.
- To share: raise `"version"`, then Lighthouse › the module › **Export** writes a `.lhmodule` file. Someone who installs
  a newer version of the same `id` gets it as an update (new permissions are asked again).

## Style rules
- Lighthouse's interface is English and Turkish; write the module's texts in the language its user asked for.
- Use SF Symbols names for icons (`cpu`, `bolt.fill`, `wifi`, `battery.75percent`…) and the colour names in the d.ts.
- Prefer `ui.card` groups with a title and icon, `ui.stat` for figures, `ui.list` for rows. Format numbers with
  `lh.format.bytes / percent / duration`.
- Show something useful immediately (render before the first timer tick: use defaults like `st.cpu || 0`).

## Example
```js
// @ts-check
/// <reference path="./lighthouse.d.ts" />
const { ui } = lh;
lh.define({
  start() { lh.every(5, () => lh.setState({ s: lh.system() })); lh.setState({ s: lh.system() }); },
  render() {
    const s = lh.state.s;
    return ui.card({ title: 'Battery', icon: 'battery.100percent', color: 'green' },
      s.battery ? ui.progress(s.battery.percent / 100, { label: lh.format.percent(s.battery.percent) })
                : ui.empty('This Mac has no battery'));
  },
});
```
(needs `"permissions": { "system": true }`)
"""#
}
