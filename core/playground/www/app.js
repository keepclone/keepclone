// The page over the note document's wasm build: two panes, each a
// Session<LoroDocument> of its own, exchanging deltas when both are
// online. Every edit goes through the crate; the DOM only renders what
// the crate returns. core/doc/architecture/playground.md says what this
// shows and what it does not.
import init, { seed, Pane } from './pkg/keepclone_playground.js';

const SEED = 'line1\nline2\nline3';
const MARK_KEYS = { b: 'bold', i: 'italic', u: 'underline' };
const panes = [];

// ---- code points (the crate counts Unicode scalar values) --------------

const cpLen = (s) => [...s].length;
const cpToUnits = (s, n) => [...s].slice(0, n).join('').length;

// ---- the body as positions ---------------------------------------------

const lineStarts = (note) => {
  let at = 0;
  return note.lines.map((line) => {
    const start = at;
    at += cpLen(line.text) + 1;
    return start;
  });
};
const editableLength = (note) => {
  const starts = lineStarts(note);
  const last = note.lines.length - 1;
  if (last < 0) return 0;
  return starts[last] + cpLen(note.lines[last].text);
};
const lineAt = (note, at) => {
  const starts = lineStarts(note);
  let line = 0;
  starts.forEach((start, index) => { if (start <= at) line = index; });
  return line;
};

// ---- one pane ----------------------------------------------------------

function createPane(name, peer) {
  const node = document.getElementById('pane-template')
    .content.firstElementChild.cloneNode(true);
  document.getElementById('panes').appendChild(node);
  const p = {
    name, peer, node, online: true, pane: null, note: null, mode: null,
    sentVersion: null, dirty: false, queued: 0, lastDelta: null,
    focus: null, // {kind: 'title'|'body', start, end}
    dragging: null,
    q: (sel) => node.querySelector(sel),
  };
  p.q('.name').textContent = `${name} (peer ${peer})`;
  wirePane(p);
  return p;
}

function seedPane(p, bytes) {
  if (p.pane) p.pane.free();
  p.pane = new Pane(bytes, BigInt(p.peer));
  p.sentVersion = p.pane.version();
  Object.assign(p, { dirty: false, queued: 0, lastDelta: null, focus: null,
    mode: null });
  render(p);
}

// ---- rendering ---------------------------------------------------------

function spansInto(el, line) {
  el.replaceChildren(...line.spans.map((s) => {
    const span = document.createElement('span');
    span.className = [s.bold && 'b', s.italic && 'i', s.underline && 'u']
      .filter(Boolean).join(' ');
    span.textContent = s.text;
    return span;
  }));
  if (!line.text) el.appendChild(document.createElement('br'));
}

/** Makes `container`'s children `wanted`, touching only what differs. */
function reconcile(container, wanted, make) {
  wanted.forEach((item, index) => {
    const signature = JSON.stringify(item);
    const current = container.children[index];
    if (current && current.dataset.signature === signature) return;
    const fresh = make(item);
    fresh.dataset.signature = signature;
    if (current) container.replaceChild(fresh, current);
    else container.appendChild(fresh);
  });
  while (container.children.length > wanted.length) {
    container.lastElementChild.remove();
  }
}

function lineElement({ line, index }) {
  const el = document.createElement('div');
  el.className = `line${line.heading ? ' h' + line.heading : ''}`;
  el.dataset.line = index;
  spansInto(el, line);
  return el;
}

function rowElement({ line, index, section, context, nested }) {
  const row = document.createElement('div');
  row.className = ['row', nested ? 'nested' : '',
    line.checked ? 'checked' : '', line.heading ? 'h' + line.heading : '',
    context ? 'context' : ''].join(' ');
  row.dataset.line = index;
  if (context) {
    row.innerHTML = '<span class="handle"></span>' +
      '<input type="checkbox" disabled><span class="ctx"></span>';
    row.querySelector('.ctx').textContent = line.text;
    return row;
  }
  row.innerHTML = (section === 'unchecked'
    ? '<span class="handle" draggable="true" title="drag">⠿</span>'
    : '<span class="handle"></span>') +
    '<input type="checkbox">' +
    '<div class="item" contenteditable="true" spellcheck="false"></div>' +
    '<button class="del" tabindex="-1" title="delete_line">×</button>';
  row.querySelector('input').checked = line.checked;
  spansInto(row.querySelector('.item'), line);
  return row;
}

function renderEditor(p) {
  const editor = p.q('.editor');
  const mode = p.note.shows_checkboxes ? 'checklist' : 'text';
  if (mode !== p.mode) {
    p.mode = mode;
    editor.innerHTML = mode === 'text'
      ? '<div class="body" contenteditable="true" spellcheck="false"></div>'
      : '<div class="unchecked"></div>' +
        '<button class="add-item">+ List item</button>' +
        '<details class="checked-section" open>' +
        '<summary></summary><div class="checked"></div></details>';
  }
  const lines = p.note.lines;
  if (mode === 'text') {
    const wanted = lines.map((line, index) => ({ line, index }));
    reconcile(p.q('.body'), wanted, lineElement);
    return;
  }
  const view = p.note.checklist;
  // A row is nested when the view renders it inside a family: the crate
  // names the family's flat line as the item's parent. A line's own
  // `parent` key may name a nested line; the view is one level.
  const item = (section) => ({ line: i, context, parent }) =>
    ({ line: lines[i], index: i, section, context,
      nested: parent !== null && parent !== undefined });
  reconcile(p.q('.unchecked'), view.unchecked.map(item('unchecked')),
    rowElement);
  reconcile(p.q('.checked'), view.checked.map(item('checked')), rowElement);
  const n = view.checked.filter((i) => !i.context).length;
  p.q('.checked-section').hidden = n === 0;
  p.q('.checked-section summary').textContent =
    `${n} checked item${n === 1 ? '' : 's'}`;
}

function render(p) {
  p.note = JSON.parse(p.pane.note());
  const title = p.q('.title');
  if (title.textContent !== p.note.title) title.textContent = p.note.title;
  renderEditor(p);
  renderChrome(p);
}

function renderChrome(p) {
  p.q('.checkboxes').checked = p.note.shows_checkboxes;
  p.q('.undo').disabled = !p.note.can_undo;
  p.q('.redo').disabled = !p.note.can_redo;
  p.node.querySelectorAll('.list-only')
    .forEach((b) => { b.disabled = !p.note.shows_checkboxes; });
  const inBody = p.focus && p.focus.kind === 'body';
  p.q('.heading').disabled = !inBody;
  if (inBody) {
    const line = p.note.lines[lineAt(p.note, p.focus.start)];
    p.q('.heading').value = String(line ? line.heading : 0);
  }
  p.node.classList.toggle('offline', !p.online);
  p.q('.state').textContent = JSON.stringify(p.note, null, 2);
  renderStatus(p);
}

function renderStatus(p) {
  let checkpoint = '?';
  try { checkpoint = p.pane.export_checkpoint().length; } catch (e) {}
  const delta = p.lastDelta === null ? '–' : `${p.lastDelta} B`;
  p.q('.status').textContent =
    `${p.online ? 'online' : 'offline'} · last delta ${delta} · ` +
    `checkpoint ${checkpoint} B · unsent edits ${p.queued}`;
}

// ---- selection <-> positions -------------------------------------------

function textBefore(el, node, offset) {
  const range = document.createRange();
  range.selectNodeContents(el);
  range.setEnd(node, offset);
  return cpLen(range.toString());
}

const hostOf = (node) => (node.nodeType === 1 ? node : node.parentElement)
  ?.closest('.title, .body, .item');

function positionOf(p, node, offset) {
  const host = hostOf(node);
  if (!host || !p.node.contains(host)) return null;
  if (host.classList.contains('title')) {
    return { kind: 'title', at: textBefore(host, node, offset) };
  }
  const starts = lineStarts(p.note);
  if (host.classList.contains('item')) {
    const line = Number(host.closest('.row').dataset.line);
    return { kind: 'body', at: starts[line] + textBefore(host, node, offset) };
  }
  if (node === host) {
    const child = host.children[offset];
    const at = child ? starts[Number(child.dataset.line)]
      : editableLength(p.note);
    return { kind: 'body', at };
  }
  const lineEl = (node.nodeType === 1 ? node : node.parentElement)
    .closest('.line');
  const line = Number(lineEl.dataset.line);
  return { kind: 'body', at: starts[line] + textBefore(lineEl, node, offset) };
}

function readSelection(p) {
  const sel = getSelection();
  if (!sel.rangeCount) return null;
  const a = positionOf(p, sel.anchorNode, sel.anchorOffset);
  const f = positionOf(p, sel.focusNode, sel.focusOffset);
  if (!a || !f || a.kind !== f.kind) return null;
  return { kind: a.kind, start: Math.min(a.at, f.at),
    end: Math.max(a.at, f.at) };
}

function pointAt(el, units) {
  const walker = document.createTreeWalker(el, NodeFilter.SHOW_TEXT);
  let node;
  let last = null;
  while ((node = walker.nextNode())) {
    if (units <= node.length) return [node, units];
    units -= node.length;
    last = node;
  }
  return last ? [last, last.length] : [el, 0];
}

/** The element and offset in it that show body position `at`. */
function bodyPoint(p, at) {
  if (!p.note.lines.length) {
    const el = p.mode === 'text' ? p.q('.body') : null;
    return el && { el, line: 0, point: [el, 0] };
  }
  const line = lineAt(p.note, at);
  const offset = at - lineStarts(p.note)[line];
  const el = p.mode === 'text'
    ? p.q(`.body .line[data-line="${line}"]`)
    : p.q(`.row[data-line="${line}"] .item`);
  if (!el) return null;
  const text = p.note.lines[line].text;
  return { el, line, point: pointAt(el, cpToUnits(text, offset)) };
}

function placeCaret(p, target) {
  if (!target) return;
  const sel = getSelection();
  if (target.kind === 'title') {
    const el = p.q('.title');
    const text = el.textContent;
    const at = (n) => pointAt(el, cpToUnits(text, Math.min(n, cpLen(text))));
    el.focus({ preventScroll: true });
    sel.setBaseAndExtent(...at(target.start), ...at(target.end ?? target.start));
    p.focus = { kind: 'title', start: target.start,
      end: target.end ?? target.start };
    return;
  }
  const length = editableLength(p.note);
  const start = Math.min(target.start, length);
  let end = Math.min(target.end ?? start, length);
  const a = bodyPoint(p, start);
  if (!a) return;
  let b = bodyPoint(p, end);
  if (!b || (p.mode === 'checklist' && b.el !== a.el)) { b = a; end = start; }
  (p.mode === 'text' ? p.q('.body') : a.el).focus({ preventScroll: true });
  sel.setBaseAndExtent(...a.point, ...b.point);
  p.focus = { kind: 'body', start, end };
}

// ---- running an operation ----------------------------------------------

function showError(p, message) {
  p.q('.error').textContent = message || '';
}

/**
 * Runs `operation` on the session and puts the caret back: where
 * `caret(edit)` says, else where the operation said, else where the
 * anchors held across it resolve.
 */
function run(p, operation, caret) {
  showError(p);
  const before = p.focus;
  const held = before && before.kind === 'body' && hold(p, before);
  let edit;
  try {
    const result = operation(p.pane);
    edit = typeof result === 'string' ? JSON.parse(result)
      : { changed: result, automatic: false, caret: null };
  } catch (e) {
    if (held) p.pane.resolve_held();
    showError(p, String(e.message || e));
    return null;
  }
  const resolved = held ? p.pane.resolve_held() : [];
  if (edit.changed) { p.dirty = true; p.queued += 1; }
  render(p);
  let target = caret ? caret(edit) : undefined;
  if (target === undefined) {
    if (edit.caret !== null && edit.caret !== undefined) {
      target = { kind: 'body', start: edit.caret };
    } else if (resolved.length === 2) {
      target = { kind: 'body', start: resolved[0], end: resolved[1] };
    } else {
      target = before;
    }
  }
  placeCaret(p, target);
  renderChrome(p);
  if (edit.changed) sync();
  return edit;
}

/**
 * Anchors `selection` across what comes next. A caret the page remembers
 * can stand past the body's end once an operation removed lines (the X,
 * an undo): such a caret is not held, and the caret goes where the
 * operation or the clamp in placeCaret puts it.
 */
function hold(p, selection) {
  const length = editableLength(p.note);
  if (selection.end > length) return false;
  p.pane.hold(selection.start, selection.end);
  return true;
}

const caretMoved = (p) => p.pane.caret_moved();

// ---- the editing mapping -----------------------------------------------

function deleteSelection(p, s) {
  if (s.end === s.start) return;
  const op = s.kind === 'title' ? (d) => d.title_delete(s.start, s.end)
    : (d) => d.delete_text(s.start, s.end);
  run(p, op, () => ({ kind: s.kind, start: s.start }));
}

function insertText(p, s, text) {
  deleteSelection(p, s);
  if (s.kind === 'title') {
    const typed = cpLen(text.replace(/\r\n/g, ' '));
    run(p, (d) => d.title_insert(s.start, text),
      () => ({ kind: 'title', start: s.start + typed }));
    return;
  }
  run(p, (d) => d.insert_text(s.start, text.replace(/\r\n?/g, '\n')));
}

function enter(p, s) {
  if (s.kind === 'title') {
    caretMoved(p);
    placeCaret(p, { kind: 'body', start: 0 });
    return;
  }
  deleteSelection(p, s);
  run(p, (d) => d.split_line(s.start));
}

function backspace(p, s) {
  if (s.end > s.start) return deleteSelection(p, s);
  if (s.kind === 'title') {
    if (s.start > 0) {
      run(p, (d) => d.title_delete(s.start - 1, s.start),
        () => ({ kind: 'title', start: s.start - 1 }));
    }
    return;
  }
  run(p, (d) => d.backspace(s.start));
}

function deleteForward(p, s) {
  if (s.end > s.start) return deleteSelection(p, s);
  if (s.kind === 'title') {
    if (s.start < cpLen(p.note.title)) {
      run(p, (d) => d.title_delete(s.start, s.start + 1), () => s);
    }
    return;
  }
  run(p, (d) => d.delete_forward(s.start));
}

function toggleMark(p, s, mark) {
  if (!s || s.kind !== 'body') return;
  run(p, (d) => d.toggle_mark(s.start, s.end, mark),
    () => ({ kind: 'body', start: s.start, end: s.end }));
}

function undoRedo(p, redo) {
  run(p, (d) => (redo ? d.redo() : d.undo()));
}

/** Arrow keys between checklist rows, which are separate editables. */
function moveBetweenRows(p, s, key) {
  if (p.mode !== 'checklist' || s.kind !== 'body') return false;
  const items = [...p.node.querySelectorAll('.item')];
  const line = lineAt(p.note, s.start);
  const offset = s.start - lineStarts(p.note)[line];
  const length = cpLen(p.note.lines[line].text);
  const index = items.findIndex((el) =>
    Number(el.closest('.row').dataset.line) === line);
  const up = key === 'ArrowUp' || (key === 'ArrowLeft' && offset === 0);
  const down = key === 'ArrowDown' ||
    (key === 'ArrowRight' && offset === length);
  const next = up ? items[index - 1] : down ? items[index + 1] : null;
  if (!next) return false;
  const target = Number(next.closest('.row').dataset.line);
  const targetLength = cpLen(p.note.lines[target].text);
  const at = key === 'ArrowLeft' ? targetLength
    : key === 'ArrowRight' ? 0 : Math.min(offset, targetLength);
  caretMoved(p);
  placeCaret(p, { kind: 'body', start: lineStarts(p.note)[target] + at });
  renderChrome(p);
  return true;
}

function onKeyDown(p, event) {
  const s = readSelection(p);
  if (!s) return;
  p.focus = s;
  const mod = event.ctrlKey || event.metaKey;
  const key = event.key;
  const lower = key.toLowerCase();
  const handled = () => event.preventDefault();
  if (mod && lower === 'z') { handled(); return undoRedo(p, event.shiftKey); }
  if (mod && lower === 'y') { handled(); return undoRedo(p, true); }
  if (mod && MARK_KEYS[lower]) {
    handled(); return toggleMark(p, s, MARK_KEYS[lower]);
  }
  if (mod || event.altKey) return;
  if (key === 'Enter') { handled(); return enter(p, s); }
  if (key === 'Backspace') { handled(); return backspace(p, s); }
  if (key === 'Delete') { handled(); return deleteForward(p, s); }
  if (key === 'Tab') {
    handled();
    if (s.kind !== 'body' || p.mode !== 'checklist') return;
    const line = lineAt(p.note, s.start);
    return run(p, (d) => (event.shiftKey ? d.outdent(line) : d.indent(line)));
  }
  if (key.startsWith('Arrow') && !event.shiftKey && s.start === s.end &&
      moveBetweenRows(p, s, key)) {
    return handled();
  }
  if (key.startsWith('Arrow') || key === 'Home' || key === 'End' ||
      key.startsWith('Page')) {
    caretMoved(p);
  }
}

function onBeforeInput(p, event) {
  event.preventDefault();
  const s = readSelection(p);
  if (!s) return;
  p.focus = s;
  const type = event.inputType;
  const pasted = () => event.dataTransfer?.getData('text/plain') || '';
  if (type === 'insertText' || type === 'insertReplacementText') {
    return insertText(p, s, event.data ?? pasted());
  }
  if (type === 'insertFromPaste' || type === 'insertFromDrop') {
    return insertText(p, s, pasted());
  }
  if (type === 'insertParagraph' || type === 'insertLineBreak') {
    return enter(p, s);
  }
  if (type === 'deleteContentBackward') return backspace(p, s);
  if (type === 'deleteContentForward') return deleteForward(p, s);
  if (type.startsWith('delete')) {
    const [range] = event.getTargetRanges();
    if (range) {
      const a = positionOf(p, range.startContainer, range.startOffset);
      const b = positionOf(p, range.endContainer, range.endOffset);
      if (a && b && a.kind === b.kind) {
        return deleteSelection(p, { kind: a.kind, start: a.at, end: b.at });
      }
    }
    return deleteSelection(p, s);
  }
  if (type === 'historyUndo') return undoRedo(p, false);
  if (type === 'historyRedo') return undoRedo(p, true);
  if (type === 'formatBold') return toggleMark(p, s, 'bold');
  if (type === 'formatItalic') return toggleMark(p, s, 'italic');
  if (type === 'formatUnderline') return toggleMark(p, s, 'underline');
  showError(p, `input type ${type} is not mapped`);
}

// ---- the checklist's drag ----------------------------------------------

/**
 * Where a drop over `row` lands: the gap in the unchecked rows the crate
 * counts, whether that gap is one of the moved rows' own (a no-op), and
 * the level the moved line would take (that of the row below the gap).
 */
function gapAt(p, row, event) {
  const rows = p.note.checklist.unchecked;
  const index = [...row.parentElement.children].indexOf(row);
  const box = row.getBoundingClientRect();
  const lower = event.clientY > box.top + box.height / 2;
  const gap = lower ? index + 1 : index;
  const dragged = p.dragging;
  const isNested = (r) => r.parent !== null && r.parent !== undefined;
  const flat = !rows.some((r) => r.line === dragged && isNested(r));
  const own = rows.map((r, at) => (r.line === dragged ||
    (flat && r.parent === dragged) ? at : -1)).filter((at) => at >= 0);
  const noOp = own.length > 0 &&
    gap >= Math.min(...own) && gap <= Math.max(...own) + 1;
  const below = rows[gap];
  const nested = !!(below && isNested(below));
  return { gap, noOp, nested };
}

function showDrop(p, at) {
  const container = p.q('.unchecked');
  const rows = container.children;
  if (at.noOp) return;
  if (at.gap < rows.length) {
    rows[at.gap].classList.add('drop-before');
    if (at.nested) rows[at.gap].classList.add('drop-nested');
  } else if (rows.length) {
    rows[rows.length - 1].classList.add('drop-after');
  }
}

function wireDrag(p) {
  const n = p.node;
  const clear = () => n.querySelectorAll('.drop-before, .drop-after')
    .forEach((r) => r.classList.remove('drop-before', 'drop-after',
      'drop-nested'));
  n.addEventListener('dragstart', (e) => {
    const handle = e.target.closest?.('.handle');
    if (!handle) return;
    p.dragging = Number(handle.closest('.row').dataset.line);
    e.dataTransfer.setData('text/plain', String(p.dragging));
    e.dataTransfer.effectAllowed = 'move';
  });
  n.addEventListener('dragover', (e) => {
    const row = e.target.closest?.('.unchecked .row');
    if (p.dragging === null || !row) return;
    e.preventDefault();
    const at = gapAt(p, row, e);
    clear();
    showDrop(p, at);
  });
  n.addEventListener('drop', (e) => {
    const row = e.target.closest?.('.unchecked .row');
    if (p.dragging === null || !row) return;
    e.preventDefault();
    const at = gapAt(p, row, e);
    const line = p.dragging;
    p.dragging = null;
    clear();
    if (!at.noOp) run(p, (d) => d.drag(line, at.gap), () => null);
  });
  n.addEventListener('dragend', () => { p.dragging = null; clear(); });
}

// ---- wiring ------------------------------------------------------------

function wirePane(p) {
  const n = p.node;
  const editable = (e) => e.target.closest?.('.title, .body, .item');
  n.addEventListener('keydown', (e) => { if (editable(e)) onKeyDown(p, e); });
  n.addEventListener('beforeinput', (e) => {
    if (editable(e)) onBeforeInput(p, e);
  });
  n.addEventListener('mousedown', (e) => { if (editable(e)) caretMoved(p); });
  document.addEventListener('selectionchange', () => {
    if (!p.note) return;
    const s = readSelection(p);
    if (s) { p.focus = s; renderChrome(p); }
  });
  n.addEventListener('click', (e) => {
    const row = e.target.closest('.row');
    if (!row) return;
    const line = Number(row.dataset.line);
    if (e.target.matches('input[type=checkbox]')) {
      e.preventDefault();
      const on = !p.note.lines[line].checked;
      run(p, (d) => d.set_checked(line, on));
    } else if (e.target.closest('.del')) {
      run(p, (d) => d.delete_line(line), () => null);
    }
  });
  wireDrag(p);
  p.q('.toolbar').addEventListener('mousedown', (e) => {
    if (e.target.closest('button')) e.preventDefault();
  });
  p.q('.heading').addEventListener('change', (e) => {
    const s = p.focus;
    if (!s || s.kind !== 'body') return;
    const line = lineAt(p.note, s.start);
    run(p, (d) => d.set_heading(line, BigInt(e.target.value)));
  });
  p.q('.checkboxes').addEventListener('change', (e) => {
    const on = e.target.checked;
    run(p, (d) => (on ? d.show_checkboxes() : d.hide_checkboxes(false)),
      () => null);
  });
  p.q('.undo').addEventListener('click', () => undoRedo(p, false));
  p.q('.redo').addEventListener('click', () => undoRedo(p, true));
  n.querySelectorAll('.mark').forEach((b) => b.addEventListener('click',
    () => toggleMark(p, readSelection(p) || p.focus, b.dataset.mark)));
  n.addEventListener('mousedown', (e) => {
    if (e.target.closest('.add-item')) e.preventDefault();
  });
  n.addEventListener('click', (e) => {
    if (e.target.closest('.add-item')) run(p, (d) => d.append_item());
  });
  p.q('.uncheck-all').addEventListener('click',
    () => run(p, (d) => d.uncheck_all()));
  p.q('.delete-checked').addEventListener('click',
    () => run(p, (d) => d.delete_checked_items(), () => null));
  p.q('.online').addEventListener('change', (e) =>
    setOnline(p.name, e.target.checked));
}

// ---- sync --------------------------------------------------------------

/** Sends every pane's unsent changes to the other, when both are online. */
function sync() {
  const [a, b] = panes;
  if (a.online && b.online) {
    for (const [source, target] of [[a, b], [b, a]]) {
      if (source.dirty) send(source, target);
    }
  }
  panes.forEach(renderStatus);
}

function send(source, target) {
  const delta = source.pane.export_delta(source.sentVersion);
  const focused = target.node.contains(document.activeElement);
  const before = target.focus;
  const held = focused && before && before.kind === 'body' &&
    hold(target, before);
  const outcome = JSON.parse(target.pane.import(delta));
  const resolved = held ? target.pane.resolve_held() : [];
  source.sentVersion = source.pane.version();
  Object.assign(source, { dirty: false, queued: 0, lastDelta: delta.length });
  if (!target.dirty) target.sentVersion = target.pane.version();
  if (!outcome.applied) return;
  render(target);
  if (resolved.length === 2) {
    placeCaret(target, { kind: 'body', start: resolved[0], end: resolved[1] });
  } else if (focused && before) {
    placeCaret(target, before);
  }
}

function setOnline(name, online) {
  const p = panes.find((x) => x.name === name);
  p.online = online;
  p.q('.online').checked = online;
  renderChrome(p);
  sync();
}

function reset(text = SEED) {
  const bytes = seed(text);
  panes.forEach((p) => {
    seedPane(p, bytes);
    p.online = true;
    p.q('.online').checked = true;
    showError(p);
    renderChrome(p);
  });
}

// ---- boot --------------------------------------------------------------

await init();
panes.push(createPane('Phone', 1), createPane('Web', 2));
reset();
document.getElementById('reset').addEventListener('click', () => reset());

const byName = (name) => panes.find((x) => x.name === name);

/** For scripted runs; typing still goes through the keyboard's events. */
window.playground = {
  panes, reset, setOnline,
  placeCaret: (name, start, end = start) => {
    const p = byName(name);
    caretMoved(p);
    placeCaret(p, { kind: 'body', start, end });
  },
  lineStart: (name, line) => lineStarts(byName(name).note)[line],
  lines: (name) => byName(name).note.lines.map((l) =>
    (l.checked ? '[x] ' : '') + (l.parent ? '> ' : '') +
    (l.heading ? `H${l.heading} ` : '') + l.text),
  shown: (name) => {
    const p = byName(name);
    const text = (el) => el.textContent;
    if (p.mode === 'text') return [...p.node.querySelectorAll('.line')]
      .map(text);
    const row = (r) => (r.classList.contains('context') ? '(context) ' : '') +
      (r.classList.contains('nested') ? '> ' : '') +
      (r.querySelector('.item, .ctx')?.textContent ?? '');
    return {
      unchecked: [...p.node.querySelectorAll('.unchecked .row')].map(row),
      checked: [...p.node.querySelectorAll('.checked .row')].map(row),
      addItem: !!p.q('.add-item'),
    };
  },
  drag: (name, line, gap) => run(byName(name), (d) => d.drag(line, gap)),
};
window.playgroundReady = true;
