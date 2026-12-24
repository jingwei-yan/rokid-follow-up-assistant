# 跟进助手 · Follow-up Assistant

[中文](../README.md) · English · [Architecture (Chinese)](architecture.md) · [Test checklist (Chinese)](testing.md) · [Changelog](../CHANGELOG.md)

**A Chinese-language voice assistant for Rokid smart glasses.** After a conversation, press the main button and say what you agreed to do. The display shows the owner, action, recipient and deadline. The app asks for missing information and waits for confirmation before saving. Swipe along the glasses arm to browse, complete or delete an item.

Listening starts on demand for a short session. The main button, back button and swipes cover the full interaction. Compatible hosts also support nodding and shaking your head.

| Review a proposal | Check the list after confirmation |
| --- | --- |
| ![Proposed action, owner, recipient and deadline with local fallback visible](images/propose.png) | ![One saved task and an eight-second undo prompt](images/saved.png) |

*Captured in AIX Web Preview using the built-in demo input and local rules. Speech recognition and the language model were unavailable in this preview.*

## How a follow-up takes shape

Say “我回头把资料发给小王” (“I’ll send the materials to Xiao Wang later”). The local rules recognize an owner and an action. “Later” leaves the deadline open, so the app asks for a time. Answer “今晚” (“tonight”) to see a proposal. Back cancels the proposal and leaves the list unchanged. The main button confirms it.

| State | Controls |
| --- | --- |
| Idle or tracking | Press the main button to listen. Finish speaking to start analysis |
| Clarification | Read or hear the question, then answer. Press the main button to answer immediately |
| Confirmation | Press the main button to accept or Back to cancel. Nod or shake if supported |
| Browsing | Swipe up or down to select an item. Press the main button to open its menu |
| Item menu | Select complete or delete, press the main button to review, then confirm |
| After a change | Press Back within eight seconds to undo the last change |

## Technology and responsibilities

| Layer | Technology | Implementation |
| --- | --- | --- |
| Display and input | Rokid AIUI, Ink, JavaScript | Listening, proposal, list and action states for a 480 × 352 target viewport. A three-row window keeps the selection visible |
| Speech and gestures | `SpeechRecognition`, `wx.speech.playTTS`, World Awareness | Short Mandarin recognition sessions, spoken questions, gesture debouncing and button fallback |
| Decisions | Host `LanguageModel` and local JavaScript rules | Build context, validate four decision types, check missing fields and match update targets. Fall back on timeout or malformed responses |
| Records | `wx.getStorageSync` and `wx.setStorageSync` | Write after confirmation, retain one undo snapshot and indicate session-only changes after a failed write |
| Development | Node.js 20+, `node:test`, AIX CLI 0.8.2, GitHub Actions | Run domain tests and build an AIX package locally. CI runs tests and builds the package |

The host supplies speech, language model, device events and storage APIs. This project controls invocation, validation, the interaction state machine and confirmation. It runs without a separate application backend or database.

## Run on a computer

From the repository root, use the following commands. For the standalone domain tests, `npm test` is sufficient.

```sh
npm ci
npm test
npm run pack
npx --no-install aix preview ../follow-up-assistant-v2.0.0.aix --html-out ../preview.html
```

The build writes the AIX package one directory above the project. Open `../preview.html` in a browser that can load the Ink Web SDK. If recognition is unavailable, start listening and select 演示输入 (demo input) on the error screen. Review the proposal, confirm and undo. Use AIUI Studio and the target glasses to verify voice input, gestures and display fit.

<details>
<summary>Reproduce clarification and proposal generation without glasses</summary>

```sh
node --input-type=module <<'JS'
import { buildQuickCaptureDecision as decide } from './lib/domain.js'
const text = '我回头把资料发给小王'
console.log(decide(text).missingFields)
console.log(decide(text, '今晚').decision)
JS
```

The first output is `[ '时间' ]` (time). The second is `PROPOSE`. Neither call writes to storage.

</details>

## Code map

- [app.json](../app.json) registers the page. [app.js](../app.js) handles the application lifecycle.
- [pages/index/index.ink](../pages/index/index.ink) connects device events, speech and model sessions, state transitions, confirmation and rendering.
- [Speech](../lib/recognition.js) and [model sessions](../lib/analysis.js) handle timeouts, cancellation and fallback. [Record updates](../lib/commitments.js) recheck the confirmed target and preserve the previous list for undo.
- [lib/domain.js](../lib/domain.js) contains the prompt, decision validation, Chinese fallback rules, list window and gesture classification.
- [tests/domain.test.js](../tests/domain.test.js) covers the standalone rules. The [architecture guide](architecture.md) follows each decision through confirmation and storage.

## Data and scope

The app retains up to 30 records. A model request includes the current utterance, clarifications and up to five pending items. The app does not store audio files. Quick capture uses the original utterance as the action text, so confirming it can persist those words. Speech and model processing depend on the host environment.

Records stay in the local task list. This version has no scheduled background reminders, calendar integration, contact resolution or cross-device sync.

[Rokid AIUI](https://js.rokid.com/AIUI) · [AIUI samples](https://github.com/jsar-project/AIUI/tree/main/samples)
