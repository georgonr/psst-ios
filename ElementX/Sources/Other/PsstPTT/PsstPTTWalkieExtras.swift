//
// PSST (R-2701-IOS A, B, D): the walkie-talkie's extras, kept thin — the logic is in Components/PsstPTT:
//   PsstPTTOwnDevicesLoader     the own devices (GET /devices, POST /keys/query) for the „neoverené zariadenie“ notice
//   PsstPTTSheets               the device list („Overiť“ / „Odhlásiť“) and the hidden „Diagnostika“, as sheets
//   PsstPTTRecordingSender      a recorded transmission → a voice message in the parent room
//   PsstPTTRecordingConverter   the page's / native recorder's recording → 48 kHz mono → Ogg Opus + waveform (off the main actor)
//

import AVFoundation
import CoreMedia
import Foundation
import MatrixRustSDK
import PsstPTT
import SwiftUI
import UIKit

// MARK: - Own devices

@MainActor
enum PsstPTTOwnDevicesLoader {
    struct Result {
        /// All own devices, unverified first.
        var devices: [PsstPTTOwnDevice]
        /// The ones that make encrypted messages fail.
        var blocking: [PsstPTTOwnDevice]
        /// The device list could be read.
        var isLoaded: Bool
    }

    static func load(clientProxy: ClientProxyProtocol, errorDeviceIDs: Set<String>) async -> Result {
        let userID = clientProxy.userID
        let currentDeviceID = clientProxy.deviceID
        var listedData: Data?
        var keysData: Data?
        if let session = PsstPTTService.serverSession(userID: userID) {
            listedData = await fetch(PsstPTTServerRequests.devices(session))
            keysData = await fetch(PsstPTTServerRequests.keysQuery(session, userID: userID))
        }
        let listed = listedData.flatMap { PsstPTTOwnDevices.parseDevices($0) }
        let keys = keysData.flatMap { PsstPTTOwnDevices.parseKeys($0, userID: userID) }
        let devices = PsstPTTOwnDevices.merge(listed: listed ?? [], keys: keys, errorDeviceIDs: errorDeviceIDs, currentDeviceID: currentDeviceID)
        let blocking = PsstPTTOwnDevices.blocking(devices, keys: keys, currentDeviceID: currentDeviceID, errorDeviceIDs: errorDeviceIDs)
        return Result(devices: devices, blocking: blocking, isLoaded: listed != nil)
    }

    private static func fetch(_ request: URLRequest?) async -> Data? {
        guard let request else { return nil }
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200 else {
                MXLog.warning("PSST PTT: own devices request answered HTTP \(status)")
                return nil
            }
            return data
        } catch {
            MXLog.warning("PSST PTT: own devices request failed: \(error.localizedDescription)")
            return nil
        }
    }
}

// MARK: - Sheets

@MainActor
enum PsstPTTSheets {
    @MainActor
    private final class HostBox {
        weak var controller: UIViewController?

        func dismiss() {
            controller?.dismiss(animated: true)
        }
    }

    /// Presents on top of whatever is on screen.
    private static func present(_ view: some View) -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        guard var top = scene?.keyWindow?.rootViewController else {
            MXLog.error("PSST PTT: no window to present on")
            return nil
        }
        while let presented = top.presentedViewController, !presented.isBeingDismissed {
            top = presented
        }
        let host = UIHostingController(rootView: view)
        host.modalPresentationStyle = .pageSheet
        top.present(host, animated: true)
        return host
    }

    /// The notice's device list: the unverified own devices with „Overiť“ and „Odhlásiť“.
    static func showUnsignedDevices() {
        guard let clientProxy = PsstPTTService.shared.userSession?.clientProxy else { return }
        let model = PsstPTTUnsignedDevicesModel()
        let box = HostBox()
        model.onClose = { box.dismiss() }
        model.onReload = { [weak model] in
            guard let model else { return }
            Task { await reload(model, clientProxy: clientProxy) }
        }
        model.onSignOut = { [weak model] device in
            guard let model else { return }
            Task { await signOut(device, model: model, clientProxy: clientProxy) }
        }
        box.controller = present(PsstPTTUnsignedDevicesView(model: model))
        Task { await reload(model, clientProxy: clientProxy) }
    }

    private static func reload(_ model: PsstPTTUnsignedDevicesModel, clientProxy: ClientProxyProtocol) async {
        model.isLoading = true
        let errorDeviceIDs = PsstPTTService.shared.active?.unsignedErrorDeviceIDs ?? []
        let result = await PsstPTTOwnDevicesLoader.load(clientProxy: clientProxy, errorDeviceIDs: errorDeviceIDs)
        model.isLoading = false
        model.devices = result.devices
        model.errorText = result.isLoaded ? nil : pttTr("ptt_unsigned_load_failed")
        PsstPTTService.shared.active?.ownDevicesAudited(result)
    }

    /// „Odhlásiť“: the account page (MAS) that ends that session, in the browser.
    private static func signOut(_ device: PsstPTTOwnDevice, model: PsstPTTUnsignedDevicesModel, clientProxy: ClientProxyProtocol) async {
        guard let accountURL = await clientProxy.accountURL(action: .deviceDelete(deviceId: device.id)),
              let url = PsstPTTOwnDevices.sessionEndURL(from: accountURL, deviceID: device.id) else {
            model.errorText = pttTr("ptt_device_sign_out_failed")
            return
        }
        model.errorText = nil
        UIApplication.shared.open(url, options: [:], completionHandler: nil)
    }

    /// The hidden „Diagnostika“ of the connected walkie-talkie, refreshed every second.
    static func showDiagnostics() {
        guard let active = PsstPTTService.shared.active else { return }
        let model = PsstPTTDiagnosticsModel()
        model.report = active.diagnosticsReport()
        // PSST (R-2701-IOS2 B): the hidden fallback to the web layer, from the next connect.
        model.usesWebEngine = PsstPTTEngine.current() == .web
        model.onEngineChanged = { usesWebEngine in
            PsstPTTEngine.set(usesWebEngine ? .web : .native)
            MXLog.info("PSST PTT: the walkie-talkie engine is now \(usesWebEngine ? "web" : "native") (from the next connect)")
        }
        let box = HostBox()
        let refresh = Task { [weak model] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let current = model else { return }
                if let report = PsstPTTService.shared.active?.diagnosticsReport() {
                    current.report = report
                }
            }
        }
        model.onClose = {
            refresh.cancel()
            box.dismiss()
        }
        box.controller = present(PsstPTTDiagnosticsView(model: model))
    }
}

// MARK: - Recording → voice message

@MainActor
enum PsstPTTRecordingSender {
    enum Outcome {
        case sent
        case discarded
        case failed(String)
    }

    /// Converts the page's recording and sends it into the parent room as a voice message (only an encrypted room).
    static func send(data: Data, fileExtension: String, baseName: String, parentRoomID: String,
                     clientProxy: ClientProxyProtocol) async -> Outcome {
        await send(source: .data(data, fileExtension: fileExtension), baseName: baseName, parentRoomID: parentRoomID, clientProxy: clientProxy)
    }

    /// PSST (R-2701-IOS2 B): the native recorder's file (removed once converted).
    static func send(fileURL: URL, baseName: String, parentRoomID: String, clientProxy: ClientProxyProtocol) async -> Outcome {
        await send(source: .file(fileURL), baseName: baseName, parentRoomID: parentRoomID, clientProxy: clientProxy)
    }

    private static func send(source: PsstPTTRecordingConverter.Source, baseName: String, parentRoomID: String,
                             clientProxy: ClientProxyProtocol) async -> Outcome {
        guard case .joined(let parent) = await clientProxy.roomForIdentifier(parentRoomID) else {
            source.removeFile()
            return .failed("parent room not available")
        }
        guard parent.infoPublisher.value.isEncrypted else {
            source.removeFile()
            return .failed("parent room not encrypted")
        }
        guard let timeline = parent.timeline as? TimelineProxy else {
            source.removeFile()
            return .failed("no timeline")
        }
        let converted: PsstPTTRecordingConverter.Output
        do {
            converted = try await Task.detached(priority: .userInitiated) {
                try await PsstPTTRecordingConverter.convert(source: source, baseName: baseName)
            }.value
        } catch {
            return .failed("conversion: \(error)")
        }
        guard PsstWalkieRecording.shouldSend(duration: converted.duration) else {
            return .discarded
        }
        // Seconds; the SDK writes them as milliseconds into `info.duration` and the MSC1767 audio block (more than 0:
        // from the decoded samples, see PsstWalkieRecording.duration).
        let audioInfo = AudioInfo(duration: converted.duration, size: converted.size, mimetype: "audio/ogg")
        defer { try? FileManager.default.removeItem(at: converted.url) }
        switch await timeline.psstSendVoiceMessage(url: converted.url,
                                                   audioInfo: audioInfo,
                                                   waveform: converted.waveform,
                                                   extraContentJSON: PsstWalkieRecording.extraContentJSON) {
        case .success:
            return .sent
        case .failure(let error):
            return .failed("\(error)")
        }
    }
}

/// The page records AAC in MP4 (fragmented, as MediaRecorder writes it). The app's voice messages are Ogg Opus at
/// 48 kHz mono: decoded here with AVAssetReader (which reads fragmented MP4) into 48 kHz mono samples, written as a
/// plain AAC file, then converted by the app's own AudioConverter. The waveform comes from the same samples.
nonisolated enum PsstPTTRecordingConverter {
    nonisolated struct Output: Sendable {
        let url: URL
        let duration: TimeInterval
        let size: UInt64?
        let waveform: [Float]
    }

    nonisolated enum ConversionError: Error {
        case noAudioTrack
        case readFailed(String)
        case noSamples
        case bufferFailed
    }

    /// PSST (R-2701-IOS2 B): the page's bytes (web engine) or the native recorder's file.
    nonisolated enum Source: Sendable {
        case data(Data, fileExtension: String)
        case file(URL)

        func removeFile() {
            if case .file(let url) = self {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }

    static func convert(data: Data, fileExtension: String, baseName: String) async throws -> Output {
        try await convert(source: .data(data, fileExtension: fileExtension), baseName: baseName)
    }

    static func convert(source: Source, baseName: String) async throws -> Output {
        let directory = URL.temporaryDirectory
            .appending(component: "PsstWalkieRecordings", directoryHint: .isDirectory)
            .appending(component: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let sourceURL: URL
        switch source {
        case .data(let data, let fileExtension):
            sourceURL = directory.appending(component: "page.\(fileExtension)")
            try data.write(to: sourceURL)
        case .file(let url):
            sourceURL = url
        }
        let aacURL = directory.appending(component: "pcm.m4a")
        // The file name is what the chat shows; the `psst-walkie-` prefix marks it (PsstWalkieRecording).
        let oggURL = directory.appending(component: "\(baseName).ogg")
        defer {
            try? FileManager.default.removeItem(at: sourceURL)
            try? FileManager.default.removeItem(at: aacURL)
        }
        let samples = try await decode(sourceURL)
        // PSST (R-2701-IOS2 B): the duration (info.duration, the MSC1767 audio duration) and the waveform both come from
        // the decoded samples of the actual file, so a recording with any audio never reads 0.
        let duration = PsstWalkieRecording.duration(sampleCount: samples.count, sampleRate: PsstWalkieRecording.sampleRate)
        guard duration > 0 else { throw ConversionError.noSamples }
        try writeAAC(samples, to: aacURL)
        try AudioConverter().convertToOpusOgg(sourceURL: aacURL, destinationURL: oggURL)
        let attributes = try? FileManager.default.attributesOfItem(atPath: oggURL.path(percentEncoded: false))
        let size = (attributes?[.size] as? NSNumber)?.uint64Value
        return Output(url: oggURL,
                      duration: duration,
                      size: size,
                      waveform: PsstWalkieRecording.waveform(samples: samples))
    }

    private static func decode(_ url: URL) async throws -> [Float] {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else {
            throw ConversionError.noAudioTrack
        }
        let reader = try AVAssetReader(asset: asset)
        let settings: [String: Any] = [AVFormatIDKey: Int(kAudioFormatLinearPCM),
                                       AVLinearPCMBitDepthKey: 32,
                                       AVLinearPCMIsFloatKey: true,
                                       AVLinearPCMIsBigEndianKey: false,
                                       AVLinearPCMIsNonInterleaved: false,
                                       AVSampleRateKey: PsstWalkieRecording.sampleRate,
                                       AVNumberOfChannelsKey: 1]
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        guard reader.canAdd(output) else {
            throw ConversionError.readFailed("cannot add output")
        }
        reader.add(output)
        guard reader.startReading() else {
            throw ConversionError.readFailed(reader.error?.localizedDescription ?? "start")
        }
        var samples: [Float] = []
        while let sampleBuffer = output.copyNextSampleBuffer() {
            guard let blockBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else { continue }
            let count = CMBlockBufferGetDataLength(blockBuffer) / MemoryLayout<Float>.size
            guard count > 0 else { continue }
            var chunk = [Float](repeating: 0, count: count)
            let status = chunk.withUnsafeMutableBytes { bytes -> OSStatus in
                guard let address = bytes.baseAddress else { return -1 }
                return CMBlockBufferCopyDataBytes(blockBuffer, atOffset: 0, dataLength: count * MemoryLayout<Float>.size, destination: address)
            }
            guard status == kCMBlockBufferNoErr else {
                throw ConversionError.readFailed("block buffer \(status)")
            }
            samples.append(contentsOf: chunk)
        }
        if reader.status == .failed {
            throw ConversionError.readFailed(reader.error?.localizedDescription ?? "read")
        }
        return samples
    }

    private static func writeAAC(_ samples: [Float], to url: URL) throws {
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: PsstWalkieRecording.sampleRate, channels: 1, interleaved: false),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
              let channels = buffer.floatChannelData else {
            throw ConversionError.bufferFailed
        }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { source in
            if let base = source.baseAddress {
                channels[0].update(from: base, count: samples.count)
            }
        }
        let settings: [String: Any] = [AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
                                       AVSampleRateKey: PsstWalkieRecording.sampleRate,
                                       AVNumberOfChannelsKey: 1,
                                       AVEncoderBitRateKey: 64000]
        let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        try file.write(from: buffer)
        file.close()
    }
}
