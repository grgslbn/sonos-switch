import Foundation
import Combine

struct Speaker: Identifiable, Equatable {
    let id: String
    var name: String, host: String, coordinator: String
    var isOn: Bool, volume: Int
    /// Transport state of the group this speaker belongs to.
    var playing: Bool
    var status: String { isOn ? (playing ? "Playing" : "On, nothing playing") : "Off" }
}

@MainActor
final class SpeakerModel: ObservableObject {
    @Published private(set) var speakers: [Speaker] = []
    @Published private(set) var searching = true
    @Published private(set) var busy: Set<String> = []
    @Published var problem: String?

    private let discovery = Discovery()
    private var hosts: Set<String> = []
    private var polling: Task<Void, Never>?
    private var volumeTasks: [String: Task<Void, Never>] = [:]
    /// Bumped by every user action so that a refresh already in flight can't overwrite it.
    private var generation = 0

    /// Groups this app paused. Only these are resumed, so switching on never starts unexpected music.
    private var pausedByUs: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: "pausedByUs") ?? []) }
        set { UserDefaults.standard.set(Array(newValue), forKey: "pausedByUs") }
    }

    /// Made-up speakers for screenshots. Never touches the network.
    init(demo: [Speaker]) { speakers = demo; searching = false }

    init() {
        discovery.start(onHosts: { [weak self] found in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.hosts.formUnion(found)
                if !found.isEmpty { self.problem = nil }
                Task { await self.refresh() }
            }
        }, onProblem: { [weak self] text in MainActor.assumeIsolated { self?.problem = text } })
        Task { try? await Task.sleep(for: .seconds(6)); searching = false }
    }

    func startPolling() {
        polling?.cancel()
        polling = Task {
            while !Task.isCancelled {
                await refresh()
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }
    func stopPolling() { polling?.cancel(); polling = nil }

    func refresh() async {
        let started = generation
        // Ask every speaker, because a new one may be missing from the others' lists.
        var members: [String: Member] = [:]
        await withTaskGroup(of: (String, [Member]).self) { group in
            for h in hosts { group.addTask { (h, (try? await SonosClient.topology(h)) ?? []) } }
            for await (host, list) in group {
                for m in list where m.visible && (members[m.id] == nil || m.host == host) { members[m.id] = m }
            }
        }
        var fresh: [Speaker] = []
        let all = members
        await withTaskGroup(of: Speaker?.self) { group in
            for m in all.values {
                group.addTask {
                    let lead = all[m.coordinator]?.host ?? m.host
                    async let muted = SonosClient.isMuted(m.host)
                    async let volume = SonosClient.volume(m.host)
                    async let state = SonosClient.transportState(lead)
                    guard let mu = try? await muted, let vo = try? await volume else { return nil }
                    let st = (try? await state) ?? ""
                    return Speaker(id: m.id, name: m.name, host: m.host, coordinator: m.coordinator,
                                   isOn: !mu, volume: vo, playing: st == "PLAYING" || st == "TRANSITIONING")
                }
            }
            for await s in group { if let s { fresh.append(s) } }
        }
        guard started == generation, busy.isEmpty, volumeTasks.isEmpty, !Task.isCancelled else { return }
        hosts.formUnion(members.values.map(\.host))
        fresh.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        if speakers != fresh { speakers = fresh }
        if !fresh.isEmpty { searching = false }
    }

    func set(_ ids: [String], on: Bool) async {
        generation += 1
        let targets = speakers.filter { ids.contains($0.id) && !busy.contains($0.id) }
        busy.formUnion(targets.map(\.id))
        problem = nil
        for t in targets {
            do {
                try await SonosClient.setMuted(t.host, !on)
                if let i = speakers.firstIndex(where: { $0.id == t.id }) { speakers[i].isOn = on }
            } catch {
                problem = "\(t.name): \(error.localizedDescription)"
            }
        }
        for lead in Set(targets.map(\.coordinator)) {
            let group = speakers.filter { $0.coordinator == lead }
            guard let host = speakers.first(where: { $0.id == lead })?.host else { continue }
            if !on, !group.contains(where: \.isOn), (try? await SonosClient.transportState(host)) == "PLAYING" {
                // Some live sources can't be paused. They stay muted, which is still "off".
                if (try? await SonosClient.pause(host)) != nil { pausedByUs.insert(lead) }
            } else if on, group.contains(where: \.isOn), pausedByUs.contains(lead) {
                pausedByUs.remove(lead)
                if (try? await SonosClient.transportState(host)) == "PAUSED_PLAYBACK" {
                    do { try await SonosClient.play(host) }
                    catch { problem = "Switched on, but the music couldn't be resumed." }
                }
            }
        }
        busy.subtract(targets.map(\.id))
        generation += 1
        await refresh()
    }

    func partners(of s: Speaker) -> [Speaker] {
        speakers.filter { $0.coordinator == s.coordinator && $0.id != s.id }
    }

    /// Groups `ids` with the speaker `id`. Whichever side is already playing keeps its music.
    func group(_ id: String, with ids: [String]) async {
        guard busy.isEmpty, let me = speakers.first(where: { $0.id == id }) else { return }
        let others = speakers.filter { ids.contains($0.id) }
        let lead = me.playing ? me.coordinator : (others.first(where: \.playing)?.coordinator ?? me.coordinator)
        // When the music comes from the other side, this speaker's whole group moves over.
        let wanted = others + [me] + partners(of: me)
        let joiners = wanted.filter { $0.coordinator != lead }
        await regroup(joiners, expect: { s in s.coordinator == lead }) {
            try await SonosClient.join($0.host, coordinator: lead)
        }
        // Someone who adds a speaker expects to hear it.
        let silent = speakers.filter { s in !s.isOn && (s.id == id || ids.contains(s.id)) }.map(\.id)
        if !silent.isEmpty { await set(silent, on: true) }
    }

    /// Takes one speaker out of its group. The rest keep playing.
    func ungroup(_ id: String) async {
        guard busy.isEmpty, let s = speakers.first(where: { $0.id == id }), !partners(of: s).isEmpty else { return }
        await regroup([s], expect: { $0.coordinator == $0.id }) { try await SonosClient.leave($0.host) }
    }

    /// Keeps the group's music on this speaker only.
    func playOnly(_ id: String) async {
        guard busy.isEmpty, let me = speakers.first(where: { $0.id == id }) else { return }
        // The leader goes last, so that this speaker is the only one left to inherit the music.
        let others = partners(of: me).sorted { a, _ in a.id != a.coordinator }
        await regroup(others, expect: { $0.coordinator == $0.id }) { try await SonosClient.leave($0.host) }
        if speakers.first(where: { $0.id == id })?.isOn == false { await set([id], on: true) }
    }

    private func regroup(_ targets: [Speaker], expect: (Speaker) -> Bool,
                         _ action: (Speaker) async throws -> Void) async {
        guard !targets.isEmpty else { return }
        generation += 1
        busy = Set(speakers.map(\.id))
        problem = nil
        var changed: [String] = []
        for t in targets {
            do { try await action(t); changed.append(t.id) }
            catch { problem = "\(t.name): \(error.localizedDescription)" }
        }
        busy = []
        generation += 1
        // Speakers take a moment to agree on the new groups.
        for _ in 0..<10 {
            await refresh()
            if speakers.filter({ changed.contains($0.id) }).allSatisfy(expect) { return }
            try? await Task.sleep(for: .milliseconds(400))
        }
        if problem == nil { problem = "The speakers didn't confirm the new grouping." }
    }

    /// Updates the slider at once and sends only the latest value to the speaker.
    func setVolume(_ id: String, _ volume: Int) {
        guard let i = speakers.firstIndex(where: { $0.id == id }), speakers[i].volume != volume else { return }
        generation += 1
        speakers[i].volume = volume
        let s = speakers[i]
        volumeTasks[id]?.cancel()
        volumeTasks[id] = Task {
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            do { try await SonosClient.setVolume(s.host, volume) }
            catch { if !Task.isCancelled { problem = "\(s.name): \(error.localizedDescription)" } }
            if !Task.isCancelled { volumeTasks[id] = nil }
        }
    }
}
