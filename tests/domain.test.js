import test from 'node:test';
import assert from 'node:assert/strict';

import {
  buildMemoryView,
  buildQuickCaptureDecision,
  classifyHeadGesture,
  extractJson,
  normalizeDecision,
} from '../lib/domain.js';

test('extractJson accepts fenced model output', () => {
  assert.deepEqual(extractJson('```json\n{"decision":"IGNORE"}\n```'), {
    decision: 'IGNORE',
  });
});

test('normalizeDecision downgrades incomplete proposal to clarification', () => {
  const result = normalizeDecision(
    {
      decision: 'PROPOSE',
      owner: '佩戴者',
      action: '发送测试链接',
      deadlineText: '',
      confidence: 0.9,
    },
    []
  );
  assert.equal(result.decision, 'ASK');
  assert.deepEqual(result.missingFields, ['时间']);
});

test('normalizeDecision refuses an update that cannot match memory', () => {
  const result = normalizeDecision(
    {
      decision: 'UPDATE',
      targetId: 'missing',
      updateStatus: 'completed',
      confidence: 0.9,
    },
    []
  );
  assert.equal(result.decision, 'ASK');
  assert.match(result.question, /哪一项/);
});

test('local fallback keeps an explicit commitment usable', () => {
  const result = buildQuickCaptureDecision('我今晚把测试链接发给小王');
  assert.equal(result.decision, 'PROPOSE');
  assert.equal(result.owner, '佩戴者');
  assert.equal(result.deadlineText, '今晚');
  assert.equal(result.counterparty, '小王');
  assert.equal(result.fallback, true);
});

test('local fallback asks only for missing slots', () => {
  const result = buildQuickCaptureDecision('我回头把资料发给小王');
  assert.equal(result.decision, 'ASK');
  assert.deepEqual(result.missingFields, ['时间']);
});

test('local fallback does not turn ordinary statements into tasks', () => {
  const result = buildQuickCaptureDecision('我今晚很开心');
  assert.equal(result.decision, 'IGNORE');
});

test('memory view keeps the selected pending item visible', () => {
  const items = [1, 2, 3, 4].map((index) => ({
    id: `p${index}`,
    owner: '佩戴者',
    action: `事项${index}`,
    deadlineText: '明天',
    counterparty: '',
    status: 'pending',
  }));
  const view = buildMemoryView(items, 'p4', 3);
  assert.equal(view.selectedPositionText, '4/4');
  assert.ok(view.memoryItems.some((item) => item.id === 'p4' && item.selected));
});

test('head gestures are optional confirmation aliases', () => {
  assert.equal(classifyHeadGesture('nod'), 'confirm');
  assert.equal(classifyHeadGesture('shake'), 'cancel');
  assert.equal(classifyHeadGesture('unknown'), '');
});
