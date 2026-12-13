import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import test from 'node:test';
import vm from 'node:vm';

const script = readFileSync(new URL('../Resources/meet.js', import.meta.url), 'utf8');

function button(label, { hidden, disabled, muted } = {}) {
  return {
    clicks: 0,
    getClientRects: () => hidden ? [] : [{}],
    getAttribute: key => ({ 'aria-label': label, 'data-is-muted': muted }[key]),
    matches: () => Boolean(disabled),
    click() { this.clicks++; },
  };
}

function meeting(controls, { call = true, url = 'https://meet.google.com/abc-defg-hij' } = {}) {
  const buttons = call ? [...controls, button('Leave call')] : controls;
  const listeners = new Map();
  const document = {
    querySelectorAll: () => buttons,
    addEventListener: (event, fn) => listeners.set(event, fn),
    removeEventListener: event => listeners.delete(event),
  };
  const apply = vm.runInNewContext(script, {
    location: new URL(url), window: {}, document,
    MutationObserver: class { observe() {} disconnect() {} },
  });
  return {
    run: (action, token = 'first', expires = Infinity) => apply(action, token, expires),
    manual: () => listeners.get('keydown')?.({ type: 'keydown', key: 'd', metaKey: true, isTrusted: true }),
  };
}

function evaluate(controls, options = {}) {
  return meeting(controls, options).run(options.mute === false ? 'check' : 'mute', 'first', options.expires);
}

for (const [name, label, state, options, expected] of [
  ['live mic', 'Turn off microphone (⌘ + d)', {}, {}, 'requested'],
  ['already muted', 'Turn on microphone (⌘ + d)', {}, {}, 'muted'],
  ['read-only check', 'Mute microphone', {}, { mute: false }, 'live'],
  ['stale request', 'Mute microphone', {}, { expires: 0 }, 'expired'],
  ['lobby', 'Mute microphone', {}, { call: false }, 'outside'],
  ['different origin', 'Mute microphone', {}, { url: 'https://example.org/abc-defg-hij' }, 'outside'],
  ['Meet home', 'Mute microphone', {}, { url: 'https://meet.google.com/' }, 'outside'],
  ['hidden mic', 'Mute microphone', { hidden: true }, {}, 'unknown'],
  ['disabled mic', 'Mute microphone', { disabled: true }, {}, 'unknown'],
  ['inconsistent state', 'Mute microphone', { muted: 'true' }, {}, 'unknown'],
  ['participant menu', 'Mute Alex', {}, {}, 'unknown'],
  ['camera control', 'Turn off camera', {}, {}, 'unknown'],
]) {
  test(name, () => {
    const mic = button(label, state);
    assert.equal(evaluate([mic], options), expected);
    assert.equal(mic.clicks, expected === 'requested' ? 1 : 0);
  });
}

test('ambiguous controls are left alone', () => {
  const controls = [button('Mute microphone'), button('Unmute microphone')];
  assert.equal(evaluate(controls), 'unknown');
  assert.deepEqual(controls.map(b => b.clicks), [0, 0]);
});

function callWithMic(initiallyMuted) {
  let muted = initiallyMuted;
  const mic = button('');
  mic.getAttribute = key => key === 'aria-label' ? (muted ? 'Turn on microphone' : 'Turn off microphone') : null;
  mic.click = () => { mic.clicks++; muted = !muted; };
  return { ...meeting([mic]), mic, muted: () => muted };
}

test('open mic mutes once and restores once', () => {
  const call = callWithMic(false);
  assert.equal(call.run('mute'), 'requested');
  assert.equal(call.run('mute'), 'muted');
  assert.equal(call.run('restore'), 'pending');
  assert.equal(call.run('restore'), 'live');
  assert.equal(call.mic.clicks, 2);
});

test('initially muted mic stays muted', () => {
  const call = callWithMic(true);
  assert.equal(call.run('mute'), 'muted');
  assert.equal(call.run('restore'), 'muted');
  assert.equal(call.mic.clicks, 0);
});

test('manual unmute followed by manual mute is preserved', () => {
  const call = callWithMic(false);
  call.run('mute');
  call.manual();
  call.mic.click();
  assert.equal(call.run('mute'), 'live');
  call.mic.click();
  assert.equal(call.run('restore'), 'muted');
  assert.equal(call.mic.clicks, 3);
});

test('stale stop cannot unmute a later dictation', () => {
  const call = callWithMic(false);
  call.run('mute', 'one');
  call.run('mute', 'two');
  assert.equal(call.run('restore', 'one'), 'muted');
  assert.equal(call.run('restore', 'two'), 'pending');
  assert.equal(call.mic.clicks, 2);
});

test('ending a session in a different tab preserves its mute', () => {
  assert.equal(callWithMic(true).run('restore'), 'muted');
});

test('expired restore retains ownership so the next attempt can unmute', () => {
  const call = callWithMic(false);
  call.run('mute');
  assert.equal(call.run('restore', 'first', 0), 'expired');
  assert.equal(call.muted(), true);
  assert.equal(call.run('restore'), 'pending');
  assert.equal(call.run('restore'), 'live');
  assert.equal(call.mic.clicks, 2);
});

test('release while Meet is still applying mute waits for the change', () => {
  let muted = false;
  const mic = button('');
  mic.getAttribute = key => key === 'aria-label' ? (muted ? 'Unmute microphone' : 'Mute microphone') : null;
  const call = meeting([mic]);
  assert.equal(call.run('mute'), 'requested');
  assert.equal(call.run('restore'), 'pending');
  assert.equal(mic.clicks, 1);
  muted = true;
  assert.equal(call.run('restore'), 'pending');
  assert.equal(call.run('restore'), 'pending');
  assert.equal(mic.clicks, 2);
  muted = false;
  assert.equal(call.run('restore'), 'live');
});
