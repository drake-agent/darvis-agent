#!/usr/bin/env node
import {spawn, execFileSync} from "node:child_process";
import {createHash} from "node:crypto";
import {mkdtempSync, mkdirSync, writeFileSync, realpathSync, readdirSync, existsSync, rmSync, chmodSync} from "node:fs";
import {tmpdir, homedir} from "node:os";
import {join, resolve, dirname} from "node:path";
import {fileURLToPath} from "node:url";

const root = resolve(dirname(fileURLToPath(import.meta.url)), "..");
const keep = process.argv.includes("--keep");
const bin = execFileSync("swift", ["build", "--package-path", join(root, "src"), "--show-bin-path"]).toString().trim();

function browserPath() {
  const cache = join(homedir(), "Library/Caches/ms-playwright");
  for (const build of readdirSync(cache).filter(n => /^chromium-\d+$/.test(n)).sort().reverse())
    for (const arch of ["chrome-mac-arm64", "chrome-mac"]) {
      const app = join(cache, build, arch, "Google Chrome for Testing.app/Contents/MacOS/Google Chrome for Testing");
      if (existsSync(app)) return app;
    }
  throw new Error("Chrome for Testing not found under ~/Library/Caches/ms-playwright");
}
const extensionID = path => [...createHash("sha256").update(path).digest("hex").slice(0, 32)]
  .map(c => String.fromCharCode(97 + parseInt(c, 16))).join("");

const extension = realpathSync(join(root, "chrome-extension"));
const id = extensionID(extension);
const profile = realpathSync(mkdtempSync(join(tmpdir(), "darvis-popup-e2e-")));
const port = `app.darvis.chrome.popup${process.pid}`;
const wrapper = join(profile, "darvis-bridge.sh");
const keyFolder = join(profile, "bridge-key");
writeFileSync(wrapper, `#!/bin/sh\nDARVIS_CHROME_PORT=${port} DARVIS_CHROME_KEY_DIR="${keyFolder}" exec "${join(bin, "darvis-chrome-bridge")}" "$@"\n`);
chmodSync(wrapper, 0o700);
mkdirSync(join(profile, "NativeMessagingHosts"));
writeFileSync(join(profile, "NativeMessagingHosts/app.darvis.chrome.json"), JSON.stringify({
  name: "app.darvis.chrome", description: "Darvis popup e2e", path: wrapper, type: "stdio",
  allowed_origins: [`chrome-extension://${id}/`]}));

const debugPort = 9400 + (process.pid % 500);
const chrome = spawn(browserPath(), [`--user-data-dir=${profile}`, `--load-extension=${extension}`,
  `--disable-extensions-except=${extension}`, `--remote-debugging-port=${debugPort}`, "--no-first-run",
  "--no-default-browser-check", "--window-size=1100,800", "https://example.com/"], {stdio: "ignore"});
const sleep = ms => new Promise(done => setTimeout(done, ms));
const targets = async () => (await fetch(`http://127.0.0.1:${debugPort}/json/list`)).json();
async function evaluate(target, expression) {
  const socket = new WebSocket(target.webSocketDebuggerUrl);
  await new Promise((done, fail) => { socket.onopen = done; socket.onerror = fail; });
  const reply = new Promise(done => { socket.onmessage = e => { const m = JSON.parse(e.data); if (m.id === 1) done(m); }; });
  socket.send(JSON.stringify({id: 1, method: "Runtime.evaluate", params: {expression, awaitPromise: true, returnByValue: true}}));
  const message = await Promise.race([reply, sleep(5000).then(() => ({result: {result: {value: {closed: "no reply"}}}}))]); socket.close();
  if (message.error || message.result.exceptionDetails) throw new Error(JSON.stringify(message.error ?? message.result.exceptionDetails));
  return message.result.result.value;
}

let failed = false;
const check = (ok, label, detail = "") => { console.log(`${ok ? "PASS" : "FAIL"}: ${label}${detail ? " — " + detail : ""}`); if (!ok) failed = true; };
try {
  for (let i = 0; i < 40; i++) { try { if ((await targets()).some(t => t.url.startsWith("https://example.com"))) break; } catch {} await sleep(250); }
  await sleep(1500);
  const page = (await targets()).find(t => t.url.startsWith("https://example.com"));
  await fetch(`http://127.0.0.1:${debugPort}/json/new?chrome-extension://${id}/popup.html`, {method: "PUT"});
  await sleep(1200);
  await fetch(`http://127.0.0.1:${debugPort}/json/activate/${page.id}`);
  await sleep(400);
  const popup = (await targets()).find(t => t.url === `chrome-extension://${id}/popup.html`);
  const read = () => evaluate(popup, `(async () => { await new Promise(d => setTimeout(d, 900));
    return {disabled: document.querySelector("#disconnect").disabled, link: document.querySelector("#link").textContent,
            status: document.querySelector("#status").textContent, state: await chrome.runtime.sendMessage({type: "status"})}; })()`);
  const before = await read();
  check(before.disabled, "before connecting, 연결 끊기 is off", JSON.stringify(before.state));
  await evaluate(popup, `document.querySelector("#connect").click(), true`);
  let after = await read();
  for (let i = 0; i < 10 && !after.state.connected; i++) after = await read();
  console.log("after connect:", JSON.stringify(after));
  check(after.state.tab === true, "connect grants the example.com tab");
  check(!after.disabled, "after connecting, 연결 끊기 is on", `link=${after.link}`);
  await evaluate(popup, `document.querySelector("#disconnect").click(), true`);
  const gone = await read();
  console.log("after disconnect:", JSON.stringify(gone));
  check(gone.state.tab === false && gone.state.active === false && gone.disabled, "연결 끊기 releases the tab and turns itself off");
} catch (error) { console.log("FAIL:", error.message); failed = true; }
finally {
  if (!keep) { chrome.kill(); await sleep(500); rmSync(profile, {recursive: true, force: true}); }
  else console.log("kept", profile, "debug port", debugPort);
}
console.log(failed ? "POPUP_E2E_FAILED" : "POPUP_E2E_OK");
process.exit(failed ? 1 : 0);
