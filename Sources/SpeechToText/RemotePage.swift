/// The phone remote, served by `RemoteServer` at `/`. Self-contained so it works with no internet.
enum RemotePage {
    static let html = #"""
<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover, user-scalable=no">
<meta name="apple-mobile-web-app-capable" content="yes">
<meta name="mobile-web-app-capable" content="yes">
<meta name="apple-mobile-web-app-status-bar-style" content="black-translucent">
<meta name="apple-mobile-web-app-title" content="STT Remote">
<meta name="theme-color" content="#111214">
<title>STT Remote</title>
<style>
  :root {
    --bg: #111214; --panel: #1c1d21; --text: #f2f2f4; --muted: #8e8e96;
    --green: #2fbf5b; --red: #e5484d; --gray: #3a3b41; --yellow: #f5c542;
  }
  * { box-sizing: border-box; -webkit-tap-highlight-color: transparent; }
  html, body { margin: 0; height: 100%; background: var(--bg); color: var(--text);
    font: 17px -apple-system, BlinkMacSystemFont, "Helvetica Neue", sans-serif; }
  body { display: flex; flex-direction: column; gap: 16px;
    padding: max(16px, env(safe-area-inset-top)) 16px max(16px, env(safe-area-inset-bottom)); }
  header { display: flex; align-items: center; justify-content: space-between; }
  h1 { font-size: 20px; margin: 0; font-weight: 600; }
  .pill { display: inline-flex; align-items: center; gap: 8px; padding: 6px 12px; border-radius: 999px;
    background: var(--panel); font-size: 15px; color: var(--muted); }
  .dot { width: 10px; height: 10px; border-radius: 50%; background: var(--muted); }
  .pill.listening { color: var(--text); }
  .pill.listening .dot { background: var(--red); animation: pulse 1.2s ease-in-out infinite; }
  .pill.busy .dot { background: var(--yellow); }
  .pill.error .dot { background: var(--yellow); }
  @keyframes pulse { 50% { opacity: .3; } }
  .meter { height: 8px; border-radius: 4px; background: var(--panel); overflow: hidden; }
  .meter > div { height: 100%; width: 0; background: var(--green); transition: width .15s; }
  .controls { display: grid; grid-template-columns: 1fr 1fr; gap: 12px; }
  button { appearance: none; border: 0; border-radius: 16px; color: #fff; font: inherit; font-weight: 600;
    font-size: 22px; padding: 28px 12px; cursor: pointer; transition: opacity .15s, transform .05s; }
  button:active { transform: scale(.97); }
  button:disabled { opacity: .3; }
  #start { background: var(--green); }
  #stop { background: var(--red); }
  #newline, #clear { background: var(--gray); padding: 20px 12px; font-size: 19px; }
  #clear.armed { background: var(--yellow); color: #111; }
  .message { color: var(--yellow); font-size: 15px; min-height: 1.2em; }
  .transcript { flex: 1; min-height: 80px; background: var(--panel); border-radius: 12px; padding: 12px 14px;
    color: var(--muted); font-size: 15px; line-height: 1.4; overflow: hidden; display: flex;
    flex-direction: column; justify-content: flex-end; white-space: pre-wrap; }
  .transcript .label { font-size: 12px; text-transform: uppercase; letter-spacing: .06em; margin-bottom: 6px; }
  #text { color: var(--text); }
  #pinOverlay { position: fixed; inset: 0; background: var(--bg); display: none; flex-direction: column;
    align-items: center; justify-content: center; gap: 16px; padding: 24px; }
  #pinOverlay.shown { display: flex; }
  #pinInput { width: 200px; font: inherit; font-size: 32px; text-align: center; letter-spacing: .3em;
    padding: 12px; border-radius: 12px; border: 1px solid var(--gray); background: var(--panel); color: var(--text); }
  #pinOverlay button { background: var(--green); padding: 16px 48px; font-size: 19px; }
  #pinError { color: var(--yellow); min-height: 1.2em; font-size: 15px; text-align: center; }
  .hint { color: var(--muted); font-size: 14px; text-align: center; max-width: 280px; }
</style>
</head>
<body>
  <header>
    <h1>Speech to Text</h1>
    <span id="status" class="pill"><span class="dot"></span><span id="statusText">Connecting…</span></span>
  </header>
  <div class="meter"><div id="level"></div></div>
  <div class="controls">
    <button id="start" disabled>Start</button>
    <button id="stop" disabled>Stop</button>
    <button id="newline" disabled>New Line</button>
    <button id="clear" disabled>Clear Screen</button>
  </div>
  <div id="message" class="message"></div>
  <div class="transcript"><div class="label">On screen</div><div id="text"></div></div>

  <form id="pinOverlay">
    <h1>Enter PIN</h1>
    <input id="pinInput" type="password" inputmode="numeric" pattern="[0-9]*" autocomplete="off" maxlength="8">
    <div id="pinError"></div>
    <button type="submit">Connect</button>
    <div class="hint">The PIN is in the app's settings under Remote Control.</div>
  </form>

<script>
  const $ = (id) => document.getElementById(id);
  let pin = '';
  try { pin = localStorage.getItem('pin') || ''; } catch (e) {}

  // A QR code from the app puts the PIN in the #fragment; save it and tidy the address bar.
  const fromHash = new URLSearchParams(location.hash.slice(1)).get('pin');
  if (fromHash) {
    pin = fromHash;
    try { localStorage.setItem('pin', pin); } catch (e) {}
    history.replaceState(null, '', location.pathname);
  }

  function askForPin(error) {
    $('pinError').textContent = error || '';
    $('pinOverlay').classList.add('shown');
    $('pinInput').value = '';
    $('pinInput').focus();
  }

  $('pinOverlay').addEventListener('submit', (e) => {
    e.preventDefault();
    pin = $('pinInput').value.trim();
    try { localStorage.setItem('pin', pin); } catch (err) {}
    $('pinOverlay').classList.remove('shown');
    poll();
  });

  async function api(path, method) {
    let response;
    try {
      response = await fetch('/api/' + path, { method: method || 'GET', headers: { 'X-PIN': pin }, cache: 'no-store' });
    } catch (e) {
      showOffline();
      return null;
    }
    if (response.status === 401) { askForPin(pin ? 'Wrong PIN' : ''); return null; }
    if (response.status === 429) { askForPin('Too many wrong tries. Wait a minute and try again.'); return null; }
    if (!response.ok) { $('message').textContent = 'Error ' + response.status; return null; }
    const status = await response.json();
    render(status);
    return status;
  }

  function showOffline() {
    $('status').className = 'pill error';
    $('statusText').textContent = 'Can’t reach the Mac';
    $('message').textContent = 'Check that the phone and Mac are on the same network and the app is open.';
    ['start', 'stop', 'newline', 'clear'].forEach((id) => $(id).disabled = true);
    $('level').style.width = '0';
  }

  const labels = { idle: 'Not listening', preparing: 'Starting…', listening: 'Listening', stopping: 'Stopping…', failed: 'Error' };

  function render(s) {
    $('status').className = 'pill ' + (s.listening ? 'listening' : (s.state === 'failed' ? 'error' : (s.running ? 'busy' : '')));
    $('statusText').textContent = labels[s.state] || s.state;
    $('message').textContent = s.message || '';
    $('start').disabled = s.running;
    $('stop').disabled = !s.running || s.state === 'stopping';
    $('newline').disabled = false;
    $('clear').disabled = false;
    $('level').style.width = Math.round(s.level * 100) + '%';
    $('text').textContent = s.text || '';
  }

  $('start').onclick = () => api('start', 'POST');
  $('stop').onclick = () => api('stop', 'POST');
  $('newline').onclick = () => api('newline', 'POST');

  // Clearing can't be undone, so it takes two taps.
  let clearTimer = null;
  $('clear').onclick = () => {
    const button = $('clear');
    if (button.classList.contains('armed')) {
      clearTimeout(clearTimer);
      button.classList.remove('armed');
      button.textContent = 'Clear Screen';
      api('clear', 'POST');
    } else {
      button.classList.add('armed');
      button.textContent = 'Tap again to clear';
      clearTimer = setTimeout(() => { button.classList.remove('armed'); button.textContent = 'Clear Screen'; }, 3000);
    }
  };

  let pollTimer = null;
  async function poll() {
    clearTimeout(pollTimer);
    if (document.hidden || $('pinOverlay').classList.contains('shown')) return;
    if (!pin) { askForPin(); return; }
    await api('status');
    pollTimer = setTimeout(poll, 1000);
  }
  document.addEventListener('visibilitychange', poll);
  poll();
</script>
</body>
</html>
"""#
}
