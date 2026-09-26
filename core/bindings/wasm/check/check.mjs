#!/usr/bin/env node
// The core in a real browser worker, headless. Serves the wasm build, the
// check page and the vectors with the headers the web image sends —
// parsed from frontend/nginx.conf, never copied, so the check and the
// deployment cannot drift apart — launches the browser on a throwaway
// profile, waits for the page to post its result, prints it as YAML and
// exits 0 only when every field passed. Two of its numbers are timings
// the verdict only checks it took at all: what the settled-cost unlock
// costs in the worker, and what one committed write on OPFS costs, which
// is what a keystroke waits for (core/doc/architecture/storage.md).
//
//   node core/bindings/wasm/check/check.mjs --browser firefox
//   node core/bindings/wasm/check/check.mjs --browser chromium [--executable p]
//
// Playwright is not the driver: stock Firefox cannot be driven by it, and
// `firefox --headless <url>` plus `chrome --headless=new <url>` need none.

import { spawn, spawnSync } from 'node:child_process';
import { existsSync, mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { createServer } from 'node:http';
import { tmpdir } from 'node:os';
import path from 'node:path';

const HERE = path.dirname(new URL(import.meta.url).pathname);
const REPO = path.resolve(HERE, '..', '..', '..', '..');
const PKG = path.join(HERE, '..', 'pkg');
const VECTORS = path.join(REPO, 'core', 'crates', 'keepclone-crypto', 'vectors');
const NGINX_CONF = path.join(REPO, 'frontend', 'nginx.conf');
const TIMEOUT_MS = 240_000;

const CONTENT_TYPES = {
  '.html': 'text/html; charset=utf-8',
  '.js': 'text/javascript; charset=utf-8',
  '.mjs': 'text/javascript; charset=utf-8',
  '.wasm': 'application/wasm',
  '.json': 'application/json',
};

function parseArguments(argv) {
  const options = { browser: null, executable: null };
  for (let i = 0; i < argv.length; i += 1) {
    if (argv[i] === '--browser') options.browser = argv[++i];
    else if (argv[i] === '--executable') options.executable = argv[++i];
    else fail(`unknown argument ${argv[i]}`);
  }
  if (!['firefox', 'chromium'].includes(options.browser)) {
    fail('--browser firefox|chromium is required');
  }
  return options;
}

function fail(message) {
  process.stderr.write(`check.mjs: ${message}\n`);
  process.exit(2);
}

// Every `add_header NAME VALUE [always];` the web image sends, as sent.
function headersFromNginxConf() {
  const text = readFileSync(NGINX_CONF, 'utf8');
  const headers = {};
  for (const match of text.matchAll(/^\s*add_header\s+(\S+)\s+(.+?)(?:\s+always)?\s*;/gm)) {
    headers[match[1]] = match[2];
  }
  if (Object.keys(headers).length === 0) fail(`no add_header in ${NGINX_CONF}`);
  return headers;
}

function routeFor(urlPath) {
  if (urlPath === '/') return path.join(HERE, 'index.html');
  if (urlPath === '/worker.js') return path.join(HERE, 'worker.js');
  if (urlPath.startsWith('/pkg/')) return path.join(PKG, urlPath.slice(5));
  if (urlPath.startsWith('/vectors/')) return path.join(VECTORS, urlPath.slice(9));
  return null;
}

function serve(headers, onResult) {
  return createServer((request, response) => {
    for (const [name, value] of Object.entries(headers)) response.setHeader(name, value);
    if (request.method === 'POST' && request.url === '/result') {
      let body = '';
      request.on('data', (chunk) => (body += chunk));
      request.on('end', () => {
        response.writeHead(204).end();
        onResult(JSON.parse(body));
      });
      return;
    }
    const file = routeFor(new URL(request.url, 'http://x').pathname);
    if (!file || !existsSync(file)) {
      response.writeHead(404).end('not found');
      return;
    }
    response.setHeader('content-type', CONTENT_TYPES[path.extname(file)] ?? 'application/octet-stream');
    response.writeHead(200).end(readFileSync(file));
  });
}

// The newest Playwright-fetched Chromium: the headless shell where it is,
// the full browser otherwise.
function defaultChromium() {
  const cache = path.join(process.env.HOME ?? '', '.cache', 'ms-playwright');
  const builds = existsSync(cache) ? readdirSync(cache).sort() : [];
  const candidates = [
    ...builds.filter((d) => d.startsWith('chromium_headless_shell-')).map((d) =>
      path.join(cache, d, 'chrome-headless-shell-linux64', 'chrome-headless-shell')),
    ...builds.filter((d) => d.startsWith('chromium-')).map((d) =>
      path.join(cache, d, 'chrome-linux64', 'chrome')),
  ].filter(existsSync);
  if (candidates.length === 0) {
    fail(`no Chromium under ${cache}; see the toolbox row for \`npx playwright install chromium\``);
  }
  return candidates[0];
}

function browserVersion(executable) {
  const output = spawnSync(executable, ['--version'], { encoding: 'utf8' });
  return (output.stdout || output.stderr || '').trim();
}

function launch(options, url, profile) {
  if (options.browser === 'firefox') {
    const executable = options.executable ?? 'firefox';
    // A fresh profile shows first-run pages; these prefs keep it quiet.
    writeFileSync(path.join(profile, 'user.js'), [
      'user_pref("browser.shell.checkDefaultBrowser", false);',
      'user_pref("datareporting.policy.dataSubmissionPolicyBypassNotification", true);',
      'user_pref("browser.startup.homepage_override.mstone", "ignore");',
      'user_pref("toolkit.telemetry.reportingpolicy.firstRun", false);',
    ].join('\n'));
    return {
      executable,
      version: browserVersion(executable),
      child: spawn(executable, ['--headless', '--no-remote', '--new-instance', '--profile', profile, url], { stdio: 'ignore' }),
    };
  }
  const executable = options.executable ?? defaultChromium();
  return {
    executable,
    version: browserVersion(executable),
    child: spawn(executable, [
      '--headless=new',
      '--no-first-run',
      '--no-default-browser-check',
      '--disable-gpu',
      '--no-sandbox',
      `--user-data-dir=${profile}`,
      url,
    ], { stdio: 'ignore' }),
  };
}

// migrate() answers the build's latest version, not what the file
// reached, so the proof is the file read back: empty before the first
// worker migrated, at that answer after, and already there when a fresh
// worker opened it — the migration persisted on OPFS. No number is held
// here, so no migration step can leave the check behind.
function migratedToLatest(first, second) {
  const latest = first.migratedTo;
  return Number.isInteger(latest) && latest > 0
    && first.schemaVersionBefore === 0
    && first.schemaVersionAfter === latest
    && second.schemaVersionBefore === latest
    && second.migratedTo === latest
    && second.schemaVersionAfter === latest;
}

function judge(result) {
  const first = result.first?.report ?? {};
  const second = result.second?.report ?? {};
  const vectorFiles = Object.values(first.vectors ?? {});
  return {
    pageIsolated: result.page?.crossOriginIsolated === true,
    workerIsolated: first.crossOriginIsolated === true && second.crossOriginIsolated === true,
    bothWorkersFinished: result.first?.ok === true && result.second?.ok === true,
    onOpfsVfs: typeof first.vfs === 'string' && first.vfs.includes('opfs'),
    migratedToLatest: migratedToLatest(first, second),
    rowSurvivedWorkerReload: second.counterBefore !== null && second.counterBefore === first.counterAfter,
    everyVectorFilePassed: vectorFiles.length === 6 && vectorFiles.every((v) => v === 'passed'),
    unlockTimed: Number.isFinite(first.unlockMs),
    writeTimed: Number.isFinite(first.write?.medianMs),
    logEmptied: first.checkpoint?.emptied === true,
  };
}

function yaml(value, indent = '') {
  if (Array.isArray(value)) {
    if (value.length === 0) return ' []\n';
    return '\n' + value.map((item) => `${indent}-${yaml(item, indent + '  ').replace(/^\n/, ' ')}`).join('');
  }
  if (value && typeof value === 'object') {
    const keys = Object.keys(value);
    if (keys.length === 0) return ' {}\n';
    return '\n' + keys.map((key) => `${indent}${key}:${yaml(value[key], indent + '  ')}`).join('');
  }
  if (typeof value === 'string') return ` ${JSON.stringify(value)}\n`;
  return ` ${value === undefined ? 'null' : String(value)}\n`;
}

async function main() {
  const options = parseArguments(process.argv.slice(2));
  const headers = headersFromNginxConf();
  const profile = mkdtempSync(path.join(tmpdir(), 'keepclone-check-'));
  let browser = null;
  let server = null;

  const outcome = await new Promise((resolve) => {
    const timer = setTimeout(() => resolve({ timedOut: true }), TIMEOUT_MS);
    server = serve(headers, (result) => {
      clearTimeout(timer);
      resolve({ result });
    });
    server.listen(0, '127.0.0.1', () => {
      const url = `http://127.0.0.1:${server.address().port}/`;
      browser = launch(options, url, profile);
      browser.child.on('exit', (code) => {
        clearTimeout(timer);
        resolve({ browserExited: code });
      });
    });
  });

  if (browser) {
    browser.child.removeAllListeners('exit');
    browser.child.kill('SIGTERM');
    await new Promise((resolve) => setTimeout(resolve, 1500));
    if (browser.child.exitCode === null) browser.child.kill('SIGKILL');
  }
  server?.close();
  rmSync(profile, { recursive: true, force: true });

  const verdict = outcome.result ? judge(outcome.result) : {};
  const passed = Object.values(verdict).length > 0 && Object.values(verdict).every(Boolean);
  process.stdout.write(yaml({
    browser: options.browser,
    executable: browser?.executable ?? null,
    browserVersion: browser?.version ?? null,
    headersSent: headers,
    timedOut: outcome.timedOut === true,
    browserExitedEarly: outcome.browserExited ?? null,
    result: outcome.result ?? null,
    verdict,
    passed,
  }).replace(/^\n/, ''));
  process.exit(passed ? 0 : 1);
}

main();
