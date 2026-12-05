// Runs in the page's MAIN world at document_start (all frames).
// Controls volume for:
//   1) Web Audio (AudioContext) — used by Google Meet and other WebRTC apps
//   2) Every HTMLMediaElement, including ones never attached to the DOM (new Audio())
(() => {
  if (window.__appVolumeInstalled) return;
  window.__appVolumeInstalled = true;

  let appVol = 1.0;
  const gains = new Set();           // master GainNode per AudioContext
  const media = new Set();           // WeakRefs to media elements
  const pageVol = new WeakMap();     // volume the page itself asked for

  // ---------- Web Audio ----------
  const BaseCtx = window.BaseAudioContext || window.AudioContext || window.webkitAudioContext;
  const masterFor = new WeakMap();

  function getMaster(ctx) {
    let g = masterFor.get(ctx);
    if (!g) {
      g = origCreateGain.call(ctx);
      g.gain.value = appVol;
      origConnect.call(g, ctx.destination);
      masterFor.set(ctx, g);
      gains.add(new WeakRef(g));
    }
    return g;
  }

  const origConnect = AudioNode.prototype.connect;
  const origDisconnect = AudioNode.prototype.disconnect;
  const origCreateGain = BaseCtx && BaseCtx.prototype.createGain;

  if (origCreateGain && window.AudioDestinationNode) {
    AudioNode.prototype.connect = function (dest, ...rest) {
      if (dest instanceof AudioDestinationNode && dest.context && !(dest.context instanceof OfflineAudioContext)) {
        return origConnect.call(this, getMaster(dest.context), ...rest);
      }
      return origConnect.call(this, dest, ...rest);
    };
    AudioNode.prototype.disconnect = function (dest, ...rest) {
      if (dest instanceof AudioDestinationNode && dest.context) {
        const g = masterFor.get(dest.context);
        if (g) return origDisconnect.call(this, g, ...rest);
      }
      return origDisconnect.call(this, dest, ...rest);
    };
  }

  // ---------- Media elements ----------
  const volDesc = Object.getOwnPropertyDescriptor(HTMLMediaElement.prototype, "volume");

  function track(el) {
    if (el.__appVolTracked) return;
    el.__appVolTracked = true;
    media.add(new WeakRef(el));
  }
  function applyEl(el) {
    const p = pageVol.has(el) ? pageVol.get(el) : volDesc.get.call(el);
    if (!pageVol.has(el)) pageVol.set(el, p);
    try { volDesc.set.call(el, Math.max(0, Math.min(1, p * appVol))); } catch (_) {}
  }

  Object.defineProperty(HTMLMediaElement.prototype, "volume", {
    configurable: true,
    enumerable: volDesc.enumerable,
    get() {
      return pageVol.has(this) ? pageVol.get(this) : volDesc.get.call(this);
    },
    set(v) {
      pageVol.set(this, v);
      track(this);
      volDesc.set.call(this, Math.max(0, Math.min(1, v * appVol)));
    },
  });

  const origPlay = HTMLMediaElement.prototype.play;
  HTMLMediaElement.prototype.play = function (...args) {
    track(this);
    applyEl(this);
    return origPlay.apply(this, args);
  };

  // Catch autoplaying elements (no explicit play() call), incl. inside shadow DOM
  document.addEventListener("play", (e) => {
    const el = e.target;
    if (el instanceof HTMLMediaElement) { track(el); applyEl(el); }
  }, true);

  // ---------- Public setter (called by the extension) ----------
  window.__appVolumeSet = (vol) => {
    appVol = Math.max(0, Math.min(1, Number(vol) || 0));
    for (const ref of gains) {
      const g = ref.deref();
      if (!g) { gains.delete(ref); continue; }
      try { g.gain.setTargetAtTime(appVol, g.context.currentTime, 0.02); }
      catch (_) { g.gain.value = appVol; }
    }
    document.querySelectorAll("video, audio").forEach(track);
    for (const ref of media) {
      const el = ref.deref();
      if (!el) { media.delete(ref); continue; }
      applyEl(el);
    }
  };
})();
