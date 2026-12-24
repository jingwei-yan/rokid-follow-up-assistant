import test from 'node:test';
import assert from 'node:assert/strict';

import { applyProposal, MAX_MEMORY_ITEMS } from '../lib/commitments.js';

const create = { kind: 'create', owner: '佩戴者', action: '发送资料', deadlineText: '今晚' };
const target = Object.freeze({ id: 'a', status: 'pending', action: '发送资料' });
const original = Object.freeze([target, { id: 'b', status: 'pending', action: '回复邮件' }]);

test('completion and deletion preserve the previous list for undo', () => {
  const completed = applyProposal(original, { kind: 'complete', targetId: 'a' });
  assert.equal(completed[0].status, 'completed');
  assert.equal(completed[1], original[1]);
  assert.deepEqual(applyProposal(original, { kind: 'delete', targetId: 'b' }), [target]);
  assert.equal(original[0].status, 'pending');
  assert.equal(original.length, 2);
});

test('unknown, incomplete and stale proposals cannot write records', () => {
  assert.equal(applyProposal(original, { kind: 'invalid' }), null);
  assert.equal(applyProposal(original, { ...create, deadlineText: '' }), null);
  assert.equal(applyProposal(original, { kind: 'delete', targetId: 'missing' }), null);
  const proposal = { kind: 'complete', targetId: 'a' };
  assert.equal(applyProposal(applyProposal(original, proposal), proposal), null);
});

test('local capture retains its source and caps stored records', () => {
  const existing = Array.from({ length: MAX_MEMORY_ITEMS }, (_, i) => ({
    ...target,
    id: String(i),
  }));
  const result = applyProposal(existing, { ...create, fallback: true });
  assert.equal(result[0].source, 'local-fallback');
  assert.equal(result.length, MAX_MEMORY_ITEMS);
  assert.equal(result.at(-1), existing.at(-2));
});
