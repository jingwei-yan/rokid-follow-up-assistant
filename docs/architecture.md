# Architecture

## 目标

跟进助手把不稳定能力包在确定性的状态机外层：模型负责语义判断，JavaScript 负责权限、状态、校验、确认、持久化和降级。模型不能直接写 Memory。

## 运行时分层

```text
Rokid inputs
  ├─ Enter / GlobalHook
  ├─ ArrowUp / ArrowDown
  ├─ Backspace
  ├─ Voice Wakeup
  └─ Head Gesture (optional)
          │
          ▼
Ink page state machine
  ├─ ASR lifecycle + timeout
  ├─ LanguageModel lifecycle + timeout
  ├─ proposal confirmation gate
  ├─ item selection/action menu
  └─ undo snapshot
          │
          ├──────────────┐
          ▼              ▼
LanguageModel       Local fallback
  semantic decision   conservative capture
          └──────┬───────┘
                 ▼
        normalized proposal
                 ▼
          explicit confirm
                 ▼
            wx Storage
```

## 状态

```text
IDLE / TRACKING
  ├─ main key → LISTENING → ANALYZING
  │                            ├─ IGNORE → IGNORED
  │                            ├─ ASK → NEEDS_CLARIFICATION → LISTENING
  │                            └─ PROPOSE / UPDATE → PROPOSED
  │                                                     ├─ confirm → TRACKING
  │                                                     └─ reject → IDLE / TRACKING
  └─ swipe → BROWSING → ITEM_ACTION → PROPOSED
```

`PROPOSED` 是唯一允许进入 Memory mutation 的入口。创建、完成和删除共用同一个确认门。

## 模型边界

模型输出先经过 `normalizeDecision()`：

- 只接受 `IGNORE / ASK / PROPOSE / UPDATE`。
- 置信度过低降级为 `ASK`。
- `PROPOSE` 缺负责人、动作或时间时降级为 `ASK`。
- `UPDATE` 必须匹配一个真实的未完成事项。
- 模型返回的确认文案不影响实际状态机权限。

## 本地降级

`buildQuickCaptureDecision()` 不是第二个模型，只是一个保守兜底：

- 需要显式动作词。
- 从有限的中文表达中识别负责人和时间提示。
- 缺字段继续追问。
- 没有明确动作时返回 `IGNORE`。
- 生成的提案标记为 `local-fallback`。

它的目标是模型短暂不可用时不丢失一条明确安排，而不是理解任意自然语言。

## 数据一致性

- Storage key 保持 `commit-lens.commitments.v1`，兼容比赛版数据。
- 每次 mutation 前保留内存快照。
- Storage 失败时 UI 标记 `sessionOnly`，不会谎报持久化成功。
- 8 秒撤销恢复完整快照并再次尝试写入 Storage。

## 生命周期

`onHide` / `onUnload` 清理：

- ASR timeout
- speech-end grace timer
- clarification timer
- LanguageModel Session
- SpeechRecognition Session
- World Awareness

从后台返回后重新检测能力并启用 World Awareness。

