import SwiftUI
import ServiceManagement

struct SonosSwitchApp: App {
    @StateObject private var model = SpeakerModel()
    var body: some Scene {
        MenuBarExtra {
            PanelView(model: model)
                .onAppear { model.startPolling() }
                .onDisappear { model.stopPolling() }
        } label: {
            Image(systemName: "hifispeaker.2.fill").accessibilityLabel("Sonos speakers")
        }
        .menuBarExtraStyle(.window)
    }
}

extension Color {
    /// Black in light mode. In dark mode a mid grey, so the white switch knob stays visible.
    static let active = Color(nsColor: NSColor(name: nil) {
        $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(white: 0.55, alpha: 1) : .black
    })
}

struct PanelView: View {
    @ObservedObject var model: SpeakerModel
    @State private var atLogin = SMAppService.mainApp.status == .enabled

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Speakers").font(.headline)
                Spacer()
                Button("All on") { setAll(true) }.disabled(model.speakers.allSatisfy(\.isOn))
                Button("All off") { setAll(false) }.disabled(!model.speakers.contains(where: \.isOn))
            }
            .controlSize(.small)
            Divider()
            if model.speakers.isEmpty {
                HStack(spacing: 8) {
                    if model.searching { ProgressView().controlSize(.small) }
                    Text(model.searching ? "Looking for speakers…" : "No speakers found on this network.")
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 60)
            }
            ForEach(model.speakers) { SpeakerRow(speaker: $0, model: model) }
            if let problem = model.problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            HStack {
                Toggle("Open at login", isOn: Binding(get: { atLogin }, set: setLogin))
                    .toggleStyle(.checkbox).tint(.active)
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
            }
            .controlSize(.small)
        }
        .padding(14)
        .frame(width: 300)
    }

    private func setAll(_ on: Bool) {
        let ids = model.speakers.filter { $0.isOn != on }.map(\.id)
        Task { await model.set(ids, on: on) }
    }
    private func setLogin(_ on: Bool) {
        do { on ? try SMAppService.mainApp.register() : try SMAppService.mainApp.unregister() }
        catch { model.problem = "Couldn't change the login setting: \(error.localizedDescription)" }
        atLogin = SMAppService.mainApp.status == .enabled
    }
}

struct SpeakerRow: View {
    let speaker: Speaker
    @ObservedObject var model: SpeakerModel
    private var partners: [Speaker] { model.partners(of: speaker) }
    private var status: String {
        partners.isEmpty ? speaker.status
            : speaker.status + " · with " + partners.map(\.name).joined(separator: ", ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text(speaker.name).fontWeight(.medium).lineLimit(1)
                    Text(status).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                if model.speakers.count > 1 { groupMenu }
                Toggle(speaker.name, isOn: Binding(
                    get: { speaker.isOn },
                    set: { on in Task { await model.set([speaker.id], on: on) } }))
                    .toggleStyle(.switch).tint(.active).labelsHidden()
                    .disabled(model.busy.contains(speaker.id))
            }
            HStack(spacing: 6) {
                Image(systemName: "speaker.wave.2.fill").font(.caption).foregroundStyle(.secondary)
                Slider(value: Binding(get: { Double(speaker.volume) },
                                      set: { model.setVolume(speaker.id, Int($0.rounded())) }), in: 0...100)
                    .controlSize(.mini).tint(.active)
                    .accessibilityLabel("\(speaker.name) volume")
                Text("\(speaker.volume)").font(.caption).monospacedDigit()
                    .foregroundStyle(.secondary).frame(width: 24, alignment: .trailing)
            }
            .disabled(!speaker.isOn)
            .opacity(speaker.isOn ? 1 : 0.45)
        }
    }

    private var groupMenu: some View {
        Menu {
            Section("Play together with") {
                ForEach(model.speakers.filter { $0.id != speaker.id }) { other in
                    Toggle(other.name, isOn: Binding(
                        get: { other.coordinator == speaker.coordinator },
                        set: { on in Task {
                            if on { await model.group(speaker.id, with: [other.id]) }
                            else { await model.ungroup(other.id) }
                        } }))
                }
            }
            Divider()
            Button("All speakers") {
                let ids = model.speakers.map(\.id).filter { $0 != speaker.id }
                Task { await model.group(speaker.id, with: ids) }
            }
            .disabled(partners.count == model.speakers.count - 1)
            Button("Only \(speaker.name)") { Task { await model.playOnly(speaker.id) } }
                .disabled(partners.isEmpty)
        } label: {
            Image(systemName: "link")
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .tint(.primary)
        .opacity(partners.isEmpty ? 0.4 : 1)
        .disabled(!model.busy.isEmpty)
        .help("Choose which speakers play together")
        .accessibilityLabel("Group \(speaker.name)")
    }
}
