import test from 'node:test';
import assert from 'node:assert/strict';

import { startAnalysis } from '../lib/analysis.js';
import { createCapture } from '../lib/recognition.js';

function capture() {
  const events = [];
  let host;
  class Recognition {
    constructor() {
      host = this;
    }
    start() {
      this.onstart();
    }
    stop() {
      events.push('stop');
    }
    abort() {
      events.push('abort');
    }
  }

  const session = createCapture(Recognition, {
    onText: (text) => events.push(text),
    onFinishing: () => events.push('finishing'),
    onEnd: (text) => events.push(['end', text]),
    onError: () => events.push('error'),
  });
  session.start();
  return { host, session, events };
}

test('a final result and a manual stop complete one capture only', () => {
  const { host, session, events } = capture();
  host.onresult({ results: [{ 0: { transcript: '我今晚回复' }, isFinal: true }] });
  session.stop();
  session.stop();
  host.onend();
  host.onend();
  assert.deepEqual(events, ['我今晚回复', 'finishing', 'stop', ['end', '我今晚回复']]);
});

test('a host error does not abort the host again or emit a stale transcript', () => {
  const { host, events } = capture();
  host.onerror();
  host.onend();
  host.onresult({ results: [[{ transcript: '旧消息' }]] });
  assert.deepEqual(events, ['error']);
});

test('page cancellation ignores delayed speech events', () => {
  const { host, session, events } = capture();
  session.cancel();
  host.onerror();
  host.onend();
  session.cancel();
  assert.deepEqual(events, ['abort']);
});

const text = '我今晚把资料发给小王';
function modelWith(session) {
  return { availability: async () => 'available', create: async () => session };
}

test('a malformed response uses local rules and releases the model', async () => {
  let destroyed = 0;
  const model = modelWith({ prompt: async () => 'invalid', destroy: () => destroyed++ });
  const decision = await startAnalysis(model, text, '', []).result;
  assert.equal(decision.fallback, true);
  assert.equal(decision.decision, 'PROPOSE');
  assert.equal(destroyed, 1);
});

test('a stalled availability check falls back within the same timeout budget', async () => {
  const model = { availability: () => new Promise(() => {}) };
  const decision = await startAnalysis(model, text, '', [], 5).result;
  assert.equal(decision.fallback, true);
});

test('a session created after cancellation is released without prompting', async () => {
  let deliver;
  let destroyed = 0;
  let prompts = 0;
  const pending = new Promise((resolve) => {
    deliver = resolve;
  });
  const request = startAnalysis(modelWith(pending), text, '', []);
  await Promise.resolve();
  request.cancel();
  deliver({ destroy: () => destroyed++, prompt: () => prompts++ });
  assert.equal(await request.result, null);
  await new Promise((resolve) => setImmediate(resolve));
  assert.equal(destroyed, 1);
  assert.equal(prompts, 0);
});

test('a valid model update is checked against pending records before display', async () => {
  const model = modelWith({
    prompt: async () =>
      JSON.stringify({
        decision: 'UPDATE',
        targetId: 'a',
        updateStatus: 'completed',
        confidence: 0.95,
        confirmationText: '错误事项',
      }),
    destroy() {},
  });
  const items = [{ id: 'a', action: '寄出资料', status: 'pending' }];
  const result = await startAnalysis(model, text, '', items).result;
  assert.equal(result.decision, 'UPDATE');
  assert.match(result.confirmationText, /寄出资料/);
  assert.equal(items[0].status, 'pending');
});
