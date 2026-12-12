import Foundation
import AVFoundation
import Speech
import Capacitor

private final class SpeechRecognitionState: @unchecked Sendable {
    var finished = false
}

/**
 Native voice recorder.

 The deployed web UI is loaded over plain HTTP, where getUserMedia() is not
 available (insecure context). The page calls this plugin instead and receives
 a base64 AAC/M4A payload that can be posted to the existing transcription API.

 JS surface (injected by Capacitor into the remote page as well):
   window.Capacitor.Plugins.VoiceRecorder.isSupported()
   window.Capacitor.Plugins.VoiceRecorder.start()
   window.Capacitor.Plugins.VoiceRecorder.stop()   -> { base64, mimeType }
   window.Capacitor.Plugins.VoiceRecorder.cancel()
 */
@objc(VoiceRecorderPlugin)
public class VoiceRecorderPlugin: CAPPlugin, CAPBridgedPlugin {
    public let identifier = "VoiceRecorderPlugin"
    public let jsName = "VoiceRecorder"
    public let pluginMethods: [CAPPluginMethod] = [
        CAPPluginMethod(name: "isSupported", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "start", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "stop", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "cancel", returnType: CAPPluginReturnPromise)
    ]

    private var audioRecorder: AVAudioRecorder?
    private var recordingURL: URL?
    private var speechRecognizer: SFSpeechRecognizer?
    private var speechTask: SFSpeechRecognitionTask?

    // MARK: - Plugin methods

    @objc func isSupported(_ call: CAPPluginCall) {
        call.resolve(["supported": true])
    }

    @objc func start(_ call: CAPPluginCall) {
        DispatchQueue.main.async {
            guard self.audioRecorder == nil else {
                call.reject("录音已在进行中")
                return
            }
            self.requestMicrophonePermission { granted in
                guard granted else {
                    call.reject("未获得麦克风权限，请在系统设置中允许 My Claude 访问麦克风")
                    return
                }
                self.beginRecording(call)
            }
        }
    }

    @objc func stop(_ call: CAPPluginCall) {
        DispatchQueue.main.async {
            guard let recorder = self.audioRecorder, let fileURL = self.recordingURL else {
                call.reject("当前没有正在进行的录音")
                return
            }
            recorder.stop()
            self.audioRecorder = nil
            self.recordingURL = nil
            self.deactivateSession()

            // Recognize with iOS Speech first: the server-side SiliconFlow
            // round-trip measured ~23.5 s, while Apple's Speech framework
            // finishes a short clip in about a second. Keep the base64
            // fallback for devices/locales where Speech is unavailable or
            // denied.
            let data = try? Data(contentsOf: fileURL)
            self.transcribeWithSpeech(fileURL: fileURL) { text in
                try? FileManager.default.removeItem(at: fileURL)
                // Keep base64 for older web bundles that do not read `text`
                // yet; newer bundles prefer `text` and skip the server.
                var payload: [String: Any] = ["mimeType": "audio/mp4"]
                if let data {
                    payload["base64"] = data.base64EncodedString()
                }
                if let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    payload["text"] = text
                }
                guard payload["base64"] != nil || payload["text"] != nil else {
                    call.reject("读取录音文件失败")
                    return
                }
                call.resolve(payload)
            }
        }
    }

    @objc func cancel(_ call: CAPPluginCall) {
        DispatchQueue.main.async {
            self.audioRecorder?.stop()
            self.audioRecorder = nil
            self.speechTask?.cancel()
            self.speechTask = nil
            self.speechRecognizer = nil
            if let fileURL = self.recordingURL {
                try? FileManager.default.removeItem(at: fileURL)
            }
            self.recordingURL = nil
            self.deactivateSession()
            call.resolve(["cancelled": true])
        }
    }

    // MARK: - Recording

    private func requestMicrophonePermission(_ completion: @escaping (Bool) -> Void) {
        let session = AVAudioSession.sharedInstance()
        switch session.recordPermission {
        case .granted:
            completion(true)
        case .denied:
            completion(false)
        case .undetermined:
            session.requestRecordPermission { granted in
                DispatchQueue.main.async {
                    completion(granted)
                }
            }
        @unknown default:
            completion(false)
        }
    }

    private func beginRecording(_ call: CAPPluginCall) {
        speechTask?.cancel()
        speechTask = nil
        speechRecognizer = nil
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker])
            try session.setActive(true)
        } catch {
            call.reject("无法启用录音会话：\(error.localizedDescription)")
            return
        }

        let fileURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("voice-\(UUID().uuidString).m4a")
        // 16 kHz mono AAC keeps the clip small enough to post as base64.
        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
            AVSampleRateKey: 16000.0,
            AVNumberOfChannelsKey: 1,
            AVEncoderAudioQualityKey: AVAudioQuality.medium.rawValue
        ]

        do {
            let recorder = try AVAudioRecorder(url: fileURL, settings: settings)
            guard recorder.record() else {
                try? session.setActive(false, options: .notifyOthersOnDeactivation)
                try? FileManager.default.removeItem(at: fileURL)
                call.reject("无法开始录音")
                return
            }
            self.audioRecorder = recorder
            self.recordingURL = fileURL
            call.resolve(["started": true])
        } catch {
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
            try? FileManager.default.removeItem(at: fileURL)
            call.reject("无法初始化录音器：\(error.localizedDescription)")
        }
    }

    private func transcribeWithSpeech(fileURL: URL, completion: @escaping (String?) -> Void) {
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "zh-CN")) else {
            completion(nil)
            return
        }
        speechRecognizer = recognizer
        SFSpeechRecognizer.requestAuthorization { status in
            DispatchQueue.main.async {
                guard status == .authorized, recognizer.isAvailable else {
                    self.speechTask = nil
                    self.speechRecognizer = nil
                    completion(nil)
                    return
                }
                let request = SFSpeechURLRecognitionRequest(url: fileURL)
                request.shouldReportPartialResults = false
                request.taskHint = .dictation
                let state = SpeechRecognitionState()
                let finish: (String?) -> Void = { text in
                    DispatchQueue.main.async {
                        guard !state.finished else { return }
                        state.finished = true
                        self.speechTask = nil
                        self.speechRecognizer = nil
                        completion(text)
                    }
                }
                self.speechTask = recognizer.recognitionTask(with: request) { result, error in
                    if let result, result.isFinal {
                        finish(result.bestTranscription.formattedString)
                    } else if error != nil {
                        finish(nil)
                    }
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 8.0) {
                    if !state.finished {
                        self.speechTask?.cancel()
                        finish(nil)
                    }
                }
            }
        }
    }

    private func deactivateSession() {
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}
