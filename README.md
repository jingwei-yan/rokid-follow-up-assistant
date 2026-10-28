# 跟进助手

面向线下面对面交流的随身跟进智能体。交流结束后，佩戴者主动说出刚形成的后续安排，Agent 判断是否需要跟进、补齐关键信息，并在确认后保存为可浏览、可完成、可删除和可撤销的本地事项。

> 对外产品名称统一为「跟进助手」。`rokid-follow-up-assistant` 仅作为 GitHub/npm 等场景下的 ASCII 技术标识，不是第二个产品名。

它不持续监听谈话，也不是一个普通语音待办：核心体验发生在用户双手仍被占用、又不想打断现场交流去操作手机的十几秒内。

## 为什么是眼镜

- 交流刚结束时上下文最完整，但掏手机记录会打断现场节奏。
- 主键启动一次短时聆听，说完自动进入 Agent 流程。
- 镜腿上下滑浏览事项，HUD 始终高亮当前目标，避免误操作“最近一条”。
- 主键/返回键是可靠主路径；宿主支持时，点头确认、摇头取消。
- 澄清问题通过 TTS + HUD 同时反馈，用户不必持续盯屏。

## Agent Loop

```text
主动唤醒
→ 一次短时 ASR
→ 结合已有待跟进状态进行判断
→ 忽略 / 追问 / 提案 / 状态更新
→ 用户显式确认
→ 本地 Memory 写入
→ 镜腿浏览、完成、删除或撤销
```

模型不会直接修改数据。所有新增、完成和删除都先生成提案，只有用户确认后才调用本地 Memory 工具。

## 眼镜端操作

| 状态 | 操作 | 结果 |
| --- | --- | --- |
| 空闲 | 主键 | 开始一次短时聆听 |
| 聆听中 | 自然说完 | 自动结束 ASR 并进入分析 |
| 待补充 | 等待 TTS 后直接回答 | 自动完成澄清 |
| 待确认 | 主键或点头 | 新增、完成或删除 |
| 待确认 | 返回键或摇头 | 取消提案，不修改数据 |
| 空闲/待跟进 | 上下滑镜腿 | 浏览并高亮未完成事项 |
| 浏览中 | 主键或点头 | 打开“标记完成 / 删除事项” |
| 刚完成修改 | 8 秒内按返回 | 撤销刚刚的修改 |

头部手势是渐进增强，不是核心流程依赖。收不到 World Awareness 事件时，主键和返回键仍能完成全部操作。

## 分层兜底

| 失败点 | 行为 |
| --- | --- |
| ASR 没有结果 | 不调用模型、不写入数据，允许重新聆听 |
| ASR 不可用 | 显示明确错误，并提供仅用于验证 Agent 流程的演示输入 |
| LanguageModel 超时/不可用 | 12 秒后切换本地快速暂存规则 |
| 模型输出无法解析 | 保留原话，进入显式标记的降级提案或继续追问 |
| 本地规则不确定 | 不编造字段，只追问负责人或时间 |
| Storage 写入失败 | 保留本次会话状态，并显示“仅会话” |
| TTS 不可用 | 继续依赖 HUD 文本，不阻断流程 |
| 头部手势不可用 | 回退到主键/返回键 |
| 误完成或误删除 | 8 秒内返回撤销 |

## 技术栈

- JavaScript
- Rokid AIUI / Ink 单文件页面
- `SpeechRecognition`
- `LanguageModel`
- `wx Storage`
- `wx.speech.playTTS`
- Page World Awareness / `onHeadGesture`

没有自建后端、外部数据库或第三方模型 API。

## 项目结构

```text
.
├── AGENTS.md                 # Agent 身份、触发条件、工具和失败规则
├── app.js                    # 应用生命周期
├── app.json                  # AIUI 页面注册
├── lib/
│   └── domain.js             # 决策校验、本地降级、Memory 视图和手势分类
├── pages/index/index.ink     # HUD、ASR、模型调用、状态机和眼镜交互
├── tests/domain.test.js      # 不依赖眼镜的确定性逻辑测试
└── docs/
    ├── architecture.md
    └── testing.md
```

## 本地开发

要求：Node.js 20+。

```bash
npm install
npm test
npm run pack
```

打包输出：

```text
../follow-up-assistant-v2.0.0.aix
```

将 `.aix` 上传到 AIUI Studio，绑定智能体后更新到 Rokid Glasses。World Awareness 需要支持 AIUI v0.16 能力的宿主；不可用时不会影响按键主流程。

## 最小验证话术

信息完整：

```text
我今晚把测试链接发给小王，明天下午一起验证眼镜端效果。
```

需要澄清：

```text
回头我把资料发给小王。
```

Agent 应追问具体时间。回答：

```text
今天晚上八点前。
```

普通评价：

```text
这个产品看起来挺不错。
```

Agent 应判断为无需跟进，不创建事项。

## 已知限制

- 不在后台持续监听，也不会自动从旁人对话中抽取承诺。
- 本地降级规则只覆盖明确负责人、动作和常见中文时间表达，不等价于 LanguageModel。
- 不提供后台提醒、日历同步、联系人解析或跨设备同步。
- 头部手势的实际事件投递取决于眼镜型号和 AIUI Host 版本。
- HUD 只展示少量当前事项；它是快速捕获与处理界面，不是完整项目管理器。

## 隐私原则

- 原始录音和完整 ASR 转写不持久化。
- 未经确认，不新增、完成或删除事项。
- 本地降级结果明确标注，不伪装成高置信度 AI 判断。

## 参考资料

- [Rokid AIUI](https://js.rokid.com/AIUI)
- [AIUI 官方仓库](https://github.com/jsar-project/AIUI)
- [AIUI Developer Skill](https://github.com/jsar-project/AIUI/tree/main/skills/aiui-dev)
- [AIUI Samples](https://github.com/jsar-project/AIUI/tree/main/samples)
