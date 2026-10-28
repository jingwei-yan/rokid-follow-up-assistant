<script def>
{
  "navigationBarTitleText": "跟进助手"
}
</script>

<script setup>
import wx from 'wx';
import { LanguageModel } from 'language-model';
import {
  SYSTEM_PROMPT,
  buildMemoryView,
  buildPrompt,
  buildQuickCaptureDecision,
  classifyHeadGesture,
  extractJson,
  extractTranscript,
  formatClock,
  getErrorMessage,
  getPendingItems,
  normalizeDecision,
  normalizeText,
} from '../../lib/domain.js';

const STORAGE_KEY = 'commit-lens.commitments.v1';
const SPEECH_LANG = 'zh-CN';
const ASR_TIMEOUT_MS = 9000;
const SPEECH_END_GRACE_MS = 650;
const CLARIFICATION_DELAY_MS = 2600;
const MODEL_TIMEOUT_MS = 12000;
const UNDO_WINDOW_MS = 8000;
const HEAD_GESTURE_DEBOUNCE_MS = 1000;
const MAX_MEMORY_ITEMS = 30;
const MEMORY_VIEW_LIMIT = 3;
const DEMO_TRANSCRIPT = '我今晚把测试链接发给小王，明天下午一起验证眼镜端效果。';

function makeId(prefix) {
  return `${prefix}-${Date.now()}-${Math.random().toString(16).slice(2)}`;
}

function cloneCommitments(items) {
  return items.map((item) => ({ ...item }));
}

function debugLog(scope, event, details = {}) {
  console.log(`[跟进助手][${scope}] ${event}`, details);
}

function promptWithTimeout(session, prompt, timeoutMs) {
  return new Promise((resolve, reject) => {
    let settled = false;
    const timer = setTimeout(() => {
      if (settled) return;
      settled = true;
      try {
        session.destroy();
      } catch (_) {}
      reject(new Error('模型响应超时'));
    }, timeoutMs);

    session.prompt(prompt).then(
      (value) => {
        if (settled) return;
        settled = true;
        clearTimeout(timer);
        resolve(value);
      },
      (error) => {
        if (settled) return;
        settled = true;
        clearTimeout(timer);
        reject(error);
      }
    );
  });
}

export default {
  data: {
    phase: 'IDLE',
    phaseLabel: '待唤醒',
    statusText: '按主键，说出刚刚形成的后续事项',
    interactionHint: '主键：开始聆听 · 上下滑：浏览事项',
    lastTranscript: '',
    liveTranscript: '',
    questionText: '',
    proposalOwner: '--',
    proposalAction: '--',
    proposalCounterparty: '--',
    proposalDeadline: '--',
    proposalSourceLabel: '',
    confirmationText: '',
    primaryLabel: '开始聆听',
    isBusy: false,
    activeCount: 0,
    memoryItems: [],
    memoryEmpty: true,
    lastSavedAt: '--:--',
    selectedPositionText: '',
    actionItems: [
      { id: 'complete', label: '标记完成', selected: true },
      { id: 'delete', label: '删除事项', selected: false },
    ],
    worldAwarenessReady: false,
    fallbackActive: false,
    sessionOnly: false,
    undoAvailable: false,
    lastError: '',
  },

  onLoad() {
    this.recognition = null;
    this.modelSession = null;
    this.asrTimer = null;
    this.speechEndTimer = null;
    this.clarificationTimer = null;
    this.undoTimer = null;
    this.finalTranscript = '';
    this.recognitionFailed = false;
    this.listeningPurpose = 'new';
    this.baseTranscript = '';
    this.clarificationAnswer = '';
    this.analysisSourceText = '';
    this.lastAnalysisTranscript = '';
    this.pendingProposal = null;
    this.commitments = [];
    this.selectedCommitmentId = '';
    this.actionIndex = 0;
    this.undoSnapshot = null;
    this.recoveryMode = 'listen';
    this.pageHidden = false;
    this.lastGestureAt = 0;
    this.worldAwarenessEnabled = false;
    debugLog('LIFECYCLE', 'page-load');
    this.loadCommitments();
    this.enablePageWorldAwareness();
    this.refreshCapabilities();
  },

  onShow() {
    this.pageHidden = false;
    this.enablePageWorldAwareness();
    this.refreshCapabilities();
  },

  onHide() {
    this.pageHidden = true;
    const interruptedPhase = this.data.phase;
    this.clearAsrTimer();
    this.clearSpeechEndTimer();
    this.clearClarificationTimer();
    this.clearUndoTimer();
    this.undoSnapshot = null;
    this.setData({ undoAvailable: false });
    this.disposeRecognition();
    this.destroyModelSession();
    this.disablePageWorldAwareness();

    if (interruptedPhase === 'LISTENING' || interruptedPhase === 'ANALYZING') {
      this.recoveryMode = interruptedPhase === 'ANALYZING' ? 'analyze' : 'listen';
      this.setData({
        phase: 'ERROR',
        phaseLabel: '已暂停',
        statusText: interruptedPhase === 'ANALYZING' ? '分析已暂停，可以继续' : '聆听已暂停，可以重新开始',
        primaryLabel: interruptedPhase === 'ANALYZING' ? '继续分析' : '重新聆听',
        interactionHint: '主键：继续 · 返回：退出',
        isBusy: false,
        undoAvailable: false,
      });
    }
  },

  onUnload() {
    this.clearAsrTimer();
    this.clearSpeechEndTimer();
    this.clearClarificationTimer();
    this.clearUndoTimer();
    this.disposeRecognition();
    this.destroyModelSession();
    this.disablePageWorldAwareness();
  },

  onKeyUp(event) {
    const code = event && event.code ? event.code : 'UNKNOWN';
    debugLog('INPUT', 'key-up', { code, phase: this.data.phase });

    if (code === 'Backspace') {
      if (this.data.phase === 'PROPOSED') {
        event.preventDefault();
        this.rejectProposal();
        return;
      }
      if (this.data.phase === 'ITEM_ACTION' || this.data.phase === 'BROWSING') {
        event.preventDefault();
        this.exitBrowsing();
        return;
      }
      if (this.data.undoAvailable) {
        event.preventDefault();
        this.undoLastMutation();
      }
      return;
    }

    if (code === 'ArrowUp' || code === 'ArrowDown') {
      if (this.data.isBusy) return;
      const delta = code === 'ArrowDown' ? 1 : -1;
      if (this.data.phase === 'ITEM_ACTION') {
        event.preventDefault();
        this.moveAction(delta);
        return;
      }
      if (['IDLE', 'TRACKING', 'IGNORED', 'BROWSING'].includes(this.data.phase)) {
        event.preventDefault();
        this.browseCommitments(delta);
      }
      return;
    }

    if (code === 'Enter' || code === 'GlobalHook') {
      event.preventDefault();
      if (this.data.phase === 'BROWSING') {
        this.openItemActions();
        return;
      }
      if (this.data.phase === 'ITEM_ACTION') {
        this.chooseItemAction();
        return;
      }
      this.handlePrimaryAction();
    }
  },

  onVoiceWakeup(event) {
    const keyword = normalizeText(event && event.keyword);
    debugLog('INPUT', 'voice-wakeup', { keyword, phase: this.data.phase });
    if (this.data.isBusy) return;
    if (['IDLE', 'TRACKING', 'IGNORED', 'BROWSING'].includes(this.data.phase)) {
      this.selectedCommitmentId = '';
      this.beginListening('new');
    }
  },

  onHeadGesture(event) {
    const now = Date.now();
    if (now - this.lastGestureAt < HEAD_GESTURE_DEBOUNCE_MS) return;
    const action = classifyHeadGesture(event && event.gesture);
    if (!action) return;
    this.lastGestureAt = now;
    debugLog('INPUT', 'head-gesture', { gesture: event && event.gesture, action, phase: this.data.phase });

    if (this.data.phase === 'PROPOSED') {
      if (action === 'confirm') this.confirmProposal();
      else this.rejectProposal();
      return;
    }
    if (this.data.phase === 'ITEM_ACTION') {
      if (action === 'confirm') this.chooseItemAction();
      else this.exitBrowsing();
      return;
    }
    if (this.data.phase === 'BROWSING') {
      if (action === 'confirm') this.openItemActions();
      else this.exitBrowsing();
    }
  },

  enablePageWorldAwareness() {
    if (this.worldAwarenessEnabled) return;
    try {
      if (typeof this.enableWorldAwareness !== 'function') {
        this.setData({ worldAwarenessReady: false });
        return;
      }
      this.enableWorldAwareness({ mode: 'micro' });
      this.worldAwarenessEnabled = true;
      this.setData({ worldAwarenessReady: true });
    } catch (error) {
      debugLog('WORLD', 'enable-failed', { error: getErrorMessage(error) });
      this.worldAwarenessEnabled = false;
      this.setData({ worldAwarenessReady: false });
    }
  },

  disablePageWorldAwareness() {
    if (!this.worldAwarenessEnabled) return;
    try {
      if (typeof this.disableWorldAwareness === 'function') this.disableWorldAwareness();
    } catch (_) {}
    this.worldAwarenessEnabled = false;
    this.setData({ worldAwarenessReady: false });
  },

  speak(text) {
    const copy = normalizeText(text).slice(0, 90);
    if (!copy) return false;
    try {
      if (wx.speech && typeof wx.speech.playTTS === 'function') {
        return !!wx.speech.playTTS(copy);
      }
    } catch (error) {
      debugLog('TTS', 'failed', { error: getErrorMessage(error) });
    }
    return false;
  },

  async refreshCapabilities() {
    const recognitionAvailable = typeof SpeechRecognition !== 'undefined';
    let modelAvailability = 'unavailable';
    try {
      modelAvailability = await LanguageModel.availability();
    } catch (error) {
      debugLog('CAPABILITY', 'model-check-failed', { error: getErrorMessage(error) });
    }
    debugLog('CAPABILITY', 'checked', { recognitionAvailable, modelAvailability });
    if (!recognitionAvailable) {
      this.recoveryMode = 'listen';
      this.setData({
        lastError: '当前宿主未提供语音识别，可使用演示输入验证 Agent 流程',
      });
    }
  },

  loadCommitments() {
    try {
      const stored = wx.getStorageSync(STORAGE_KEY);
      this.commitments = Array.isArray(stored)
        ? stored.filter((item) => item && item.id && item.action).slice(0, MAX_MEMORY_ITEMS)
        : [];
      this.setData({ sessionOnly: false });
    } catch (error) {
      this.commitments = [];
      this.setData({
        sessionOnly: true,
        lastError: '本地存储不可用，新事项仅保留在本次会话',
      });
    }
    this.refreshMemoryView();
  },

  saveCommitments() {
    let persisted = true;
    try {
      wx.setStorageSync(STORAGE_KEY, this.commitments.slice(0, MAX_MEMORY_ITEMS));
    } catch (error) {
      persisted = false;
      debugLog('MEMORY', 'persist-failed', { error: getErrorMessage(error) });
    }
    this.setData({ sessionOnly: !persisted });
    this.refreshMemoryView();
    return persisted;
  },

  refreshMemoryView() {
    const view = buildMemoryView(
      this.commitments,
      this.selectedCommitmentId,
      MEMORY_VIEW_LIMIT
    );
    const latest = this.commitments[0];
    this.setData({
      ...view,
      lastSavedAt: latest ? formatClock(latest.confirmedAt || latest.completedAt) : '--:--',
    });
  },

  clearAsrTimer() {
    if (this.asrTimer) clearTimeout(this.asrTimer);
    this.asrTimer = null;
  },

  clearSpeechEndTimer() {
    if (this.speechEndTimer) clearTimeout(this.speechEndTimer);
    this.speechEndTimer = null;
  },

  clearClarificationTimer() {
    if (this.clarificationTimer) clearTimeout(this.clarificationTimer);
    this.clarificationTimer = null;
  },

  clearUndoTimer() {
    if (this.undoTimer) clearTimeout(this.undoTimer);
    this.undoTimer = null;
  },

  armUndo(snapshot) {
    this.clearUndoTimer();
    this.undoSnapshot = snapshot;
    this.setData({ undoAvailable: true });
    this.undoTimer = setTimeout(() => {
      this.undoTimer = null;
      this.undoSnapshot = null;
      this.setData({ undoAvailable: false });
    }, UNDO_WINDOW_MS);
  },

  undoLastMutation() {
    if (!this.undoSnapshot) return;
    this.commitments = cloneCommitments(this.undoSnapshot);
    this.undoSnapshot = null;
    this.clearUndoTimer();
    const persisted = this.saveCommitments();
    this.setData({
      undoAvailable: false,
      phase: this.commitments.length ? 'TRACKING' : 'IDLE',
      phaseLabel: '已撤销',
      statusText: persisted ? '刚刚的操作已撤销' : '已在本次会话中撤销',
      interactionHint: '主键：继续聆听 · 上下滑：浏览事项',
      primaryLabel: '继续聆听',
      lastError: persisted ? '' : '本地存储不可用，当前仅为会话内状态',
    });
    this.speak('已撤销');
  },

  scheduleSpeechEnd(recognition) {
    this.clearSpeechEndTimer();
    this.setData({ statusText: '听到你说完了，正在生成文本' });
    this.speechEndTimer = setTimeout(() => {
      this.speechEndTimer = null;
      if (this.recognition !== recognition || this.data.phase !== 'LISTENING') return;
      try {
        recognition.stop();
      } catch (_) {}
    }, SPEECH_END_GRACE_MS);
  },

  scheduleClarificationListening(delayMs = CLARIFICATION_DELAY_MS) {
    this.clearClarificationTimer();
    this.clarificationTimer = setTimeout(() => {
      this.clarificationTimer = null;
      if (this.data.phase !== 'NEEDS_CLARIFICATION' || this.data.isBusy || this.recognition) return;
      this.beginListening('clarify');
    }, delayMs);
  },

  refreshAsrTimer() {
    this.clearAsrTimer();
    this.asrTimer = setTimeout(() => {
      if (this.data.phase !== 'LISTENING' || !this.recognition) return;
      try {
        this.recognition.stop();
      } catch (_) {}
    }, ASR_TIMEOUT_MS);
  },

  disposeRecognition() {
    this.clearSpeechEndTimer();
    const recognition = this.recognition;
    if (!recognition) return;
    try {
      recognition.onstart = null;
      recognition.onaudiostart = null;
      recognition.onsoundstart = null;
      recognition.onspeechstart = null;
      recognition.onspeechend = null;
      recognition.onsoundend = null;
      recognition.onaudioend = null;
      recognition.onresult = null;
      recognition.onnomatch = null;
      recognition.onerror = null;
      recognition.onend = null;
      recognition.abort();
    } catch (_) {}
    this.recognition = null;
  },

  releaseRecognition(recognition) {
    if (this.recognition === recognition) this.recognition = null;
  },

  bindRecognition() {
    if (typeof SpeechRecognition === 'undefined') return false;
    this.disposeRecognition();
    const recognition = new SpeechRecognition();
    recognition.lang = SPEECH_LANG;
    recognition.continuous = false;
    recognition.interimResults = true;
    recognition.maxAlternatives = 1;

    recognition.onstart = () => {
      this.refreshAsrTimer();
      this.setData({
        phase: 'LISTENING',
        phaseLabel: this.listeningPurpose === 'clarify' ? '补充中' : '聆听中',
        statusText: '自然说完即可，不需要再次触碰镜腿',
      });
    };
    recognition.onaudiostart = () => this.refreshAsrTimer();
    recognition.onsoundstart = () => this.refreshAsrTimer();
    recognition.onspeechstart = () => {
      this.clearSpeechEndTimer();
      this.refreshAsrTimer();
    };
    recognition.onspeechend = () => this.scheduleSpeechEnd(recognition);
    recognition.onresult = (event) => {
      const { transcript, hasFinal } = extractTranscript(event);
      this.refreshAsrTimer();
      if (transcript) this.setData({ liveTranscript: transcript });
      if (hasFinal && transcript) {
        this.finalTranscript = transcript;
        this.scheduleSpeechEnd(recognition);
      }
    };
    recognition.onnomatch = () => {
      this.setData({ statusText: '没有听清，正在结束本轮' });
    };
    recognition.onerror = (event) => {
      debugLog('ASR', 'error', { error: event && event.error, message: event && event.message });
      this.clearAsrTimer();
      this.clearSpeechEndTimer();
      this.releaseRecognition(recognition);
      this.recognitionFailed = true;
      this.recoveryMode = 'listen';
      this.lastAnalysisTranscript = '';
      this.setData({
        phase: 'ERROR',
        phaseLabel: '没有听清',
        statusText: '请检查麦克风权限，或重新聆听',
        isBusy: false,
        primaryLabel: '重新聆听',
        interactionHint: '主键：重试 · 页面按钮：演示输入',
        lastError: '语音识别暂时不可用',
      });
    };
    recognition.onend = async () => {
      this.clearAsrTimer();
      this.clearSpeechEndTimer();
      this.releaseRecognition(recognition);
      if (this.recognitionFailed || this.pageHidden) return;
      const transcript = normalizeText(this.finalTranscript || this.data.liveTranscript);
      this.setData({ isBusy: false, liveTranscript: '' });
      if (!transcript) {
        this.recoveryMode = 'listen';
        this.setData({
          phase: 'ERROR',
          phaseLabel: '没有听清',
          statusText: '请靠近麦克风，用一句完整的话重新说明',
          primaryLabel: '重新聆听',
          interactionHint: '主键：重试 · 页面按钮：演示输入',
        });
        return;
      }
      await this.consumeTranscript(transcript, this.listeningPurpose);
    };

    this.recognition = recognition;
    return true;
  },

  beginListening(purpose = 'new') {
    if (this.data.isBusy) return;
    this.clearClarificationTimer();
    this.clearUndoTimer();
    this.setData({ undoAvailable: false });
    if (!this.bindRecognition()) {
      this.recoveryMode = 'listen';
      this.setData({
        phase: 'ERROR',
        phaseLabel: '语音不可用',
        statusText: '当前宿主没有提供语音识别',
        primaryLabel: '重新检测',
        interactionHint: '页面按钮：使用演示输入验证流程',
        lastError: 'SpeechRecognition 不可用',
      });
      return;
    }

    this.listeningPurpose = purpose;
    this.finalTranscript = '';
    this.recognitionFailed = false;
    if (purpose === 'new') {
      this.baseTranscript = '';
      this.clarificationAnswer = '';
      this.lastAnalysisTranscript = '';
    }
    this.setData({
      phase: 'LISTENING',
      phaseLabel: purpose === 'clarify' ? '补充中' : '聆听中',
      statusText: purpose === 'clarify' ? this.data.questionText : '说出刚刚形成的后续事项',
      liveTranscript: '',
      isBusy: true,
      primaryLabel: '结束聆听',
      interactionHint: '说完自动继续 · 主键仅作手动结束兜底',
      fallbackActive: false,
      lastError: '',
    });

    try {
      this.recognition.start();
    } catch (error) {
      this.disposeRecognition();
      this.recoveryMode = 'listen';
      this.setData({
        phase: 'ERROR',
        phaseLabel: '启动失败',
        statusText: '请确认页面仍在前台并再次尝试',
        isBusy: false,
        primaryLabel: '重新聆听',
        interactionHint: '主键：重试 · 页面按钮：演示输入',
        lastError: getErrorMessage(error),
      });
    }
  },

  stopListening() {
    if (!this.recognition) return;
    this.clearSpeechEndTimer();
    try {
      this.recognition.stop();
      this.setData({ statusText: '正在结束识别并生成文本' });
    } catch (error) {
      this.setData({ lastError: getErrorMessage(error) });
    }
  },

  destroyModelSession() {
    if (!this.modelSession) return;
    try {
      this.modelSession.destroy();
    } catch (_) {}
    this.modelSession = null;
  },

  async createModelSession() {
    const availability = await LanguageModel.availability();
    if (availability !== 'available') throw new Error('LanguageModel 不可用');
    this.destroyModelSession();
    this.modelSession = await LanguageModel.create({
      initialPrompts: [{ role: 'system', content: SYSTEM_PROMPT }],
    });
    return this.modelSession;
  },

  async consumeTranscript(transcript, purpose) {
    if (purpose === 'clarify') {
      this.clarificationAnswer = this.clarificationAnswer
        ? `${this.clarificationAnswer}；${transcript}`
        : transcript;
    } else {
      this.baseTranscript = transcript;
      this.clarificationAnswer = '';
    }
    this.analysisSourceText = this.clarificationAnswer
      ? `${this.baseTranscript}；补充：${this.clarificationAnswer}`
      : this.baseTranscript;
    this.lastAnalysisTranscript = this.analysisSourceText;
    this.recoveryMode = 'analyze';
    this.setData({
      lastTranscript: this.analysisSourceText,
      phase: 'ANALYZING',
      phaseLabel: '分析中',
      statusText: '正在判断是否需要跟进，并补齐关键信息',
      isBusy: true,
      primaryLabel: '分析中',
      interactionHint: '模型超时后会自动切换本地快速暂存',
      fallbackActive: false,
      lastError: '',
    });

    let session = null;
    try {
      session = await this.createModelSession();
      const response = await promptWithTimeout(
        session,
        buildPrompt(this.baseTranscript, this.clarificationAnswer, this.commitments),
        MODEL_TIMEOUT_MS
      );
      if (this.pageHidden) return;
      const decision = normalizeDecision(extractJson(response), this.commitments);
      this.applyDecision(decision);
    } catch (error) {
      if (this.pageHidden) return;
      debugLog('LM', 'fallback', { error: getErrorMessage(error) });
      const fallback = buildQuickCaptureDecision(this.baseTranscript, this.clarificationAnswer);
      this.setData({
        fallbackActive: true,
        lastError: '',
      });
      this.applyDecision(fallback);
    } finally {
      if (session) {
        try {
          session.destroy();
        } catch (_) {}
      }
      if (this.modelSession === session) this.modelSession = null;
      this.setData({ isBusy: false });
    }
  },

  applyDecision(decision) {
    this.pendingProposal = null;
    if (decision.decision === 'IGNORE') {
      this.setData({
        phase: 'IGNORED',
        phaseLabel: '无需跟进',
        statusText: decision.reason || '刚刚没有形成需要执行的后续事项',
        questionText: '',
        primaryLabel: '继续聆听',
        interactionHint: '主键：继续 · 上下滑：浏览事项',
      });
      return;
    }

    if (decision.decision === 'ASK') {
      this.setData({
        phase: 'NEEDS_CLARIFICATION',
        phaseLabel: '需要补充',
        statusText: decision.fallback ? '本地规则需要一项补充信息' : '还有一项信息需要确认',
        questionText: decision.question,
        primaryLabel: '立即回答',
        interactionHint: '问题播报后自动继续聆听 · 主键可立即回答',
        fallbackActive: !!decision.fallback,
      });
      const spoken = this.speak(decision.question);
      this.scheduleClarificationListening(spoken ? CLARIFICATION_DELAY_MS : 900);
      return;
    }

    this.pendingProposal = {
      kind: decision.decision === 'UPDATE' ? 'complete' : 'create',
      ...decision,
      sourceTranscript: this.analysisSourceText,
    };
    this.setData({
      phase: 'PROPOSED',
      phaseLabel: '等待确认',
      statusText: decision.fallback ? '模型未完成，已保留原话作为快速暂存' : '请确认后加入待跟进',
      questionText: '',
      proposalOwner: decision.owner,
      proposalAction: decision.action,
      proposalCounterparty: decision.counterparty || '当前交流对象',
      proposalDeadline: decision.deadlineText,
      proposalSourceLabel: decision.fallback ? '本地快速暂存' : 'AI 结构化提案',
      confirmationText: decision.confirmationText,
      primaryLabel: decision.decision === 'UPDATE' ? '确认完成' : '确认加入',
      interactionHint: this.data.worldAwarenessReady
        ? '点头或主键：确认 · 摇头或返回：取消'
        : '主键：确认 · 返回：取消',
      fallbackActive: !!decision.fallback,
    });
    const confirmationPrompt = decision.fallback
      ? '模型暂时不可用，已保留原话。请确认是否暂存。'
      : this.data.worldAwarenessReady
        ? '已整理。点头或按主键确认，摇头或返回取消。'
        : '已整理。按主键确认，按返回取消。';
    this.speak(confirmationPrompt);
  },

  confirmProposal() {
    const proposal = this.pendingProposal;
    if (!proposal) return;
    const snapshot = cloneCommitments(this.commitments);
    const now = new Date().toISOString();

    if (proposal.kind === 'complete') {
      this.commitments = this.commitments.map((item) =>
        item.id === proposal.targetId ? { ...item, status: 'completed', completedAt: now } : item
      );
    } else if (proposal.kind === 'delete') {
      this.commitments = this.commitments.filter((item) => item.id !== proposal.targetId);
    } else {
      this.commitments = [
        {
          id: makeId('commitment'),
          owner: proposal.owner,
          action: proposal.action,
          counterparty: proposal.counterparty || '当前交流对象',
          deadlineText: proposal.deadlineText,
          followUp: proposal.followUp || '',
          source: proposal.fallback ? 'local-fallback' : 'language-model',
          status: 'pending',
          confirmedAt: now,
          completedAt: '',
        },
        ...this.commitments,
      ].slice(0, MAX_MEMORY_ITEMS);
    }

    const persisted = this.saveCommitments();
    this.armUndo(snapshot);
    this.pendingProposal = null;
    this.baseTranscript = '';
    this.clarificationAnswer = '';
    this.selectedCommitmentId = '';
    const labels = {
      complete: ['已完成', '这项跟进已标记完成'],
      delete: ['已删除', '这项跟进已删除'],
      create: ['已加入', proposal.fallback ? '原话已加入快速暂存' : '已加入待跟进'],
    };
    const [phaseLabel, statusText] = labels[proposal.kind] || labels.create;
    this.setData({
      phase: 'TRACKING',
      phaseLabel,
      statusText: persisted ? `${statusText}，8 秒内按返回可撤销` : `${statusText}，当前仅保存在本次会话`,
      confirmationText: '',
      primaryLabel: '继续聆听',
      interactionHint: '返回：撤销 · 主键：继续 · 上下滑：浏览',
      fallbackActive: false,
      lastError: persisted ? '' : '本地存储不可用，退出后可能丢失',
    });
    this.refreshMemoryView();
    this.speak(phaseLabel);
  },

  rejectProposal() {
    this.pendingProposal = null;
    this.setData({
      phase: this.commitments.length ? 'TRACKING' : 'IDLE',
      phaseLabel: '已取消',
      statusText: '没有修改待跟进事项',
      confirmationText: '',
      primaryLabel: '重新聆听',
      interactionHint: '主键：重新聆听 · 上下滑：浏览事项',
      fallbackActive: false,
    });
  },

  browseCommitments(delta) {
    const pending = getPendingItems(this.commitments);
    if (!pending.length) {
      this.setData({ statusText: '当前没有未完成事项', interactionHint: '主键：开始聆听' });
      return;
    }
    let index = pending.findIndex((item) => item.id === this.selectedCommitmentId);
    if (index < 0) index = delta > 0 ? 0 : pending.length - 1;
    else index = (index + delta + pending.length) % pending.length;
    this.selectedCommitmentId = pending[index].id;
    this.setData({
      phase: 'BROWSING',
      phaseLabel: '浏览中',
      statusText: pending[index].action,
      primaryLabel: '管理所选',
      interactionHint: '上下滑：切换 · 主键或点头：管理 · 返回：结束浏览',
    });
    this.refreshMemoryView();
  },

  exitBrowsing() {
    this.selectedCommitmentId = '';
    this.setData({
      phase: this.commitments.length ? 'TRACKING' : 'IDLE',
      phaseLabel: '待唤醒',
      statusText: '按主键，说出新的后续事项',
      primaryLabel: '开始聆听',
      interactionHint: '主键：开始聆听 · 上下滑：浏览事项',
    });
    this.refreshMemoryView();
  },

  openItemActions() {
    const target = this.commitments.find(
      (item) => item.id === this.selectedCommitmentId && item.status === 'pending'
    );
    if (!target) {
      this.exitBrowsing();
      return;
    }
    this.actionIndex = 0;
    this.setData({
      phase: 'ITEM_ACTION',
      phaseLabel: '选择操作',
      statusText: target.action,
      actionItems: [
        { id: 'complete', label: '标记完成', selected: true },
        { id: 'delete', label: '删除事项', selected: false },
      ],
      primaryLabel: '确认操作',
      interactionHint: '上下滑：选择 · 主键或点头：继续 · 返回：取消',
    });
  },

  moveAction(delta) {
    const actions = ['complete', 'delete'];
    this.actionIndex = (this.actionIndex + delta + actions.length) % actions.length;
    this.setData({
      actionItems: [
        { id: 'complete', label: '标记完成', selected: this.actionIndex === 0 },
        { id: 'delete', label: '删除事项', selected: this.actionIndex === 1 },
      ],
    });
  },

  chooseItemAction() {
    if (this.actionIndex === 1) this.requestDeleteSelected();
    else this.requestCompleteSelected();
  },

  requestCompleteSelected() {
    const target = this.commitments.find(
      (item) => item.id === this.selectedCommitmentId && item.status === 'pending'
    );
    if (!target) return;
    this.showMutationProposal('complete', target, `标记“${target.action}”为已完成？`);
  },

  requestDeleteSelected() {
    const target = this.commitments.find((item) => item.id === this.selectedCommitmentId);
    if (!target) return;
    this.showMutationProposal('delete', target, `删除“${target.action}”？删除后仍可立即撤销。`);
  },

  showMutationProposal(kind, target, confirmationText) {
    this.pendingProposal = {
      kind,
      targetId: target.id,
      owner: target.owner,
      action: target.action,
      counterparty: target.counterparty,
      deadlineText: target.deadlineText,
      followUp: target.followUp,
      confirmationText,
      fallback: false,
    };
    this.setData({
      phase: 'PROPOSED',
      phaseLabel: '等待确认',
      statusText: kind === 'delete' ? '删除前需要确认' : '完成状态需要确认',
      proposalOwner: target.owner,
      proposalAction: target.action,
      proposalCounterparty: target.counterparty || '当前交流对象',
      proposalDeadline: target.deadlineText,
      proposalSourceLabel: kind === 'delete' ? '删除事项' : '更新状态',
      confirmationText,
      primaryLabel: kind === 'delete' ? '确认删除' : '确认完成',
      interactionHint: this.data.worldAwarenessReady
        ? '点头或主键：确认 · 摇头或返回：取消'
        : '主键：确认 · 返回：取消',
    });
    this.speak(kind === 'delete' ? '确认删除这项跟进吗？' : '确认这项跟进已经完成吗？');
  },

  loadDemoTranscript() {
    if (this.data.isBusy) return;
    this.consumeTranscript(DEMO_TRANSCRIPT, 'new');
  },

  handlePrimaryAction() {
    if (this.data.phase === 'LISTENING') {
      this.stopListening();
      return;
    }
    if (this.data.isBusy) return;
    if (this.data.phase === 'BROWSING') {
      this.openItemActions();
      return;
    }
    if (this.data.phase === 'ITEM_ACTION') {
      this.chooseItemAction();
      return;
    }
    if (this.data.phase === 'PROPOSED') {
      this.confirmProposal();
      return;
    }
    if (this.data.phase === 'NEEDS_CLARIFICATION') {
      this.beginListening('clarify');
      return;
    }
    if (this.data.phase === 'ERROR' && this.recoveryMode === 'analyze' && this.lastAnalysisTranscript) {
      this.consumeTranscript(this.lastAnalysisTranscript, 'new');
      return;
    }
    this.beginListening('new');
  },
};
</script>

<page>
  <view class="page">
    <view class="header">
      <view class="brand">
        <text class="product-name">跟进助手</text>
        <text class="slogan">把聊完后的事，继续跟进</text>
      </view>
      <view class="phase-badge"><text>{{phaseLabel}}</text></view>
    </view>

    <view class="status-line">
      <text class="status-marker">|</text>
      <text class="status-copy">{{statusText}}</text>
      <button
        class="primary-button"
        ink:if="{{phase === 'IDLE' || phase === 'TRACKING' || phase === 'IGNORED' || phase === 'BROWSING' || phase === 'ITEM_ACTION' || phase === 'PROPOSED' || phase === 'ERROR'}}"
        bindtap="handlePrimaryAction"
      >{{primaryLabel}}</button>
    </view>

    <view class="example-guide" ink:if="{{phase === 'IDLE' && memoryEmpty}}">
      <text class="section-label">直接说一件需要跟进的事</text>
      <text class="example-utterance">“我今晚把测试链接发给小王。”</text>
      <text class="example-utterance">“回头我把资料发给你。”</text>
      <text class="privacy-note">主动唤醒后才处理 · 不持续监听</text>
    </view>

    <view
      class="flow-panel"
      ink:if="{{phase === 'LISTENING' || phase === 'ANALYZING' || phase === 'NEEDS_CLARIFICATION'}}"
    >
      <text class="section-label">刚刚说到</text>
      <text class="transcript" ink:if="{{phase === 'LISTENING'}}">{{liveTranscript || '正在聆听...'}}</text>
      <text class="transcript" ink:else>{{lastTranscript}}</text>
      <view class="question-block" ink:if="{{phase === 'NEEDS_CLARIFICATION'}}">
        <text class="question-label">还需要确认</text>
        <text class="question-text">{{questionText}}</text>
      </view>
      <view class="analysis-track" ink:if="{{phase === 'ANALYZING'}}">
        <view class="analysis-progress"></view>
      </view>
    </view>

    <view class="proposal-panel" ink:if="{{phase === 'PROPOSED'}}">
      <view class="proposal-header">
        <text class="section-label">{{proposalSourceLabel}}</text>
        <text class="source-chip" ink:if="{{fallbackActive}}">降级模式</text>
      </view>
      <view class="field-row"><text class="field-label">负责人</text><text class="field-value">{{proposalOwner}}</text></view>
      <view class="field-row action-row"><text class="field-label">动作</text><text class="field-value field-action">{{proposalAction}}</text></view>
      <view class="field-row"><text class="field-label">对象</text><text class="field-value">{{proposalCounterparty}}</text></view>
      <view class="field-row"><text class="field-label">时间</text><text class="field-value">{{proposalDeadline}}</text></view>
      <text class="confirmation">{{confirmationText}}</text>
    </view>

    <view class="memory-panel" ink:if="{{phase === 'IDLE' || phase === 'TRACKING' || phase === 'IGNORED' || phase === 'BROWSING' || phase === 'ITEM_ACTION'}}">
      <view class="memory-header">
        <text class="section-label">待跟进 · {{activeCount}} 项</text>
        <text class="memory-position" ink:if="{{selectedPositionText}}">{{selectedPositionText}}</text>
        <text class="memory-time" ink:elif="{{memoryEmpty === false}}">更新 {{lastSavedAt}}</text>
      </view>
      <text class="memory-empty" ink:if="{{memoryEmpty}}">还没有待跟进事项</text>
      <view class="memory-list" ink:else>
        <view class="memory-item {{item.selected ? 'memory-item-selected' : ''}}" ink:for="{{memoryItems}}" ink:key="id">
          <text class="memory-marker">{{item.selected ? '>' : '·'}}</text>
          <view class="memory-copy">
            <text class="memory-summary">{{item.summary}}</text>
            <text class="memory-meta">{{item.statusLabel}} · {{item.meta}}</text>
          </view>
        </view>
      </view>
    </view>

    <view class="action-panel" ink:if="{{phase === 'ITEM_ACTION'}}">
      <text class="section-label">处理所选事项</text>
      <view class="action-options">
        <view class="action-option {{item.selected ? 'action-option-selected' : ''}}" ink:for="{{actionItems}}" ink:key="id">
          <text>{{item.selected ? '>' : '·'}} {{item.label}}</text>
        </view>
      </view>
    </view>

    <view class="error-line" ink:if="{{lastError}}">
      <text>{{lastError}}</text>
      <button class="small-button" ink:if="{{phase === 'ERROR'}}" bindtap="loadDemoTranscript">演示输入</button>
    </view>

    <view class="interaction-bar">
      <text class="key-hint">{{interactionHint}}</text>
      <view class="mode-flags">
        <text class="mode-flag" ink:if="{{worldAwarenessReady}}">头势</text>
        <text class="mode-flag" ink:if="{{fallbackActive}}">本地降级</text>
        <text class="mode-flag" ink:if="{{sessionOnly}}">仅会话</text>
        <text class="mode-flag" ink:if="{{undoAvailable}}">可撤销</text>
      </view>
    </view>
  </view>
</page>

<style>
.page {
  box-sizing: border-box;
  width: 100%;
  min-height: 352px;
  padding: 12px 16px;
  display: flex;
  flex-direction: column;
  gap: 8px;
  background-color: var(--color-background);
  color: var(--color-text-primary);
  font-family: sans-serif;
}

.header,
.status-line,
.proposal-header,
.memory-header,
.memory-item,
.field-row,
.interaction-bar,
.mode-flags,
.error-line,
.action-options {
  display: flex;
  flex-direction: row;
  align-items: center;
}

.header,
.proposal-header,
.memory-header,
.interaction-bar,
.error-line {
  justify-content: space-between;
}

.brand {
  display: flex;
  flex-direction: column;
  gap: 1px;
}

.product-name {
  font-size: 22px;
  line-height: 25px;
  font-weight: 500;
  color: var(--color-primary);
}

.slogan,
.section-label,
.question-label,
.field-label,
.memory-time,
.memory-position,
.privacy-note,
.key-hint,
.mode-flag,
.source-chip {
  font-size: 10px;
  line-height: 13px;
  color: var(--color-text-secondary);
}

.slogan {
  font-size: 9px;
  opacity: 0.68;
}

.phase-badge,
.source-chip,
.mode-flag {
  padding: 3px 6px;
  border: 1px solid var(--border-color-default);
  border-radius: 4px;
}

.phase-badge {
  font-size: 11px;
  border-color: var(--border-color-strong);
}

.status-line {
  min-height: 34px;
  gap: 7px;
  padding: 4px 8px;
  border-left: 2px solid var(--border-color-accent);
  border-top: 1px solid var(--border-color-muted);
  border-bottom: 1px solid var(--border-color-muted);
}

.status-marker {
  color: var(--color-primary);
  font-family: monospace;
}

.status-copy {
  flex: 1;
  font-size: 12px;
  line-height: 16px;
}

.primary-button,
.small-button {
  box-sizing: border-box;
  min-height: 30px;
  padding: 4px 9px;
  border: 1px solid var(--border-color-strong);
  border-radius: 4px;
  color: var(--color-primary);
  background-color: var(--color-surface-highlight);
  font-size: 10px;
}

.example-guide,
.flow-panel,
.proposal-panel,
.memory-panel,
.action-panel {
  box-sizing: border-box;
  border: 1px solid var(--border-color-muted);
  border-radius: 6px;
}

.example-guide {
  flex: 1;
  min-height: 116px;
  padding: 12px;
  display: flex;
  flex-direction: column;
  justify-content: center;
  gap: 7px;
  border-style: dashed;
}

.example-utterance {
  font-size: 13px;
  line-height: 17px;
}

.privacy-note {
  margin-top: 3px;
  opacity: 0.72;
}

.flow-panel,
.proposal-panel {
  flex: 1;
  min-height: 176px;
  padding: 12px;
  display: flex;
  flex-direction: column;
}

.proposal-panel {
  border: 2px solid var(--border-color-accent);
  background-color: var(--color-surface-highlight);
}

.transcript {
  flex: 1;
  margin-top: 9px;
  font-size: 15px;
  line-height: 20px;
}

.question-block {
  margin-top: 10px;
  padding: 8px;
  border-left: 2px dashed var(--border-color-strong);
}

.question-text {
  display: block;
  margin-top: 4px;
  font-size: 15px;
  line-height: 20px;
  color: var(--color-primary);
}

.analysis-track {
  height: 2px;
  margin-top: 12px;
  background-color: var(--border-color-muted);
}

.analysis-progress {
  width: 58%;
  height: 2px;
  background-color: var(--color-primary);
  animation: scan 1200ms ease-in-out infinite alternate;
}

@keyframes scan {
  from { transform: translateX(0); }
  to { transform: translateX(70%); }
}

.field-row {
  min-height: 25px;
  border-top: 1px solid var(--border-color-muted);
}

.action-row {
  min-height: 45px;
}

.field-label {
  width: 54px;
}

.field-value {
  flex: 1;
  font-size: 13px;
  line-height: 17px;
}

.field-action {
  font-size: 15px;
  line-height: 19px;
  font-weight: 500;
  color: var(--color-primary);
}

.confirmation {
  margin-top: 6px;
  padding-top: 6px;
  border-top: 1px dashed var(--border-color-strong);
  font-size: 11px;
  line-height: 14px;
}

.memory-panel {
  flex: 1;
  min-height: 100px;
  padding: 8px 10px;
}

.memory-empty {
  display: block;
  margin-top: 14px;
  font-size: 12px;
  color: var(--color-text-secondary);
}

.memory-list {
  margin-top: 4px;
}

.memory-item {
  min-height: 42px;
  gap: 7px;
  padding: 3px 5px;
  border-top: 1px solid var(--border-color-muted);
}

.memory-item-selected {
  border: 1px solid var(--border-color-strong);
  background-color: var(--color-surface-highlight);
}

.memory-marker {
  width: 10px;
  color: var(--color-primary);
  font-family: monospace;
}

.memory-copy {
  flex: 1;
  display: flex;
  flex-direction: column;
  gap: 2px;
}

.memory-summary {
  font-size: 12px;
  line-height: 15px;
}

.memory-meta {
  font-size: 10px;
  line-height: 13px;
  color: var(--color-text-secondary);
}

.action-panel {
  padding: 8px 10px;
}

.action-options {
  margin-top: 6px;
  gap: 8px;
}

.action-option {
  flex: 1;
  padding: 5px 8px;
  border: 1px solid var(--border-color-muted);
  border-radius: 4px;
  font-size: 11px;
}

.action-option-selected {
  border: 2px solid var(--border-color-accent);
  color: var(--color-primary);
  background-color: var(--color-surface-highlight);
}

.error-line {
  gap: 8px;
  padding: 4px 7px;
  border: 1px dashed var(--border-color-strong);
  border-radius: 4px;
  font-size: 10px;
  line-height: 13px;
}

.small-button {
  min-height: 24px;
  flex-shrink: 0;
}

.interaction-bar {
  min-height: 21px;
  gap: 8px;
}

.key-hint {
  flex: 1;
  letter-spacing: 0;
}

.mode-flags {
  gap: 4px;
}

.mode-flag,
.source-chip {
  padding: 2px 5px;
  font-size: 9px;
}
</style>
