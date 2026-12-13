// Chrome keeps this state in the Meet document. Navigation discards ownership.
((action, session, expires) => {
  if (location.origin !== 'https://meet.google.com' ||
      !/^\/[a-z]{3}-[a-z]{4}-[a-z]{3}\/?$/.test(location.pathname)) return 'outside';

  const labels = button => ['aria-label', 'data-tooltip', 'title']
    .map(key => (button.getAttribute(key) || '').trim());
  const matches = (button, pattern) => labels(button).some(label => pattern.test(label));
  const off = /^(turn (?:off (?:your |the )?microphone|(?:your |the )?microphone off)|mute(?: (?:your |the )?microphone)?)(?:\s*\(|$)/i;
  const on = /^(turn (?:on (?:your |the )?microphone|(?:your |the )?microphone on)|unmute(?: (?:your |the )?microphone)?)(?:\s*\(|$)/i;
  const buttons = Array.from(document.querySelectorAll('button, [role="button"]'))
    .filter(button => button.getClientRects().length > 0);
  if (!buttons.some(button => matches(button, /^(leave (the )?(call|meeting)|end call)\b/i))) {
    return 'outside';
  }

  const controls = buttons.filter(button => matches(button, off) || matches(button, on));
  if (controls.length !== 1) return 'unknown';
  const mic = controls[0];
  const muted = matches(mic, on);
  const attribute = mic.getAttribute('data-is-muted');
  if (muted === matches(mic, off) || (attribute !== null && attribute !== undefined &&
      attribute !== String(muted)) || mic.matches(':disabled, [aria-disabled="true"]')) return 'unknown';
  const observed = muted ? 'muted' : 'live';
  if (action === 'check') return observed;
  if (Date.now() > expires) return 'expired';

  const key = Symbol.for('local.automicmute.session');
  if (window[key] && window[key].path !== location.pathname) window[key].cleanup();
  const state = window[key];
  if (action === 'restore') {
    if (state?.session !== session) return observed;
    if (!state.owned) { state.cleanup(); return observed; }
    if (!muted) {
      // Meet may acknowledge the initial mute after the key is released.
      if (!state.confirmed && Date.now() - state.muteAt < 1200) return 'pending';
      state.cleanup();
      return 'live';
    }
    state.confirmed = true;
    if (Date.now() - (state.restoreAt ?? 0) >= 900) {
      state.restoreAt = Date.now();
      mic.click();
    }
    return 'pending';
  }
  if (action !== 'mute') return observed;
  if (state?.session === session) {
    if (!muted && state.confirmed) state.owned = false;
    if (muted) state.confirmed = true;
    if (!muted && state.owned && !state.confirmed && Date.now() - state.muteAt >= 900) {
      state.muteAt = Date.now();
      mic.click();
      return 'requested';
    }
    return observed;
  }

  // Consecutive sessions can overlap while Chrome is responding.
  const carryOwnership = muted && state?.owned === true;
  state?.cleanup();
  const current = { session, path: location.pathname, owned: !muted || carryOwnership, confirmed: muted, muteAt: Date.now() };
  window[key] = current;
  const cancel = event => {
    if (!event.isTrusted) return;
    if (event.type === 'keydown') {
      if (!(event.metaKey || event.ctrlKey) || event.key.toLowerCase() !== 'd') return;
    } else {
      const control = event.target.closest?.('button, [role="button"]');
      if (!control || (!matches(control, off) && !matches(control, on))) return;
    }
    current.owned = false;
  };
  // Also catch toggles from a headset or Meet itself, between app checks.
  const observer = new MutationObserver(() => {
    if (!mic.isConnected) return;
    if (matches(mic, on)) current.confirmed = true;
    else if (!current.restoreAt && current.confirmed && matches(mic, off)) current.owned = false;
  });
  observer.observe(mic, { attributes: true, attributeFilter: ['aria-label', 'data-tooltip', 'title', 'data-is-muted'] });
  document.addEventListener('click', cancel, true);
  document.addEventListener('keydown', cancel, true);
  current.cleanup = () => {
    observer.disconnect();
    document.removeEventListener('click', cancel, true);
    document.removeEventListener('keydown', cancel, true);
    delete window[key];
  };
  if (muted) return 'muted';
  mic.click();
  return 'requested';
})
