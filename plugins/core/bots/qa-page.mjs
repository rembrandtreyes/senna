// The page side of QA: opens a browser, takes a page through one check's steps, and takes a picture of
// where it ended. Used by qa-run.mjs. A step that cannot get somewhere (no such button) is "reach"; one that
// finds something other than what it expects is "expect". Steps are data: nothing in them is run as code.
import { readFileSync } from "node:fs";
import { createRequire } from "node:module";
import { homedir } from "node:os";
import { join } from "node:path";

const WAIT = Number(process.env.HARNESS_QA_STEP_TIMEOUT || 5) * 1000;
const OPEN_WAIT = 60000; // a dev server builds a page when it is first asked for
const DESKTOP = { width: 1280, height: 800 }, PHONE = { width: 390, height: 844 };
export const sleep = ms => new Promise(r => setTimeout(r, ms));
const norm = s => String(s ?? "").replace(/[\s\u00a0]+/g, " ").replace(/[\u2018\u2019]/g, "'").replace(/[\u201c\u201d]/g, '"').trim().toLowerCase();
export const short = (s, n) => { const t = String(s ?? "").replace(/\s+/g, " ").trim(); return t.length > n ? t.slice(0, n) + "..." : t; };
// holds <text> <what to find> : as whole words and whole numbers, so that 5 is not found in 50, 5.50 or -5
export function holds(text, want) {
  const t = norm(text), w = norm(want), word = c => /[\p{L}\p{N}_]/u.test(c ?? ""), digit = c => /\d/.test(c ?? "");
  for (let i = t.indexOf(w); i !== -1; i = t.indexOf(w, i + 1)) {
    const [a, b] = [t[i - 1], t[i + w.length]];
    if (word(w[0]) && word(a)) continue;
    if (digit(w[0]) && ((/[.,]/.test(a ?? "") && digit(t[i - 2])) || (/[-\u2212]/.test(a ?? "") && !word(t[i - 2])))) continue;
    if (word(w.at(-1)) && word(b)) continue;
    if (digit(w.at(-1)) && /[.,]/.test(b ?? "") && digit(t[i + w.length + 1])) continue;
    return true;
  }
  return false;
}
// The other way round it is loose: "not there" means no trace of it
export const traces = (text, want) => norm(text).includes(norm(want));

// The project's own Playwright first, then one for the whole machine, then the one /present uses
export async function browser(project) {
  const from = [join(project, "package.json"), import.meta.url, join(process.env.HARNESS_PW_DIR || join(homedir(), ".cache", "senna", "present"), "package.json")];
  let found = false, last = "";
  for (const f of from) for (const name of ["playwright", "@playwright/test", "playwright-core"]) {
    let chromium;
    try { ({ chromium } = createRequire(f)(name)); } catch { continue; }
    if (!chromium) continue;
    found = true;
    for (const o of [{}, { channel: "chrome" }, { executablePath: "/opt/pw-browsers/chromium" }]) {
      try { return await chromium.launch(o); } catch (e) { last = short(e.message, 200); }
    }
  }
  throw new Error(found ? `Playwright is here and no browser starts (${last}). Install one: npx playwright install chromium`
    : "Playwright is not installed. In a web project: npm i -D @playwright/test && npx playwright install chromium. Or for every project, with Google Chrome: npm install --prefix ~/.cache/senna/present playwright-core");
}

export class Stop extends Error { constructor(kind, saw) { super(saw); this.kind = kind; } }
const ROLES = new Set(["button", "link", "heading", "checkbox", "radio", "tab", "menuitem", "option", "switch", "textbox", "combobox", "row", "cell", "listitem", "dialog", "img", "navigation", "region", "alert", "status"]);

// "button: Save", "row: Mug > button: Remove", "css: .total". The exact name first, then part of it.
function places(page, on) {
  const parts = /^css\s*:/.test(on) ? [on] : on.split(/\s+>\s+/);
  let scopes = [page];
  for (const part of parts) {
    const m = part.match(/^([a-z]+)\s*:\s*([\s\S]+)$/);
    if (!m) throw new Stop("reach", `"${part}" does not say what kind of thing it is`);
    const [, kind, name] = m, out = [];
    for (const exact of [true, false]) for (const s of scopes) {
      if (ROLES.has(kind)) out.push(s.getByRole(kind, { name, exact }));
      else if (kind === "label") out.push(s.getByLabel(name, { exact }));
      else if (kind === "placeholder") out.push(s.getByPlaceholder(name, { exact }));
      else if (kind === "text") out.push(s.getByText(name, { exact }));
      else if (kind === "testid") { if (exact) out.push(s.getByTestId(name)); }
      else if (kind === "css") { if (exact) out.push(s.locator(name)); }
      else throw new Stop("reach", `"${kind}" is not a kind of thing on a page`);
    }
    scopes = out;
  }
  return scopes;
}
async function visible(locator) {
  const out = [];
  try { for (const l of (await locator.all()).slice(0, 50)) if (await l.isVisible()) out.push(l); } catch { /* the page moved on */ }
  return out;
}
async function find(page, on) {
  const until = Date.now() + WAIT;
  let many = 0;
  for (;;) {
    many = 0;
    for (const p of places(page, on)) {
      const v = await visible(p);
      if (v.length === 1) return v[0];
      if (v.length > 1) { many = v.length; break; }
    }
    if (Date.now() > until) break;
    await sleep(100);
  }
  throw new Stop("reach", many ? `${many} things on the page match ${on}` : `there is no ${on} on the page`);
}
const textOf = async (page, on) => {
  if (!on) return page.evaluate(() => document.body?.innerText ?? "");
  const el = await find(page, on);
  return el.evaluate(e => (/^(input|textarea|select)$/i.test(e.tagName)
    ? (e.tagName.toLowerCase() === "select" ? e.selectedOptions[0]?.text : e.value) : e.innerText) ?? "");
};
// The line that shares the most words with what was looked for: "saw Total: $5.00" says more than a page of text
export function nearest(text, want) {
  const words = new Set(norm(want).split(" "));
  let best = "", score = 0;
  for (const line of String(text).split("\n")) {
    const n = norm(line).split(" ").filter(w => words.has(w)).length;
    if (n > score) { score = n; best = line; }
  }
  return best ? `the nearest is "${short(best, 160)}"` : norm(text) ? `what is there is "${short(text, 160)}"` : "there is nothing there";
}
async function until(test) {
  const end = Date.now() + WAIT;
  for (;;) {
    let r;
    try { r = await test(); } catch (e) { if (e instanceof Stop) throw e; r = false; }   // a page on its way to the next one
    if (r || Date.now() > end) return r;
    await sleep(100);
  }
}
async function settle(page) {
  await page.waitForLoadState("networkidle", { timeout: 3000 }).catch(() => {});   // so that a click finds a page that listens
  await sleep(150);
}

async function step(page, base, s) {
  switch (s.do) {
    case "open": {
      let r;
      try { r = await page.goto(base + s.on, { waitUntil: "load", timeout: OPEN_WAIT }); }
      catch (e) { throw new Stop("reach", `${s.on} did not open: ${short(e.message.split("\n")[0], 160)}`); }
      await settle(page);
      return r ? r.status() : 0;
    }
    case "click": await act(() => find(page, s.on), l => l.click({ timeout: WAIT }), s.on); return settle(page);
    case "fill": return act(() => find(page, s.on), l => l.fill(s.value, { timeout: WAIT }), s.on);
    case "choose": return act(() => find(page, s.on), l => l.selectOption({ label: s.value }, { timeout: WAIT }), s.on);
    case "press": await page.keyboard.press(s.value).catch(() => { throw new Stop("reach", `there is no key ${s.value}`); }); return settle(page);
    case "see": {
      let text = "";
      if (!await until(async () => { text = await textOf(page, s.on); return holds(text, s.value); })) throw new Stop("expect", nearest(text, s.value));
      return;
    }
    case "not_see": {
      await settle(page);
      let text = "";
      if (!await until(async () => { text = await textOf(page, s.on); return !traces(text, s.value); })) throw new Stop("expect", `it is there: ${nearest(text, s.value)}`);
      return;
    }
    case "at": {
      const here = () => { const u = new URL(page.url()); return u.pathname + (s.value.includes("?") ? u.search : ""); };
      if (!await until(async () => here() === s.value)) throw new Stop("expect", `the page is at ${here()}`);
      return;
    }
    case "enabled": case "disabled": {
      const el = await find(page, s.on), want = s.do === "enabled";
      if (!await until(async () => (await el.isEnabled()) === want)) throw new Stop("expect", `${s.on} is ${want ? "disabled" : "enabled"}`);
      return;
    }
    default: throw new Stop("reach", `there is no step "${s.do}" for a page`);
  }
}
async function act(get, doit, on) {
  const l = await get();
  try { await doit(l); } catch (e) { throw new Stop("reach", `${on} is there and did not take it: ${short(e.message.split("\n")[0], 160)}`); }
}
// What is on the page, for whoever has to name a button that exists
const help = page => page.evaluate(() => {
  const t = (sel, f) => [...new Set([...document.querySelectorAll(sel)].filter(e => e.getClientRects().length).map(f).map(s => (s || "").replace(/\s+/g, " ").trim()).filter(Boolean))].slice(0, 30);
  const name = e => e.getAttribute("aria-label") || e.innerText || e.value || e.title;
  return { headings: t("h1,h2,h3,[role=heading]", name), buttons: t("button,[role=button],input[type=submit]", name), links: t("a[href]", name),
    fields: t("input,textarea,select", e => e.labels?.[0]?.innerText || e.getAttribute("aria-label") || e.placeholder || e.name), text: (document.body?.innerText || "").replace(/\s+/g, " ").slice(0, 1200) };
}).catch(() => null);

// Chrome on a Mac without a graphics card now and then answers that it cannot take a picture, and takes the same
// one a moment later. Only that answer is asked again.
export async function shoot(page, how) {
  for (let left = 2; ; left--) {
    try { return await page.screenshot(how); } catch (e) { if (!left || !/Unable to capture screenshot/.test(e.message)) throw e; }
    await sleep(500);
  }
}
async function picture(page, file) {
  const tall = await page.evaluate(() => document.documentElement.scrollHeight).catch(() => 0);
  await shoot(page, { path: file, fullPage: tall <= 2400, animations: "disabled", caret: "hide" }).catch(() => {});
}

export async function pageCheck(b, job, c) {
  const context = await b.newContext({ viewport: DESKTOP, ignoreHTTPSErrors: true, reducedMotion: "reduce", locale: "en-US" });
  const page = await context.newPage(), broke = new Set(), logged = new Set();
  const plain = s => short(String(s).split(job.url).join(""), 200);
  page.on("pageerror", e => broke.add(`the page threw: ${plain(e.message)}`));
  page.on("console", m => { if (m.type() === "error") logged.add(plain(m.text())); });
  page.on("response", r => { if (r.status() >= 500) broke.add(`${r.request().method()} ${plain(r.url())} answered ${r.status()}`); });
  const out = { ok: true, step: 0, kind: "", saw: "", status: 0 };
  for (const [i, s] of c.steps.entries()) {
    if (s.do === "wait") { await sleep(s.value * 1000); continue; }
    try { const r = await step(page, job.url, s); if (s.do === "open") out.status = r; }
    catch (e) {
      Object.assign(out, { ok: false, step: i + 1, kind: e.kind || "reach", saw: plain(e.message) + (out.status >= 400 ? ` (the page answered ${out.status})` : "") });
      out.help = await help(page);
      break;
    }
  }
  const name = `${c.id}-${job.version}`;
  await picture(page, join(job.shots, `${name}.png`));
  await page.setViewportSize(PHONE); await sleep(250);
  out.wide = await page.evaluate(() => document.documentElement.scrollWidth - innerWidth).catch(() => 0);
  await picture(page, join(job.shots, `${name}-phone.png`));
  await context.close();
  return { ...out, broke: [...broke].slice(0, 10), logged: [...logged].slice(0, 10), shots: [`${name}.png`, `${name}-phone.png`] };
}

const esc = t => String(t).replace(/[&<>"]/g, c => `&#${c.charCodeAt(0)};`);
// One picture of a check, before beside after, that can go into a pull request as it is
export async function sheet(b, shots, id, title) {
  const src = f => { try { return `data:image/png;base64,${readFileSync(join(shots, f)).toString("base64")}`; } catch { return ""; } };
  const side = (v, name) => `<section><h2>${name}</h2><div>${[[`${id}-${v}.png`, 640], [`${id}-${v}-phone.png`, 195]].map(([f, w]) => src(f) ? `<img src="${src(f)}" width="${w}">` : `<p>no picture: the app did not run</p>`).join("")}</div></section>`;
  const context = await b.newContext({ viewport: { width: 1800, height: 600 }, deviceScaleFactor: 2 }), page = await context.newPage();
  await page.setContent(`<meta charset="utf-8"><style>body{margin:0;padding:24px;font:16px/1.4 system-ui,sans-serif;color:#1f2328;background:#fff}h1{font-size:20px;margin:0 0 16px}
    main{display:grid;grid-template-columns:1fr 1fr;gap:24px}h2{font-size:16px;margin:0 0 8px}div{display:flex;gap:12px;align-items:flex-start}img{border:1px solid #d0d7de}</style>
    <h1>${esc(title)}</h1><main>${side("before", "Before")}${side("after", "After")}</main>`, { waitUntil: "load" });
  await shoot(page, { path: join(shots, `${id}.png`), fullPage: true });
  await context.close();
}
