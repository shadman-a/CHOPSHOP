import SwiftUI

struct TrackLibrarySheet: View {
    @Bindable var workspace: Workspace
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            TrackLibraryPane(workspace: workspace, selected: { dismiss() })
                .navigationTitle("Tracks").toolbar { Button("Done") { dismiss() } }
        }.tint(ShopTheme.purple).preferredColorScheme(.dark)
    }
}

struct TrackLibraryPane: View {
    @Bindable var workspace: Workspace
    var selected: () -> Void = {}
    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("YOUR TRACKS").font(.system(.caption, design: .monospaced)).tracking(2)
                    Spacer(); Text("\(workspace.records.count)").font(.caption).foregroundStyle(.secondary)
                }.padding(.vertical, 10)
                if workspace.records.isEmpty {
                    ContentUnavailableView("A little quiet here", systemImage: "music.note", description: Text("Add a song from YouTube or Files to start."))
                }
                ForEach(workspace.records) { record in
                    let track = try? JSONDecoder().decode(Project.self, from: record.payload)
                    Button { workspace.open(record); selected() } label: {
                        HStack(spacing: 12) {
                            Image(systemName: track?.stems.count == 4 ? "waveform.path" : "music.note")
                                .font(.title3).foregroundStyle(ShopTheme.purple)
                                .frame(width: 44, height: 48).background(ShopTheme.purple.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
                            VStack(alignment: .leading, spacing: 5) {
                                Text(record.title).font(.subheadline.weight(.semibold)).lineLimit(2).foregroundStyle(.primary)
                                Text("\(trackTime(Double(track?.sourceFrames ?? 0) / 44_100)) · \(track?.stems.count == 4 ? "4 stems" : "Original")")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                            if workspace.project.id == record.id { Image(systemName: "checkmark.circle.fill").foregroundStyle(ShopTheme.purple) }
                        }.padding(12).background(ShopTheme.panel, in: RoundedRectangle(cornerRadius: 14))
                    }.buttonStyle(.plain).disabled(workspace.busy != nil)
                        .contextMenu { Button("Delete track", role: .destructive) { workspace.delete(record) } }
                }
            }.padding(20)
        }.background(ShopTheme.background)
    }
}

func trackTime(_ seconds: Double) -> String {
    let value = max(0, Int(seconds.isFinite ? seconds : 0))
    return String(format: "%d:%02d", value / 60, value % 60)
}
