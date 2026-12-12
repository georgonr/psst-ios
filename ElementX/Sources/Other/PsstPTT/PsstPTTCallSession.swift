//
// PSST (R-2701-IOS2 B): since R-2701-IOS2 only the hidden fallback („Diagnostika“ → „Záložný režim (webová vrstva)“);
// the walkie-talkie runs on the native engine by default (PsstPTTNativeSession.swift).
//
// PSST (R-2701 F): the walkie-talkie's MatrixRTC session — the app's existing Element Call integration (the same embedded
// Element Call web app, widget driver, LiveKit focus and per-participant E2EE as group calls), run in a web view the
// user never sees: audio only, joined quietly (no ring, no lobby, so Element Call starts with the microphone off), and
// muted / unmuted with the widget action `io.element.device_mute` (the one CallKit mute used). The short tones play
// inside the same web view (Web Audio), so the app never touches the audio session itself.
//

import Combine
import EmbeddedElementCall
import Foundation
import MatrixRustSDK
import PsstPTT
import SwiftUI
import WebKit

@MainActor
final class PsstPTTCallSession: NSObject {
    /// PSST (R-2701-IOS2 B): the events both engines share (PsstPTTNativeSession.swift). The page sends `.loaded` when
    /// Element Call joined the widget API, `.ended` when Element Call closed, `.recording` with a recorded transmission.
    typealias Event = PsstPTTMediaEvent

    private let elementCallBaseURL: URL
    private let widgetDriver: ElementCallWidgetDriverProtocol
    private var webView: WKWebView?
    private var url: URL?
    private var cancellables = Set<AnyCancellable>()
    private var isStopped = false

    var onEvent: ((Event) -> Void)?

    /// PSST (R-2701-IOS A): the page's latest two reports (every second; see PsstPTTPageScript).
    private(set) var stats: PsstPTTPageStats?
    private(set) var previousStats: PsstPTTPageStats?

    init?(roomProxy: JoinedRoomProxyProtocol, clientProxy: ClientProxyProtocol, elementCallBaseURL: URL) {
        guard let deviceID = clientProxy.deviceID else {
            MXLog.error("PSST PTT: no device ID for the walkie-talkie session")
            return nil
        }
        self.elementCallBaseURL = elementCallBaseURL
        widgetDriver = roomProxy.elementCallWidgetDriver(deviceID: deviceID)
        super.init()
        // Joining an existing call never rings the room; with the lobby skipped Element Call joins muted.
        (widgetDriver as? ElementCallWidgetDriver)?.psstIntentOverride = .joinExisting
    }

    /// Builds the widget, loads Element Call into a 1×1 web view behind the app's window and joins the session.
    func start(in window: UIWindow?) async -> Bool {
        widgetDriver.messagePublisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] message in
                self?.evaluate("postMessage(\(message), '*')")
            }
            .store(in: &cancellables)

        widgetDriver.actions
            .receive(on: DispatchQueue.main)
            .sink { [weak self] action in
                switch action {
                case .callEnded:
                    self?.onEvent?(.ended)
                case .mediaStateChanged(let audioEnabled, _):
                    self?.onEvent?(.microphoneChanged(isEnabled: audioEnabled))
                }
            }
            .store(in: &cancellables)

        let rageshakeURL: String? = nil
        switch await widgetDriver.start(baseURL: elementCallBaseURL,
                                        clientID: InfoPlistReader.main.bundleIdentifier,
                                        colorScheme: .dark,
                                        voiceOnly: true,
                                        rageshakeURL: rageshakeURL,
                                        analyticsConfiguration: nil) {
        case .success(let url):
            guard !isStopped else { return false }
            self.url = url
            load(url, in: window)
            return true
        case .failure(let error):
            MXLog.error("PSST PTT: starting the Element Call widget failed: \(error)")
            return false
        }
    }

    /// Mutes or unmutes the published microphone track; the camera always stays off.
    func setMicrophoneEnabled(_ isEnabled: Bool) {
        let message = ElementCallWidgetMessage(direction: .toWidget,
                                               action: .mediaState,
                                               data: .init(audioEnabled: isEnabled, videoEnabled: false),
                                               widgetId: widgetDriver.widgetID)
        post(message)
    }

    func play(_ tone: PsstPTTTone) {
        guard PsstPTTPreferences.soundsEnabled() else { return } // PSST (WALKIE-FIX 27.01.0): „Zvukové signály“
        evaluate(PsstPTTTones.javaScript(tone))
    }

    // MARK: PSST (R-2701-IOS A, D): audio help, recording

    /// WebKit's own state of the page's microphone capture: none / active / muted.
    var microphoneCaptureStateText: String {
        guard let webView else { return "no page" }
        switch webView.microphoneCaptureState {
        case .none: return "none"
        case .active: return "active"
        case .muted: return "muted"
        @unknown default: return "unknown"
        }
    }

    /// While this device transmits, a capture WebKit muted (e.g. interrupted when the system activated the audio
    /// session) is set back to active. Returns whether it had to.
    func ensureMicrophoneCaptureActive() -> Bool {
        guard let webView, webView.microphoneCaptureState == .muted else { return false }
        webView.setMicrophoneCaptureState(.active, completionHandler: nil)
        return true
    }

    /// Resumes the page's suspended / interrupted audio (AudioContexts, paused remote <audio> elements).
    func resumeAudio() {
        evaluate(PsstPTTPageScript.resumeAudio)
    }

    /// Records the microphone track the page sends, from now until ``stopRecording(id:)``.
    func startRecording(id: Int) {
        evaluate(PsstPTTPageScript.startRecording(id: id))
    }

    func stopRecording(id: Int) {
        evaluate(PsstPTTPageScript.stopRecording(id: id))
    }

    /// Hangs up (leaving the MatrixRTC session) and removes the web view.
    func stop() {
        guard !isStopped else { return }
        isStopped = true
        setMicrophoneEnabled(false)
        // The host's hang-up request to Element Call, then the same message the call screen posts when it ends a call.
        post(ElementCallWidgetMessage(direction: .toWidget, action: .hangup, widgetId: widgetDriver.widgetID))
        post(ElementCallWidgetMessage(direction: .fromWidget, action: .hangup, widgetId: widgetDriver.widgetID))
        onEvent = nil
        // Give the hang-up a moment to leave the MatrixRTC session (through the widget driver) before the page goes.
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            cancellables.removeAll()
            webView?.removeFromSuperview()
            webView = nil
        }
    }

    // MARK: - Private

    private func load(_ url: URL, in window: UIWindow?) {
        let configuration = WKWebViewConfiguration()
        let userContentController = WKUserContentController()
        CallScreenJavaScriptMessageName.allCases.forEach {
            userContentController.add(PsstPTTScriptMessageHandler(self), name: $0.rawValue)
        }
        configuration.preferences.setValue(true, forKey: "allowFileAccessFromFileURLs")
        configuration.userContentController = userContentController
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = []
        let appName = InfoPlistReader.main.bundleDisplayName
        configuration.applicationNameForUserAgent = configuration.applicationNameForUserAgent.map { "\($0) \(appName)" } ?? appName
        let script = WKUserScript(source: CallScreenJavaScriptMessageName.allCasesInjectionScript, injectionTime: .atDocumentEnd, forMainFrameOnly: false)
        configuration.userContentController.addUserScript(script)
        // PSST (R-2701-IOS A, D): before Element Call's own code runs — the diagnostics and the recording.
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains(Self.fakeMicrophoneArgument) {
            MXLog.warning("PSST PTT: using the simulator's fake microphone (test tone)")
            configuration.userContentController.addUserScript(WKUserScript(source: Self.fakeMicrophoneScript, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        }
        #endif
        configuration.userContentController.addUserScript(WKUserScript(source: PsstPTTPageScript.source, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        for name in [PsstPTTPageScript.statsHandler, PsstPTTPageScript.recordingHandler] {
            userContentController.add(PsstPTTScriptMessageHandler(self), name: name)
        }

        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 1, height: 1), configuration: configuration)
        webView.uiDelegate = self
        webView.navigationDelegate = self
        webView.isUserInteractionEnabled = false
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.accessibilityElementsHidden = true
        // In the window (WebKit throttles pages that are not), behind everything the user sees.
        window?.insertSubview(webView, at: 0)
        self.webView = webView

        if url.isFileURL {
            webView.loadFileURL(url, allowingReadAccessTo: EmbeddedElementCall.bundle.bundleURL)
        } else {
            webView.load(URLRequest(url: url))
        }
    }

    fileprivate func received(_ message: WKScriptMessage) {
        if message.name == PsstPTTPageScript.statsHandler {
            if let body = message.body as? String, let report = PsstPTTPageStats(json: body) {
                previousStats = stats
                stats = report
            }
            return
        }
        if message.name == PsstPTTPageScript.recordingHandler {
            if let body = message.body as? String, let file = PsstWalkieRecording.PageFile(json: body) {
                onEvent?(.recording(file))
            }
            return
        }
        guard let handler = CallScreenJavaScriptMessageName(rawValue: message.name) else { return }
        switch handler {
        case .widgetAction:
            guard let body = message.body as? String else { return }
            if let decoded = try? DecodedWidgetMessage.decode(message: body) {
                if decoded.hasLoaded {
                    onEvent?(.loaded)
                }
                // Element Call's answer to our own mute request is not for the SDK's widget driver.
                if decoded.api == ElementCallWidgetMessage.Direction.toWidget.rawValue,
                   decoded.action == ElementCallWidgetMessage.Action.mediaState.rawValue {
                    return
                }
            }
            Task { await widgetDriver.handleMessage(body) }
        case .forwardLogs:
            guard let body = message.body as? [String: String], let text = body["message"] else { return }
            if body["level"] == "error" {
                MXLog.error("PSST PTT [ElementCall]: \(text)")
            } else if body["level"] == "warn" {
                MXLog.warning("PSST PTT [ElementCall]: \(text)")
            }
        case .showNativeOutputDevicePicker, .onOutputDeviceSelect, .onBackButtonPressed, .onPipMediaOrientationUpdate:
            break
        }
    }

    private func post(_ message: ElementCallWidgetMessage) {
        guard let data = try? JSONEncoder().encode(message), let json = String(data: data, encoding: .utf8) else {
            MXLog.error("PSST PTT: could not encode a widget message")
            return
        }
        evaluate("postMessage(\(json), '*')")
    }

    private func evaluate(_ script: String) {
        // The completion-handler variant: the script may evaluate to nothing, which the async variant can't take.
        webView?.evaluateJavaScript(script) { _, error in
            if let error {
                MXLog.warning("PSST PTT: script evaluation failed: \(error.localizedDescription)")
            }
        }
    }
}

#if DEBUG && targetEnvironment(simulator)
// MARK: - Simulator test microphone

extension PsstPTTCallSession {
    /// Launch argument of a debug build on the simulator: the page gets a 440 Hz tone instead of the microphone, so a
    /// test can check that audio leaves the app. Never compiled into a device or release build.
    static let fakeMicrophoneArgument = "-PsstPTTFakeMicrophone"

    static let fakeMicrophoneScript = #"""
    (function () {
      var md = navigator.mediaDevices;
      if (!md || !md.getUserMedia || md.__psstFake) { return; }
      var original = md.getUserMedia.bind(md);
      md.__psstFake = true;
      md.getUserMedia = function (constraints) {
        if (!constraints || !constraints.audio || constraints.video) { return original(constraints); }
        var Ctx = window.AudioContext || window.webkitAudioContext;
        var ctx = new Ctx();
        var osc = ctx.createOscillator();
        osc.frequency.value = 440;
        var gain = ctx.createGain();
        gain.gain.value = 0.2;
        var dest = ctx.createMediaStreamDestination();
        osc.connect(gain);
        gain.connect(dest);
        osc.start();
        if (ctx.state !== 'running') { ctx.resume(); }
        return Promise.resolve(dest.stream);
      };
    })();
    """#
}
#endif

// MARK: - WKUIDelegate, WKNavigationDelegate

extension PsstPTTCallSession: WKUIDelegate, WKNavigationDelegate {
    func webView(_ webView: WKWebView, decideMediaCapturePermissionsFor origin: WKSecurityOrigin, initiatedBy frame: WKFrameInfo, type: WKMediaCaptureType) async -> WKPermissionDecision {
        // Like the call screen: only the embedded Element Call (or the call's own host), and only the microphone.
        guard origin.protocol == "file" || origin.host == url?.host else { return .deny }
        return type == .camera ? .deny : .grant
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let navigationURL = navigationAction.request.url, let url else { return .cancel }
        if navigationURL.scheme == url.scheme, navigationURL.host == url.host {
            return .allow
        }
        if let targetFrame = navigationAction.targetFrame, !targetFrame.isMainFrame {
            return .allow
        }
        return .cancel
    }
}

/// Avoids a retain cycle between the web view's configuration and the session.
private final class PsstPTTScriptMessageHandler: NSObject, WKScriptMessageHandler {
    private weak var session: PsstPTTCallSession?

    init(_ session: PsstPTTCallSession) {
        self.session = session
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        session?.received(message)
    }
}
