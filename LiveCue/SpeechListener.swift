import Foundation
import Combine
import Speech
import AVFoundation
import UIKit

@MainActor
final class SpeechListener: ObservableObject {
    @Published private(set) var isListening = false
    @Published private(set) var isStarting = false
    @Published private(set) var level: Float = 0
    @Published private(set) var transcript: String = ""
    @Published private(set) var message: String? = nil
    @Published private(set) var onDeviceAvailable = false
    @Published private(set) var recognitionMode = "尚未开始"
    @Published private(set) var listeningStartedAt: Date?
    @Published private(set) var lastTranscriptAt: Date?

    var onTranscript: ((String, UUID) -> Void)?
    var onListeningChanged: ((Bool) -> Void)?

    private var sessionID: UUID?
    private var segmentID: UUID?
    private var recognizer: SFSpeechRecognizer?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var engine: AVAudioEngine?
    private var pipe: SpeechAudioPipe?
    private var tapInstalled = false
    private var ownsAudioSession = false
    private var observers: [NSObjectProtocol] = []
    private var engineObserver: NSObjectProtocol?
    private var renewalTask: Task<Void, Never>?
    private var recoveryTask: Task<Void, Never>?
    private var speechPermissionTask: Task<SFSpeechRecognizerAuthorizationStatus, Never>?
    private var microphonePermissionTask: Task<Bool, Never>?
    private var context: [String] = []
    private var allowServer = false
    private var serverFallback = false
    private var requestUsesOnDevice = true
    private var retryCount = 0
    private var requestBegan: TimeInterval = 0
    private var lastText = ""

    private static let serverNotice = "已允许 Apple 在线语音识别，音频可能发送至 Apple。"

    init() {
        onDeviceAvailable = SFSpeechRecognizer(locale: Locale(identifier: "zh-CN"))?
            .supportsOnDeviceRecognition == true
    }

    deinit {
        renewalTask?.cancel()
        recoveryTask?.cancel()
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        if let engineObserver { NotificationCenter.default.removeObserver(engineObserver) }
        pipe?.close()
        engine?.stop()
        if tapInstalled { engine?.inputNode.removeTap(onBus: 0) }
        recognitionTask?.cancel()
        // Normal lifecycle uses stop(); this is defensive cleanup, not a restart.
        if ownsAudioSession {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    func start(allowServerRecognition: Bool = false, contextualStrings: [String] = []) async {
        guard sessionID == nil, !Task.isCancelled else { return }
        guard UIApplication.shared.applicationState == .active else {
            message = "请在应用前台点击开始监听。"
            return
        }
        let id = UUID()
        sessionID = id
        isStarting = true
        message = nil
        transcript = ""
        listeningStartedAt = nil
        lastTranscriptAt = nil
        recognitionMode = "正在准备"
        level = 0
        retryCount = 0
        allowServer = allowServerRecognition
        serverFallback = false
        context = contextualStrings.prefix(100).map { String($0.prefix(100)) }
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        observeSession(id)

        let authorization = await speechPermission()
        guard continueStart(id) else { return }
        guard authorization == .authorized else {
            finish(authorization == .restricted
                ? "语音识别受系统限制，请检查屏幕使用时间或设备管理设置。"
                : "未获准使用语音识别。请在系统设置中允许「随声提词」使用语音识别。")
            return
        }
        recognizer = SFSpeechRecognizer(locale: Locale(identifier: "zh-CN"))
        recognizer?.queue = .main
        onDeviceAvailable = recognizer?.supportsOnDeviceRecognition == true
        guard recognizer != nil else {
            finish("此设备暂不支持普通话语音识别。")
            return
        }
        guard onDeviceAvailable || allowServer else {
            finish("普通话本机识别当前不可用，未发送任何音频。请检查系统语言与识别资源，或明确开启「允许在线识别」后重试。")
            return
        }
        let microphoneGranted = await microphonePermission()
        guard continueStart(id) else { return }
        guard microphoneGranted else {
            finish("未获准使用麦克风。请在系统设置中允许「随声提词」访问麦克风。")
            return
        }
        do { try openCapture(id) }
        catch { recover(from: error, session: id) }
    }

    func stop() { finish(nil) }
    func clearMessage() { message = nil }

    private func continueStart(_ id: UUID) -> Bool {
        // An old permission waiter must never stop a newer start.
        guard sessionID == id else { return false }
        guard !Task.isCancelled else { finish(nil); return false }
        guard UIApplication.shared.applicationState != .background else {
            finish("应用已进入后台，监听已停止。")
            return false
        }
        return true
    }

    private func speechPermission() async -> SFSpeechRecognizerAuthorizationStatus {
        if let pending = speechPermissionTask { return await pending.value }
        let status = SFSpeechRecognizer.authorizationStatus()
        guard status == .notDetermined else { return status }
        // Share a pending OS prompt across stop/start. Only its native callback
        // resumes the continuation; cancellation never tries to resume it again.
        let task = Task<SFSpeechRecognizerAuthorizationStatus, Never> {
            await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
            }
        }
        speechPermissionTask = task
        let result = await task.value
        speechPermissionTask = nil
        return result
    }

    private func microphonePermission() async -> Bool {
        if let pending = microphonePermissionTask { return await pending.value }
        let task = Task<Bool, Never> {
            await withCheckedContinuation { continuation in
                AVAudioApplication.requestRecordPermission { continuation.resume(returning: $0) }
            }
        }
        microphonePermissionTask = task
        let result = await task.value
        microphonePermissionTask = nil
        return result
    }

    private func openCapture(_ id: UUID) throws {
        guard sessionID == id else { return }
        guard UIApplication.shared.applicationState != .background else {
            throw SetupFailure("应用已进入后台，监听已停止。")
        }
        let audioSession = AVAudioSession.sharedInstance()
        try audioSession.setCategory(.record, mode: .measurement, options: [.allowBluetooth])
        try audioSession.setActive(true)
        ownsAudioSession = true

        let newEngine = AVAudioEngine()
        let newPipe = SpeechAudioPipe { [weak self] value in
            guard let self, self.sessionID == id else { return }
            self.level = value
        }
        engine = newEngine
        pipe = newPipe
        let input = newEngine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw SetupFailure("未找到可用的麦克风输入，请检查耳机或音频设备连接后重试。")
        }
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            // Never capture mutable listener state or dispatch audio buffers.
            newPipe.consume(buffer)
        }
        tapInstalled = true
        let engineIdentity = ObjectIdentifier(newEngine)
        engineObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: newEngine, queue: .main
        ) { [weak self] _ in
            DispatchQueue.main.async { [weak self] in
                guard let self, self.sessionID == id,
                      let current = self.engine, ObjectIdentifier(current) == engineIdentity else { return }
                self.recover(from: CaptureChange("音频输入配置发生变化"), session: id)
            }
        }
        newEngine.prepare()
        try newEngine.start()
        try beginRequest(id)
        isStarting = false
        setListening(true)
    }

    private func beginRequest(_ id: UUID) throws {
        guard sessionID == id, let recognizer, let pipe, engine?.isRunning == true else {
            throw SetupFailure("麦克风未就绪，请重新开始监听。")
        }
        onDeviceAvailable = recognizer.supportsOnDeviceRecognition
        requestUsesOnDevice = onDeviceAvailable && !serverFallback
        guard requestUsesOnDevice || allowServer else {
            throw PrivacyFailure()
        }
        if !requestUsesOnDevice && !recognizer.isAvailable {
            throw SetupFailure("Apple 在线语音识别暂不可用，请检查网络后重试。")
        }
        endRequest()
        let segment = UUID()
        segmentID = segment
        requestBegan = ProcessInfo.processInfo.systemUptime
        lastText = ""
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.requiresOnDeviceRecognition = requestUsesOnDevice
        request.taskHint = .dictation
        request.contextualStrings = requestUsesOnDevice ? context : []
        message = requestUsesOnDevice ? nil : Self.serverNotice
        recognitionMode = requestUsesOnDevice ? "设备端普通话" : "Apple 在线普通话"
        recognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
            // Speech callbacks are fenced again on the main actor, including final/error pairs.
            DispatchQueue.main.async { [weak self] in
                self?.received(result, error: error, session: id, segment: segment)
            }
        }
        pipe.setRequest(request)
        renewalTask = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 50_000_000_000) }
            catch { return }
            guard let self, self.sessionID == id, self.segmentID == segment else { return }
            self.renew(session: id, segment: segment)
        }
    }

    private func received(_ result: SFSpeechRecognitionResult?, error: Error?,
                          session id: UUID, segment: UUID) {
        guard sessionID == id, segmentID == segment else { return }
        if let result {
            let text = result.bestTranscription.formattedString
            // Text is never debounced, paced by a timer, or held until final.
            if !text.isEmpty, text != lastText {
                lastText = text
                transcript = text
                lastTranscriptAt = Date()
                onTranscript?(text, segment)
                // The client may synchronously stop from onTranscript.
                guard sessionID == id, segmentID == segment else { return }
            }
        }
        if let error {
            recover(from: error, session: id, recognitionFailed: true)
        } else if result?.isFinal == true {
            renew(session: id, segment: segment)
        }
    }

    private func renew(session id: UUID, segment: UUID) {
        guard sessionID == id, segmentID == segment else { return }
        // An endless stream of immediate finals must not spin the recognizer.
        if ProcessInfo.processInfo.systemUptime - requestBegan < 1 {
            recover(from: SetupFailure("语音识别过早结束"), session: id)
            return
        }
        do { try beginRequest(id) }
        catch { recover(from: error, session: id) }
    }

    private func endRequest() {
        segmentID = nil
        renewalTask?.cancel()
        renewalTask = nil
        pipe?.setRequest(nil)
        let oldTask = recognitionTask
        recognitionTask = nil
        oldTask?.cancel()
    }

    private func recover(from error: Error, session id: UUID, recognitionFailed: Bool = false) {
        guard sessionID == id, recoveryTask == nil else { return }
        if error is PrivacyFailure {
            finish(error.localizedDescription)
            return
        }
        guard UIApplication.shared.applicationState != .background else {
            finish("应用已进入后台，监听已停止。")
            return
        }
        guard SFSpeechRecognizer.authorizationStatus() == .authorized,
              AVAudioApplication.shared.recordPermission == .granted else {
            finish("麦克风或语音识别权限不可用，请在系统设置中检查授权。")
            return
        }
        let detail = Self.describe(error)
        // A small total budget per explicit start, not reset by fleeting success.
        // Route changes share this budget so broken hardware cannot retry forever.
        guard retryCount < 3 else {
            finish("语音监听已停止：\(detail)\n已达到自动重试上限，请检查设备与网络后点击开始。")
            return
        }
        retryCount += 1
        // Only an explicit opt-in permits relaxing the on-device requirement.
        // Route/engine changes say nothing about the speech model's availability.
        if allowServer, requestUsesOnDevice, recognitionFailed {
            serverFallback = true
        }
        tearDownCapture()
        isStarting = true
        let delay = UInt64(1 << (retryCount - 1)) * 500_000_000
        message = "语音监听暂时中断：\(detail)\n正在重试（\(retryCount)/3）。"
            + (serverFallback ? "\n\(Self.serverNotice)" : "")
        recoveryTask = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: delay) }
            catch { return }
            guard let self, self.sessionID == id else { return }
            self.recoveryTask = nil
            do { try self.openCapture(id) }
            catch { self.recover(from: error, session: id) }
        }
        setListening(false)
    }

    private func tearDownCapture() {
        if let engineObserver { NotificationCenter.default.removeObserver(engineObserver) }
        engineObserver = nil
        // Closing the pipe takes the same lock as append; after it returns no
        // in-flight tap can append to a finished or replacement request.
        pipe?.close()
        endRequest()
        engine?.stop()
        if tapInstalled { engine?.inputNode.removeTap(onBus: 0) }
        tapInstalled = false
        engine = nil
        pipe = nil
        level = 0
        if ownsAudioSession {
            do {
                try AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
                ownsAudioSession = false
            } catch {
                message = "麦克风采集已停止，但音频会话释放失败：\(Self.describe(error))"
            }
        }
    }

    private func finish(_ reason: String?) {
        // Invalidate all callbacks before cancellation or changing published state.
        // Keep native errors, but do not leave a cancelled retry looking active.
        if reason == nil, recoveryTask != nil { message = "监听已停止。" }
        sessionID = nil
        recoveryTask?.cancel()
        recoveryTask = nil
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers.removeAll()
        tearDownCapture()
        recognizer = nil
        context = []
        isStarting = false
        if let reason { message = reason }
        setListening(false)
    }

    private func setListening(_ value: Bool) {
        guard isListening != value else { return }
        isListening = value
        if value, listeningStartedAt == nil { listeningStartedAt = Date() }
        onListeningChanged?(value)
    }

    private func observeSession(_ id: UUID) {
        let center = NotificationCenter.default
        for name in [UIApplication.didEnterBackgroundNotification,
                     AVAudioSession.interruptionNotification,
                     AVAudioSession.routeChangeNotification,
                     AVAudioSession.mediaServicesWereLostNotification,
                     AVAudioSession.mediaServicesWereResetNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.sessionID == id else { return }
                    if note.name == UIApplication.didEnterBackgroundNotification {
                        self.finish("应用已进入后台，监听已停止。")
                    } else if note.name == AVAudioSession.interruptionNotification {
                        let value = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? NSNumber)?.uintValue
                        if value == AVAudioSession.InterruptionType.began.rawValue {
                            // Do not unexpectedly reopen the mic after calls/Siri.
                            self.finish("麦克风被电话、Siri 或其他音频中断，监听已停止。结束后请点击开始。")
                        }
                    } else if note.name == AVAudioSession.routeChangeNotification {
                        let value = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? NSNumber)?.uintValue
                        guard let value, let reason = AVAudioSession.RouteChangeReason(rawValue: value),
                              reason != .categoryChange, reason != .override,
                              self.engine != nil else { return }
                        self.recover(from: CaptureChange("麦克风或耳机连接发生变化"), session: id)
                    } else {
                        // Objects from the old media service are invalid; require a fresh tap.
                        self.finish("系统音频服务已重置或暂不可用，监听已停止，请稍后点击开始。")
                    }
                }
            })
        }
    }

    private static func describe(_ error: Error) -> String {
        if error is SetupFailure || error is CaptureChange { return error.localizedDescription }
        let native = error as NSError
        return "\(native.localizedDescription)（\(native.domain)，\(native.code)）"
    }
}

private struct SetupFailure: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

private struct CaptureChange: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

private struct PrivacyFailure: LocalizedError {
    var errorDescription: String? {
        "普通话本机识别当前不可用，已停止监听，未切换到在线识别。请检查系统识别资源，或明确允许在线识别后重试。"
    }
}

/// Owns the request on the audio thread without retaining the listener or buffers.
/// Locking also fences endAudio against an in-flight append; meter delivery has
/// at most one queued main-thread block, even while the UI is busy.
private final class SpeechAudioPipe: @unchecked Sendable {
    private let lock = NSLock()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var closed = false
    private var lastMeterTime: TimeInterval = 0
    private var pendingLevel: Float = 0
    private var meterScheduled = false
    private let onLevel: @MainActor (Float) -> Void

    init(onLevel: @escaping @MainActor (Float) -> Void) {
        self.onLevel = onLevel
    }

    func setRequest(_ newRequest: SFSpeechAudioBufferRecognitionRequest?) {
        lock.lock()
        defer { lock.unlock() }
        guard !closed else { return }
        request?.endAudio()
        request = newRequest
    }

    func close() {
        lock.lock()
        defer { lock.unlock() }
        guard !closed else { return }
        closed = true
        request?.endAudio()
        request = nil
        pendingLevel = 0
    }

    func consume(_ buffer: AVAudioPCMBuffer) {
        // Never wait behind main-thread teardown on a real-time audio callback.
        guard lock.try() else { return }
        guard !closed else { lock.unlock(); return }
        request?.append(buffer)
        let now = ProcessInfo.processInfo.systemUptime
        var enqueue = false
        if now - lastMeterTime >= 0.05 {
            lastMeterTime = now
            pendingLevel = Self.rmsLevel(buffer)
            if !meterScheduled {
                meterScheduled = true
                enqueue = true
            }
        }
        lock.unlock()
        if enqueue {
            DispatchQueue.main.async { [weak self] in self?.deliverLevel() }
        }
    }

    @MainActor
    private func deliverLevel() {
        lock.lock()
        let value = pendingLevel
        let shouldDeliver = !closed
        meterScheduled = false
        lock.unlock()
        if shouldDeliver { onLevel(value) }
    }

    private static func rmsLevel(_ buffer: AVAudioPCMBuffer) -> Float {
        guard let channels = buffer.floatChannelData else { return 0 }
        let frames = Int(buffer.frameLength)
        let count = Int(buffer.format.channelCount)
        guard frames > 0, count > 0 else { return 0 }
        var energy: Double = 0
        if buffer.format.isInterleaved {
            for index in 0..<(frames * count) {
                let sample = Double(channels[0][index])
                energy += sample * sample
            }
        } else {
            for channel in 0..<count {
                for frame in 0..<frames {
                    let sample = Double(channels[channel][frame])
                    energy += sample * sample
                }
            }
        }
        let rms = sqrt(energy / Double(frames * count))
        guard rms.isFinite, rms > 0 else { return 0 }
        // A -60 dB noise floor, not simulated activity or a self-running animation.
        return Float(min(1, max(0, (20 * log10(rms) + 60) / 60)))
    }
}
