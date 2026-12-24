import ActionModels
import Foundation
import RunnerClient
import SonioxSpeech

/// 将核心层状态、风险提示和错误信息转换为面向用户的简体中文文案。
/// 保留核心包内部英文契约不变，确保所有核心单元测试与协议行为不受影响。
enum L10n {
    static func statusLabel(_ label: String) -> String {
        switch label {
        case "Idle": return "待机"
        case "Starting": return "启动中"
        case "Pairing": return "配对中"
        case "Mic paused": return "麦克风已暂停"
        case "Listening": return "聆听中"
        case "Thinking": return "思考中"
        case "Tapping": return "点击中"
        case "Typing": return "输入中"
        case "Clearing": return "清空中"
        case "Entering": return "提交中"
        case "Scrolling": return "滑动中"
        case "Going Home": return "返回桌面"
        case "Opening Link": return "正在打开链接"
        case "Waiting": return "等待中"
        case "Planning": return "规划中"
        case "Noting": return "记录中"
        case "Needs Help": return "需要协助"
        case "Loading Script": return "加载脚本能力"
        case "Running Script": return "执行脚本中"
        case "Saving Skill": return "保存技能中"
        case "Confirming": return "待确认"
        case "Approval Required": return "待审批"
        case "Answering": return "回答中"
        case "Done": return "已完成"
        case "Stopped": return "已停止"
        case "Cancelled": return "已取消"
        case "Memory Cleared": return "已清除记忆"
        case "Model Error": return "模型错误"
        case "Phone Error": return "设备错误"
        case "Step Limit": return "步骤已达上限"
        default:
            if label.hasPrefix("Opening ") {
                let app = String(label.dropFirst("Opening ".count))
                return "正在打开 \(app)"
            }
            return label
        }
    }

    static func statusDetail(_ detail: String) -> String {
        translateSystemMessage(detail)
    }

    static func describe(_ error: Error) -> String {
        if let runner = error as? RunnerError {
            return describe(runner)
        }
        if let model = error as? ActionModelError {
            return describe(model)
        }
        if let soniox = error as? SonioxError {
            return describe(soniox)
        }
        if let failure = error as? SessionController.Failure {
            return failure.description
        }
        if let chatgpt = error as? ChatGPTAuth.Failure {
            return chatgpt.errorDescription ?? "\(chatgpt)"
        }
        if let speech = error as? SpeechPipeline.Failure {
            return speech.description
        }
        let nsError = error as NSError
        if nsError.domain == NSOSStatusErrorDomain {
            switch nsError.code {
            case 561015905, 561145187, 560557684, 1768841571:
                return "后台麦克风启动被系统拦截：请确认已在系统设置中为 Siri Auto 开启「实时活动（灵动岛）」，并将操作按钮直接绑定为「后台开关语音控制」（若刚重装或强制退出，解锁状态下按一次即可恢复）。"
            case 561017449, 1936290409:
                return "麦克风正被通话、Siri 或其他音频占用，请稍后再试。"
            case 561145203:
                return "当前没有可用的音频输入硬件，请检查麦克风或耳机连接。"
            default:
                break
            }
        }
        let raw = (error as? LocalizedError)?.errorDescription ?? nsError.localizedDescription
        return translateSystemMessage(raw)
    }

    static func describe(_ error: RunnerError) -> String {
        switch error {
        case .notPaired:
            return "尚未与 iCTRL Runner 配对，请先配对并在手机通知中点击“允许”。"
        case .pairingDenied(let message):
            return "手机端拒绝了配对请求：\(message)"
        case .pairingBusy(let seconds, let message):
            return "当前无法配对（\(message)），请 \(seconds) 秒后重试。"
        case .unauthorized(let code, let message):
            return "Runner 拒绝了请求（\(code)）：\(message)"
        case .unreachable(let detail):
            return "无法连接到 iCTRL Runner（请确认 iCTRL 服务已启动）：\(detail)"
        case .rpc(let code, let message):
            return "Runner 返回错误（\(code)）：\(message)"
        case .timeout(let method, let seconds):
            return "Runner 响应 \(method) 超时（\(String(format: "%g", seconds)) 秒），操作可能仍在执行。"
        case .rejected(let status, let code, let message):
            return "Runner 拒绝请求（HTTP \(status)，\(code)）：\(message)"
        case .invalidResponse(let detail):
            return "无法解析 Runner 的响应：\(detail)"
        case .phoneLocked:
            return "手机处于锁屏状态，请先解锁后再打开应用。"
        case .unknownElement(let index, let listed):
            return "屏幕上不存在编号为 \(index) 的元素（上次共识别 \(listed) 个）。"
        case .notAPhoneAction(let action):
            return "操作 \(action) 仅由代理循环处理，无法直接发送给手机。"
        }
    }

    static func describe(_ error: ActionModelError) -> String {
        switch error {
        case .rateLimited(let retryAfter, let message):
            if message.contains("subscription_sharing_usage_limit_exceeded") {
                return "ChatGPT 订阅共享额度已达上限，请在 ChatGPT 设置中查看额度或切换其他模型。"
            }
            let wait = retryAfter.map { "，请 \(Int($0.rounded(.up))) 秒后重试" } ?? ""
            return "请求触发限流（HTTP 429）\(wait)：\(message)"
        case .http(let status, let message):
            return "模型接口错误（HTTP \(status)）：\(message)"
        case .timedOut(let seconds):
            return "模型在 \(Int(seconds)) 秒内未返回完整响应。"
        case .network(let reason):
            return "网络错误：\(reason)"
        case .badReply(let reason):
            return "模型返回格式异常：\(reason)"
        }
    }

    static func describe(_ error: SonioxError) -> String {
        switch error {
        case .refused(let code, let message):
            return "Soniox 拒绝连接（\(code)）：\(message)"
        case .invalidSampleRate(let rate):
            return "采样率无效（\(rate) Hz），必须为正整数。"
        case .alreadyStarted:
            return "语音识别器已启动，请重新开始会话。"
        case .stopped:
            return "在 Soniox 建立连接前，语音识别已停止。"
        case .unreadableMessage(let prefix):
            return "无法解析 Soniox 返回的消息：\(prefix)"
        case .unreachable(let seconds):
            return "已超过 \(seconds) 秒无法连接 Soniox，语音识别已停止。"
        }
    }

    /// 翻译通过字符串传递的系统/核心提示（如 RiskGate 倒计时、TaskFailure 详情、语音流失败原因）。
    static func translateSystemMessage(_ text: String) -> String {
        switch text {
        case "Send with the Return key":
            return "按回车键发送"
        case "Post editor open":
            return "已打开发帖编辑框"
        case "The model returned no actions":
            return "模型未返回任何操作"
        case "Couldn't identify the Compose post button. Open X's Home tab and try again.":
            return "未找到发帖按钮，请先打开 X 的首页后再试。"
        case "Couldn't verify the post editor. Stopped without another tap.":
            return "未能确认发帖编辑框已打开，已停止以避免重复点击。"
        case "The editor didn't open. Stopped before tapping the same button again.":
            return "编辑框未打开，已停止以避免重复点击同一按钮。"
        case "The last taps didn't change the controls. Stopped before tapping there again.":
            return "连续点击未引起界面变化，已停止以避免重复点击。"
        case "Unknown error":
            return "未知错误"
        case "Start a new speech session with 16 kHz audio.":
            return "请使用 16 kHz 音频重新启动语音会话。"
        case "No pause detected for 30 seconds. Try a shorter command in a quieter place.":
            return "连续 30 秒未检测到停顿，请在较安静的环境下说简短一些的指令。"
        case "Transcription fell behind. Start a new session.":
            return "语音转写处理过载，请重新开始会话。"
        case "OpenRouter denied access. Live speech requires Realtime access. Try a non-live model.":
            return "OpenRouter 拒绝访问：实时语音需要 Realtime 权限，请尝试非实时模型。"
        case "OpenRouter returned an invalid transcription.":
            return "OpenRouter 返回了无效的转写结果。"
        case "OpenRouter speech disconnected. Check your connection and model access.":
            return "OpenRouter 语音连接已断开，请检查网络和模型权限。"
        case "Not paired with the iCTRL runner: pair first, then approve the request on the phone.":
            return "尚未与 iCTRL Runner 配对，请先配对并在手机通知中点击“允许”。"
        case "The phone is locked, so no app can be opened until it is unlocked.":
            return "手机处于锁屏状态，请先解锁后再打开应用。"
        case "The recognizer has already started; create a new one to listen again.":
            return "语音识别器已启动，请重新开始会话。"
        case "The recognizer was stopped before Soniox accepted the session.":
            return "在 Soniox 建立连接前，语音识别已停止。"
        default:
            break
        }

        if text.contains("subscription_sharing_usage_limit_exceeded") {
            return "ChatGPT 订阅共享额度已达上限，请在 ChatGPT 设置中查看额度或切换其他模型。"
        }
        if text.hasPrefix("Start a new OpenAI speech session") {
            return "请使用 16 kHz 音频重新启动 OpenAI 语音会话。"
        }
        if text.hasPrefix("OpenAI transcription fell behind") {
            return "OpenAI 语音转写处理过载，请重新开始会话。"
        }
        if text.hasPrefix("OpenAI rejected the API key") {
            return "OpenAI 拒绝了 API 密钥（HTTP 401），请在设置中检查 OpenAI 密钥。"
        }
        if text.hasPrefix("OpenAI denied speech access") {
            return "OpenAI 拒绝语音模型访问（HTTP 403），请检查账号的模型权限。"
        }
        if text.hasPrefix("OpenAI transcription failed (HTTP ") {
            return "OpenAI 语音转写失败：" + String(text.dropFirst("OpenAI transcription failed ".count))
        }
        if text.hasPrefix("OpenAI returned an invalid transcription.") {
            return "OpenAI 返回了无效的转写结果。"
        }
        if text.hasPrefix("OpenAI speech disconnected") {
            return "OpenAI 语音连接已断开，请检查网络和模型权限。"
        }
        if text.hasPrefix("Start a new Gemini speech session") {
            return "请使用 16 kHz 音频重新启动 Gemini 语音会话。"
        }
        if text.hasPrefix("Gemini transcription fell behind") {
            return "Gemini 语音转写处理过载，请重新开始会话。"
        }
        if text.hasPrefix("Gemini rejected the API key") {
            return "Gemini 拒绝了 API 密钥或模型权限，请在设置中检查 Google Gemini 密钥。"
        }
        if text.hasPrefix("Gemini speech rate limit reached") {
            return "Gemini 语音触发免费档限流（HTTP 429），请稍后再试或在 AI Studio 关联 Ultra 每月赠金。"
        }
        if text.hasPrefix("Gemini rejected the speech request") {
            return "Gemini 拒绝了语音请求：" + String(text.dropFirst("Gemini rejected the speech request ".count))
        }
        if text.hasPrefix("Gemini transcription failed") {
            return "Gemini 语音转写失败：" + String(text.dropFirst("Gemini transcription failed ".count))
        }
        if text.hasPrefix("Gemini returned an invalid transcription.") {
            return "Gemini 返回了无效的转写结果。"
        }
        if text.hasPrefix("Gemini Live disconnected") {
            return "Gemini Live 连接已断开，请检查网络与模型权限。"
        }
        if text.hasPrefix("Tap ") {
            return "点击 " + String(text.dropFirst("Tap ".count))
        }
        if text.hasPrefix("Stopped after ") {
            if let range = text.range(of: " model calls without finishing") {
                let count = text[text.index(text.startIndex, offsetBy: "Stopped after ".count)..<range.lowerBound]
                return "已调用模型 \(count) 次仍未完成，已自动停止"
            }
            if let range = text.range(of: " actions without finishing") {
                let count = text[text.index(text.startIndex, offsetBy: "Stopped after ".count)..<range.lowerBound]
                return "已执行 \(count) 步操作仍未完成，已自动停止"
            }
        }
        if text.hasPrefix("OpenRouter transcription failed (HTTP ") {
            let rest = text.dropFirst("OpenRouter transcription failed (HTTP ".count)
            let code = rest.prefix(while: \.isNumber)
            return "OpenRouter 语音转写失败（HTTP \(code)），请检查 API 密钥、余额与模型权限。"
        }
        if text.hasPrefix("Rate limited (HTTP 429)") {
            return text
                .replacingOccurrences(of: "Rate limited (HTTP 429), retry after ", with: "请求触发限流（HTTP 429），请等待 ")
                .replacingOccurrences(of: "Rate limited (HTTP 429): ", with: "请求触发限流（HTTP 429）：")
                .replacingOccurrences(of: " s: ", with: " 秒后重试：")
        }
        if text.hasPrefix("No complete reply within "), text.hasSuffix(" s") {
            let secs = text.dropFirst("No complete reply within ".count).dropLast(2)
            return "模型在 \(secs) 秒内未返回完整响应"
        }
        if text.hasPrefix("Network error: ") {
            return "网络错误：" + String(text.dropFirst("Network error: ".count))
        }
        if text.hasPrefix("Bad reply: ") {
            return "模型返回格式异常：" + String(text.dropFirst("Bad reply: ".count))
        }
        if text.hasPrefix("The iCTRL runner is not reachable: ") {
            return "无法连接到 iCTRL Runner：" + String(text.dropFirst("The iCTRL runner is not reachable: ".count))
        }
        if text.hasPrefix("The runner reported an error ") {
            return "Runner 返回错误" + String(text.dropFirst("The runner reported an error ".count))
        }
        if text.hasPrefix("The runner refused the request ") {
            return "Runner 拒绝了请求" + String(text.dropFirst("The runner refused the request ".count))
        }
        if text.hasPrefix("The runner did not answer ") {
            return "Runner 响应超时：" + String(text.dropFirst("The runner did not answer ".count))
        }
        if text.hasPrefix("The runner's reply could not be read: ") {
            return "无法解析 Runner 的响应：" + String(text.dropFirst("The runner's reply could not be read: ".count))
        }
        if text.hasPrefix("Pairing was denied on the phone: ") {
            return "手机端拒绝了配对请求：" + String(text.dropFirst("Pairing was denied on the phone: ".count))
        }
        if text.hasPrefix("Soniox refused the session ") {
            return "Soniox 拒绝连接" + String(text.dropFirst("Soniox refused the session ".count))
        }
        if text.hasPrefix("Soniox has been unreachable for over ") {
            let rest = text.dropFirst("Soniox has been unreachable for over ".count)
            let secs = rest.prefix(while: \.isNumber)
            return "已超过 \(secs) 秒无法连接 Soniox，语音识别已停止。"
        }
        return text
    }

    static func displayPrice(_ raw: String) -> String {
        raw == "Varies" ? "按量浮动" : raw
    }

    static func displayTier(_ tier: String) -> String {
        switch tier.lowercased() {
        case "default": return "默认"
        case "priority": return "优先"
        case "standard": return "标准"
        case "fast": return "快速"
        case "ultrafast": return "极速"
        case "flex": return "弹性"
        default: return tier.capitalized
        }
    }

    static func effortShortTitle(_ effort: String) -> String {
        switch effort.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "none": return "关闭"
        case "minimal": return "极低"
        case "low": return "低"
        case "medium": return "中"
        case "high": return "高"
        case "xhigh": return "超高"
        case "max": return "最高"
        default: return effort
        }
    }

    static func effortOptionTitle(_ effort: String) -> String {
        switch effort.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "none": return "关闭（不思考 · 最快）"
        case "minimal": return "极低（极速 · 浅思考）"
        case "low": return "低（较快 · 常规推荐）"
        case "medium": return "中（均衡）"
        case "high": return "高（深度推理 · 较慢）"
        case "xhigh": return "超高（极深推理 · 很慢）"
        case "max": return "最高（极限推理 · 最慢）"
        default: return effort
        }
    }

    static func effortSourceTitle(_ source: ReasoningMetadataSource) -> String? {
        switch source {
        case .chatGPTLive: return "ChatGPT 实时目录"
        case .openRouterLive: return "OpenRouter 实时目录"
        case .openRouterCrossReference: return "OpenRouter 目录同步"
        case .builtInProfile: return "内置模型规格"
        case .unsupported: return nil
        }
    }
}
