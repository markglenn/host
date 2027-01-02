// Drives a headless Chromium, to sign in to an app and take screenshots of it.
// Needs Node 22 or newer, and nothing else. Set CHROMIUM for one in another place.
import { spawn } from "node:child_process";
import { existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { delimiter, join } from "node:path";

const WIDTH = 1280;
const HEIGHT = 800;

export const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

function findBrowser() {
  const names = ["chromium", "chromium-browser", "google-chrome", "google-chrome-stable"];
  const paths = (process.env.PATH ?? "").split(delimiter);
  const found = [
    process.env.CHROMIUM,
    ...names.flatMap((name) => paths.map((path) => join(path, name))),
    "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
    "/Applications/Chromium.app/Contents/MacOS/Chromium",
  ].find((path) => path && existsSync(path));
  if (!found) throw new Error("Chromium isn't installed. Set CHROMIUM to where it is");
  return found;
}

async function retry(what, attempt, timeout = 15_000) {
  const end = Date.now() + timeout;
  for (;;) {
    const result = await attempt();
    if (result) return result;
    if (Date.now() > end) throw new Error(`Waited too long for ${what}`);
    await sleep(100);
  }
}

export async function open(url, { scheme = "light" } = {}) {
  const profile = mkdtempSync(join(tmpdir(), "homeyard-catalog-browser-"));
  const options = ["--headless", "--disable-gpu", "--hide-scrollbars", "--no-first-run", "--lang=en-US"];
  const browser = spawn(
    findBrowser(),
    [...options, `--user-data-dir=${profile}`, "--remote-debugging-port=0", "about:blank"],
    { stdio: "ignore" },
  );
  const stop = () => browser.kill();
  process.once("exit", stop);

  const portFile = join(profile, "DevToolsActivePort");
  const port = await retry("the browser", () => {
    return existsSync(portFile) && readFileSync(portFile, "utf8").split("\n")[0];
  });
  const target = await retry("a page", async () => {
    const targets = await (await fetch(`http://127.0.0.1:${port}/json`)).json();
    return targets.find((target) => target.type === "page");
  });

  const socket = new WebSocket(target.webSocketDebuggerUrl);
  await new Promise((resolve, reject) => {
    socket.onopen = resolve;
    socket.onerror = reject;
  });
  const waiting = new Map();
  let id = 0;
  let loading = 0;
  socket.onmessage = ({ data }) => {
    const message = JSON.parse(data);
    if (message.method === "Network.requestWillBeSent") loading = Date.now();
    if (!waiting.has(message.id)) return;
    const { resolve, reject } = waiting.get(message.id);
    waiting.delete(message.id);
    message.error ? reject(new Error(message.error.message)) : resolve(message.result);
  };
  const send = (method, params = {}) =>
    new Promise((resolve, reject) => {
      waiting.set(++id, { resolve, reject });
      socket.send(JSON.stringify({ id, method, params }));
    });

  await send("Page.enable");
  await send("Network.enable");
  await send("Emulation.setDeviceMetricsOverride", {
    width: WIDTH,
    height: HEIGHT,
    deviceScaleFactor: 1,
    mobile: false,
  });
  await send("Emulation.setEmulatedMedia", {
    features: [{ name: "prefers-color-scheme", value: scheme }],
  });

  const page = {
    send,

    // Runs JavaScript in the page, and returns what it results in
    async evaluate(expression) {
      const { result, exceptionDetails } = await send("Runtime.evaluate", {
        expression,
        awaitPromise: true,
        returnByValue: true,
      });
      if (exceptionDetails) {
        throw new Error(exceptionDetails.exception?.description ?? exceptionDetails.text);
      }
      return result.value;
    },

    // Until the page asked for nothing new for a moment
    async settle(quiet = 800, timeout = 15_000) {
      const end = Date.now() + timeout;
      await sleep(quiet);
      while (Date.now() < end) {
        const ready = await page.evaluate("document.readyState === 'complete'").catch(() => false);
        if (ready && Date.now() - loading > quiet) return;
        await sleep(100);
      }
    },

    async goto(address) {
      const { errorText } = await send("Page.navigate", { url: address });
      if (errorText) throw new Error(`${address}: ${errorText}`);
      await page.settle();
    },

    waitFor(selector, timeout) {
      const test = `!!document.querySelector(${JSON.stringify(selector)})`;
      return retry(selector, () => page.evaluate(test).catch(() => false), timeout);
    },

    // As a user would, so that frameworks notice it. Replaces what was there
    async type(selector, text) {
      await page.waitFor(selector);
      await page.evaluate(`(() => {
        const field = document.querySelector(${JSON.stringify(selector)});
        field.focus();
        field.select?.();
      })()`);
      await send("Input.insertText", { text });
    },

    async click(selector) {
      await page.waitFor(selector);
      await page.evaluate(`document.querySelector(${JSON.stringify(selector)}).click()`);
      await page.settle();
    },

    // What is on the page, to find out what to click
    fields() {
      return page.evaluate(`[...document.querySelectorAll("input, select, textarea, button, a[href]")]
        .filter((element) => element.checkVisibility())
        .slice(0, 80)
        .map((element) => [
          element.tagName.toLowerCase(),
          element.id && "#" + element.id,
          element.name && "[name=" + element.name + "]",
          element.type,
          element.getAttribute("href"),
          (element.innerText || element.placeholder || element.ariaLabel || "").trim().slice(0, 40),
        ].filter(Boolean).join(" "))
        .join("\\n")`);
    },

    // A .webp for the catalog, or a .png
    async shot(file) {
      await page.settle(300);
      const format = file.endsWith(".png") ? { format: "png" } : { format: "webp", quality: 82 };
      const { data } = await send("Page.captureScreenshot", format);
      writeFileSync(file, Buffer.from(data, "base64"));
    },

    async close() {
      socket.close();
      const closed = new Promise((resolve) => browser.once("exit", resolve));
      stop();
      await closed;
      process.removeListener("exit", stop);
      rmSync(profile, { recursive: true, force: true, maxRetries: 5 });
    },
  };

  await page.goto(url);
  return page;
}
