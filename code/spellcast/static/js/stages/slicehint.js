// The hint after a render, in the Images workbench: "Does image contain multiple views/figures?" - slice it
// above the viewport, and check each view's side - with a "Got it" button. A sheet of several views made into 3D as ONE picture
// gives a poor model, and the buttons that cut it (slicer.js, above the picture) are easy to miss.
//
// It shows where the page's messages do (ui.js toast: the workbench's bottom-left corner) for HINT_MS after every
// render of the prop on screen; ATTENTION_MS after it shows, the slicer's buttons ask for attention, so the two
// are seen as one. "Got it" ends it for good - in this browser, for every project and prop (as the tooltips'
// switch is kept).

import { h } from '../dom.js';
import { toast } from '../ui.js';

const PREF_KEY = 'spellcast3d.sliceHint';
// Its words, the ones in [brackets] bold. A blank line sets the check apart from the question.
export const HINT_WORDS = [
  'Does image contain multiple views/figures?\nIf yes, slice it into separate views, above viewport.\n\n'
  + 'Confirm that ', ['front'], ' is front, ', ['left'], ' is left, and ', ['no duplicates'], '.\n'
  + 'Usually front + left works well. More views is better.',
];
export const HINT_TEXT = HINT_WORDS.flat().join('');
const hintMessage = () => HINT_WORDS.map((part) => (Array.isArray(part) ? h('b', null, part[0]) : part));
export const HINT_MS = 12000;        // how long it stays
export const ATTENTION_MS = 2000;    // after it shows: the slicer's buttons ask for attention
const GRACE_MS = 4000;               // a render's picture may reach the page a moment after its job ended

/** Not yet answered with "Got it" (a browser that keeps nothing shows it at every render). */
export function hintWanted() {
  try {
    return localStorage.getItem(PREF_KEY) !== 'off';
  } catch {
    return true;
  }
}

function gotIt() {
  try {
    localStorage.setItem(PREF_KEY, 'off');
  } catch { /* shown again at the next render */ }
}

/**
 * Tells when a render of a prop has just delivered its picture, from what its workbench sees whenever it is
 * drawn: `running` (a job makes the prop's pictures) and the prop's `images`. -> seen(running, images, now):
 * true once, when the render is over and the chosen picture is one the prop did not have when it began. A render
 * that failed or was stopped delivers none; choosing another of the pictures already there is no render.
 */
export function renderWatch(graceMs = GRACE_MS) {
  let had = null;     // the prop's pictures when the render began (null: none is watched)
  let ended = null;   // when its job ended
  return (running, images, now = performance.now()) => {
    const pictures = images?.candidates || [];
    if (running) {
      had ??= new Set(pictures);
      ended = null;
      return false;
    }
    if (!had) return false;
    ended ??= now;
    const made = !!images?.chosen && !had.has(images.chosen) && pictures.includes(images.chosen);
    if (made || now - ended > graceMs) had = ended = null;
    return made;
  };
}

/**
 * The hint of one workbench. rendered(): a render has just delivered its picture - it shows (again, from the
 * start, when it still shows), unless "Got it" was pressed before. `attention()` is called ATTENTION_MS later.
 * hide(): it goes now (the artist is slicing, another render began, the workbench goes).
 */
export function createSliceHint({ attention = () => {}, show = toast } = {}) {
  let shown = null;
  let timers = [];
  const hide = () => {
    timers.forEach(clearTimeout);
    timers = [];
    shown?.dismiss();
    shown = null;
  };
  return {
    rendered() {
      if (!hintWanted()) return;
      hide();
      shown = show(hintMessage(), 'warn', 0, { label: 'Got it', onclick: () => { gotIt(); hide(); } });
      timers = [setTimeout(attention, ATTENTION_MS), setTimeout(hide, HINT_MS)];
    },
    hide,
  };
}
