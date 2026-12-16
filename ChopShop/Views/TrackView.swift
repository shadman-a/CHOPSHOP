import SwiftUI

struct TrackView: View {
    @Bindable var workspace: Workspace
    var addYouTube: () -> Void
    var importAudio: () -> Void
    @State private var seekValue: Double?
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                if workspace.project.source == nil { empty }
                else {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("NOW PLAYING").font(.system(.caption2, design: .monospaced)).tracking(2).foregroundStyle(ShopTheme.purple)
                        TextField("Track title", text: $workspace.project.title, axis: .vertical)
                            .font(.system(size: 28, weight: .bold)).onSubmit { workspace.changed() }
                            .onChange(of: workspace.project.title) { _, _ in workspace.changed() }
                        Text(workspace.status).font(.caption).foregroundStyle(.secondary)
                    }
                    transport
                    effects
                    stems
                }
            }.padding(24).frame(maxWidth: 700).frame(maxWidth: .infinity)
        }
    }
    private var empty: some View {
        VStack(alignment: .leading, spacing: 24) {
            Image(systemName: "waveform").font(.system(size: 64, weight: .light)).foregroundStyle(ShopTheme.purple).padding(.top, 45)
            Text("Start with a song.").font(.system(size: 36, weight: .bold))
            Text("Separate the stems. Shift the pitch. Find your speed.").font(.title3).foregroundStyle(.secondary)
            Button("Add from YouTube", systemImage: "play.rectangle.fill", action: addYouTube).buttonStyle(.borderedProminent).controlSize(.large)
            Button("Import from Files", systemImage: "folder", action: importAudio).buttonStyle(.bordered).controlSize(.large)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    private var transport: some View {
        TimelineView(.periodic(from: .now, by: 0.25)) { _ in
            let position = seekValue ?? workspace.player.position
            VStack(spacing: 14) {
                TrackWaveform(peaks: workspace.peaks, fraction: position / max(1, workspace.player.duration))
                    .frame(height: 105).accessibilityHidden(true)
                Slider(value: Binding(get: { position }, set: { seekValue = $0 }), in: 0...max(0.01, workspace.player.duration)) { editing in
                    if !editing, let seekValue { workspace.seek(seekValue); self.seekValue = nil }
                }.accessibilityLabel("Playback position")
                HStack {
                    Text(trackTime(position)); Spacer(); Text(trackTime(workspace.player.duration))
                }.font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
                HStack(spacing: 36) {
                    Button { workspace.seek(max(0, position - 15)) } label: { Image(systemName: "gobackward.15").font(.title2).frame(width: 48, height: 48) }.accessibilityLabel("Back 15 seconds")
                    Button { workspace.togglePlayback() } label: {
                        Image(systemName: workspace.player.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 25)).foregroundStyle(ShopTheme.background)
                            .frame(width: 68, height: 68).background(ShopTheme.purple, in: Circle())
                    }.accessibilityLabel(workspace.player.isPlaying ? "Pause" : "Play").disabled(workspace.splitting)
                    Button { workspace.seek(position + 15) } label: { Image(systemName: "goforward.15").font(.title2).frame(width: 48, height: 48) }.accessibilityLabel("Forward 15 seconds")
                }.foregroundStyle(.white)
            }
        }
    }
    private var effects: some View {
        VStack(spacing: 24) {
            VStack(spacing: 10) {
                HStack {
                    Label("Pitch", systemImage: "pianokeys").font(.subheadline.weight(.semibold))
                    Spacer(); Text(String(format: "%+.0f st", workspace.project.pitchSemitones ?? 0)).monospacedDigit().foregroundStyle(ShopTheme.purple)
                }
                Slider(value: Binding(get: { workspace.project.pitchSemitones ?? 0 }, set: { workspace.setEffects(pitch: $0) }), in: -12...12, step: 1).accessibilityLabel("Pitch in semitones")
                HStack { Text("−12"); Spacer(); Text("+12") }.font(.caption2).foregroundStyle(.secondary)
            }
            VStack(spacing: 10) {
                HStack {
                    Label("Speed", systemImage: "speedometer").font(.subheadline.weight(.semibold))
                    Spacer(); Text(String(format: "%.2f×", workspace.project.playbackRate ?? 1)).monospacedDigit().foregroundStyle(ShopTheme.purple)
                }
                Slider(value: Binding(get: { workspace.project.playbackRate ?? 1 }, set: { workspace.setEffects(rate: $0) }), in: 0.5...2, step: 0.05).accessibilityLabel("Playback speed")
                HStack { Text("0.5×"); Spacer(); Text("2×") }.font(.caption2).foregroundStyle(.secondary)
            }
            Button("Reset pitch & speed") { workspace.setEffects(pitch: 0, rate: 1) }.font(.caption)
                .disabled((workspace.project.pitchSemitones ?? 0) == 0 && (workspace.project.playbackRate ?? 1) == 1)
        }.shopPanel()
    }
    private var stems: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("STEMS").font(.system(.caption, design: .monospaced)).tracking(2)
                Spacer()
                if workspace.player.hasStems {
                    Toggle("Stem mix", isOn: Binding(get: { workspace.player.usesStems }, set: { workspace.player.usesStems = $0 })).labelsHidden().accessibilityLabel("Use stem mix instead of original")
                }
            }
            if workspace.project.stems.count == 4 {
                Text(workspace.player.usesStems ? "Listening to your stem mix" : "Listening to the original")
                    .font(.caption).foregroundStyle(.secondary)
                ForEach(["vocals", "drums", "bass", "other"], id: \.self) { name in
                    TrackStemRow(workspace: workspace, name: name).disabled(!workspace.player.usesStems)
                }
            } else {
                Text("Vocals, drums, bass, and everything else.").font(.subheadline).foregroundStyle(.secondary)
                Button("Separate stems", systemImage: "waveform.path") { workspace.splitStems() }
                    .buttonStyle(.borderedProminent).controlSize(.large).disabled(workspace.busy != nil)
                Text("Runs on your iPhone. Check the Live Activity for background progress.").font(.caption).foregroundStyle(.secondary)
            }
        }.shopPanel()
    }
}

private struct TrackStemRow: View {
    var workspace: Workspace
    var name: String
    private var color: Color { switch name { case "vocals": .cyan; case "drums": .orange; case "bass": .pink; default: ShopTheme.purple } }
    var body: some View {
        let setting = workspace.stemSetting(name)
        VStack(spacing: 4) {
            HStack {
                Circle().fill(color).frame(width: 6, height: 6)
                Text(name == "other" ? "Other" : name.capitalized).font(.subheadline.weight(.medium))
                Spacer()
                Button { var next = setting; next.muted.toggle(); workspace.setStemSetting(name, next) } label: {
                    Image(systemName: setting.muted ? "speaker.slash.fill" : "speaker.wave.2").frame(width: 40, height: 36)
                }.foregroundStyle(setting.muted ? .orange : .secondary).accessibilityLabel("\(setting.muted ? "Unmute" : "Mute") \(name)")
                Button("Solo") { var next = setting; next.solo.toggle(); workspace.setStemSetting(name, next) }
                    .font(.caption.weight(.semibold)).buttonStyle(.bordered).tint(setting.solo ? color : .gray)
                    .accessibilityLabel("\(setting.solo ? "Unsolo" : "Solo") \(name)")
            }
            Slider(value: Binding(get: { Double(workspace.stemSetting(name).volume) }, set: {
                var next = workspace.stemSetting(name); next.volume = Float($0); workspace.setStemSetting(name, next)
            }), in: 0...1).tint(color).accessibilityLabel("\(name) volume")
        }
    }
}

private struct TrackWaveform: View {
    var peaks: [Float]
    var fraction: Double
    var body: some View {
        Canvas { context, size in
            let count = min(peaks.count, max(1, Int(size.width / 3)))
            guard count > 0 else { return }
            for i in 0..<count {
                let first = i * peaks.count / count, last = min(peaks.count, max(first + 1, (i + 1) * peaks.count / count))
                let peak = peaks[first..<last].max() ?? 0
                let height = max(3, min(1, CGFloat(peak)) * size.height)
                let rect = CGRect(x: CGFloat(i) / CGFloat(count) * size.width, y: (size.height - height) / 2, width: 2, height: height)
                context.fill(Path(roundedRect: rect, cornerRadius: 1), with: .color(Double(i) / Double(count) <= fraction ? ShopTheme.purple : .white.opacity(0.18)))
            }
        }
    }
}
