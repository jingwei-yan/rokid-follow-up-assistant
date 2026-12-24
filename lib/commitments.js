// Mutations return a new list so the previous one remains a valid undo snapshot.
export const MAX_MEMORY_ITEMS = 30;

export function applyProposal(items, proposal, now = new Date().toISOString()) {
  if (!proposal) return null;

  if (proposal.kind === 'create') {
    const { owner, action, deadlineText, counterparty, followUp, fallback } = proposal;
    if (!owner || owner === '未知' || !action || !deadlineText) return null;
    const item = {
      id: `commitment-${Date.now()}-${Math.random().toString(16).slice(2)}`,
      owner,
      action,
      counterparty: counterparty || '当前交流对象',
      deadlineText,
      followUp: followUp || '',
      source: fallback ? 'local-fallback' : 'language-model',
      status: 'pending',
      confirmedAt: now,
      completedAt: '',
    };
    return [item, ...items].slice(0, MAX_MEMORY_ITEMS);
  }

  // Recheck the selected record at confirmation time.
  const index = items.findIndex((item) => item.id === proposal.targetId);
  if (index < 0 || items[index].status !== 'pending') return null;
  if (proposal.kind === 'delete') return items.filter((_, i) => i !== index);
  if (proposal.kind !== 'complete') return null;

  const next = items.slice();
  next[index] = { ...items[index], status: 'completed', completedAt: now };
  return next;
}
