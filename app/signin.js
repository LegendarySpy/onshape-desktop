R"JS(
// Signs back in through Onshape's own form when a session ends. The app holds the password and only
// hands it over on Onshape's sign-in page. `ons` is all the app calls.
(() => {
  if (window !== top) return;
  const send = m => window.chrome?.webview ? chrome.webview.postMessage(m) : webkit.messageHandlers.signin.postMessage(m);
  const shown = s => [...document.querySelectorAll(s)].find(e => e.offsetParent && !e.disabled);
  const EMAIL = 'input[name=username]', PASSWORD = 'input[type=password]', NEXT = '.continue-button', SUBMIT = '.os-signin-button';
  // People with several accounts are asked which one, by address. This one's is the page's own.
  const account = () => [...document.querySelectorAll('.ent-url')].find(e => e.offsetParent && e.textContent.trim() === location.host);
  const signingIn = () => /^(\/c)?\/signin\b/.test(location.pathname);
  let email = '', asked = false, inside = false;

  const fill = (input, value) => {
    Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value').set.call(input, value);
    input.dispatchEvent(new Event('input', { bubbles: true }));
    input.dispatchEvent(new Event('change', { bubbles: true }));
  };
  const find = async look => {
    for (let i = 0; i < 75; i++) {
      const e = signingIn() && look();
      if (e) return e;
      await new Promise(r => setTimeout(r, 200));
    }
    throw new Error('not shown');
  };
  globalThis.onsSignIn = async (name, password) => {
    try {
      if (!shown(PASSWORD) && !account()) {
        fill(await find(() => shown(EMAIL)), name);
        (await find(() => shown(NEXT))).click();
      }
      if (!(await find(() => shown(PASSWORD) || account())).matches(PASSWORD)) account().click();
      fill(await find(() => shown(PASSWORD)), password);
      (await find(() => shown(SUBMIT))).click();
    } catch {} // The form changed or wants something else, so it is left to the user.
  };

  // What the user signs in with, offered for saving once it has worked.
  const note = () => {
    if (!signingIn()) return;
    email = shown(EMAIL)?.value || new URLSearchParams(location.search).get('email') || email;
    const password = shown(PASSWORD)?.value;
    if (email && password) send('typed ' + JSON.stringify([email, password]));
  };
  addEventListener('keydown', e => { if (e.isTrusted && e.key === 'Enter') note(); }, true);
  addEventListener('click', e => {
    if (!e.isTrusted || !(e.target instanceof Element)) return;
    if (e.target.closest('[data-automation=sign-out-button], [ng-click*="logout()"]')) send('signed-out');
    else if (e.target.closest('button')) note();
  }, true);

  // Onshape changes pages without loading them, so this looks instead of waiting for a load.
  setInterval(() => {
    if (signingIn()) {
      if (!asked && (shown(EMAIL) || shown(PASSWORD) || account())) asked = true, send('sign-in');
    } else asked = false;
    const now = location.pathname.startsWith('/documents');
    if (now && !inside) send('signed-in');
    inside = now;
  }, 500);
})();
)JS"
