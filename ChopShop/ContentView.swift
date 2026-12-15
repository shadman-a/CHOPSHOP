import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @Bindable var workspace: Workspace
    @Environment(\.scenePhase) private var scenePhase
    @State private var youtube = false
    @State private var importing = false
    @State private var library = false
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("CHOPSHOP").font(.system(size: 22, weight: .black, design: .monospaced)).tracking(-1)
                    Text("Your music, pulled apart.").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button { library = true } label: { Image(systemName: "music.note.list").frame(width: 44, height: 44) }.accessibilityLabel("Tracks")
                Menu {
                    Button("YouTube", systemImage: "play.rectangle") { youtube = true }
                    Button("Import audio", systemImage: "folder") { importing = true }
                } label: { Image(systemName: "plus.circle.fill").font(.title2).frame(width: 44, height: 44) }.accessibilityLabel("Add track")
            }.padding(.horizontal, 20).padding(.vertical, 10)
            GeometryReader { geometry in
                if geometry.size.width >= 600 { expanded }
                else { trackPane }
            }
            if let message = workspace.busy {
                HStack(spacing: 12) {
                    if let progress = workspace.progress { ProgressView(value: progress).frame(width: 65) } else { ProgressView() }
                    Text(message).font(.caption)
                    Spacer()
                    Button("Cancel") { workspace.cancel() }.font(.caption)
                }.padding(16).background(ShopTheme.panel)
            }
        }
        .background(ShopTheme.background).foregroundStyle(.white).tint(ShopTheme.purple).preferredColorScheme(.dark)
        .fileImporter(isPresented: $importing, allowedContentTypes: [.audio, .movie]) { result in
            switch result { case .success(let url): workspace.importFile(url); case .failure(let error): workspace.fail(error) }
        }
        .sheet(isPresented: $library) { TrackLibrarySheet(workspace: workspace) }
        .sheet(isPresented: $youtube) {
            NavigationStack {
                DiscoverView(workspace: workspace) { youtube = false; importing = true }
                    .navigationTitle("Add from YouTube").navigationBarTitleDisplayMode(.inline)
                    .toolbar { Button("Done") { youtube = false } }
                    .onChange(of: workspace.project.id) { _, _ in youtube = false }
            }.tint(ShopTheme.purple).preferredColorScheme(.dark)
        }
        .alert("CHOPSHOP", isPresented: Binding(get: { workspace.error != nil }, set: { if !$0 { workspace.error = nil } })) {
            Button("OK") { workspace.error = nil }
        } message: { Text(workspace.error ?? "") }
        .onChange(of: scenePhase) { _, phase in workspace.sceneChanged(phase) }
        .onOpenURL { url in
            if url.isFileURL { workspace.importFile(url) }
            else if let id = YouTubeDiscoveryService.videoID(url.absoluteString) {
                Task { do { let video = try await workspace.discovery.video(id); workspace.importYouTube(video) } catch { workspace.fail(error) } }
            }
        }
    }
    private var trackPane: some View {
        TrackView(workspace: workspace, addYouTube: { youtube = true }, importAudio: { importing = true })
    }
    @ViewBuilder private var expanded: some View {
        if #available(iOS 27.1, *) {
            ArrangementView {
                TrackLibraryPane(workspace: workspace).splitArrangementLayoutRatio(0.35)
            } secondary: {
                trackPane.splitArrangementLayoutRatio(0.65)
            }.arrangementViewStyle(.split.axes([.horizontal, .vertical]))
        } else {
            HStack(spacing: 0) {
                TrackLibraryPane(workspace: workspace).frame(maxWidth: 320)
                Divider(); trackPane.frame(maxWidth: .infinity)
            }
        }
    }
}
