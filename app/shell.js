R"JS(
// Makes Onshape's toolbar the title bar: room for the window buttons, and dragging where it is empty.
(() => {
  if (window !== top) return;
  const windows = navigator.userAgent.includes('Windows');
  const send = m => windows ? chrome.webview.postMessage(m) : webkit.messageHandlers.shell.postMessage(m);
  const BAR = 'nav.navbar.fixed-top', EMPTY = '.navbar-document-and-workspace-names';

  // Tells the app the open Part Studio's solid parts, one per line as name, tab, STL address, with
  // all of them together first.
  window.onsParts = async () => {
    let lines = [];
    try {
      const [, d, kind, w, e] = location.pathname.match(/^\/documents\/(\w+)\/([wvm])\/(\w+)\/e\/(\w+)/);
      const at = `d/${d}/${kind}/${w}/e/${e}`, found = await fetch(`/api/parts/${at}`);
      const parts = (await found.json()).filter(p => p.bodyType === 'solid' && !p.isHidden);
      // Fine enough that round parts print round.
      const line = (name, ids) => name.replace(/\s+/g, ' ') + `\t${location.origin}/api/partstudios/${at}/stl?` + new URLSearchParams({ mode: 'binary', units: 'millimeter', grouping: true, angleTolerance: 0.05, chordTolerance: 0.00002, partIds: ids.join() });
      lines = parts.map(p => line(p.name, [p.partId]));
      if (lines.length > 1) lines.unshift(line('All Parts', parts.map(p => p.partId)));
    } catch {} // Not a Part Studio.
    send('parts ' + lines.join('\n'));
  };

  // Onshape drops the connection when it has been idle, and asks for a click to get it back. Coming
  // back to it is enough here. Until then it stays idle, as Onshape wants.
  let at = '', clicked = -Infinity;
  const back = e => {
    if (!e.isTrusted) return;
    if (e.type === 'mousemove') {
      // The page also reports moves when something changes under a mouse that is lying still.
      const was = at;
      at = e.screenX + ' ' + e.screenY;
      if (!was || was === at) return;
    }
    if (performance.now() - clicked < 15000) return;
    const link = [...document.querySelectorAll('.osx-message-bubble-link')].find(l => /reconnect/i.test(l.textContent));
    if (link) clicked = performance.now(), link.click();
  };
  for (const type of ['mousemove', 'wheel', 'keydown']) addEventListener(type, back, { capture: true, passive: true });

  const css = new CSSStyleSheet();
  // The page stays put when a scroll runs past its end. Lists inside it still scroll.
  css.replaceSync('html, body { overscroll-behavior: none !important; }' + (windows ? `
    ${BAR} { padding-right: 138px !important; app-region: drag; }
    ${BAR} > *, ${BAR} ${EMPTY} > * { app-region: no-drag; }
    ${BAR} ${EMPTY} { app-region: drag; }
    #ons-drag { position: fixed; inset: 0 138px auto 0; height: 28px; z-index: 2147483646; app-region: drag; }
    html:has(${BAR}) #ons-drag { display: none; }
    #ons-buttons { position: fixed; top: 0; right: 0; height: 40px; display: flex; z-index: 2147483647; color: var(--ons-ink, #000); }
    #ons-buttons div { width: 46px; display: grid; place-items: center; font: 10px "Segoe Fluent Icons", "Segoe MDL2 Assets"; user-select: none; }
    #ons-buttons div:hover { background: rgb(128 128 128 / .22); }
    #ons-buttons div:last-child:hover { background: #c42b1c; color: #fff; }`
  : `html:not(.ons-full) ${BAR} { padding-left: 76px !important; }`));
  document.adoptedStyleSheets = [...document.adoptedStyleSheets, css];

  if (!windows) {
    addEventListener('mousedown', e => {
      if (e.button || !(e.target instanceof Element)) return;
      const bar = document.querySelector(BAR);
      const empty = bar ? e.target === bar || e.target.matches(EMPTY)
        : e.clientY < 28 && !e.target.closest('a, button, input, select, textarea, [role=button]');
      if (empty) send(e.detail === 2 ? 'zoom' : 'drag');
    }, true);
    return;
  }

  const build = () => {
    const drag = document.createElement('div');
    drag.id = 'ons-drag';
    const buttons = document.createElement('div');
    buttons.id = 'ons-buttons';
    for (const [name, glyph] of [['minimize', '\uE921'], ['maximize', '\uE922'], ['close', '\uE8BB']]) {
      const b = document.createElement('div');
      b.textContent = glyph;
      b.style.setProperty('app-region', name);
      b.onclick = () => send(name);
      buttons.append(b);
    }
    window.onsMaximized = on => { buttons.children[1].textContent = on ? '\uE923' : '\uE922'; };
    document.documentElement.append(drag, buttons);
    send('ready');
    // The window's top edge and the buttons follow the color of whatever is at the top of the page.
    let last = '';
    const color = () => {
      for (const e of document.elementsFromPoint(innerWidth / 2, 2)) {
        if (e === drag || buttons.contains(e)) continue;
        const [r, g, b, a = 1] = (getComputedStyle(e).backgroundColor.match(/[\d.]+/g) || [0, 0, 0, 0]).map(Number);
        if (a < 1) continue;
        const now = `color ${r} ${g} ${b}`;
        if (now !== last) send(last = now);
        document.documentElement.style.setProperty('--ons-ink', r * .3 + g * .59 + b * .11 > 128 ? '#000' : '#fff');
        return;
      }
    };
    color();
    setInterval(color, 1000);
  };
  document.readyState === 'loading' ? addEventListener('DOMContentLoaded', build) : build();
})();
)JS"
