# 跟进助手

中文 · [English](docs/README.en.md) · [架构与状态机](docs/architecture.md) · [测试与真机检查](docs/testing.md) · [更新记录](CHANGELOG.md)

**一款为 Rokid 智能眼镜设计的中文语音跟进助手。** 面对面沟通结束后，按下主键说出刚约好的事。眼镜会显示谁、在什么时间、为谁做什么。缺少信息时会追问，确认后才保存。之后可以滑动镜腿浏览事项，标记完成或删除。

应用按需启动一次短时聆听。主要操作可以用主键、返回键和镜腿滑动完成，支持头部手势的宿主还可以用点头或摇头回应。

| 核对提案 | 确认后查看待跟进列表 |
| --- | --- |
| ![眼镜界面列出负责人、动作、对象和时间，标明本地降级](docs/images/propose.png) | ![确认后出现一条待跟进事项，并提示八秒内可以撤销](docs/images/saved.png) |

*画面来自 AIX 网页预览。预览环境未接入语音识别和语言模型，使用应用内置的「演示输入」和本地规则。*

## 一次跟进如何形成

> 佩戴者说「我回头把资料发给小王。」

应用识别出负责人和动作，但「回头」缺少具体时间。本地规则会追问时间。补充「今晚」后，界面进入待确认状态。此时按返回键，列表保持不变。按主键确认，事项才进入列表。

| 当前状态 | 可执行的操作 |
| --- | --- |
| 空闲或查看列表 | 按主键开始聆听，自然说完后进入分析 |
| 等待补充 | 看屏幕或听播报，继续回答，也可以按主键立即回答 |
| 等待确认 | 主键确认，返回键取消。可选点头或摇头 |
| 浏览事项 | 上下滑选中具体事项，主键打开操作菜单 |
| 操作菜单 | 上下滑选择完成或删除，主键生成提案，再次确认后生效 |
| 刚完成修改 | 8 秒内按返回键撤销最近一次修改 |

## 技术栈与职责

| 层次 | 技术 | 项目实现 |
| --- | --- | --- |
| 界面与输入 | Rokid AIUI、Ink、JavaScript | 在 480 × 352 的目标视口中切换聆听、提案、列表和操作菜单。列表最多显示三条，并保持选中项可见 |
| 语音与手势 | `SpeechRecognition`、`wx.speech.playTTS`、World Awareness | 控制中文短时识别、追问播报、手势去抖和按键回退 |
| 语义判断 | 宿主 `LanguageModel`、本地 JavaScript 规则 | 构造上下文，解析四类决策，校验缺失字段和更新目标。模型请求超时或响应无法解析时走本地规则 |
| 事项管理 | `wx.getStorageSync`、`wx.setStorageSync` | 确认后写入，保留最近一次修改前的快照。写入失败时标记「仅会话」 |
| 开发与验证 | Node.js 20+、`node:test`、AIX CLI 0.8.2、GitHub Actions | 在电脑上测试领域逻辑、生成应用包。仓库 CI 运行单元测试并打包 |

宿主提供语音、语言模型、设备事件和存储接口。项目负责决定何时调用、如何验证结果、何时允许用户修改事项。应用没有自建后端或数据库。

## 在电脑上运行

在仓库根目录执行以下命令。只验证中文提取规则和状态判断时，运行 `npm test` 即可。

```sh
npm ci
npm test
npm run pack
npx --no-install aix preview ../follow-up-assistant-v2.0.0.aix --html-out ../preview.html
```

打包文件位于项目上级目录。打开 `../preview.html` 查看界面，预览器需要加载 Ink Web SDK。若语音识别不可用，触发一次聆听后点击「演示输入」，即可检查提案、确认与撤销。完整的语音、手势和显示效果需要在 AIUI Studio 和目标眼镜上验证，详见[检查清单](docs/testing.md)。

<details>
<summary>不接眼镜，复现上面的追问和提案</summary>

```sh
node --input-type=module <<'JS'
import { buildQuickCaptureDecision as decide } from './lib/domain.js'
const text = '我回头把资料发给小王'
console.log(decide(text).missingFields)
console.log(decide(text, '今晚').decision)
JS
```

第一行输出 `[ '时间' ]`，第二行输出 `PROPOSE`。这段代码只计算提案，没有调用存储接口。

</details>

## 维护入口

- [app.json](app.json) 注册页面，[app.js](app.js) 处理应用生命周期。
- [pages/index/index.ink](pages/index/index.ink) 处理硬件输入、会话、状态切换、确认和屏幕渲染。
- [语音识别](lib/recognition.js) 和 [模型会话](lib/analysis.js) 管理超时、取消和异常回退。[事项变更](lib/commitments.js) 在确认时核对目标，保留修改前的列表用于撤销。
- [lib/domain.js](lib/domain.js) 定义提示词、决策校验、中文降级规则、列表窗口和手势分类。
- [tests/domain.test.js](tests/domain.test.js) 覆盖可独立运行的规则。[架构说明](docs/architecture.md) 标出了容易混淆的决策与写入边界。

## 数据与使用边界

应用最多保留 30 条记录。调用宿主模型时，提示词包含本轮话语、补充回答和最多 5 条待跟进事项。应用不保存录音文件。本地快速暂存会把原话作为动作内容，确认后这段文字会随事项一起保存。宿主如何处理语音和模型请求取决于运行环境。

当前版本只管理本地事项，不提供后台定时提醒、日历同步、联系人解析或跨设备同步。

[Rokid AIUI](https://js.rokid.com/AIUI) · [AIUI 示例](https://github.com/jsar-project/AIUI/tree/main/samples)
