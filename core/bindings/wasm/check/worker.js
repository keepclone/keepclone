// The core inside a dedicated worker, which is the only place its storage
// can live (ADR-0038 r5): open the database on OPFS, migrate, bump the
// counter row, and — when asked for the full run — drive every vector
// file through the binding and time the settled-cost unlock. One message
// back, whatever happened, so the page can say which step died.

import init, * as core from '/pkg/keepclone_wasm.js';

const DATABASE = 'keepclone-check.db';
const SETTLED_MEMORY_KIB = 65536;

const mode = new URL(self.location.href).searchParams.get('mode') ?? 'full';
const report = { mode, steps: [] };

function step(name) {
  report.steps.push(name);
}

function fromBase64Url(text) {
  const padded = text.replace(/-/g, '+').replace(/_/g, '/');
  const binary = atob(padded + '='.repeat((4 - (padded.length % 4)) % 4));
  return Uint8Array.from(binary, (char) => char.charCodeAt(0));
}

function toBase64Url(bytes) {
  const binary = String.fromCharCode(...bytes);
  return btoa(binary).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
}

function canonical(value) {
  if (Array.isArray(value)) return `[${value.map(canonical).join(',')}]`;
  if (value && typeof value === 'object') {
    const keys = Object.keys(value).sort();
    return `{${keys.map((k) => `${JSON.stringify(k)}:${canonical(value[k])}`).join(',')}}`;
  }
  return JSON.stringify(value);
}

function expectEqual(actual, expected, what) {
  if (actual !== expected) {
    throw new Error(`${what}: got ${actual}, expected ${expected}`);
  }
}

async function vectors(file) {
  const response = await fetch(`/vectors/${file}`);
  if (!response.ok) throw new Error(`${file}: HTTP ${response.status}`);
  return response.json();
}

async function listOpfsRoot() {
  const root = await navigator.storage.getDirectory();
  const names = [];
  for await (const [name] of root.entries()) names.push(name);
  return names.sort();
}

// What one committed transaction costs on OPFS. `metaSet` is one row in
// one transaction, which is what an editor operation writes, so this is
// the browser half of the keystroke cost the core is measured on
// natively (core/doc/architecture/storage.md).
function timedWrites(storage, writes) {
  const samples = [];
  for (let index = 0; index < writes; index += 1) {
    const started = performance.now();
    storage.metaSet('write-cost', String(index));
    samples.push(performance.now() - started);
  }
  samples.sort((a, b) => a - b);
  const at = (share) => Number(samples[Math.floor(samples.length * share)].toFixed(3));
  return { writes, medianMs: at(0.5), slowestMs: Number(samples[writes - 1].toFixed(3)) };
}

// What emptying the write-ahead log costs on OPFS, which a sync pass
// pays once a pass and a keystroke never does. Taken after the writes
// above, so the log carries what a burst of them leaves in it.
function timedCheckpoint(storage) {
  const started = performance.now();
  const emptied = storage.checkpoint();
  return { emptied, ms: Number((performance.now() - started).toFixed(3)) };
}

async function runStorage() {
  step('open');
  const storage = await core.openStorage(DATABASE);
  report.vfs = core.Storage.vfsName();
  // The file's own version on either side of migrate(), whose answer is
  // the build's latest version whatever the file reached: the check
  // judges the file, and holds no version of its own to fall behind.
  step('schema version');
  report.schemaVersionBefore = storage.schemaVersion();
  step('migrate');
  report.migratedTo = storage.migrate();
  report.schemaVersionAfter = storage.schemaVersion();
  step('counter');
  const before = storage.metaGet('counter');
  report.counterBefore = before === undefined ? null : Number(before);
  report.counterAfter = (report.counterBefore ?? 0) + 1;
  storage.metaSet('counter', String(report.counterAfter));
  step('write cost');
  report.write = timedWrites(storage, 100);
  step('checkpoint cost');
  report.checkpoint = timedCheckpoint(storage);
  storage.close();
  report.opfsEntries = await listOpfsRoot();
}

function checkArgon2id(entries) {
  for (const entry of entries) {
    const started = performance.now();
    const key = core.stretchPassphrase(
      entry.passphrase,
      fromBase64Url(entry.salt),
      entry.cost.m,
      entry.cost.t,
      entry.cost.p,
    );
    if (entry.cost.m === SETTLED_MEMORY_KIB) {
      report.stretchMs = Math.round(performance.now() - started);
    }
    expectEqual(toBase64Url(key), entry.key, entry.name);
  }
}

function checkHkdf(file) {
  for (const entry of file.rfc5869) {
    const salt = entry.salt == null ? undefined : fromBase64Url(entry.salt);
    const okm = core.hkdfSha256(
      fromBase64Url(entry.ikm),
      salt,
      fromBase64Url(entry.info),
      entry.length,
    );
    expectEqual(toBase64Url(okm), entry.okm, entry.name);
  }
  for (const entry of file.derive_from_high_entropy) {
    const key = core.deriveFromHighEntropy(entry.secret, entry.info);
    expectEqual(toBase64Url(key), entry.key, entry.name);
  }
}

function checkAead(entries) {
  for (const entry of entries) {
    const key = fromBase64Url(entry.key);
    const nonce = fromBase64Url(entry.nonce);
    const sealed = core.sealWithNonce(
      key,
      nonce,
      fromBase64Url(entry.plaintext),
      fromBase64Url(entry.aad),
    );
    expectEqual(toBase64Url(sealed.ciphertext), entry.ciphertext, entry.name);
    let opened;
    try {
      opened = core.open(
        key,
        nonce,
        fromBase64Url(entry.ciphertext),
        fromBase64Url(entry.open_aad),
      );
    } catch (error) {
      if (entry.opens) throw new Error(`${entry.name}: ${error.message}`);
      continue;
    }
    if (!entry.opens) throw new Error(`${entry.name}: opened, must not`);
    expectEqual(toBase64Url(opened), entry.plaintext, entry.name);
  }
}

function checkX25519(entries) {
  for (const entry of entries) {
    const publicKey = core.publicKeyOf(fromBase64Url(entry.private_key));
    expectEqual(toBase64Url(publicKey), entry.public_key, entry.name);
  }
  const pair = core.newIdentityKeyPair();
  expectEqual(
    toBase64Url(core.publicKeyOf(pair.privateKey)),
    toBase64Url(pair.publicKey),
    'a fresh pair',
  );
}

function checkRecordIds(entries) {
  for (const entry of entries) {
    const id = core.settingsId(fromBase64Url(entry.id_key));
    expectEqual(id, entry.settings, entry.name);
  }
}

function timedUnlock(entry, secret) {
  const started = performance.now();
  const keyring = core.unlock(JSON.stringify(entry.material), secret);
  const elapsed = Math.round(performance.now() - started);
  expectEqual(canonical(JSON.parse(keyring)), canonical(entry.keyring), entry.name);
  return elapsed;
}

function checkKeyringWrap(entries) {
  for (const entry of entries) {
    const settled = entry.material.wraps.some(
      (wrap) => wrap.kdf && wrap.kdf.m === SETTLED_MEMORY_KIB,
    );
    const passphraseMs = timedUnlock(entry, entry.passphrase);
    const recoveryMs = timedUnlock(entry, entry.recovery_code_as_typed);
    if (settled) {
      report.unlockMs = passphraseMs;
      report.unlockWithRecoveryCodeMs = recoveryMs;
    }
    let refused = false;
    try {
      core.unlock(JSON.stringify(entry.material), 'not the secret');
    } catch {
      refused = true;
    }
    if (!refused) throw new Error(`${entry.name}: a wrong secret opened it`);
  }
}

const CHECKS = {
  'argon2id.json': checkArgon2id,
  'hkdf_sha256.json': checkHkdf,
  'xchacha20poly1305.json': checkAead,
  'x25519.json': checkX25519,
  'record_ids.json': checkRecordIds,
  'keyring_wrap.json': checkKeyringWrap,
};

async function runVectors() {
  report.vectors = {};
  for (const [file, check] of Object.entries(CHECKS)) {
    step(`vectors ${file}`);
    try {
      check(await vectors(file));
      report.vectors[file] = 'passed';
    } catch (error) {
      report.vectors[file] = `failed: ${error.message}`;
    }
  }
}

async function main() {
  step('init');
  await init();
  report.version = core.version();
  report.crossOriginIsolated = self.crossOriginIsolated;
  await runStorage();
  if (mode === 'full') await runVectors();
  postMessage({ ok: true, report });
}

main().catch((error) => {
  postMessage({ ok: false, report, error: String(error?.stack ?? error) });
});
