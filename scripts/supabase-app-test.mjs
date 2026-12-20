// Use the supabase template's app in headless Chrome, as a person would:
// sign in anonymously; see a todo added, checked off and deleted elsewhere
// (Realtime) as it happens; add, edit, check off and delete todos, and find
// them as they were after a reload; with the database out of reach, a toggle that
// fails puts its box back (and the next one that works clears the
// problem), and an add that fails keeps what was typed; a double click,
// slower than the answers, changes nothing; sign up with a password (and
// see no one else's todos: row level security, nor the password after
// signing out), sign in with a wrong password, then the right one; and
// sign in with a magic link, from the email in Mailpit.
//
// Run it in the project, with its local Supabase started (supabase status
// says where Supabase and Mailpit are), and the app served at URL, on the
// port sign-ins come back to (8000).  The screenshot and the page's console
// go in OUT.  scripts/supabase-test.sh runs it.
//
//   node scripts/supabase-app-test.mjs http://127.0.0.1:8000/ OUT
//
// CHROME is the browser (google-chrome-stable, google-chrome or chromium,
// the first that runs).
import { execFileSync, spawn } from "node:child_process";
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

const [url, out] = process.argv.slice(2);
mkdirSync(out, { recursive: true });

// supabase status: the local Supabase's URL and publishable key (the anon
// key, of an older CLI), and Mailpit's URL (Inbucket's)
const status = {};
for (const line of execFileSync("supabase", ["status", "-o", "env"], { encoding: "utf8", stdio: ["ignore", "pipe", "ignore"] }).split("\n")) {
  const m = line.match(/^([A-Z_]+)="?(.*?)"?$/);
  if (m) status[m[1]] = m[2];
}
const api = status.API_URL;
const key = status.PUBLISHABLE_KEY || status.ANON_KEY;
const mailpit = status.MAILPIT_URL || status.INBUCKET_URL;
if (!api || !key || !mailpit) throw new Error("supabase status shows no URL, key or Mailpit: " + JSON.stringify(status));

// the page makes the client with them (static/index.html)
const html = await (await fetch(url)).text();
for (const [what, value] of [["URL", api], ["publishable key", key]])
  if (!html.includes(value)) throw new Error(`the page does not make the client with the local Supabase's ${what}, ${value}:\n${html}`);

function findChrome() {
  const candidates = process.env.CHROME ? [process.env.CHROME] : ["google-chrome-stable", "google-chrome", "chromium", "chromium-browser"];
  for (const c of candidates) {
    try {
      execFileSync(c, ["--version"], { stdio: "ignore" });
      return c;
    } catch {}
  }
  throw new Error("no Chrome: set CHROME");
}
const profile = mkdtempSync(join(tmpdir(), "supabase-app-test-"));
const chrome = spawn(
  findChrome(),
  [
    "--headless=new",
    "--no-first-run",
    "--no-default-browser-check",
    `--user-data-dir=${profile}`,
    "--remote-debugging-port=0",
    "--window-size=600,800",
    ...(process.env.CI ? ["--no-sandbox"] : []),
    "about:blank",
  ],
  { stdio: ["ignore", "ignore", "pipe"] }
);
// Chrome, and its profile, go when this does (also when it fails; the end
// waits for Chrome to stop writing its profile)
process.on("exit", () => {
  chrome.kill("SIGKILL");
  try {
    rmSync(profile, { recursive: true, force: true, maxRetries: 10, retryDelay: 50 });
  } catch {}
});
const devtools = await new Promise((resolve, reject) => {
  let err = "";
  chrome.stderr.on("data", (chunk) => {
    err += chunk;
    const m = err.match(/DevTools listening on (ws:\/\/\S+)/);
    if (m) resolve(new URL(m[1]));
  });
  chrome.on("exit", (code) => reject(new Error(`Chrome exited (${code}): ${err}`)));
});
// its page (about:blank), which can come after it says it listens
let target;
for (let i = 0; !target; i++) {
  if (i === 100) throw new Error("Chrome has no page");
  target = (await (await fetch(`http://${devtools.host}/json/list`)).json()).find((t) => t.type === "page");
  if (!target) await new Promise((resolve) => setTimeout(resolve, 100));
}
const ws = new WebSocket(target.webSocketDebuggerUrl);
await new Promise((resolve, reject) => {
  ws.addEventListener("open", resolve, { once: true });
  ws.addEventListener("error", () => reject(new Error("could not connect to Chrome's DevTools")), { once: true });
  ws.addEventListener("close", () => reject(new Error("Chrome's DevTools connection closed")), { once: true });
});

// the DevTools protocol: send a command, and the page's console.  A command
// Chrome refuses fails, and when Chrome goes (a crash), the commands fail
// rather than wait for ever.
let lastId = 0;
const pending = new Map();
const console_ = [];
ws.addEventListener("close", () => {
  for (const { reject } of pending.values()) reject(new Error("Chrome's DevTools connection closed"));
  pending.clear();
});
ws.addEventListener("message", (event) => {
  const m = JSON.parse(event.data);
  if (m.id && pending.has(m.id)) {
    const { method, resolve, reject } = pending.get(m.id);
    pending.delete(m.id);
    if (m.error) reject(new Error(`${method}: ${m.error.message}`));
    else resolve(m);
  } else if (m.method === "Runtime.consoleAPICalled") {
    console_.push(m.params.type + ": " + m.params.args.map((a) => a.value ?? a.description).join(" "));
  } else if (m.method === "Runtime.exceptionThrown") {
    const d = m.params.exceptionDetails;
    console_.push("exception: " + (d.exception?.description ?? d.text));
  }
});
const send = (method, params = {}) =>
  new Promise((resolve, reject) => {
    if (ws.readyState !== WebSocket.OPEN) return reject(new Error("Chrome's DevTools connection closed"));
    const id = ++lastId;
    pending.set(id, { method, resolve, reject });
    ws.send(JSON.stringify({ id, method, params }));
  });
// the expression's value; it throws what the expression throws
async function evaluate(expression) {
  const m = await send("Runtime.evaluate", { expression, returnByValue: true, awaitPromise: true });
  const thrown = m.result?.exceptionDetails;
  if (thrown) throw new Error(thrown.exception?.description ?? thrown.text);
  return m.result?.result?.value;
}
const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));
const text = () => evaluate("document.body.innerText").catch(() => "");
const has = (s) => `document.body.innerText.includes(${JSON.stringify(s)})`;
// (an expression that throws, as the page loads, is not true yet)
async function waitFor(expression, what, ms = 20000) {
  const start = Date.now();
  while (Date.now() - start < ms) {
    if (await evaluate(expression).catch(() => false)) return;
    await sleep(100);
  }
  throw new Error(`no ${what} after ${ms / 1000}s; the page shows:\n${await text()}`);
}
const click = (label) =>
  evaluate(`(() => {
    const b = [...document.querySelectorAll("button")].find((b) => b.textContent.trim() === ${JSON.stringify(label)});
    if (!b) throw new Error("no button " + ${JSON.stringify(label)});
    b.click();
  })()`);
const type = (selector, value) =>
  evaluate(`(() => {
    const i = document.querySelector(${JSON.stringify(selector)});
    i.value = ${JSON.stringify(value)};
    i.dispatchEvent(new Event("input", { bubbles: true }));
  })()`);
const task = "input[placeholder='What needs doing?']";
const add = async (todo) => {
  await type(task, todo);
  await click("Add");
  await waitFor(has(todo), `todo ${JSON.stringify(todo)}`);
};
const signOut = async () => {
  await click("Sign out");
  await waitFor(has("Try it without an account"), "sign-in form, after signing out");
};

// the magic link of the email Supabase sent to whom
async function magicLink(whom) {
  for (let i = 0; i < 80; i++) {
    const found = await (await fetch(`${mailpit}/api/v1/search?query=${encodeURIComponent("to:" + whom)}`)).json();
    if (found.messages?.length) {
      const m = await (await fetch(`${mailpit}/api/v1/message/${found.messages[0].ID}`)).json();
      const link = `${m.Text} ${m.HTML}`.match(/https?:\/\/[^\s"'<>()]+\/auth\/v1\/verify\?[^\s"'<>()]+/)?.[0];
      if (link) return link.replaceAll("&amp;", "&");
      throw new Error("no sign-in link in the email:\n" + m.Text);
    }
    await sleep(250);
  }
  throw new Error(`no email to ${whom} in Mailpit (${mailpit})`);
}

async function steps() {
  const run = Date.now();
  await waitFor(has("Try it without an account"), "sign-in form", 90000);

  // anonymously: add, check off, delete; a reload keeps the session (local
  // storage) and the todos as they were
  await click("Try it without an account");
  await waitFor(has("Signed in anonymously"), "anonymous sign-in");
  await waitFor(has("Nothing to do."), "empty list");
  // live: a todo added, checked off and deleted elsewhere (here by the
  // page's client, not the app) shows without a reload
  await waitFor(`document.querySelector(".live") !== null`, "live updates (Realtime)", 60000);
  const elsewhere = (call) =>
    evaluate(`(async () => {
      const { error } = await globalThis.supabase.from("todos")${call};
      if (error) throw new Error(error.message);
    })()`);
  await elsewhere(`.insert({ task: "From another tab" })`);
  await waitFor(has("From another tab"), "a todo added elsewhere");
  await elsewhere(`.update({ is_complete: true }).eq("task", "From another tab")`);
  await waitFor(`document.querySelector("li span.done")?.textContent === "From another tab"`, "a todo checked off elsewhere");
  await elsewhere(`.delete().eq("task", "From another tab")`);
  await waitFor(has("Nothing to do."), "a todo deleted elsewhere");
  await add("Buy milk");
  await add("Write the README");
  const box = `document.querySelector("li input[type=checkbox]")`;
  const problem = `document.querySelector(".problem")`;
  const done = `document.querySelector("li span.done")?.textContent === "Buy milk"`;
  // the database out of reach: a toggle that fails puts its box back
  await send("Network.enable");
  await send("Network.setBlockedURLs", { urls: ["*/rest/v1/*"] });
  await evaluate(`${box}.click()`);
  await waitFor(`${problem} !== null && !${box}.checked && !(${done})`, "box put back after a failed toggle");
  // back in reach: a toggle works, and clears the problem
  await send("Network.setBlockedURLs", { urls: [] });
  await evaluate(`${box}.click()`);
  await waitFor(`${done} && ${box}.checked && ${problem} === null`, "checked off todo, and the problem gone");
  // out of reach again (with no problem shown): an add that fails keeps
  // what was typed
  await send("Network.setBlockedURLs", { urls: ["*/rest/v1/*"] });
  await type(task, "Not sent");
  await click("Add");
  await waitFor(`${problem} !== null && document.querySelector(${JSON.stringify(task)}).value === "Not sent"`, "task kept after a failed add");
  await send("Network.setBlockedURLs", { urls: [] });
  await type(task, "");
  // a double click, slower than the answers (400 ms): the second click
  // undoes the first, so Buy milk stays checked off (also after a reload)
  await send("Network.emulateNetworkConditions", { offline: false, latency: 400, downloadThroughput: -1, uploadThroughput: -1 });
  await evaluate(`${box}.click()`);
  await sleep(150);
  await evaluate(`${box}.click()`);
  await sleep(2000);
  await send("Network.emulateNetworkConditions", { offline: false, latency: 0, downloadThroughput: -1, uploadThroughput: -1 });
  await waitFor(`${done} && ${box}.checked`, "checked off todo after a double click");
  // edit a todo's text
  await evaluate(`[...document.querySelectorAll("li")].find((l) => l.innerText.includes("Buy milk")).querySelector("button.edit").click()`);
  await waitFor(`document.querySelector("li form input")?.value === "Buy milk"`, "the todo's text, to edit");
  await type("li form input", "Buy oat milk");
  await click("Save");
  await waitFor(`document.querySelector("li form") === null && document.querySelector("li span.done")?.textContent === "Buy oat milk"`, "edited todo");
  await evaluate(`[...document.querySelectorAll("li")].find((l) => l.innerText.includes("Write the README")).querySelector("button.delete").click()`);
  await waitFor(`!${has("Write the README")}`, "deleted todo gone");
  await evaluate("window.beforeReload = true; location.reload()");
  await waitFor(`!window.beforeReload && ${has("Signed in anonymously")} && document.querySelector("li span.done")?.textContent === "Buy oat milk"`, "session and todos (edited) after a reload", 90000);
  if (await evaluate(has("Write the README"))) throw new Error("the deleted todo is back after a reload");
  await signOut();

  // a password: sign up (a local Supabase confirms at once), and see only
  // the new user's todos
  const email = `password-${run}@example.com`;
  await type("input[type=email]", email);
  await type("input[type=password]", "password-1");
  await click("Sign up");
  await waitFor(has(`Signed in as ${email}`), "sign-up");
  await waitFor(has("Nothing to do."), "new user's empty list");
  await add("Mine only");
  await signOut();
  await waitFor(`document.querySelector("input[type=password]").value === ""`, "empty password field after signing out");
  await type("input[type=email]", email);
  await type("input[type=password]", "wrong");
  await click("Sign in");
  await waitFor(has("Invalid login credentials"), "error of a wrong password");
  await type("input[type=password]", "password-1");
  await click("Sign in");
  // (their todo comes with the fetch: only theirs, by row level security)
  await waitFor(`${has(`Signed in as ${email}`)} && ${has("Mine only")} && !${has("Buy oat milk")}`, "password sign-in, with the user's todo and no one else's");
  await signOut();

  // a magic link: Supabase emails it (to Mailpit), and it comes back to the
  // app, signed in
  const linked = `magic-${run}@example.com`;
  await type("input[type=email]", linked);
  await click("Email me a sign-in link");
  await waitFor(has("Check your email for the sign-in link."), "notice of the email");
  await evaluate(`location.href = ${JSON.stringify(await magicLink(linked))}`);
  await waitFor(has(`Signed in as ${linked}`), "magic link sign-in", 90000);
  const back = await evaluate("location.origin + location.pathname");
  if (back !== url) throw new Error(`the magic link came back to ${back}, not ${url}`);
  await add("From the link");
}

await send("Runtime.enable");
await send("Page.enable");
await send("Page.navigate", { url });
let ok = true;
try {
  await steps();
} catch (e) {
  ok = false;
  console.error("supabase app test: " + e.message);
}
const png = await send("Page.captureScreenshot", { format: "png" }).catch(() => null);
if (png?.result) writeFileSync(join(out, "app.png"), Buffer.from(png.result.data, "base64"));
writeFileSync(join(out, "console.log"), console_.join("\n") + "\n");
if (!ok && console_.length) console.error("the page's console:\n" + console_.join("\n"));
// Chrome closes (all its processes, so none writes its profile any more)
const closed = new Promise((resolve) => {
  chrome.once("exit", resolve);
  setTimeout(resolve, 10000);
});
await send("Browser.close").catch(() => chrome.kill());
await closed;
process.exit(ok ? 0 : 1);
