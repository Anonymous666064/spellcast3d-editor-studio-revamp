// The Omni-Texture viewer's tools, on the prop's result - or on its 3D model, which the first tool taken up makes a
// result of its own (bind's `begin`: paintbar.js) -: Projection's paint bar (stages/paintbar.js) - the marker and the
// clone stamp, whose strokes are saved into the step shown as hand paint (the texels painted alone: the hub keeps
// them as a layer over the steps it makes again) - with a tool of its own at the column's foot, the mask marker. It
// paints magenta over what the artist wants made again (the model's overlay, paint3d.js, on the page alone; the x to
// its left discards the mask). Once something is masked, the side panel's button is "Render Masked" (stages/
// omnitexture.js), with a field above it for words of the artist's own, if they have any, and "No Facets" on its
// left (`side`). It sends the hub what is masked (the overlay's texels covered at least half way), the viewport's
// camera in the model's own space as the view is at the press, and the words; the hub's job has Qwen-Image paint the
// masked surface again as that camera sees it (adapters/omnitexture.py retouch) and the prop gets a new result, one
// more of its omnitexture.steps; the marker is put down. While the mask marker is up, the viewport outside the
// square that camera sees is covered in black; the view moves as with any tool (Alt + drag, the middle and right
// buttons, the wheel). "No Facets": the depth map Qwen-Image is shown is then blurred until the model's flat faces
// are gone from it (`smoothing`).
// Under the mask marker stands "Inverse perspective": a button that bends the viewport's view round the model
// (viewer3d.js LensCamera: the lines of sight meet behind it), so that what turns away from a camera - a face's
// cheeks - shows, is masked and is repainted from there; a slider to its left sets how far, and the view bends no
// further than leaves all it shows of the model whole. "Render Masked" sends
// that lens with the view, and the hub's worker looks through the same one. Gone when the artist leaves the stage's
// view (no other stage shows it).
// Ctrl+Z takes back the newest change first: a stroke (paint3d.js keeps them per model), or a repaint, a picture
// taken off the model or the whole result taken off it (their × on the right: stages/omnitexture.js), each a step of
// its own - the prop then shows the step before it again with its mask as it was, stroke by stroke (the page keeps a
// model's mask when it leaves the model, and puts it on again when that model is loaded once more). Ctrl+Y goes
// forward the same way. The magenta is only ever on the page: nothing is saved of it but the mask a repaint was made
// from.

import { api, propApi, putBytes } from '../api.js';
import { replaceProp, startJob } from '../actions.js';
import { h } from '../dom.js';
import { icon } from '../icons.js';
import { projectId } from '../store.js';
import { toast, toastError } from '../ui.js';
import { isNewest, undoList, undoStamp } from '../undo.js';
import { createPaintBar } from './paintbar.js';
import { TAKEN_OFF } from './rules.js';

export const MASK_COLOUR = '#ff00ff';
const MASKED = 128;                // an overlay texel covered this far or more is masked (half way)
const HINT = 'Mask marker: paint over what to make again, then “Render Masked” on the right';
const LOST = 'The mask went with it: paint it again then.';
const WORDS_MOST = 400;            // (the hub takes no more: adapters/omnitexture.py retouch_prompt)
const WORDS_HINT = 'e.g. a smooth armour plate with a few scratches';
const FACETS = 'No Facets: Qwen-Image is shown the depth map blurred, without the model’s flat faces and hard '
  + 'creases, so it paints them rounded';

const diverged = new WeakSet();    // sessions masked again after a Ctrl+Z: Ctrl+Y no longer leads on from them
const stamps = new Map();          // "project/prop/glb" of a step's model -> the stamp of the change that made it
const kept = new Map();            // "project/prop/glb" -> the mask on that model as the page left it (paint3d keep)
const KEPT = 6;                    // ... of that many models at most: each holds its strokes' tiles
const lastShown = new Map();       // "project/prop" -> the model last shown of it: tells a repaint's result as it arrives
// "Inverse perspective" as the artist set it, kept from prop to prop while the page is open: on or off, and how far
// along its slider (0 to 1). The slider's whole way takes the view's perspective (viewer3d.js LensCamera) from a
// camera's own, 1, down by LENS_SPAN: a quarter of the way there is none left, from there on it is inverse. It
// starts half way, as inverse as a camera is perspective. The view itself bends no further than leaves all it
// shows of the model whole (LensCamera.held): there the rest of the slider's way changes nothing.
const lens = { on: false, amount: 0.5 };
const LENS_SPAN = 4;
const BEND = {
  off: 'Inverse perspective: bends the view round the model, so that what turns away from you - the cheeks of a '
    + 'face - shows and can be masked and repainted',
  on: 'Inverse perspective is on: click for the usual view again',
  amount: 'How far the view is bent: a quarter of the way there is no perspective left; beyond that, what is farther '
    + 'shows larger and the sides turn towards you - as far as all of the model in view stays whole',
};
// "No Facets" as the artist set it, kept like the lens: on, a repaint's depth map goes without the model's facets.
const smoothing = { on: false };

/** The view's perspective (LensCamera.perspective) for a setting of "Inverse perspective": {on, amount}. */
export const perspectiveOf = ({ on, amount }) => (on ? 1 - amount * LENS_SPAN : 1);

// A mask goes to the hub this many pixels a side at most, whatever the texture's size: the worker lays it over the
// texture's own texels again (omnitexture_repaint.py _marked), and a repaint keeps its mask for as long as its step.
const MASK_SIDE = 2048;

/**
 * `mask` (a byte per texel, `size` a side) halved until it is MASK_SIDE a side at most, a pixel masked where any of
 * its texels is -> [mask, size].
 */
export function compactMask(mask, size) {
  while (size > MASK_SIDE && size % 2 === 0) {
    const half = size / 2;
    const small = new Uint8Array(half * half);
    for (let y = 0; y < half; y++) {
      const top = 2 * y * size;
      for (let x = 0; x < half; x++) {
        const at = top + 2 * x;
        small[y * half + x] = Math.max(mask[at], mask[at + 1], mask[at + size], mask[at + size + 1]);
      }
    }
    [mask, size] = [small, half];
  }
  return [mask, size];
}

/** The texels masked, from the overlay's coverage (paint3d.js readOverlay) -> {mask: a byte per texel, 255 masked; count}. */
export function maskOf(cover) {
  const mask = new Uint8Array(cover.length);
  let count = 0;
  for (let t = 0; t < cover.length; t++) {
    if (cover[t] < MASKED) continue;
    mask[t] = 255;
    count++;
  }
  return { mask, count };
}

/** The largest centred square of a `width` x `height` viewport: its side as a share of the viewport's height. */
export const squareShare = (width, height) => Math.min(width, height) / (height || 1);

/** Where `glb` is among the prop's steps, and the ones before and after it -> {index, before, after} (null: none). */
export function stepsAround(steps, glb) {
  const list = Array.isArray(steps) ? steps : [];
  const index = list.indexOf(glb);
  return { index, before: index > 0 ? list[index - 1] : null, after: index >= 0 && index < list.length - 1 ? list[index + 1] : null };
}

/**
 * A prop's models were made again under other names (a repaint's fade, stages/omnitexture.js: `renamed`, step as
 * it was -> step as it is): what the page keeps per model - the repaints' places in Ctrl+Z's order, the masks - follows.
 */
export function renameModels(project, propId, renamed) {
  const prop = `${project}/${propId}`;
  for (const [was, now] of Object.entries(renamed || {})) {
    for (const map of [stamps, kept]) {
      if (!map.has(`${prop}/${was}`)) continue;
      map.set(`${prop}/${now}`, map.get(`${prop}/${was}`));
      map.delete(`${prop}/${was}`);
    }
    if (lastShown.get(prop) === was) lastShown.set(prop, now);
  }
}

/** The page took a prop's result off as a whole (stages/omnitexture.js): the newest change, Ctrl+Z's first. */
export function tookOff(project, propId) {
  stamps.set(`${project}/${propId}/${TAKEN_OFF}`, undoStamp());
}

/**
 * Saves the hand paint on the step `glb` of the prop's Omni-Texture: the texels painted alone (readAll's patch, alpha
 * 255 where painted, 0 elsewhere) -> the prop. Nothing is sent when no texel differs from the files (a stroke taken
 * back before it was saved).
 */
export function saveHandPaint({ project, propId, glb }, image) {
  if (!image.patch) return null;
  const query = `glb=${encodeURIComponent(glb)}&width=${image.width}&height=${image.height}`;
  return putBytes(`${propApi(project, propId)}/omnitexture/paint?${query}`, image.patch);
}

/** A mask (a byte per texel) as a PNG's bytes. */
async function maskPng(mask, size) {
  const canvas = document.createElement('canvas');
  canvas.width = canvas.height = size;
  const context = canvas.getContext('2d');
  const image = context.createImageData(size, size);
  for (let t = 0, i = 0; t < mask.length; t++, i += 4) {
    image.data[i] = image.data[i + 1] = image.data[i + 2] = mask[t];
    image.data[i + 3] = 255;
  }
  context.putImageData(image, 0, 0);
  const blob = await new Promise((resolve) => canvas.toBlob(resolve, 'image/png'));
  if (!blob) throw new Error('The mask could not be made into a picture.');
  return new Uint8Array(await blob.arrayBuffer());
}

/**
 * The viewer's camera in the space of the model on screen, as the viewport's largest centred square sees through it:
 * {eye, forward, up, tan}, and `wide` when its lens is bent. Half that square's side at depth z from the eye is
 * wide + tan * z (viewer3d.js LensCamera.lens): a camera's own is the tangent of half its angle, and no `wide`.
 */
export function cameraOf(viewer) {
  const object = viewer.current.children[0];
  object.updateWorldMatrix(true, false);
  viewer.camera.updateMatrixWorld();
  const inverse = object.matrixWorld.clone().invert();
  const v = viewer.camera.position.clone();
  const eye = viewer.camera.getWorldPosition(v).applyMatrix4(inverse).toArray();
  const forward = viewer.camera.getWorldDirection(v).transformDirection(inverse).toArray();
  const up = v.set(0, 1, 0).transformDirection(viewer.camera.matrixWorld).transformDirection(inverse).toArray();
  const canvas = viewer.renderer.domElement;
  const square = squareShare(canvas.clientWidth || canvas.width, canvas.clientHeight || canvas.height);
  const { tan, wide } = viewer.camera.lens();
  const scale = object.getWorldScale(v).x;       // (`wide` is a length: sent in the model's own units)
  return { eye, forward, up, tan: tan * square, ...(wide ? { wide: (wide * square) / scale } : {}) };
}

/**
 * The tools of one Omni-Texture view: {el, cover (nodes for the viewport), bind({viewer, project, propId, glb, steps,
 * step?, select(view), begin?}), unbind(), settle(), flush(), destroy()}. step: the prop's step the model stands for
 * when it is not the model itself (TAKEN_OFF: the 3D model, shown for a result taken off). cover: black outside the square "Render Masked" sends,
 * while the mask marker is up; select: moves the model to a map view on the artist's behalf (the map bar's select,
 * `byArtist`); busy(): the stage works on the prop
 * (its job starting, a fade, a picture being taken off): nothing paints and Ctrl+Z waits. settle(): see below.
 */
export function createMaskBar({ busy: stageBusy = () => false, changed: told = () => {} } = {}) {
  let binding = null;       // the step shown: {viewer, project, propId, glb, steps, step, select}
  let token = 0;
  let working = false;      // the mask is on its way to the hub, or a step is being taken

  const key = (glb) => `${binding.project}/${binding.propId}/${glb}`;
  const stepShown = () => binding.step ?? binding.glb;
  const around = () => (binding ? stepsAround(binding.steps, stepShown()) : { index: -1, before: null, after: null });
  /** The stamp of the change that made the step shown (0: it is the first step, or one from before this visit). */
  const renderStamp = () => (binding && around().before ? stamps.get(key(stepShown())) || 0 : 0);

  const marker = h('button', {
    type: 'button', class: 'pt-tool', 'aria-label': 'Mask marker',
    title: 'Mask marker: paint over what should be made again, then “Render Masked” (Esc puts it down)',
  }, icon('mask'));
  // While the marker is up, the viewport outside the square "Render Masked" sends (squareShare) is covered in
  // black, so the artist frames what is to be painted inside it.
  const cover = h('div', { class: 'mk-cover', hidden: true }, h('div', { class: 'mk-square' }));

  // ---- for the side panel's "Render Masked" (`side`): the artist's own words for the repaint, and "No Facets" ----
  // Qwen-Image hears the words after the hub's own (adapters/omnitexture.py RETOUCH_ASK). Enter renders (Shift+Enter:
  // a new line), Escape gives the keys back to the viewer.
  let words = '';           // what the field holds
  let wordsSent = false;    // ... rendered as they stand: clicked into, the field selects them, to type over
  const wordsField = h('textarea', {
    class: 'input mk-ask-input', rows: 2, maxlength: WORDS_MOST, placeholder: WORDS_HINT, spellcheck: 'true',
    'aria-label': 'Anything to add about the masked part (optional)',
  });
  wordsField.addEventListener('input', () => {
    words = wordsField.value;
    wordsSent = false;
  });
  wordsField.addEventListener('focus', () => { if (wordsSent) wordsField.select(); });
  wordsField.addEventListener('keydown', (e) => {
    e.stopPropagation();
    if (e.key === 'Enter' && !e.shiftKey && !e.isComposing) {
      e.preventDefault();
      renderMasked();
    } else if (e.key === 'Escape') {
      wordsField.blur();
    }
  });
  const facets = h('button', {
    type: 'button', class: 'btn ot-facets', title: FACETS, 'aria-pressed': String(smoothing.on),
    onclick: () => {
      smoothing.on = !smoothing.on;
      facets.blur();
      sync();
    },
  }, 'No Facets');
  const side = {
    words: h('div', { class: 'ot-mask-words', hidden: true },
      h('span', { class: 'mk-ask-label' }, 'Explain: (optional)'), wordsField),
    facets,
  };
  // Under the marker: "Inverse perspective" (the module's `lens`), and to its left while it is on, how far.
  let seen = null;          // the viewer this view bent the lens of: set straight again when the view goes
  const aim = () => (binding?.viewer || seen)?.setPerspective(perspectiveOf(lens));
  const bend = h('button', {
    type: 'button', class: 'pt-tool mk-bend', 'aria-label': 'Inverse perspective',
    onclick: () => {
      lens.on = !lens.on;
      aim();
      sync();
    },
  }, icon('lens'));
  const amount = h('input', {
    type: 'range', class: 'range', min: 0, max: 100, value: Math.round(lens.amount * 100), title: BEND.amount,
    'aria-label': 'How far the view is bent',
  });
  amount.addEventListener('input', () => {
    lens.amount = amount.value / 100;
    amount.style.setProperty('--fill', `${amount.value}%`);
    aim();
  });
  amount.addEventListener('pointerup', () => amount.blur());    // (the keys belong to the viewer again)
  const amountGlass = h('span', { class: 'mk-lens', hidden: true }, amount);
  const bar = createPaintBar({
    save: saveHandPaint,
    patches: true,
    overlay: {
      button: marker, colour: MASK_COLOUR, hint: HINT, lost: LOST,
      wipe: 'Discard the mask (Ctrl+Z brings it back)',
      up: () => { cover.hidden = false; sync(); },
      down: () => { cover.hidden = true; sync(); },
    },
    foot: h('span', { class: 'pt-own' }, amountGlass, bend),
    busy: () => working || stageBusy(),
    undo: walk,
    changed: (layer) => {
      const s = bar.session();
      if (layer === 'overlay' && s && around().after) diverged.add(s);
      sync();
    },
  });

  function sync() {
    const busy = working || stageBusy();
    marker.disabled = busy;
    facets.setAttribute('aria-pressed', String(smoothing.on));
    bend.disabled = amount.disabled = busy;
    bend.title = lens.on ? BEND.on : BEND.off;
    bend.setAttribute('aria-pressed', String(lens.on));
    amountGlass.hidden = !lens.on;
    amount.value = Math.round(lens.amount * 100);
    amount.style.setProperty('--fill', `${amount.value}%`);
    told();
  }
  /** The artist is masking: the marker is up, or something on the model is masked. */
  const masking = () => !cover.hidden || !!bar.session()?.painted('overlay');

  // ---- "Render Masked" ------------------------------------------------------------------------------------------
  async function renderMasked() {
    const s = bar.session();
    if (working || stageBusy() || !s || !binding || bar.painting()) return;
    const { viewer, project, propId, glb } = binding;
    const mine = token;
    working = true;
    sync();
    try {
      await bar.flush();         // the hand paint into the files first: the hub takes none while the job is under way
      const { data, width } = await s.readOverlay();
      const { mask, count } = maskOf(data);
      if (!count) {
        toast('Nothing is masked yet: paint over what should be made again first.', 'info');
        return;
      }
      const camera = cameraOf(viewer);
      const said = words.trim();
      const png = await maskPng(...compactMask(mask, width));
      if (mine !== token) return;
      const sent = await putBytes(`${propApi(project, propId)}/omnitexture/mask?glb=${encodeURIComponent(glb)}`, png);
      bar.pick(null);
      diverged.delete(s);          // what follows this mask from now on is the repaint made of it
      keepMask();
      await startJob('omnitexture', [propId], {
        params: {
          retouch: { mask: sent.mask, ...camera, ...(said ? { words: said } : {}), ...(smoothing.on ? { smooth: true } : {}) },
        },
      });
      wordsSent = true;
    } catch (e) {
      kept.delete(`${project}/${propId}/${glb}`);
      console.warn(e);
      toastError(e);
    } finally {
      working = false;
      sync();
    }
  }

  // ---- Ctrl+Z / Ctrl+Y: after the strokes, the prop's steps ------------------------------------------------------
  /** The mask on the model shown, kept for when the page shows that model again (a step retraced, a model made again). */
  function keepMask() {
    if (!binding) return;
    const mark = key(binding.glb);
    kept.delete(mark);
    const s = bar.session();
    const mask = s?.keep('overlay');
    if (!mask || !(mask.steps.length || mask.undone.length || mask.strokes.overlay)) return;
    kept.set(mark, { ...mask, diverged: diverged.has(s) });
    for (const oldest of kept.keys()) {
      if (kept.size <= KEPT) break;
      kept.delete(oldest);
    }
  }

  /** The prop shows another of its steps (`forward`: a repaint again, the newest change once more). */
  async function step(to, forward = false) {
    const { project, propId } = binding;
    working = true;
    sync();
    keepMask();
    try {
      if (forward) stamps.set(`${project}/${propId}/${to}`, undoStamp());
      const prop = await api('POST', `${propApi(project, propId)}/omnitexture/step`, { glb: to });
      if (projectId() === project) replaceProp(prop);
    } catch (e) {
      toastError(e);
    } finally {
      working = false;
      sync();
    }
  }

  /** Ctrl+Z / Ctrl+Y once no stroke on the model is the change to take back or bring back (paintbar.js asks). */
  function walk(which) {
    if (!binding) return false;
    const { before, after } = around();
    if (which === 'undo') {
      const repaint = renderStamp();
      if (!repaint || !isNewest(repaint)) return false;
      step(before);
      return true;
    }
    const s = bar.session();
    if (after == null || (s && diverged.has(s)) || after === binding.pair?.larger) return false;
    step(after, true);
    return true;
  }
  const dropUndo = undoList(renderStamp);

  // ---- binding to a model -----------------------------------------------------------------------------------
  async function bind(next) {
    if (binding && next && binding.glb === next.glb && binding.propId === next.propId && binding.viewer === next.viewer) {
      binding = { ...binding, ...next };
      sync();
      return;
    }
    unbind();
    if (!next?.viewer) return;
    const mine = token;
    await bar.bind(next);
    if (mine !== token) return;
    binding = { ...next };
    seen = binding.viewer;
    aim();
    // A step seen for the first time after the one before it (a repaint, a picture taken off): the newest change
    // on the page, so Ctrl+Z takes it back first. Not a result's Detail (omnitexture.js `pair`): the panel's switch
    // shows it or the result as painted.
    const shown = key(stepShown());
    const prop = `${binding.project}/${binding.propId}`;
    const { before } = around();
    if (before && lastShown.get(prop) === before && binding.pair?.larger !== stepShown() && !stamps.has(shown)) {
      stamps.set(shown, undoStamp());
    }
    lastShown.set(prop, stepShown());
    // A mask kept of this model goes onto it again, strokes and all, when the viewer loaded the model anew (while
    // the viewer held it, the mask is still on: put() then refuses).
    const mark = key(binding.glb);
    const mask = kept.get(mark);
    kept.delete(mark);
    const s = mask && bar.session(true);
    if (s?.put(mask) && mask.diverged) diverged.add(s);
    sync();
  }

  function unbind() {
    token++;
    bar.unbind();
    binding = null;
    sync();
  }

  return {
    el: bar.el,
    cover,
    bind,
    unbind,
    // For the side panel's button, which is "Render Masked" while the artist is masking (`changed` tells when any
    // of this may have changed), and what it shows then: `side.words` above it, `side.facets` left of it.
    masking,
    side,
    working: () => working,
    render: renderMasked,
    /**
     * The page is about to have the hub make the prop's steps again (a fade, a picture taken off, a job): the hand
     * paint goes into the files first - the hub takes none while that is under way - and the mask on the model is
     * kept for when it comes back -> once the paint is in the files.
     */
    async settle() {
      await bar.flush();
      keepMask();
    },
    flush: () => bar.flush(),
    destroy() {
      if (!cover.hidden) bar.pick(null);       // the marker is this view's: no other arrives with its view locked
      seen?.setPerspective(1);                 // ... nor with its lens bent
      unbind();
      dropUndo();
      bar.destroy();
    },
  };
}
