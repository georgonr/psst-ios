// PSST (L2-D): GIF picker — search Wikimedia Commons through the psst server, animated preview grid, send.
import SwiftUI

@MainActor
public final class GifPickerModel: ObservableObject {
    public enum State: Equatable {
        case idle
        case loading
        case results
        case empty
        case failed
    }

    @Published public var query = ""
    @Published public private(set) var items: [GifItem] = []
    @Published public private(set) var state: State = .idle
    @Published public var selected: GifItem?
    @Published public private(set) var isSending = false

    let provider: GifProviding
    private var searchTask: Task<Void, Never>?

    public init(provider: GifProviding, initialQuery: String = "") {
        self.provider = provider
        query = initialQuery
    }

    /// Debounced search for the current query.
    public func queryChanged() {
        searchTask?.cancel()
        let query = query
        guard !query.trimmingCharacters(in: .whitespaces).isEmpty else {
            items = []
            state = .idle
            return
        }
        searchTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            await self?.search(query)
        }
    }

    public func search(_ query: String) async {
        state = .loading
        do {
            let found = try await provider.search(query)
            guard !Task.isCancelled, query == self.query else { return }
            items = found
            state = found.isEmpty ? .empty : .results
        } catch {
            guard !Task.isCancelled else { return }
            items = []
            state = .failed
        }
    }

    /// Downloads the full GIF (through the proxy) for sending.
    public func download(_ item: GifItem) async -> Data? {
        isSending = true
        defer { isSending = false }
        return try? await provider.data(for: item.mediaURL)
    }
}

/// One animated thumbnail loaded with the Authorization header (no AsyncImage with a bare URL).
struct GifThumbnail: View {
    let item: GifItem
    let provider: GifProviding
    @SwiftUI.State private var animation: GifAnimation?
    @SwiftUI.State private var failed = false

    var body: some View {
        ZStack {
            Rectangle().fill(Color.gray.opacity(0.15))
            if let animation {
                AnimatedGifView(animation: animation)
            } else if failed {
                Image(systemName: "photo").foregroundStyle(.secondary)
            } else {
                ProgressView()
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .clipped()
        .task(id: item.thumbnailURL) {
            guard let data = try? await provider.data(for: item.thumbnailURL) else {
                failed = true
                return
            }
            let decoded = await Task.detached(priority: .userInitiated) { GifAnimation(data: data, maxPixelSize: 220, maxFrames: 60) }.value
            animation = decoded
            failed = decoded == nil
        }
        .accessibilityLabel(item.fileName)
    }
}

public struct GifPickerView: View {
    @ObservedObject var model: GifPickerModel
    let onSend: @MainActor (GifItem, Data) -> Void
    let onCancel: () -> Void

    public init(model: GifPickerModel, onSend: @escaping @MainActor (GifItem, Data) -> Void, onCancel: @escaping () -> Void) {
        self.model = model
        self.onSend = onSend
        self.onCancel = onCancel
    }

    private let columns = [GridItem(.adaptive(minimum: 104), spacing: 4)]

    public var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                TextField(tr("gif_search_placeholder"), text: $model.query)
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .onChange(of: model.query) { model.queryChanged() }
                    .onSubmit { Task { await model.search(model.query) } }
                content
                footer
            }
            .navigationTitle(tr("gif_title"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(tr("action_cancel"), action: onCancel)
                }
            }
        }
        .task {
            if !model.query.isEmpty, model.items.isEmpty { await model.search(model.query) }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch model.state {
        case .idle:
            placeholder(tr("gif_idle"), systemImage: "magnifyingglass")
        case .loading where model.items.isEmpty:
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        case .empty:
            placeholder(tr("gif_no_results"), systemImage: "photo.on.rectangle")
        case .failed:
            placeholder(tr("gif_failed"), systemImage: "wifi.exclamationmark")
        case .loading, .results:
            ScrollView {
                LazyVGrid(columns: columns, spacing: 4) {
                    ForEach(model.items) { item in
                        GifThumbnail(item: item, provider: model.provider)
                            .overlay {
                                if model.selected == item {
                                    RoundedRectangle(cornerRadius: 2).stroke(Color.accentColor, lineWidth: 4)
                                }
                            }
                            .onTapGesture { model.selected = item }
                    }
                }
                .padding(.horizontal, 4)
            }
        }
    }

    @ViewBuilder
    private var footer: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let selected = model.selected {
                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(selected.fileName).font(.subheadline.weight(.semibold)).lineLimit(1)
                        Text(selected.attribution).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                    Spacer()
                    if model.isSending {
                        ProgressView()
                    } else {
                        Button(tr("gif_send")) {
                            Task {
                                if let data = await model.download(selected) { onSend(selected, data) }
                            }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
            }
            Text(tr("gif_footer"))
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.bar)
    }

    private func placeholder(_ text: String, systemImage: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: systemImage).font(.largeTitle).foregroundStyle(.secondary)
            Text(text).multilineTextAlignment(.center).foregroundStyle(.secondary)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
