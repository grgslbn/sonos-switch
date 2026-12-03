import SwiftUI

/// Shown for a moment, like the real menu bar panel, because controls only use their active colours in a key window.
final class SnapshotWindow: NSPanel {
    override var canBecomeKey: Bool { true }
}

// Command-line use: --list, --on "Name", --off "Name", --group "Name" "Other"..., --ungroup "Name", --only "Name",
// --snapshot file.png [dark] [demo]. With no arguments, runs the menu bar app.
let args = Array(CommandLine.arguments.dropFirst())
if let command = args.first, ["--list", "--on", "--off", "--group", "--ungroup", "--only", "--snapshot"].contains(command) {
    NSApplication.shared.setActivationPolicy(.accessory)
    Task { @MainActor in
        let demo = command == "--snapshot" && args.contains("demo")
        let model = demo ? SpeakerModel(demo: [
            Speaker(id: "1", name: "Bedroom", host: "demo", coordinator: "1", isOn: false, volume: 12, playing: false),
            Speaker(id: "2", name: "Kitchen", host: "demo", coordinator: "3", isOn: true, volume: 22, playing: true),
            Speaker(id: "3", name: "Living Room", host: "demo", coordinator: "3", isOn: true, volume: 35, playing: true),
        ]) : SpeakerModel()
        if !demo {
            try? await Task.sleep(for: .seconds(4))
            await model.refresh()
        }
        if !["--list", "--snapshot"].contains(command) {
            guard args.count > 1, let s = model.speakers.first(where: { $0.name == args[1] }) else {
                print("No speaker with that name"); exit(1)
            }
            switch command {
            case "--group":
                await model.group(s.id, with: model.speakers.filter { args.dropFirst(2).contains($0.name) }.map(\.id))
            case "--ungroup": await model.ungroup(s.id)
            case "--only": await model.playOnly(s.id)
            default: await model.set([s.id], on: command == "--on")
            }
        }
        if command == "--snapshot", args.count > 1 {
            let view = NSHostingView(rootView: PanelView(model: model).background(Color(nsColor: .windowBackgroundColor)))
            let window = SnapshotWindow(contentRect: NSRect(origin: .zero, size: view.fittingSize),
                                  styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: args.contains("dark") ? .darkAqua : .aqua)
            window.contentView = view
            view.layoutSubtreeIfNeeded()
            window.level = .floating
            window.center()
            window.makeKeyAndOrderFront(nil)
            try? await Task.sleep(for: .seconds(1))
            let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
            view.cacheDisplay(in: view.bounds, to: rep)
            try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: args[1]))
        }
        for s in model.speakers { print("\(s.name) | \(s.status) | volume \(s.volume) | \(s.host) | with: \(model.partners(of: s).map(\.name).joined(separator: ", "))") }
        if let p = model.problem { print("Problem: \(p)") }
        exit(model.problem == nil && !model.speakers.isEmpty ? 0 : 1)
    }
    NSApplication.shared.run()
} else {
    SonosSwitchApp.main()
}
