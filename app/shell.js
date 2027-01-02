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
    html { --ons-room: 138px; }
    html.ons-update { --ons-room: 222px; }
    ${BAR} { padding-right: var(--ons-room) !important; app-region: drag; }
    ${BAR} > *, ${BAR} ${EMPTY} > * { app-region: no-drag; }
    ${BAR} ${EMPTY} { app-region: drag; }
    #ons-drag { position: fixed; inset: 0 var(--ons-room) auto 0; height: 28px; z-index: 2147483646; app-region: drag; }
    html:has(${BAR}) #ons-drag { display: none; }
    #ons-buttons { position: fixed; top: 0; right: 0; height: 40px; display: flex; z-index: 2147483647; color: var(--ons-ink, #000); }
    #ons-buttons div { width: 46px; display: grid; place-items: center; font: 10px "Segoe Fluent Icons", "Segoe MDL2 Assets"; user-select: none; }
    #ons-buttons div:hover { background: rgb(128 128 128 / .22); }
    #ons-buttons div:last-child:hover { background: #c42b1c; color: #fff; }
    #ons-buttons button { width: 76px; height: 26px; margin: 7px 4px; border: 0; border-radius: 4px; background: #1b5cbe; color: #fff; font: 600 12px "Segoe UI"; app-region: no-drag; }
    #ons-buttons button:hover { background: #174ea2; }
    html:not(.ons-update) #ons-buttons button { display: none; }`
  : `html:not(.ons-full) ${BAR} { padding-left: 76px !important; }`));
  document.adoptedStyleSheets = [...document.adoptedStyleSheets, css];

  // Right-clicking anything that has a page of its own offers to open it in a window.
  const OPEN = 'Open in new window', ITEM = '.context-menu-item-span, .dropdown-item, [role=menuitem]';
  const pageOf = e => {
    const tab = e.closest('tab-list-item[data-id]')?.dataset.id;
    // Folders are in the tab bar too, but have no page.
    if (tab) return !/^[0-9a-f]{24}$/.test(tab) || !/\/e\/\w+/.test(location.pathname) ? '' : location.origin + location.pathname.replace(/\/e\/\w+/, '/e/' + tab);
    const link = e.closest('a[href]') || e.closest('tr, li, [role=row]')?.querySelector('a[href*="/documents/"]');
    return link && link.origin === location.origin && link.pathname.startsWith('/documents') ? link.href : '';
  };
  addEventListener('contextmenu', e => {
    const url = e.target instanceof Element ? pageOf(e.target) : '';
    // A menu that Onshape uses again still has the last one, for another page.
    document.querySelectorAll('.ons-open').forEach(i => i.remove());
    const offer = () => {
      const items = [...document.querySelectorAll(ITEM)].filter(i => i.offsetParent);
      // Onshape's own, which works the same.
      const own = items.filter(i => i.textContent.trim() === OPEN || /^open in new (browser )?tab$/i.test(i.textContent.trim()));
      for (const i of own) {
        const text = [...i.childNodes].find(n => n.nodeType === 3 && n.data.trim()) || i;
        if (i.textContent.trim() !== OPEN) text.textContent = OPEN;
      }
      const menu = [...document.querySelectorAll('.context-menu-root')].find(m => m.offsetParent || m.getClientRects().length);
      if (own.length || !url || !menu) return;
      const item = document.createElement('li'), name = document.createElement('span');
      item.className = 'context-menu-item ons-open';
      name.className = 'context-menu-item-span';
      name.textContent = OPEN;
      item.append(name);
      item.addEventListener('mouseenter', () => item.classList.add('context-menu-hover'));
      item.addEventListener('mouseleave', () => item.classList.remove('context-menu-hover'));
      item.addEventListener('mouseup', e => {
        e.stopPropagation();
        document.querySelector('#context-menu-layer')?.dispatchEvent(new MouseEvent('mousedown', { bubbles: true }));
        open(url, '_blank');
      });
      menu.prepend(item);
    };
    for (const wait of [0, 60, 250]) setTimeout(offer, wait);
  }, true);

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
    // Only there while a newer version is.
    const update = document.createElement('button');
    update.onclick = () => { update.disabled = true; update.textContent = 'Updating…'; send('update'); };
    window.onsUpdate = on => {
      document.documentElement.classList.toggle('ons-update', on);
      update.disabled = false;
      update.textContent = 'Update';
    };
    buttons.append(update);
    for (const [name, glyph] of [['minimize', '\uE921'], ['maximize', '\uE922'], ['close', '\uE8BB']]) {
      const b = document.createElement('div');
      b.textContent = glyph;
      b.style.setProperty('app-region', name);
      b.onclick = () => send(name);
      buttons.append(b);
    }
    window.onsMaximized = on => { buttons.children[2].textContent = on ? '\uE923' : '\uE922'; };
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
    // The account menu is made again when Onshape changes pages.
    const about = () => {
      const last = document.querySelector('.dropdown-menu [data-automation=sign-out-button]')?.closest('li');
      if (!last || last.parentElement.querySelector('.ons-about')) return;
      const item = document.createElement('li'), link = document.createElement('a');
      link.className = 'dropdown-item ons-about';
      link.textContent = 'About Onshape Desktop';
      link.onclick = () => send('about');
      item.append(link);
      last.before(item);
    };
    const keep = () => { color(); about(); };
    keep();
    setInterval(keep, 1000);
  };
  document.readyState === 'loading' ? addEventListener('DOMContentLoaded', build) : build();
})();
)JS"
