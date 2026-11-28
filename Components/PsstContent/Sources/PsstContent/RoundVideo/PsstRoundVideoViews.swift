// PSST (L2c): round video — the circular player bubble in the timeline and the recorder screen.
import AVFoundation
import SwiftUI

// MARK: - Player layer

/// AVPlayerLayer with aspect fill (the circle clips it).
struct PsstPlayerLayerView: View {
    let player: AVPlayer

    var body: some View {
        Representable(player: player)
    }

    #if os(iOS)
    struct Representable: UIViewRepresentable {
        let player: AVPlayer
        final class LayerView: UIView {
            override class var layerClass: AnyClass { AVPlayerLayer.self }
            var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer } // swiftlint:disable:this force_cast
        }

        func makeUIView(context: Context) -> LayerView {
            let view = LayerView()
            view.playerLayer.videoGravity = .resizeAspectFill
            view.playerLayer.player = player
            return view
        }

        func updateUIView(_ view: LayerView, context: Context) { view.playerLayer.player = player }
    }
    #else
    struct Representable: NSViewRepresentable {
        let player: AVPlayer
        func makeNSView(context: Context) -> NSView {
            let view = NSView()
            view.wantsLayer = true
            let layer = AVPlayerLayer(player: player)
            layer.videoGravity = .resizeAspectFill
            view.layer = layer
            return view
        }

        func updateNSView(_ view: NSView, context: Context) { (view.layer as? AVPlayerLayer)?.player = player }
    }
    #endif
}

// MARK: - Bubble

/// Playback state of one round video bubble. Loading the (decrypted) file is delegated to the app.
@MainActor
final class PsstRoundVideoPlayback: ObservableObject {
    enum State: Equatable { case idle, loading, playing, paused, failed }

    @Published var state: State = .idle
    @Published var progress: Double = 0
    private(set) var player: AVPlayer?
    private var observer: Any?
    private var endObserver: NSObjectProtocol?

    func toggle(load: @escaping () async -> URL?) {
        switch state {
        case .idle, .failed:
            state = .loading
            Task {
                guard let url = await load() else {
                    state = .failed
                    return
                }
                play(url: url)
            }
        case .loading:
            break
        case .playing:
            player?.pause()
            state = .paused
        case .paused:
            player?.play()
            state = .playing
        }
    }

    private func play(url: URL) {
        let player = AVPlayer(url: url)
        self.player = player
        observer = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 20), queue: .main) { [weak self, weak player] time in
            MainActor.assumeIsolated {
                guard let self, let duration = player?.currentItem?.duration.seconds, duration.isFinite, duration > 0 else { return }
                self.progress = min(1, time.seconds / duration)
            }
        }
        endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: player.currentItem, queue: .main) { [weak self, weak player] _ in
            MainActor.assumeIsolated {
                player?.seek(to: .zero)
                self?.progress = 0
                self?.state = .paused
            }
        }
        player.play()
        state = .playing
    }

    func stop() {
        player?.pause()
        if let observer { player?.removeTimeObserver(observer) }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        observer = nil
        endObserver = nil
        player = nil
        if state != .failed { state = .idle }
        progress = 0
    }
}

/// Round video in the timeline: thumbnail in a circle; tap plays inline with sound, tap again pauses.
public struct PsstRoundVideoBubble<Thumbnail: View>: View {
    let duration: TimeInterval
    let diameter: CGFloat
    let thumbnail: Thumbnail
    let loadVideo: () async -> URL?

    @StateObject private var playback = PsstRoundVideoPlayback()

    public init(duration: TimeInterval, diameter: CGFloat = 220,
                loadVideo: @escaping () async -> URL?, @ViewBuilder thumbnail: () -> Thumbnail) {
        self.duration = duration
        self.diameter = diameter
        self.loadVideo = loadVideo
        self.thumbnail = thumbnail()
    }

    public var body: some View {
        ZStack {
            thumbnail
                .frame(width: diameter, height: diameter)
            if let player = playback.player {
                PsstPlayerLayerView(player: player)
                    .frame(width: diameter, height: diameter)
            }
            overlay
        }
        .frame(width: diameter, height: diameter)
        .clipShape(Circle())
        .overlay {
            Circle()
                .trim(from: 0, to: playback.progress)
                .stroke(Color.white.opacity(0.9), style: StrokeStyle(lineWidth: 4, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .padding(2)
        }
        .overlay(alignment: .bottom) {
            Text(PsstContentFormat.duration(duration))
                .font(.caption2.monospacedDigit().weight(.semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Capsule().fill(Color.black.opacity(0.45)))
                .padding(.bottom, 10)
        }
        .contentShape(Circle())
        .onTapGesture { playback.toggle(load: loadVideo) }
        .onDisappear { playback.stop() }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(psstContentTr("psst_round_video"))
        .accessibilityValue(PsstContentFormat.duration(duration))
        .accessibilityAddTraits(.isButton)
    }

    @ViewBuilder
    private var overlay: some View {
        switch playback.state {
        case .idle, .paused:
            Image(systemName: "play.fill")
                .font(.title)
                .foregroundStyle(.white)
                .padding(16)
                .background(Circle().fill(Color.black.opacity(0.35)))
        case .loading:
            ProgressView()
                .tint(.white)
                .padding(16)
                .background(Circle().fill(Color.black.opacity(0.35)))
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.title2)
                .foregroundStyle(.white)
                .padding(16)
                .background(Circle().fill(Color.black.opacity(0.35)))
        case .playing:
            EmptyView()
        }
    }
}

/// Neutral thumbnail placeholder (also used by the gallery).
public struct PsstRoundVideoPlaceholder: View {
    public init() { }
    public var body: some View {
        LinearGradient(colors: [Color(red: 0.25, green: 0.45, blue: 0.75), Color(red: 0.55, green: 0.3, blue: 0.7)],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
            .overlay { Image(systemName: "person.fill").font(.system(size: 64)).foregroundStyle(.white.opacity(0.6)) }
    }
}

// MARK: - Recorder screen

public struct PsstRoundVideoRecorderScreen: View {
    @ObservedObject var model: PsstRoundVideoRecorderModel
    let onCancel: () -> Void
    let onSend: (PsstRoundVideoFile) -> Void

    @State private var previewPlayer: AVPlayer?
    @State private var loopObserver: NSObjectProtocol?

    public init(model: PsstRoundVideoRecorderModel, onCancel: @escaping () -> Void, onSend: @escaping (PsstRoundVideoFile) -> Void) {
        self.model = model
        self.onCancel = onCancel
        self.onSend = onSend
    }

    private let diameter: CGFloat = 300

    public var body: some View {
        VStack(spacing: 24) {
            HStack {
                Button(psstContentTr("psst_common_cancel")) {
                    model.cancel()
                    onCancel()
                }
                Spacer()
            }
            .padding(.horizontal)

            Spacer()

            ZStack {
                circleContent
                    .frame(width: diameter, height: diameter)
                    .clipShape(Circle())
                Circle()
                    .trim(from: 0, to: model.progress)
                    .stroke(Color.red, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .frame(width: diameter + 14, height: diameter + 14)
            }

            Text(statusText)
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal)

            Spacer()

            controls
                .padding(.bottom, 24)
        }
        .padding(.top)
        .task { await model.start() }
        .onDisappear {
            stopPreview()
            model.stop()
        }
        .onChange(of: model.phase) { _, phase in
            if case .preview(let file) = phase { startPreview(file.url) } else { stopPreview() }
        }
    }

    @ViewBuilder
    private var circleContent: some View {
        switch model.phase {
        case .preview:
            if let previewPlayer {
                PsstPlayerLayerView(player: previewPlayer)
            } else {
                PsstRoundVideoPlaceholder()
            }
        case .unavailable:
            ZStack {
                Color.gray.opacity(0.3)
                VStack(spacing: 8) {
                    Image(systemName: "video.slash").font(.largeTitle)
                    Text(psstContentTr("psst_round_video_camera_unavailable"))
                        .font(.footnote)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 40)
                }
                .foregroundStyle(.secondary)
            }
        case .processing:
            ZStack {
                (model.camera?.previewView ?? AnyView(PsstRoundVideoPlaceholder()))
                Color.black.opacity(0.4)
                ProgressView().tint(.white)
            }
        default:
            model.camera?.previewView ?? AnyView(PsstRoundVideoPlaceholder())
        }
    }

    private var statusText: String {
        switch model.phase {
        case .starting, .ready:
            return psstContentTr("psst_round_video_hold_hint", Int(model.maxDuration))
        case .unavailable(.permissionDenied):
            return psstContentTr("psst_round_video_permission_denied", psstContentAppName)
        case .unavailable:
            return psstContentTr("psst_round_video_camera_unavailable")
        case .recording:
            return psstContentTr("psst_round_video_recording", PsstContentFormat.duration(model.elapsed), PsstContentFormat.duration(model.maxDuration))
        case .processing:
            return psstContentTr("psst_round_video_processing")
        case .preview(let file):
            return psstContentTr("psst_round_video_preview", PsstContentFormat.duration(file.duration))
        case .failed:
            return psstContentTr("psst_round_video_failed")
        }
    }

    @ViewBuilder
    private var controls: some View {
        switch model.phase {
        case .preview(let file):
            HStack(spacing: 48) {
                Button {
                    model.retake()
                } label: {
                    Label(psstContentTr("psst_round_video_retake"), systemImage: "arrow.counterclockwise")
                }
                Button {
                    onSend(model.takeFileForSending() ?? file)
                } label: {
                    Label(psstContentTr("psst_round_video_send"), systemImage: "paperplane.fill")
                        .font(.headline)
                }
                .buttonStyle(.borderedProminent)
            }
        case .failed:
            Button(psstContentTr("psst_round_video_retake")) { model.retake() }
        default:
            recordButton
        }
    }

    private var recordButton: some View {
        let isRecording = model.isRecording
        let enabled = model.phase == .ready || isRecording
        return ZStack {
            Circle().stroke(Color.secondary.opacity(0.5), lineWidth: 4).frame(width: 84, height: 84)
            RoundedRectangle(cornerRadius: isRecording ? 8 : 34)
                .fill(Color.red.opacity(enabled ? 1 : 0.35))
                .frame(width: isRecording ? 36 : 68, height: isRecording ? 36 : 68)
                .animation(.easeInOut(duration: 0.15), value: isRecording)
        }
        .contentShape(Circle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in if !model.isRecording { model.pressBegan() } }
                .onEnded { _ in model.pressEnded() }
        )
        .accessibilityLabel(psstContentTr("psst_round_video_record_a11y"))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { model.isRecording ? model.pressEnded() : model.pressBegan() }
    }

    private func startPreview(_ url: URL) {
        stopPreview()
        let player = AVPlayer(url: url)
        loopObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: player.currentItem, queue: .main) { [weak player] _ in
            player?.seek(to: .zero)
            player?.play()
        }
        previewPlayer = player
        player.play()
    }

    private func stopPreview() {
        previewPlayer?.pause()
        previewPlayer = nil
        if let loopObserver { NotificationCenter.default.removeObserver(loopObserver) }
        loopObserver = nil
    }
}
