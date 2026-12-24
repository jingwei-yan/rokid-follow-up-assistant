import {
  SYSTEM_PROMPT,
  buildPrompt,
  buildQuickCaptureDecision,
  extractJson,
  normalizeDecision,
} from './domain.js';

const MODEL_TIMEOUT_MS = 12000;

// Own the session for one utterance, including host initialization.
// Cancellation resolves without a proposal. Failures use the local rules.
export function startAnalysis(model, text, clarification, items, timeoutMs = MODEL_TIMEOUT_MS) {
  let active = true;
  let session;
  let timer;
  let resolve;
  const result = new Promise((done) => {
    resolve = done;
  });

  function destroy(handle) {
    try {
      if (handle) handle.destroy();
    } catch (_) {
      // Some hosts have already released the session on page hide.
    }
  }

  function finish(decision) {
    if (!active) return;
    active = false;
    clearTimeout(timer);
    destroy(session);
    resolve(decision);
  }

  function fallback() {
    if (active) finish(buildQuickCaptureDecision(text, clarification));
  }

  async function run() {
    try {
      const availability = await model.availability();
      if (!active) return;
      if (availability !== 'available') return fallback();
      session = await model.create({
        initialPrompts: [{ role: 'system', content: SYSTEM_PROMPT }],
      });
      if (!active) return destroy(session);
      const response = await session.prompt(buildPrompt(text, clarification, items));
      if (active) finish(normalizeDecision(extractJson(response), items));
    } catch (_) {
      fallback();
    }
  }

  timer = setTimeout(fallback, timeoutMs);
  run();
  return { result, cancel: () => finish(null) };
}
