# <a name="stardive"></a>![Stardive](docs/images/horizon.jpg)

<p align="center">
  <strong>Tell your iPhone what to do, and watch&nbsp;it&nbsp;happen.</strong>
</p>

<p align="center">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-Apache_2.0-blue?style=flat" alt="Apache 2.0 license"></a>
  <a href="#getting-started"><img src="https://img.shields.io/badge/iOS-27%2B-555?style=flat" alt="iOS 27 or newer"></a>
  <a href="#getting-started"><img src="https://img.shields.io/badge/status-experimental-555?style=flat" alt="Experimental"></a>
</p>

<p align="center">
  <a href="#download-ipas">Download IPAs</a> ·
  <a href="#build-from-source">Build from source</a> ·
  <a href="#models">Models</a> ·
  <a href="#how-it-works">How it works</a> ·
  <a href="#privacy-and-safety">Privacy</a>
</p>

Stardive is a voice agent that runs on your iPhone. Tell it what you want to do and it taps, types and swipes across apps. The Dynamic Island shows what it heard and what it's doing.

## Siri Auto 优化版说明（基于 Stardive 的深度增强 Fork）

本仓库基于 [DanielOu1208/stardive](https://github.com/DanielOu1208/stardive) 进行深度优化，面向中文真机日常使用（实测适配 iPhone 17 Pro / iOS 27），核心改进如下：

### 1. 精准点击、机型适配与第三方输入法防错位
- **原生分辨率与坐标系修正（`vendor/iCTRL`）**：为 Runner 注入 `UILaunchScreen` 避免 320×480 兼容模式缩放；在横竖屏切换时实时校验 `pointSize` 并向触摸合成透传 `interfaceOrientation`；控件框改用 `lround` 四舍五入减少像素截断偏移；允许 1pt 逻辑尺寸舍入误差（适配 iPhone 17 Pro 402×874）。
- **第三方输入法偏移修复**：改进 `SoftKeyboardTyper` 对微信输入法/搜狗/百度/Gboard 等键盘扩展安全区偏移的计算与 `Button` 按键识别，降低打字与点选错位。

### 2. 极速低延迟与按需视觉（VisionPolicy）
- **原子级屏幕读取 `observe`**：在 iCTRL 新增 `observe` RPC（自动协商 `fast_observe` 能力），单次调用即可返回可见控件树、键盘状态与直出 JPEG 截图，跳过 PNG 往返编解码及冗余 OCR/滚动诊断；客户端与服务端加密封包均采用预计算 HMAC 密钥流原地 XOR 加速。
- **按需发图 + 控件树智能裁剪**：新增视觉策略（默认「按需发图」/ 可选「始终发图」/「极速纯文本」）。常规页面仅发送纯文本控件树（超过 90 个节点时优先保留全部可交互控件与原始编号），遇到无控件树、视觉依赖指令或操作恢复时自动附带低体积 JPEG 截图（`quality: 0.42`）。
- **更激进的结算与中文 App 秒开**：优化 `SinglePassSettling`（`0.22s / 0.30s`）与缓存新鲜度；内置常用中文 App Bundle ID 表（微信、美团、美团外卖、支付宝、淘宝、小红书、抖音、高德、滴滴等）0ms 直启，跳过阻塞式在线 App Store 查询；App 冷启动黑屏首帧自动本地重试，并对面容 ID 应用锁场景给出明确提醒避免死循环等待。

### 3. 多步连续批操作（本地串行执行）
- 新增 `tap_text`、`scroll_to_text`、`clear_text`、`open_url`、`double_tap`、`long_press` 动作，并支持多开关连点、连续 `swipe` 翻页及假搜索框自动聚焦恢复（`ensureTextInputReady`）。
- 可预测的跨页流程（例如 `open "美团" → tap_text "外卖" → tap_text "搜索" → type "麻辣烫" → enter`）可在一次模型回复中本地毫秒级连续完成，大幅减少云端往返；若遇意外弹窗或目标缺失则立即安全停止并附带截图交回模型决策。

### 4. 多渠道大模型接入 & 分模型推理深度
- **动作模型支持 4 大渠道**：OpenRouter（扩充多款高性价比模型目录）、OpenAI 官方 API、**ChatGPT 订阅 OAuth 直连（Codex Responses API）**、Google Gemini 官方 API。
- **语音识别扩充**：除 Soniox / Apple Speech / OpenRouter 外，新增 OpenAI（Realtime / 录音转写）与 Gemini 语音识别渠道。
- **分模型推理深度（`ReasoningEffortProfile`）**：按不同模型能力动态展示可选推理深度档位（关闭/极低/低/中/高/超高），并在服务端拒绝不支持档位时自动降级避免 HTTP 400。

### 5. 并行语音监听、智能纠偏、长记忆与防拒答
- **前后台并行 + 智能纠偏（Smart Steer）**：后台执行任务期间前台持续监听，自动忽略“嗯/好的”等语气词；听到“不对/别点/等等”等纠偏词立刻冻结当前动作，完整指令实时注入当前上下文纠正方向。
- **无限步数与长任务自动压缩**：默认移除强制步骤上限（设置中可选不限 / 30 / 60 / 100 步），长任务自动压缩历史步骤并保留跨轮 `SessionMemory` 会话记忆。
- **我的上下文与偏好 + 中文风控门禁**：支持持久化保存常用地址、忌口、预算和个人规则并自动注入 Prompt；放开外卖/购物/打车等已安装 App 的正常操作流程，仅在最终「提交订单 / 立即支付 / 去支付 / 免密支付 / 确认删除」等不可逆中文动作前触发确认倒计时。

### 6. 全中文界面、Siri Auto 图标、常亮与 AI 回复展示
- **全面汉化与品牌焕新**：主界面、设置页、灵动岛、状态文案及 iCTRL 关键视图全面中文化；展示名更新为 **Siri Auto** 并更换极简扁平图标（保留原 Bundle ID 与 `stardive://` URL Scheme 以无缝继承本地配置）。
- **防息屏常亮 & 回复可见性优化**：语音会话期间自动保持屏幕常亮；AI `say` 回复支持 4 种提示方式（灵动岛主动展开 / 顶部通知横幅显示全文 / 两者同时 / 静默），序列化灵动岛更新并保证至少 5 秒停留，同时在主界面新增 AI 回复气泡列表。

---

## Siri Auto v0.3 自主进化版更新说明

在 v0.2 优化版的基础上，v0.3 围绕**长流程自主闭环、本地零延迟脚本/技能沉淀、精细化风控与免看屏交互**完成了 8 项核心升级（全量改动在 `Shared/`、`Widgets/`、`App/`、`Core/` 闭环完成，无需重编 `vendor/iCTRL`）：

1. **灵动岛一键静音 / 恢复收音（「安静干活模式」）**
   - 灵动岛展开态右上角并排提供「静音/恢复麦克风」与「停止」按钮，紧凑态静音时显示琥珀色 `mic.slash.fill` 图标；不打断后台 `AgentLoop` 任务，随时可恢复收音并节省实时转写计费。
   - 设置页可选开启 **「任务执行期间自动静音，完成后恢复收音」**（默认关闭）。
2. **AI 自主闭环能力（Checklist + 工作便签本 + 完工核验 + 卡死自救）**
   - 新增本地元动作 `plan "<分步计划>"`（置顶注入 Prompt）、`note "<关键信息>"`（跨页/跨轮持久化便签，永不裁剪）与 `need_help "<协助事项>"`（遇到面容 ID / 图形验证码 / 短信验证码时暂停并推送带「继续执行 / 停止」按钮的灵动岛与通知横幅）。
   - 放宽单任务步骤历史保留（60 步内原样保留，超长任务仅轻度折叠连续 `swipe`/`wait`，结合 90 节点交互优先控件树精简与 AI 自主便签）；新增轻量完工核验门禁（Verification Gate）与连续 2 步界面无变化自动补截图卡死自救（Stuck Detector）。
3. **本地微型 DSL 脚本引擎（`ScriptEngine`）**
   - AI 可通过 `script { ... }` 输出受限声明式微脚本并在本机零模型延迟直接驱动 iCTRL：支持 `if_exists / else`、`repeat <N>`（上限 30）、`while_exists / while_not_exists ... max <N>`（强制 `max <= 25`）、`wait_until ... timeout <sec>`（上限 15s）、`collect "<tag>"`（采集当前屏文本写入便签本）及全部安全原子操作。
   - 内置 60 步 / 45 秒熔断上限、连续 2 轮循环界面无变化自动中止回交截图、以及命中 `RiskGate` 立即中断进入审批。
4. **可复用技能库（Saved Skills，只读查看 / 开关 / 删除）**
   - AI 可输出 `save_skill "<名称>" "<触发词1|触发词2>"` 沉淀成功流程，主界面完成的任务卡片也提供一键 **「存为技能」**；本地持久化于 `Application Support/SiriAuto/skills.json`。
   - 后续说出或输入触发词时精准高置信匹配已启用技能并零云端思考直跑，界面变化失败时自动平滑切回云端 AI 接管；`SkillsView` 仅提供只读步骤/DSL 预览、启用开关与删除，刻意不提供手写脚本编辑器。
5. **高风险操作「等待手动审批」模式（防过度保守边界）**
   - 设置页安全选项升级为三档：`手动审批（暂停等待确认，推荐）` / `3 秒倒计时自动执行` / `跳过确认直接执行`。
   - 手动审批态下灵动岛与交互式通知横幅同步展示 **「确认执行 / 取消」** 双按钮；同时在 `RiskGate` 与 System Prompt 中明确放行所有可逆中间步骤（打开 App、搜索、选规格、`加入购物车`、`选好了`、`去结算`、`立即购买` 进入订单确认页、点赞收藏等），仅在最终不可逆提交（`立即支付`/`确认支付`/`提交订单`/`免密支付`/`买单`、`发送`/`发布`/`发表`、`确认删除`/`注销`/`清空`）触发确认。
6. **快慢脑双模型分工（Planner + Fast Actor，可选开关）**
   - 设置页可选开启 **「启用双模型分工（大脑规划 + 小脑执行）」**（默认关闭），各自支持独立选择 4 渠道模型与独立推理深度。
   - 复杂多步首轮规划、卡死恢复、脚本异常接管与跨页采集汇总自动路由至 **Planner（规划大脑）**，常规点击/翻页/打字自动走 **Fast Actor（日常执行）**；关闭时 100% 保持单模型行为。
7. **语音播报（TTS）+ AirPods 半双工防回声保护**
   - 基于系统 `AVSpeechSynthesizer` 实现零额外成本的本地中英文高质量语音播报，兼容 `.allowBluetoothHFP` / `.allowBluetoothA2DP` 耳机路由，支持设置 **关闭 / 仅连接耳机时播报 / 始终播报** 与语速调节。
   - 严格半双工防回声：开始播报前立即门控麦克风帧，播报完成后延迟 ~250ms 恢复收音，并严格尊重灵动岛手动静音状态。
8. **侧边操作按钮（Action Button）+ 文字 / 语音双入口**
   - 新增 `AppIntents` 快捷指令：`启动 / 停止 Siri Auto 语音控制`、`向 Siri Auto 发送文字指令`（绑定操作按钮后在任意 App 弹出系统轻量文字框并后台静默执行）、`静音 / 恢复 Siri Auto 麦克风`。
   - 主界面底部新增 **文字指令输入框 + 发送按钮**，无需麦克风权限即可直接连接 iCTRL 执行任务；可在 **「系统设置 → 操作按钮 → 快捷指令 → Siri Auto」** 一键绑定。

### macOS / Xcode 27 打包与全量验证

回到 Mac 后只需执行：

```sh
git pull
tools/package_ipa.sh
```

脚本将自动通过 XcodeGen 重新生成工程、运行单元测试并输出 `release/SiriAuto.ipa`。

---

<table>
  <tr>
    <td width="33%" align="center" valign="top">
      <a href="docs/images/calculator.mp4"><img src="docs/images/calculator.gif" width="100%" alt="Watch Stardive calculate five times five with sound"></a>
      <br><strong>Calculator</strong><br>
      Multiplies 5 by 5 and shows 25.
    </td>
    <td width="33%" align="center" valign="top">
      <a href="docs/images/translate.mp4"><img src="docs/images/translate.gif" width="100%" alt="Watch Stardive use Google Translate with sound"></a>
      <br><strong>Google Translate</strong><br>
      Translates “hello” into Japanese.
    </td>
    <td width="33%" align="center" valign="top">
      <a href="docs/images/chatgpt.mp4"><img src="docs/images/chatgpt.gif" width="100%" alt="Watch Stardive open ChatGPT and draft a question with sound"></a>
      <br><strong>ChatGPT</strong><br>
      Drafts a question about the fastest car sold in Canada.
    </td>
  </tr>
</table>

<p align="center">
  Select a clip for sound ·
  <a href="https://x.com/imnotchalk/status/2133065780858343562">Full demo on X (36s)</a>
</p>

## Features

- **Starts before you finish.** With live transcription, a turn can begin two words into your sentence. Safe steps, like opening an app, run at once; typing and anything risky wait for the whole sentence.
- **Fast.** On an iPhone 15 Pro Max, the first action arrived 0.3 to 0.5 seconds after the model was asked.
- **Acts as the answer streams.** The model replies in plain action lines that run as they arrive, and consecutive taps reach the phone in one request.
- **Interruptible.** Speak to change course. Once transcribed, "stop", "home" and "scroll down" run without calling the action model.
- **A countdown for risky actions.** By default, Stardive gives you three seconds to cancel when it detects a send, post, payment or deletion.
- **Dynamic Island.** What it heard, what it's doing, and a Stop button.
- **No Stardive account.** Your provider keys stay in the iPhone Keychain.

## Getting started

### Download IPAs

To skip compiling, download **both** files from the [latest release](https://github.com/DanielOu1208/stardive/releases/latest):

- [Stardive.ipa](https://github.com/DanielOu1208/stardive/releases/latest/download/Stardive.ipa) is the voice app.
- [iCTRLUITests-Runner.ipa](https://github.com/DanielOu1208/stardive/releases/latest/download/iCTRLUITests-Runner.ipa) reads the screen and performs taps, typing and swipes.

Verify the [checksums](https://github.com/DanielOu1208/stardive/releases/latest/download/SHA256SUMS), then **sign both IPAs with your own Apple account**. The [installation guide](https://github.com/DanielOu1208/stardive/releases/latest/download/INSTALL.md) uses a Mac with Xcode 27 to prepare an iPhone running iOS 27 or later. Windows and Linux setup hasn't been verified.

**Upgrading from beta 1?** Update both apps and relaunch the runner. The typing fix requires the new runner even if the old one still connects.

### Build from source

To build and sign Stardive yourself, you need:

- **A Mac with Xcode 27,** signed in with your Apple ID under Xcode → Settings → Accounts.
- **An iPhone on iOS 27** with Developer Mode on (Settings → Privacy & Security → Developer Mode), connected by cable, unlocked and trusting the Mac. Open Xcode → Window → Devices and Simulators once so Xcode prepares it for development.
- **[XcodeGen](https://github.com/yonaskolb/XcodeGen) and `iproxy`:** `brew install xcodegen libusbmuxd`. The scripts use the Python 3 that comes with Xcode, with no extra packages.
- **An [OpenRouter key](https://openrouter.ai/settings/keys)** for actions and optionally voice input. A [Soniox key](https://console.soniox.com/) is optional. Provider charges apply.

Then:

1. **Get the code.**

   ```sh
   git clone https://github.com/DanielOu1208/stardive.git
   cd stardive
   ```

2. **Install and start the runner,** the on-phone service that performs the touches. Find your connected iPhone's **UDID**. The default `Identifier` column shows a CoreDevice UUID that `iproxy` can't use.

   ```sh
   xcrun devicectl list devices --filter "connectionProperties.transportType == 'wired'" \
     --hide-default-columns --columns Name UDID
   ```

   Replace `<udid>` with your iPhone's UDID and `com.yourname` with your own bundle prefix. Keep using this terminal through step 4. The build finds your signing team in the keychain and downloads about 215 MB the first time.

   ```sh
   export STARDIVE_DEVICE='<udid>'
   cd vendor/iCTRL
   ICTRL_BUNDLE_PREFIX=com.yourname.stardive make ipa
   xcrun devicectl device install app --device "$STARDIVE_DEVICE" iCTRLUITests-Runner.ipa
   xcrun devicectl device process launch --device "$STARDIVE_DEVICE" com.yourname.stardive.ictrl.uitests.xctrunner
   cd ../..
   ```

   On the phone, allow its notifications, and Local Network if asked. If iOS says the developer is untrusted, trust it under Settings → General → VPN & Device Management and launch again.

3. **Connect your Mac to the runner.** Forward the runner port (8200) and the app port (8201) over USB, then pair. Long-press the "Authorization Request" notification on the phone and choose Allow if the fingerprint matches the one in your terminal.

   ```sh
   iproxy -s 127.0.0.1 -u "$STARDIVE_DEVICE" 8200:8200 8201:8201 &
   python3 vendor/iCTRL/Scripts/ictrl_rpc.py --host 127.0.0.1:8200 pair --name my-mac
   ```

   If pairing reports `Connection reset by peer`, check that the runner is running and that `STARDIVE_DEVICE` holds the UDID from step 2. Stop any old `iproxy` jobs on these ports before restarting the forward. Even before pairing, `curl --max-time 5 http://127.0.0.1:8200/whoami` should return a `device_id`.

4. **Sign and install the app.** In `Config/Local.xcconfig`, set `STARDIVE_BUNDLE_PREFIX` to your prefix and `DEVELOPMENT_TEAM` to the team the runner build found.

   ```sh
   cp Config/Local.xcconfig.example Config/Local.xcconfig
   grep DEVELOPMENT_TEAM vendor/iCTRL/Config/Local.xcconfig    # your team
   tools/run_on_phone.sh
   ```

5. **Add your keys on the iPhone.** Open Stardive, tap the Settings gear, then choose **OpenRouter** under **API Keys**. Paste your key, optionally tap **Test Connection**, then tap **Save Key**. Repeat for **Soniox** if you use it. A connection test checks the key with the provider, not your balance or access to a particular model.

   Keys stay in this iPhone’s Keychain. Use **Replace Key** to test a new key before saving it. **Remove Key** deletes the local copy without revoking it at the provider. For debug builds, `tools/push_keys.sh` still accepts `OPENROUTER_API_KEY` and `SONIOX_API_KEY` from your Mac's environment.

6. **Talk.** Choose your [models](#models), close Settings and tap **Talk**. Allow microphone access and approve the app's own pairing request from the runner, then leave the app and speak.

The runner stops when the phone restarts; start it again with the `launch` command from step 2. If the Dynamic Island stays empty, turn on Live Activities under Settings → Apps → Stardive.

## Models

Choose **Actions** and **Voice input** independently in Settings or on the main screen before tapping **Talk**. Stop a session to switch. Stardive remembers both choices on this phone.

**Actions** decides what to tap, type or swipe. With OpenRouter, **Automatic** tries DeepSeek V4.1 Flash, then GPT-6.1 Terra if the first model fails before acting. Tap **Actions** to choose a specific model instead. Search by model or provider and tap a star to pin a favorite.

The picker refreshes OpenRouter's public catalog when opened. Pull down to refresh manually. It shows chat models that accept text and screenshots and return text. Models outside **Recommended** may not follow Stardive's action format or tap accurately. Prices are base input and output rates in US dollars per million tokens, not quotes. Image fees and provider rates can differ. If the catalog is offline, Stardive keeps the last successful list.

**Routing** defaults to **Recommended** unless you already chose a route. DeepSeek tries `modal/fast`, `fireworks/ultrafast`, then `particle-ai/us/fast`. Terra tries `openai/fast`, then `openai`. Other models prefer low latency. Fast tiers can cost more than the catalog's base price.

You can instead choose **Ultra Fast** (ultrafast first, then priority and standard, sorted by latency within each tier), **Fastest response** (lowest latency), **Fastest generation** (highest token throughput), or **Cheapest**. A fast first token doesn't guarantee a fast first tap.

**Provider** lists the selected model's OpenRouter endpoints and prices. Choose one to override routing for that model, or choose **Use routing preference** to reset it. **Reasoning** shows the effort levels the model advertises, with **Off** only when supported. Leave it at the model default to send no override. Lower effort can reduce delay but may affect accuracy. Automatic keeps its own settings for DeepSeek and never passes its provider or effort to the Terra fallback.

| Voice input | When Stardive gets the words |
|---|---|
| Automatic | Streams through Soniox when its key is present, otherwise uses Apple Speech. |
| Soniox Realtime or Apple Speech | As you speak. Apple uses on-device recognition when available. |
| OpenRouter: Scribe v3 Live or Scribe v2 Realtime | As you speak. Requires [Realtime alpha access](https://openrouter.ai/docs/guides/overview/multimodal/realtime). Billing includes silence while connected. |
| OpenRouter: Whisper v3 Turbo, GPT-4o Mini Transcribe, Nova-3 or Scribe v2 | After a pause. Stardive sends a [recorded command](https://openrouter.ai/docs/guides/overview/multimodal/stt) for transcription. Continuous audio over 30 seconds stops the session instead of executing a fragment. |

After-pause models don't start early. A spoken “stop” must also be transcribed, so use **Stop** or **Cancel** in the Dynamic Island when timing matters.

## How it works

The speech recognizer turns your voice into instructions. The loop reads the screen through the runner (a screenshot and a numbered list of what's on it), and a vision model answers with action lines such as `tap 12`, `type "hello"` or `open "Maps"`. The action presets live in [`Presets.swift`](Core/ActionModels/Sources/ActionModels/Presets.swift).

For a simple request like “Open X and create a new post” or “Open the composer” while in X, Stardive looks for one **Compose post** button instead of guessing screen coordinates. If the target is unclear, it refreshes once. It respects your countdown setting, checks that the editor opened and stops there. It never taps **Post** for this request.

Single taps and grouped taps use the same fast runner method. Stardive groups taps only while the layout can still be trusted, such as on a keypad. For screens at least two seconds old it rechecks the targets before tapping. If two nearby coordinate taps leave the controls unchanged outside a keyboard or keypad, Stardive stops before a third attempt.

After stopping Talk, open **Settings → Diagnostics → Recent taps** to inspect up to 20 tap attempts, newest first. Each entry shows the target, coordinates and age of the screen Stardive used. This list stays in memory and can be cleared. A tap attempt is not proof that the app responded.

| Folder | What's in it |
|---|---|
| [`App/`](App), [`Widgets/`](Widgets) | The iPhone app and its Live Activity |
| [`Core/AgentLoop/`](Core/AgentLoop) | The turn logic: early start, interruption, the risk check |
| [`Core/ActionModels/`](Core/ActionModels) | The prompt, the streaming parser and the model presets |
| [`Core/RunnerClient/`](Core/RunnerClient) | The encrypted connection to the runner |
| [`Core/SonioxSpeech/`](Core/SonioxSpeech) | Soniox and OpenRouter speech recognition |
| [`tools/`](tools) | Scripts for running tasks and timing them from a Mac |
| [`vendor/iCTRL/`](vendor/iCTRL) | The on-phone runner |

Each package has its own tests, which run on the Mac without a phone: `cd Core/AgentLoop && swift test`.

## Privacy and safety

- **A model decides the taps.** It can do anything you can do by touching the phone, it makes mistakes, and text on screen can mislead it. The countdown is a check on control names, not a guarantee. Don't leave it unattended.
- **Skip action countdowns** is off by default. In Settings → Safety, accepting the warning removes the cancellation window for all actions, including Return and actions flagged by the model. This applies to future Talk sessions until you turn it off. Stop still interrupts ongoing work, but it cannot undo an action.
- **What leaves the phone:** the selected speech service receives your audio (Soniox, Apple when not on-device, or the transcription provider through OpenRouter). The action model receives the transcript, a screenshot and on-screen text. There is no Stardive server.
- **The runner** gives full control of the phone to whoever holds a paired key. Approve only the pairing requests you started.

## Known limits

- The runner is started from a Mac, and iOS shows an "Automation Running" banner and dims the screen while it's active.
- Everything it hears is an instruction, so people talking nearby will interrupt it.
- No sound cues yet, and a locked phone isn't handled.

## License

Stardive's source code uses the [Apache License 2.0](LICENSE). Touch input and screen reading on the phone are provided by [iCTRL](https://github.com/OpenMinis/iCTRL) by OpenMinis, also Apache 2.0, included in `vendor/iCTRL` with changes for grouped taps and text entry; see [`vendor/VENDORED.md`](vendor/VENDORED.md). Stardive isn't affiliated with or endorsed by OpenAI.
