import { extractTranscript, normalizeText } from './domain.js';

const ASR_TIMEOUT_MS = 9000;
const SPEECH_END_GRACE_MS = 650;

// One short capture. Late callbacks from a stopped host must not reach the next capture.
export function createCapture(Recognition, { onText, onFinishing, onEnd, onError }) {
  const host = new Recognition();
  host.lang = 'zh-CN';
  host.continuous = false;
  host.interimResults = true;
  host.maxAlternatives = 1;

  let active = true;
  let stopping = false;
  let live = '';
  let finalText = '';
  let idleTimer;
  let endTimer;

  function release(abort) {
    if (!active) return;
    active = false;
    if (idleTimer != null) clearTimeout(idleTimer);
    if (endTimer != null) clearTimeout(endTimer);
    if (abort) {
      try {
        host.abort();
      } catch (_) {
        /* The host may already have stopped. */
      }
    }
  }

  function fail() {
    if (!active) return;
    release(true);
    onError();
  }

  function stop() {
    if (!active || stopping) return;
    stopping = true;
    if (endTimer != null) clearTimeout(endTimer);
    if (idleTimer != null) clearTimeout(idleTimer);
    // A host can accept stop() but fail to deliver onend.
    idleTimer = setTimeout(fail, ASR_TIMEOUT_MS);
    onFinishing();
    try {
      host.stop();
    } catch (_) {
      fail();
    }
  }

  function refresh() {
    if (!active || stopping) return;
    if (idleTimer != null) clearTimeout(idleTimer);
    idleTimer = setTimeout(stop, ASR_TIMEOUT_MS);
  }

  function scheduleEnd() {
    if (!active || stopping) return;
    if (endTimer != null) clearTimeout(endTimer);
    endTimer = setTimeout(stop, SPEECH_END_GRACE_MS);
  }

  host.onstart = refresh;
  host.onaudiostart = refresh;
  host.onsoundstart = refresh;
  host.onspeechstart = () => {
    if (!active) return;
    if (endTimer != null) clearTimeout(endTimer);
    refresh();
  };
  host.onspeechend = scheduleEnd;
  host.onresult = (event) => {
    if (!active) return;
    refresh();
    const { transcript, hasFinal } = extractTranscript(event);
    if (!transcript) return;
    live = transcript;
    onText(live);
    if (hasFinal) {
      finalText = transcript;
      scheduleEnd();
    }
  };
  host.onnomatch = scheduleEnd;
  // The host already ended recognition. Calling abort here can re-enter onerror.
  host.onerror = () => {
    if (!active) return;
    release(false);
    onError();
  };
  host.onend = () => {
    if (!active) return;
    release(false);
    onEnd(normalizeText(finalText || live));
  };

  return {
    start() {
      refresh();
      try {
        host.start();
      } catch (_) {
        fail();
      }
    },
    stop,
    cancel: () => release(true),
  };
}
