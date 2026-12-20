// Use the supabase template's app in headless Chrome, as a person would:
// sign in anonymously, add, check off and delete todos, and find them as
// they were after a reload; sign up with a password (and see no one else's
// todos: row level security), sign in with a wrong password, then the
// right one; and sign in with a magic link, from the email in Mailpit.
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
import { mkdirSync, mkdtempSync, writeFileSync } from "node:fs";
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
const chrome = spawn(
  findChrome(),
  [
    "--headless=new",
    "--no-first-run",
    "--no-default-browser-check",
    `--user-data-dir=${mkdtempSync(join(tmpdir(), "supabase-app-test-"))}`,
    "--remote-debugging-port=0",
    "--window-size=600,800",
    ...(process.env.CI ? ["--no-sandbox"] : []),
    "about:blank",
  ],
  { stdio: ["ignore", "ignore", "pipe"] }
);
const devtools = await new Promise((resolve, reject) => {
  let err = "";
  chrome.stderr.on("data", (chunk) => {
    err += chunk;
    const m = err.match(/DevTools listening on (ws:\/\/\S+)/);
    if (m) resolve(new URL(m[1]));
  });
  chrome.on("exit", (code) => reject(new Error(`Chrome exited (${code}): ${err}`)));
});
const target = (await (await fetch(`http://${devtools.host}/json/list`)).json()).find((t) => t.type === "page");
const ws = new WebSocket(target.webSocketDebuggerUrl);
await new Promise((resolve) => ws.addEventListener("open", resolve, { once: true }));

// the DevTools protocol: send a command, and the page's console
let lastId = 0;
const pending = new Map();
const console_ = [];
ws.addEventListener("message", (event) => {
  const m = JSON.parse(event.data);
  if (m.id && pending.has(m.id)) {
    pending.get(m.id)(m);
    pending.delete(m.id);
  } else if (m.method === "Runtime.consoleAPICalled") {
    console_.push(m.params.type + ": " + m.params.args.map((a) => a.value ?? a.description).join(" "));
  } else if (m.method === "Runtime.exceptionThrown") {
    const d = m.params.exceptionDetails;
    console_.push("exception: " + (d.exception?.description ?? d.text));
  }
});
const send = (method, params = {}) =>
  new Promise((resolve) => {
    const id = ++lastId;
    pending.set(id, resolve);
    ws.send(JSON.stringify({ id, method, params }));
  });
const evaluate = async (expression) =>
  (await send("Runtime.evaluate", { expression, returnByValue: true, awaitPromise: true })).result?.result?.value;
const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));
const text = () => evaluate("document.body.innerText");
const has = (s) => `document.body.innerText.includes(${JSON.stringify(s)})`;
async function waitFor(expression, what, ms = 20000) {
  const start = Date.now();
  while (Date.now() - start < ms) {
    if (await evaluate(expression)) return;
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
  await add("Buy milk");
  await add("Write the README");
  await evaluate(`document.querySelector("li input[type=checkbox]").click()`);
  await waitFor(`document.querySelector("li span.done")?.textContent === "Buy milk"`, "checked off todo");
  await evaluate(`[...document.querySelectorAll("li")].find((l) => l.innerText.includes("Write the README")).querySelector("button").click()`);
  await waitFor(`!${has("Write the README")}`, "deleted todo gone");
  await evaluate("window.beforeReload = true; location.reload()");
  await waitFor(`!window.beforeReload && ${has("Signed in anonymously")} && document.querySelector("li span.done")?.textContent === "Buy milk"`, "session and todos after a reload", 90000);
  if (await evaluate(has("Write the README"))) throw new Error("the deleted todo is back after a reload");
  await signOut();

  // a password: sign up (a local Supabase confirms at once), and see only
  // the new user's todos
  const email = `password-${run}@example.com`;
  await type("input[type=email]", email);
  await type("input[type=password]", "password-1");
  await click("Sign up");
  await waitFor(has(`Signed in as ${email}`), "sign-up");
  await waitFor(has("Nothing to do."), "new user's empty list (row level security)");
  await add("Mine only");
  await signOut();
  await type("input[type=email]", email);
  await type("input[type=password]", "wrong");
  await click("Sign in");
  await waitFor(has("Invalid login credentials"), "error of a wrong password");
  await type("input[type=password]", "password-1");
  await click("Sign in");
  await waitFor(`${has(`Signed in as ${email}`)} && ${has("Mine only")} && !${has("Buy milk")}`, "password sign-in, with the user's todo");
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
const png = await send("Page.captureScreenshot", { format: "png" });
if (png.result) writeFileSync(join(out, "app.png"), Buffer.from(png.result.data, "base64"));
writeFileSync(join(out, "console.log"), console_.join("\n") + "\n");
if (!ok && console_.length) console.error("the page's console:\n" + console_.join("\n"));
chrome.kill();
process.exit(ok ? 0 : 1);
