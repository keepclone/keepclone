#!/usr/bin/env node
// Drives the document playground headless through the maintainer's
// examples, each through the page's keyboard, mouse and sync as a person
// at the page would, and prints each scenario's result against what the
// maintainer expects. Exits 0 only when every scenario passed and the
// page raised no error.
//
//   cd core/playground/driver && npm ci
//   node core/playground/driver/scenarios.mjs http://127.0.0.1:8765/
//   node core/playground/driver/scenarios.mjs <url> --executable /path/to/chrome
//   node core/playground/driver/scenarios.mjs <url> --only bug-6
//
// The page has to be served already (doc/toolbox.md). The Chromium is
// the newest one Playwright fetched into ~/.cache/ms-playwright, as
// core/bindings/wasm/check/check.mjs finds it, unless --executable says
// otherwise. What a passing run proves, and what it does not, is
// core/doc/architecture/playground.md.

import { existsSync, readdirSync } from 'node:fs';
import path from 'node:path';
import { chromium } from 'playwright-core';

function fail(message) {
  process.stderr.write(`scenarios.mjs: ${message}\n`);
  process.exit(2);
}

function parseArguments(argv) {
  const options = { url: null, executable: null, only: null };
  for (let i = 0; i < argv.length; i += 1) {
    if (argv[i] === '--executable') options.executable = argv[++i];
    else if (argv[i] === '--only') options.only = argv[++i];
    else if (!options.url && !argv[i].startsWith('--')) options.url = argv[i];
    else fail(`unknown argument ${argv[i]}`);
  }
  if (!options.url) fail('the served page\'s URL is required');
  return options;
}

// The newest Playwright-fetched Chromium: the headless shell where it is,
// the full browser otherwise.
function defaultChromium() {
  const cache = path.join(process.env.HOME ?? '', '.cache', 'ms-playwright');
  const builds = existsSync(cache) ? readdirSync(cache).sort().reverse() : [];
  const candidates = [
    ...builds.filter((d) => d.startsWith('chromium_headless_shell-')).map(
      (d) => path.join(cache, d, 'chrome-headless-shell-linux64',
        'chrome-headless-shell')),
    ...builds.filter((d) => d.startsWith('chromium-')).map((d) =>
      path.join(cache, d, 'chrome-linux64', 'chrome')),
  ].filter(existsSync);
  if (candidates.length === 0) {
    fail(`no Chromium under ${cache}; see doc/toolbox.md for ` +
      '`npx playwright@1.63.0 install chromium`');
  }
  return candidates[0];
}

// ---- what a scenario can do at the page --------------------------------

function helpers(page) {
  const kb = page.keyboard;
  const ev = (fn, arg) => page.evaluate(fn, arg);
  const pane = (name) => page.locator('.pane').nth(name === 'Phone' ? 0 : 1);
  const h = {
    kb,
    pane,
    reset: (text) => ev((t) => playground.reset(t), text),
    online: (name, on) =>
      ev(([n, o]) => playground.setOnline(n, o), [name, on]),
    caret: (name, start) =>
      ev(([n, s]) => playground.placeCaret(n, s, s), [name, start]),
    lineStart: (name, line) =>
      ev(([n, l]) => playground.lineStart(n, l), [name, line]),
    lineEnd: async (name, line) => {
      const lines = await ev((n) => playground.panes
        .find((p) => p.name === n).note.lines.map((l) => l.text), name);
      return (await h.lineStart(name, line)) + [...lines[line]].length;
    },
    // The model's lines: "[x] " ticked, "> " naming a parent, "H1 " a heading.
    lines: (name) => ev((n) => playground.lines(n), name),
    // What the page renders: text mode a list of lines; checklist mode the
    // two sections, "> " a nested row, "(context) " a greyed parent.
    shown: (name) => ev((n) => playground.shown(n), name),
    plaintext: (name) => ev((n) => playground.panes
      .find((p) => p.name === n).note.plaintext, name),
    showCheckboxes: (name) => pane(name).locator('.checkboxes').click(),
    heading: async (name, line, level) => {
      await h.caret(name, await h.lineStart(name, line));
      await pane(name).locator('.heading').selectOption(String(level));
    },
    clickRowEnd: async (name, row) => {
      await pane(name).locator('.unchecked .item').nth(row).click();
      await kb.press('End');
    },
    tab: async (name, row) => {
      await pane(name).locator('.unchecked .item').nth(row).click();
      await kb.press('Tab');
    },
    tick: (name, row) =>
      pane(name).locator('.unchecked .row').nth(row).locator('input').click(),
    cross: (name, row) => pane(name).locator('.unchecked .row').nth(row)
      .locator('.del').click({ force: true }),
    // Drags unchecked row `from` by its handle onto row `to`, into the gap
    // above it, or below it with `lower`.
    dragRow: async (name, from, to, lower = false) => {
      const rows = pane(name).locator('.unchecked .row');
      const box = await rows.nth(to).boundingBox();
      await pane(name).locator('.unchecked .handle').nth(from).dragTo(
        rows.nth(to),
        { targetPosition: { x: 60, y: lower ? box.height - 3 : 3 } });
    },
    errors: () => ev(() => [...document.querySelectorAll('.error')]
      .map((e) => e.textContent).filter(Boolean)),
  };
  return h;
}

const same = (a, b) => JSON.stringify(a) === JSON.stringify(b);

// Each scenario opens with what it reproduces, returns what it observed
// and says whether that is what the maintainer expects.

const SCENARIOS = [
  {
    id: 'merge-experiment',
    what: 'The maintainer\'s Keep experiment (ADR-0039 one-text.md): the ' +
      'Phone, offline, edits every line; the Web deletes line2 and its ' +
      'newline; both converge on "Aliane1aBxb\\nClicne3c".',
    async run(h) {
      await h.reset('line1\nline2\nline3');
      await h.online('Phone', false);
      const edits = [['A', 'a', 'a'], ['B', 'x', 'b'], ['C', 'c', 'c']];
      for (const [line, [first, middle, last]] of edits.entries()) {
        const start = await h.lineStart('Phone', line);
        await h.caret('Phone', start); await h.kb.type(first);
        await h.caret('Phone', start + 3); await h.kb.type(middle);
        await h.caret('Phone', start + 7); await h.kb.type(last);
      }
      await h.caret('Web', await h.lineEnd('Web', 1));
      for (let i = 0; i < 6; i += 1) await h.kb.press('Backspace');
      await h.online('Phone', true);
      const observed = [await h.plaintext('Phone'), await h.plaintext('Web')];
      const expected = 'Aliane1aBxb\nClicne3c';
      return { observed, passed: observed.every((t) => t === expected) };
    },
  },
  {
    id: 'bug-6',
    what: 'Bug 6: line1 / line2 (2.1 2.2 2.3 nested) / line3. The Phone, ' +
      'offline, drags line2 below line3; the Web adds "a" between 2.2 ' +
      'and 2.3. Keep, and now ours: line1, line3, line2, 2.1, 2.2, a, 2.3.',
    async run(h) {
      await h.reset('line1\nline2\n2.1\n2.2\n2.3\nline3');
      await h.showCheckboxes('Web');
      for (const row of [2, 3, 4]) await h.tab('Web', row);
      await h.online('Phone', false);
      await h.dragRow('Phone', 1, 5, true);
      await h.clickRowEnd('Web', 3);
      await h.kb.press('Enter');
      await h.kb.type('a');
      await h.online('Phone', true);
      const expected = ['line1', 'line3', 'line2', '> 2.1', '> 2.2', '> a',
        '> 2.3'];
      const observed = [(await h.shown('Phone')).unchecked,
        (await h.shown('Web')).unchecked];
      return { observed, passed: observed.every((v) => same(v, expected)) };
    },
  },
  {
    id: 'nest-versus-drag',
    what: 'A (a1), B (b1 b2), C. Offline, the Phone drops B into the gap ' +
      'between A and a1 (nesting the family), the Web drags B below C. ' +
      'B, b1, b2 land together in one of the two places, the same on ' +
      'both, every line once. Keep let the offline device win; ours ' +
      'follows Loro\'s order.',
    async run(h) {
      await h.reset('A\na1\nB\nb1\nb2\nC');
      await h.showCheckboxes('Web');
      for (const row of [1, 3, 4]) await h.tab('Web', row);
      await h.online('Phone', false);
      await h.online('Web', false);
      await h.dragRow('Phone', 2, 1);
      await h.dragRow('Web', 2, 5, true);
      await h.online('Phone', true);
      await h.online('Web', true);
      const nested = ['A', '> B', '> b1', '> b2', '> a1', 'C'];
      const flat = ['A', '> a1', 'C', 'B', '> b1', '> b2'];
      const phone = (await h.shown('Phone')).unchecked;
      const web = (await h.shown('Web')).unchecked;
      const landed = same(phone, nested) ? 'nested under A'
        : same(phone, flat) ? 'flat below C' : 'split';
      return {
        observed: { phone, web, landed },
        passed: same(phone, web) && landed !== 'split',
      };
    },
  },
  {
    id: 'drag-nested-row-alone',
    what: 'A nested row is one item (D24): after B\'s family is nested ' +
      'under A on a drop, dragging B below C moves B alone; b1 and b2 ' +
      'stay under A where they rendered.',
    async run(h) {
      await h.reset('A\na1\nB\nb1\nb2\nC');
      await h.showCheckboxes('Web');
      for (const row of [1, 3, 4]) await h.tab('Web', row);
      await h.dragRow('Web', 2, 1);
      const nestedFamily = (await h.shown('Web')).unchecked;
      await h.dragRow('Web', 1, 5, true);
      const expected = ['A', '> b1', '> b2', '> a1', 'C', 'B'];
      const observed = { nestedFamily, after: [(await h.shown('Phone'))
        .unchecked, (await h.shown('Web')).unchecked] };
      return {
        observed,
        passed: same(nestedFamily, ['A', '> B', '> b1', '> b2', '> a1', 'C'])
          && observed.after.every((v) => same(v, expected)),
      };
    },
  },
  {
    id: 'cross-on-a-parent',
    what: 'The X on a top-level row with nested items removes it and every ' +
      'item nested under it on screen (Keep); one undo brings all three ' +
      'back in place.',
    async run(h) {
      await h.reset('tent\nfood\nbread\ncheese\nmap');
      await h.showCheckboxes('Web');
      for (const row of [2, 3]) await h.tab('Web', row);
      await h.cross('Web', 1);
      const removed = (await h.shown('Web')).unchecked;
      await h.pane('Web').locator('.undo').click();
      const undone = (await h.shown('Web')).unchecked;
      return {
        observed: { removed, undone },
        passed: same(removed, ['tent', 'map']) && same(undone,
          ['tent', 'food', '> bread', '> cheese', 'map']),
      };
    },
  },
  {
    id: 'untick-a-nested-item-of-a-ticked-item',
    what: 'The maintainer, as Keep: a ticked item holds only ticked nested ' +
      'items. food (bread, cheese) ticked; unticking bread unticks food ' +
      'too and leaves cheese ticked; one undo ticks both again.',
    async run(h) {
      await h.reset('food\nbread\ncheese\nmap');
      await h.showCheckboxes('Web');
      for (const row of [1, 2]) await h.tab('Web', row);
      await h.tick('Web', 0);
      const ticked = await h.shown('Web');
      await h.pane('Web').locator('.checked .row').nth(1).locator('input')
        .click();
      const unticked = await h.shown('Web');
      await h.pane('Web').locator('.undo').click();
      const undone = await h.shown('Web');
      const allTicked = { unchecked: ['map'],
        checked: ['food', '> bread', '> cheese'] };
      const pick = ({ unchecked, checked }) => ({ unchecked, checked });
      return {
        observed: { ticked: pick(ticked), unticked: pick(unticked),
          undone: pick(undone) },
        passed: same(pick(ticked), allTicked)
          && same(pick(unticked), { unchecked: ['food', '> bread', 'map'],
            checked: ['(context) food', '> cheese'] })
          && same(pick(undone), allTicked),
      };
    },
  },
  {
    id: 'tick-against-an-added-nested-item',
    what: 'The maintainer: food (bread, cheese). The Phone, offline, ticks ' +
      'food; the Web adds salt under bread. Back online, both devices ' +
      'untick food: salt unticked, bread and cheese ticked.',
    async run(h) {
      await h.reset('food\nbread\ncheese\nmap');
      await h.showCheckboxes('Web');
      for (const row of [1, 2]) await h.tab('Web', row);
      await h.online('Phone', false);
      await h.tick('Phone', 0);
      await h.clickRowEnd('Web', 1);
      await h.kb.press('Enter');
      await h.kb.type('salt');
      await h.online('Phone', true);
      const expected = { unchecked: ['food', '> salt', 'map'],
        checked: ['(context) food', '> bread', '> cheese'] };
      const pick = ({ unchecked, checked }) => ({ unchecked, checked });
      const observed = [pick(await h.shown('Phone')),
        pick(await h.shown('Web'))];
      return { observed, passed: observed.every((v) => same(v, expected)) };
    },
  },
  {
    id: 'return-on-a-ticked-parent',
    what: 'The maintainer, as Keep: food (bread, cheese) ticked. Return at ' +
      'the end of food makes a ticked item first under it; the unticked ' +
      'section keeps only map.',
    async run(h) {
      await h.reset('food\nbread\ncheese\nmap');
      await h.showCheckboxes('Web');
      for (const row of [1, 2]) await h.tab('Web', row);
      await h.tick('Web', 0);
      await h.pane('Web').locator('.checked .item').nth(0).click();
      await h.kb.press('End');
      await h.kb.press('Enter');
      await h.kb.type('salt');
      const { unchecked, checked } = await h.shown('Web');
      const observed = { unchecked, checked };
      return {
        observed,
        passed: same(unchecked, ['map'])
          && same(checked, ['food', '> salt', '> bread', '> cheese']),
      };
    },
  },
  {
    id: 'b4.2-renumbering',
    what: 'E (B4.2): "1. a / 2. b| / 4. c", Enter, gives "1. a / 2. b / ' +
      '3. | / 4. c": renumbering never bumps a number already past the ' +
      'new one.',
    async run(h) {
      await h.reset('1. a\n2. b\n4. c');
      await h.caret('Web', await h.lineEnd('Web', 1));
      await h.kb.press('Enter');
      const observed = await h.lines('Web');
      return { observed, passed: same(observed, ['1. a', '2. b', '3. ',
        '4. c']) };
    },
  },
  {
    id: 'b4.1-enter-enter-backspace',
    what: 'B4.1, an intended difference from Keep: "1. a / 2. b| / 3. c", ' +
      'Enter Enter Backspace. Ours: "2. b|" then "4. c"; Keep leaves ' +
      '"3. " and an empty line before "4. c".',
    async run(h) {
      await h.reset('1. a\n2. b\n3. c');
      await h.caret('Web', await h.lineEnd('Web', 1));
      await h.kb.press('Enter');
      await h.kb.press('Enter');
      await h.kb.press('Backspace');
      const observed = await h.lines('Web');
      return { observed, passed: same(observed, ['1. a', '2. b', '4. c']) };
    },
  },
  {
    id: 'b5.1-return-in-a-heading',
    what: 'F (B5.1): Enter inside an H1 keeps both halves H1; at its start ' +
      'the H1 moves down with the line; at its very end the new line is ' +
      'plain (confirmed on Keep).',
    async run(h) {
      const at = async (offset) => {
        await h.reset('Tripplan');
        await h.heading('Web', 0, 1);
        await h.caret('Web', offset);
        await h.kb.press('Enter');
        return h.lines('Web');
      };
      const observed = { inside: await at(4), start: await at(0),
        end: await at(8) };
      return {
        observed,
        passed: same(observed.inside, ['H1 Trip', 'H1 plan'])
          && same(observed.start, ['', 'H1 Tripplan'])
          && same(observed.end, ['H1 Tripplan', '']),
      };
    },
  },
  {
    id: 'b5.2-empty-line-above',
    what: 'F (B5.2, confirmed on Keep): "Title" as H1, an empty line ' +
      'formatted H1, then plain "text". Backspace at the start of "text" ' +
      'removes the empty line and "text" stays plain; Delete on the empty ' +
      'line does the same.',
    async run(h) {
      const setUp = async () => {
        await h.reset('Title\n\ntext');
        await h.heading('Web', 0, 1);
        await h.heading('Web', 1, 1);
      };
      await setUp();
      await h.caret('Web', await h.lineStart('Web', 2));
      await h.kb.press('Backspace');
      const backspace = await h.lines('Web');
      await setUp();
      await h.caret('Web', await h.lineStart('Web', 1));
      await h.kb.press('Delete');
      const forward = await h.lines('Web');
      const expected = ['H1 Title', 'text'];
      return { observed: { backspace, forward },
        passed: same(backspace, expected) && same(forward, expected) };
    },
  },
  {
    id: 'forward-delete-at-a-row-end',
    what: 'D: with checkboxes shown, Delete at the very end of a row writes ' +
      'nothing, whether the next item is ticked or not; inside a row it ' +
      'deletes the next character.',
    async run(h) {
      const atEnd = async (tickNext) => {
        await h.reset('a\nb\nc');
        await h.showCheckboxes('Web');
        if (tickNext) await h.tick('Web', 1);
        const before = await h.shown('Web');
        await h.clickRowEnd('Web', 0);
        await h.kb.press('Delete');
        return same(await h.shown('Web'), before);
      };
      const ticked = await atEnd(true);
      const unticked = await atEnd(false);
      await h.reset('ab\nc');
      await h.showCheckboxes('Web');
      await h.caret('Web', 0);
      await h.kb.press('Delete');
      const inside = (await h.shown('Web')).unchecked;
      return { observed: { ticked, unticked, inside },
        passed: ticked && unticked && same(inside, ['b', 'c']) };
    },
  },
  {
    id: 'return-at-a-parent-end',
    what: 'C: Return at the end of an item with nested items gives an empty ' +
      'item nested under it, above its first nested item (Keep).',
    async run(h) {
      await h.reset('p\nc1\nc2\nq');
      await h.showCheckboxes('Web');
      for (const row of [1, 2]) await h.tab('Web', row);
      await h.clickRowEnd('Web', 0);
      await h.kb.press('Enter');
      await h.kb.type('new');
      const observed = (await h.shown('Web')).unchecked;
      return { observed, passed: same(observed,
        ['p', '> new', '> c1', '> c2', 'q']) };
    },
  },
  {
    id: 'g-first-item-on-two-devices',
    what: 'G, an intended difference from Keep: two devices type the first ' +
      'item of an empty checklist, one offline. Ours keeps both texts in ' +
      'one item ("mobileweb" or "webmobile"); Keep keeps one of them.',
    async run(h) {
      await h.reset('');
      await h.showCheckboxes('Web');
      await h.online('Phone', false);
      await h.pane('Phone').locator('.unchecked .item').nth(0).click();
      await h.kb.type('mobile');
      await h.pane('Web').locator('.unchecked .item').nth(0).click();
      await h.kb.type('web');
      await h.online('Phone', true);
      const observed = [(await h.shown('Phone')).unchecked,
        (await h.shown('Web')).unchecked];
      const one = (v) => v.length === 1 &&
        ['mobileweb', 'webmobile'].includes(v[0]);
      return { observed, passed: observed.every(one) &&
        same(observed[0], observed[1]) };
    },
  },
];

async function main() {
  const options = parseArguments(process.argv.slice(2));
  const executable = options.executable ?? defaultChromium();
  const browser = await chromium.launch({ executablePath: executable });
  const page = await browser.newPage({
    viewport: { width: 1300, height: 900 } });
  const problems = [];
  page.on('console', (message) => {
    if (message.type() === 'error') problems.push(message.text());
  });
  page.on('pageerror', (error) => problems.push(error.message));
  await page.goto(options.url);
  await page.waitForFunction(() => window.playgroundReady, null,
    { timeout: 30_000 });
  const h = helpers(page);
  const chosen = SCENARIOS.filter((s) => !options.only || s.id === options.only);
  if (chosen.length === 0) fail(`no scenario ${options.only}`);
  let failed = 0;
  for (const scenario of chosen) {
    let outcome;
    try {
      outcome = await scenario.run(h);
      const errors = await h.errors();
      if (errors.length) outcome = { ...outcome, passed: false, errors };
    } catch (error) {
      outcome = { passed: false, thrown: String(error.message ?? error) };
    }
    if (!outcome.passed) failed += 1;
    console.log(`${outcome.passed ? 'PASS' : 'FAIL'} ${scenario.id}`);
    console.log(`  what:     ${scenario.what}`);
    console.log(`  observed: ${JSON.stringify(outcome.observed ?? null)}`);
    if (outcome.errors) console.log(`  errors:   ${JSON.stringify(outcome.errors)}`);
    if (outcome.thrown) console.log(`  thrown:   ${outcome.thrown}`);
  }
  await browser.close();
  if (problems.length) {
    console.log(`page errors: ${JSON.stringify(problems)}`);
  }
  console.log(`${chosen.length - failed} of ${chosen.length} passed` +
    ` (${executable})`);
  process.exit(failed === 0 && problems.length === 0 ? 0 : 1);
}

main();
