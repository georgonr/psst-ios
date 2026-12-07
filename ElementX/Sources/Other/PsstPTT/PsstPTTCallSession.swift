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
    enum Event {
        /// The Element Call page loaded and joined the widget API.
        case loaded
        /// Element Call reported its microphone state (it may differ from what was asked).
        case microphoneChanged(isEnabled: Bool)
        /// Element Call closed (hung up from its own UI, or failed).
        case ended
    }

    private let elementCallBaseURL: URL
    private let widgetDriver: ElementCallWidgetDriverProtocol
    private var webView: WKWebView?
    private var url: URL?
    private var cancellables = Set<AnyCancellable>()
    private var isStopped = false

    var onEvent: ((Event) -> Void)?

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
        evaluate(PsstPTTTones.javaScript(tone))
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
