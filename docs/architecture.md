# 从语音输入到本地事项

[项目首页](../README.md) · [验证清单](testing.md) · [领域逻辑](../lib/domain.js) · [Ink 页面](../pages/index/index.ink)

应用有两种入口。语音入口从本轮话语判断意图，浏览入口直接选中已有事项。两条路径最终都把变更交给佩戴者确认。

```mermaid
flowchart TD
  Listen["主键或语音唤醒"] --> ASR["单次中文识别"]
  ASR -->|取得文本| Analyze["模型判断或本地规则"]
  ASR -->|失败| Retry["提示重试或选择演示输入"]
  Analyze -->|IGNORE| Skip["无需跟进"]
  Analyze -->|ASK| Ask["显示问题并尝试播报"]
  Ask -->|补充回答| ASR
  Analyze -->|PROPOSE 或 UPDATE| Review["核对提案"]
  Browse["滑动选择已有事项"] --> Menu["选择完成或删除"]
  Menu --> Review
  Review -->|取消| Keep["保留原列表"]
  Review -->|确认| Apply["保存旧快照并修改列表"]
  Apply --> Save["尝试写入本地存储"]
  Apply -->|8 秒内撤销| Undo["恢复旧快照"]
  Undo --> Save
```

## 在哪里做决定

| 入口 | 实际行为 |
| --- | --- |
| `consumeTranscript` → `buildPrompt` | 合并本轮原话、补充回答、当前时间和最多 5 条待跟进记录。时间以 ISO 字符串传递 |
| `extractJson` → `normalizeDecision` | 解析模型输出。未知决策转为追问。除 `IGNORE` 外，置信度低于 0.55 的决策也转为追问 |
| `PROPOSE` | 检查负责人、动作和时间是否齐全。对象允许为空。时间按文本保存，不触发日历或定时任务 |
| `UPDATE` | 只允许将状态为 `pending` 的已知 `targetId` 标为完成。展示字段取自命中的记录。未知目标会触发追问 |
| `buildQuickCaptureDecision` | 模型不可用、请求超时或解析失败时，按中文动作词、负责人和时间提示生成本地结果。可以忽略、追问或提议新增 |
| `showMutationProposal` | 从界面选中具体记录后，生成完成或删除提案。删除仅从操作菜单发起 |

模型的 `confidence` 是输出字段，0.55 是应用采用的判断阈值。通过校验仍然可能选错一条真实存在的记录，所以界面会展示具体内容并等待确认。

## 写入、撤销与恢复

`confirmProposal` 保留原列表用于撤销，[applyProposal](../lib/commitments.js) 在确认时再次核对目标并返回新列表。若初次读取失败，本次会话不再覆盖原存储。`saveCommitments` 使用 `commit-lens.commitments.v1` 写入最多 30 条记录。新增放在最前面，超过上限时移除末尾记录。写入失败后，当前页面仍可看到改动，并标记「仅会话」。

`undoLastMutation` 在 8 秒窗口内恢复最近一次快照，并再次尝试写入。下一次修改会替换快照，隐藏页面也会清除撤销状态。模型不能调用这些写入函数。

## 设备时序

| 参数 | 当前实现 | 验证时关注 |
| --- | --- | --- |
| 语音识别 | [createCapture](../lib/recognition.js) 在 9 秒无识别活动时请求停止，语音结束后留 650 毫秒等待结果。停止后再等最多 9 秒 | 长停顿、尾音和无结果重试 |
| 追问 | 播报成功时延迟 2.6 秒再听，否则延迟 0.9 秒 | 固定延迟可能与实际播报时长不一致 |
| 模型 | [startAnalysis](../lib/analysis.js) 为能力检查、会话创建和模型请求合计预留 12 秒 | 分别检查初始化失败和请求超时 |
| 头部手势 | 同类交互共用 1 秒去抖间隔，在浏览、操作菜单和待确认三个状态响应 | 重复点头不可连续跨越多个步骤 |

页面隐藏或卸载时释放识别、模型会话和手势监听并清理定时器。重新显示后再检查宿主能力。
