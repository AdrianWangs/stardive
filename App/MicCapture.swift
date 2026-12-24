import AVFoundation
import SonioxSpeech

/// Both recognizers share this input path so an audio route change rebuilds either tap.
final class MicCapture {
    static let outputSampleRate: Double = 16_000

    enum Output {
        case native((AVAudioPCMBuffer) -> Void)
        case pcm16(@Sendable (Data) -> Void)
        case meterOnly
    }

    struct SessionProfile: Equatable {
        let category: AVAudioSession.Category
        let mode: AVAudioSession.Mode
        let options: AVAudioSession.CategoryOptions
        let useVoiceProcessing: Bool
    }

    static let voiceProcessingProfile = SessionProfile(
        category: .playAndRecord,
        mode: .voiceChat,
        options: [.mixWithOthers, .defaultToSpeaker, .allowBluetoothHFP],
        useVoiceProcessing: true
    )

    static let playAndRecordMixable = SessionProfile(
        category: .playAndRecord,
        mode: .default,
        options: [.mixWithOthers, .defaultToSpeaker, .allowBluetoothHFP, .allowBluetoothA2DP],
        useVoiceProcessing: false
    )

    static let playAndRecordExclusive = SessionProfile(
        category: .playAndRecord,
        mode: .default,
        options: [.defaultToSpeaker, .allowBluetoothHFP, .allowBluetoothA2DP],
        useVoiceProcessing: false
    )

    // `.record` only permits `.allowBluetoothHFP` (never `.mixWithOthers`, `.defaultToSpeaker`, or `.allowBluetoothA2DP`).
    static let recordBluetooth = SessionProfile(
        category: .record,
        mode: .default,
        options: [.allowBluetoothHFP],
        useVoiceProcessing: false
    )

    static let recordBare = SessionProfile(
        category: .record,
        mode: .default,
        options: [],
        useVoiceProcessing: false
    )

    /// Ordered `AVAudioSession` profiles for starting microphone capture.
    /// In background `AudioRecordingIntent` contexts (`preferRecordOnly == true`), `.record`
    /// starts input-only audio without requesting playback permission (`!pla` / 561015905).
    static func candidateProfiles(voiceProcessing: Bool, preferRecordOnly: Bool) -> [SessionProfile] {
        if preferRecordOnly {
            return [recordBluetooth, recordBare, playAndRecordExclusive, playAndRecordMixable]
        }
        var profiles: [SessionProfile] = []
        if voiceProcessing {
            profiles.append(voiceProcessingProfile)
        }
        profiles.append(contentsOf: [playAndRecordMixable, recordBluetooth, recordBare])
        return profiles
    }

    private(set) var engine: AVAudioEngine?
    private let lock = NSLock()
    private var activeTap: Tap?
    private var buffers = 0
    private var latestLevel: Float = 0
    private var gateMuted = false
    private var voiceProcessingActive = false

    /// Monotonic across tap replacements, so the monitor can detect a stalled replacement.
    var stats: (buffers: Int, level: Float) {
        lock.lock(); defer { lock.unlock() }
        return (buffers, gateMuted ? 0 : latestLevel)
    }

    /// True while audio capture is running.
    var isRunning: Bool { engine != nil }

    /// True when Apple hardware Voice Processing I/O (AEC + noise suppression) is active on the current engine.
    var isVoiceProcessingActive: Bool {
        lock.withLock { voiceProcessingActive }
    }

    /// Mutes or unmutes forwarding audio frames to the active speech recognizer without tearing down
    /// the background audio engine. Safe to call from any thread.
    func setGateMuted(_ muted: Bool) {
        let tap = lock.withLock { () -> Tap? in
            gateMuted = muted
            if muted { latestLevel = 0 }
            return activeTap
        }
        tap?.setMuted(muted)
    }

    /// Replaces the current audio output consumer while keeping the existing AVAudioEngine active.
    /// Returns false if the engine is not running yet (caller should invoke `start(_:)`).
    @discardableResult
    func setOutput(_ output: Output) -> Bool {
        let tap = lock.withLock { activeTap }
        guard engine != nil, let tap else { return false }
        tap.setOutput(output)
        return true
    }

    func start(_ output: Output = .meterOnly, voiceProcessing: Bool = false, preferRecordOnly: Bool = false) throws {
        guard engine == nil else {
            setOutput(output)
            return
        }
        let profiles = Self.candidateProfiles(voiceProcessing: voiceProcessing, preferRecordOnly: preferRecordOnly)
        var lastError: Error?
        for profile in profiles {
            do {
                try startEngine(output: output, profile: profile)
                return
            } catch {
                lastError = error
                stop()
                try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            }
        }
        throw lastError ?? MicError.noInput
    }

    private func startEngine(output: Output, profile: SessionProfile) throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(profile.category, mode: profile.mode, options: profile.options)
        try session.setActive(true)

        let localEngine = AVAudioEngine()
        var vpActive = false
        do {
            let input = localEngine.inputNode
            if profile.useVoiceProcessing {
                try input.setVoiceProcessingEnabled(true)
                input.voiceProcessingOtherAudioDuckingConfiguration =
                    AVAudioVoiceProcessingOtherAudioDuckingConfiguration(
                        enableAdvancedDucking: false,
                        duckingLevel: .min
                    )
                vpActive = input.isVoiceProcessingEnabled
            }
            let format = input.outputFormat(forBus: 0)
            guard format.sampleRate > 0,
                  format.channelCount >= 1,
                  format.channelCount <= 2,
                  format.commonFormat == .pcmFormatFloat32,
                  !format.isInterleaved else {
                throw MicError.noInput
            }
            let initiallyMuted = lock.withLock { gateMuted }
            let tap = Tap(output: output, sampleRate: format.sampleRate, muted: initiallyMuted)
            let size: AVAudioFrameCount = if case .native = output { 1024 } else { 2048 }
            try input.installAudioTap(onBus: 0, bufferSize: size, format: format) { [weak self] buffer, _ in
                guard let self, let level = tap.receive(buffer) else { return }
                self.lock.withLock {
                    self.buffers += 1
                    self.latestLevel = self.gateMuted ? 0 : level
                }
            }
            localEngine.prepare()
            try localEngine.start()
            lock.withLock {
                activeTap = tap
                voiceProcessingActive = vpActive
            }
            self.engine = localEngine
        } catch {
            localEngine.inputNode.removeTap(onBus: 0)
            localEngine.stop()
            if localEngine.inputNode.isVoiceProcessingEnabled {
                try? localEngine.inputNode.setVoiceProcessingEnabled(false)
            }
            lock.withLock {
                activeTap = nil
                voiceProcessingActive = false
            }
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
            throw error
        }
    }

    func stop() {
        lock.withLock {
            activeTap = nil
            latestLevel = 0
            voiceProcessingActive = false
        }
        guard let engine else { return }
        self.engine = nil
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        if engine.inputNode.isVoiceProcessingEnabled {
            try? engine.inputNode.setVoiceProcessingEnabled(false)
        }
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private enum MicError: LocalizedError {
        case noInput
        var errorDescription: String? { "当前没有可用的麦克风输入设备。" }
    }

    // One tap owns one converter; state transitions synchronize through `tapLock`.
    final class Tap: @unchecked Sendable {
        private let tapLock = NSLock()
        private let sampleRate: Double
        private var output: Output
        private var muted: Bool
        private var converter: PCM16Converter?

        init(output: Output, sampleRate: Double, muted: Bool = false) {
            self.sampleRate = sampleRate
            self.output = output
            self.muted = muted
            if case .pcm16 = output {
                converter = PCM16Converter(inputSampleRate: sampleRate, outputSampleRate: MicCapture.outputSampleRate)
            }
        }

        func setMuted(_ muted: Bool) {
            tapLock.withLock { self.muted = muted }
        }

        func setOutput(_ newOutput: Output) {
            tapLock.withLock {
                self.output = newOutput
                if case .pcm16 = newOutput {
                    if converter == nil {
                        converter = PCM16Converter(inputSampleRate: sampleRate, outputSampleRate: MicCapture.outputSampleRate)
                    }
                } else {
                    converter = nil
                }
            }
        }

        func receive(_ buffer: AVReadOnlyAudioPCMBuffer) -> Float? {
            guard buffer.frameLength > 0, case .float(let channel) = buffer.channelData(0) else { return nil }
            return channel.withUnsafeBufferPointer { samples in
                enum DispatchPayload {
                    case pcm16(@Sendable (Data) -> Void, Data)
                    case native((AVAudioPCMBuffer) -> Void)
                    case none
                }
                let (isMuted, payload): (Bool, DispatchPayload) = tapLock.withLock {
                    if muted { return (true, .none) }
                    switch output {
                    case .pcm16(let send):
                        if let data = converter?.convert(samples) {
                            return (false, .pcm16(send, data))
                        }
                        return (false, .none)
                    case .native(let send):
                        return (false, .native(send))
                    case .meterOnly:
                        return (false, .none)
                    }
                }
                if isMuted { return 0 }
                var sum: Float = 0
                for sample in samples { sum += sample * sample }
                switch payload {
                case .pcm16(let send, let data): send(data)
                case .native(let send): send(AVAudioPCMBuffer(copying: buffer))
                case .none: break
                }
                return min(1, (sum / Float(samples.count)).squareRoot() * 8)
            }
        }
    }
}
