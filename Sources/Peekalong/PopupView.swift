import PeekalongCore
import PeekalongMedia
import SwiftUI

extension ZoomStrength {
    var label: String { rawValue.capitalized }
}

struct PopupView: View {
    @ObservedObject var recorder: Recorder
    var record: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if !recorder.allowed { permission } else {
                settings
                Button(action: record) {
                    HStack {
                        Circle().fill(.white).frame(width: 9, height: 9).accessibilityHidden(true)
                        Text("Record").fontWeight(.semibold)
                        Spacer()
                        Text(HotKey.label).opacity(0.8)
                    }
                    .padding(.horizontal, 14)
                    .frame(height: 38)
                    .foregroundStyle(.white)
                    .background(Color.brand, in: RoundedRectangle(cornerRadius: 9))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.defaultAction)
                .accessibilityLabel("Record")
            }
            if let message = recorder.message {
                Text(message).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            footer
        }
        .padding(16)
        .frame(width: 290)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.primary.opacity(0.1)))
    }

    private var settings: some View {
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 12) {
            GridRow {
                Text("Source")
                Menu {
                    Picker("Displays", selection: $recorder.source) { ForEach(recorder.displays) { Text($0.name).tag($0.source) } }
                    if !recorder.windows.isEmpty {
                        Picker("Windows", selection: $recorder.source) { ForEach(recorder.windows) { Text($0.name).tag($0.source) } }
                    }
                } label: { Text(recorder.sourceName).lineLimit(1).truncationMode(.middle) }
                    .pickerStyle(.inline)
                    .accessibilityLabel("Source: \(recorder.sourceName)")
            }
            GridRow {
                Text("Zoom")
                Picker("Zoom", selection: $recorder.strength) { ForEach(ZoomStrength.allCases, id: \.self) { Text($0.label) } }
                    .labelsHidden()
            }
            GridRow {
                Text("Microphone")
                Toggle("Microphone", isOn: $recorder.microphone).labelsHidden().frame(maxWidth: .infinity, alignment: .trailing)
            }
            GridRow {
                Text("Mac audio")
                Toggle("Mac audio", isOn: $recorder.systemAudio).labelsHidden().frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .toggleStyle(.switch)
        .controlSize(.regular)
    }

    private var permission: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Let Peekalong see your screen").font(.headline)
            Text("Turn on Peekalong under Screen Recording in System Settings, then reopen it. Recordings stay on this Mac.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Open Settings") { recorder.requestAccess() }.buttonStyle(.borderedProminent)
                Button("Reopen") { recorder.relaunch() }
            }
        }
    }

    private var footer: some View {
        HStack {
            Menu("Recent") {
                ForEach(recorder.recent, id: \.self) { url in
                    Button(url.deletingPathExtension().lastPathComponent) { recorder.openRecording(url) }
                }
                Divider()
                Button("Show in Finder") { NSWorkspace.shared.open(Recording.library) }
            }
            .disabled(recorder.recent.isEmpty)
            .menuStyle(.borderlessButton)
            .fixedSize()
            Spacer()
            Button("Quit") { NSApp.terminate(nil) }.buttonStyle(.plain)
        }
        .foregroundStyle(.secondary)
    }
}

struct StopPill: View {
    @ObservedObject var recorder: Recorder
    var stop: () -> Void

    var body: some View {
        Button(action: stop) {
            HStack(spacing: 9) {
                RoundedRectangle(cornerRadius: 2.5).fill(Color.brand).frame(width: 12, height: 12)
                Text("Stop").fontWeight(.medium)
                if case .recording(let since) = recorder.state {
                    Text(clock(-since.timeIntervalSinceNow)).monospacedDigit().foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 16)
            .frame(width: 136, height: 36)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(.primary.opacity(0.12)))
        .accessibilityLabel("Stop recording")
    }
}
