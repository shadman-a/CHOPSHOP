import SwiftUI
import WebKit

struct DiscoverView: View {
    @Bindable var workspace: Workspace
    var importAudio: () -> Void
    @State private var query = ""
    @State private var selected: Video?
    @State private var searching = false
    @State private var searchTask: Task<Void, Never>?
    @State private var browserSearch: BrowserSearch?
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                Text("Find your next track.").font(.title.bold())
                Text("Search YouTube or paste a YouTube Music link.").font(.subheadline).foregroundStyle(.secondary)
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Search or paste a link", text: $query).textInputAutocapitalization(.never)
                        .autocorrectionDisabled().submitLabel(.search).onSubmit(search)
                    if searching { ProgressView() }
                    else { Button(action: search) { Image(systemName: "arrow.right.circle.fill").font(.title2) }.accessibilityLabel("Search YouTube") }
                }.padding(16).background(ShopTheme.panel, in: RoundedRectangle(cornerRadius: 14))
                PasteButton(payloadType: String.self) { values in if let text = values.first { query = text; search() } }.buttonStyle(.bordered)
                if let video = selected {
                    VStack(alignment: .leading, spacing: 14) {
                        AsyncImage(url: video.thumbnail) { image in image.resizable().scaledToFit() } placeholder: {
                            Rectangle().fill(.white.opacity(0.05)).aspectRatio(16 / 9, contentMode: .fit).overlay(Image(systemName: "play.rectangle"))
                        }.clipShape(RoundedRectangle(cornerRadius: 10))
                        Text(video.title).font(.headline)
                        if !video.channel.isEmpty { Text(video.channel).font(.caption).foregroundStyle(.secondary) }
                        Button("Download track", systemImage: "arrow.down.to.line") { workspace.importYouTube(video) }
                            .buttonStyle(.borderedProminent).controlSize(.large).disabled(workspace.busy != nil)
                        Link("Listen on YouTube", destination: URL(string: "https://www.youtube.com/watch?v=\(video.id)")!).font(.caption)
                    }.shopPanel()
                }
                if let message = workspace.busy {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(message).font(.subheadline)
                        if let progress = workspace.progress { ProgressView(value: progress) } else { ProgressView() }
                        Button("Cancel") { workspace.cancel() }.font(.caption)
                    }.shopPanel()
                }
                Button("Import from Files instead", systemImage: "folder", action: importAudio).font(.subheadline)
            }.padding(24)
        }.background(ShopTheme.background).onDisappear { searchTask?.cancel() }
        .sheet(item: $browserSearch) { search in
            YouTubeSearchSheet(query: search.query) { id in browserSearch = nil; loadVideo(id) }
        }
    }
    private func search() {
        searchTask?.cancel()
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        if let id = YouTubeDiscoveryService.videoID(text) { loadVideo(id) }
        else if text.contains("://") { workspace.error = "Paste a YouTube video or YouTube Music song link." }
        else { browserSearch = BrowserSearch(query: text) }
    }
    private func loadVideo(_ id: String) {
        searchTask?.cancel()
        searchTask = Task {
            searching = true; defer { searching = false }
            do { let video = try await workspace.discovery.video(id); try Task.checkCancellation(); selected = video }
            catch { workspace.fail(error) }
        }
    }
}

private struct BrowserSearch: Identifiable {
    let id = UUID()
    var query: String
}

private struct YouTubeSearchSheet: View {
    var query: String
    var select: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            YouTubeSearchBrowser(query: query, select: select)
                .navigationTitle("YouTube")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("Done") { dismiss() } }
                .safeAreaInset(edge: .bottom) {
                    Text("Choose a video to add as a track.")
                        .font(.caption).padding(12).frame(maxWidth: .infinity).background(ShopTheme.panel)
                }
        }.preferredColorScheme(.dark)
    }
}

private struct YouTubeSearchBrowser: UIViewRepresentable {
    var query: String
    var select: (String) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(select: select) }
    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.allowsInlineMediaPlayback = true
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        context.coordinator.observation = webView.observe(\.url, options: [.new]) { [weak coordinator = context.coordinator] view, _ in
            Task { @MainActor [weak view] in if let url = view?.url { coordinator?.visit(url) } }
        }
        var url = URLComponents(string: "https://m.youtube.com/results")!
        url.queryItems = [URLQueryItem(name: "search_query", value: query)]
        webView.load(URLRequest(url: url.url!))
        return webView
    }
    func updateUIView(_ view: WKWebView, context: Context) { }
    static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) {
        coordinator.observation?.invalidate(); view.stopLoading(); view.navigationDelegate = nil
    }
    @MainActor final class Coordinator: NSObject, WKNavigationDelegate {
        var observation: NSKeyValueObservation?
        var selected = false
        var select: (String) -> Void
        init(select: @escaping (String) -> Void) { self.select = select }
        func visit(_ url: URL) {
            guard !selected, let id = YouTubeDiscoveryService.videoID(url.absoluteString) else { return }
            selected = true; select(id)
        }
        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
            if let url = navigationAction.request.url, YouTubeDiscoveryService.videoID(url.absoluteString) != nil {
                visit(url); return .cancel
            }
            return .allow
        }
    }
}
