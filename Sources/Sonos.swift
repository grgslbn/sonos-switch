import Foundation
import Network

struct SonosError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// Minimal client for the local control interface every Sonos speaker exposes on port 1400.
struct SonosClient {
    enum Service: String {
        case transport = "AVTransport", rendering = "RenderingControl", topology = "ZoneGroupTopology"
        var path: String { self == .topology ? "ZoneGroupTopology" : "MediaRenderer/\(rawValue)" }
    }

    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 4
        c.connectionProxyDictionary = [:]
        return URLSession(configuration: c)
    }()

    /// Arguments are fixed keywords, integers and checked speaker IDs, so they need no XML escaping.
    @discardableResult
    static func call(_ host: String, _ service: Service, _ action: String,
                     _ args: [(String, String)] = []) async throws -> [String: String] {
        guard let url = URL(string: "http://\(host):1400/\(service.path)/Control") else {
            throw SonosError(message: "Bad speaker address")
        }
        let urn = "urn:schemas-upnp-org:service:\(service.rawValue):1"
        let all = (service == .topology ? [] : [("InstanceID", "0")]) + args
        let body = all.map { "<\($0.0)>\($0.1)</\($0.0)>" }.joined()
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("text/xml; charset=\"utf-8\"", forHTTPHeaderField: "Content-Type")
        req.setValue("\"\(urn)#\(action)\"", forHTTPHeaderField: "SOAPACTION")
        req.httpBody = Data("""
        <?xml version="1.0"?><s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" \
        s:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/"><s:Body>\
        <u:\(action) xmlns:u="\(urn)">\(body)</u:\(action)></s:Body></s:Envelope>
        """.utf8)
        let (data, response) = try await session.data(for: req)
        let values = LeafParser.parse(data)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw SonosError(message: "Speaker refused \(action) (error \(values["errorCode"] ?? "unknown"))")
        }
        return values
    }

    static func topology(_ host: String) async throws -> [Member] {
        let state = try await call(host, .topology, "GetZoneGroupState")["ZoneGroupState"] ?? ""
        return TopologyParser.parse(Data(state.utf8))
    }
    static func transportState(_ host: String) async throws -> String {
        try await call(host, .transport, "GetTransportInfo")["CurrentTransportState"] ?? ""
    }
    static func isMuted(_ host: String) async throws -> Bool {
        try await call(host, .rendering, "GetMute", [("Channel", "Master")])["CurrentMute"] == "1"
    }
    static func volume(_ host: String) async throws -> Int {
        Int(try await call(host, .rendering, "GetVolume", [("Channel", "Master")])["CurrentVolume"] ?? "") ?? 0
    }
    static func setMuted(_ host: String, _ muted: Bool) async throws {
        try await call(host, .rendering, "SetMute", [("Channel", "Master"), ("DesiredMute", muted ? "1" : "0")])
    }
    static func setVolume(_ host: String, _ volume: Int) async throws {
        try await call(host, .rendering, "SetVolume",
                       [("Channel", "Master"), ("DesiredVolume", String(min(100, max(0, volume))))])
    }
    static func play(_ host: String) async throws { try await call(host, .transport, "Play", [("Speed", "1")]) }
    static func pause(_ host: String) async throws { try await call(host, .transport, "Pause") }
    /// Makes a speaker play whatever the group led by `coordinator` plays.
    static func join(_ host: String, coordinator: String) async throws {
        guard coordinator.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }) else {
            throw SonosError(message: "Unexpected speaker ID")
        }
        try await call(host, .transport, "SetAVTransportURI",
                       [("CurrentURI", "x-rincon:\(coordinator)"), ("CurrentURIMetaData", "")])
    }
    /// Takes a speaker out of its group. If it led the group, Sonos hands the music to the others.
    static func leave(_ host: String) async throws {
        try await call(host, .transport, "BecomeCoordinatorOfStandaloneGroup")
    }
}

struct Member {
    let id: String, name: String, host: String, coordinator: String, visible: Bool
}

/// Collects the text of each element, keyed by element name.
private final class LeafParser: NSObject, XMLParserDelegate {
    private var values: [String: String] = [:], text = ""
    static func parse(_ data: Data) -> [String: String] {
        let d = LeafParser(), p = XMLParser(data: data)
        p.delegate = d; p.parse()
        return d.values
    }
    func parser(_ p: XMLParser, didStartElement e: String, namespaceURI: String?, qualifiedName: String?,
                attributes: [String: String]) { text = "" }
    func parser(_ p: XMLParser, foundCharacters s: String) { text += s }
    func parser(_ p: XMLParser, didEndElement e: String, namespaceURI: String?, qualifiedName: String?) {
        values[e] = text; text = ""
    }
}

private final class TopologyParser: NSObject, XMLParserDelegate {
    private var members: [Member] = [], coordinator = ""
    static func parse(_ data: Data) -> [Member] {
        let d = TopologyParser(), p = XMLParser(data: data)
        p.delegate = d; p.parse()
        return d.members
    }
    func parser(_ p: XMLParser, didStartElement e: String, namespaceURI: String?, qualifiedName: String?,
                attributes a: [String: String]) {
        if e == "ZoneGroup" { coordinator = a["Coordinator"] ?? "" }
        if e == "ZoneGroupMember", let id = a["UUID"], let host = a["Location"].flatMap({ URL(string: $0)?.host }) {
            members.append(Member(id: id, name: a["ZoneName"] ?? id, host: host,
                                  coordinator: coordinator, visible: a["Invisible"] != "1"))
        }
    }
}

/// Finds speakers through Bonjour. This also sees newly added ones that other speakers don't list yet.
final class Discovery {
    private var browser: NWBrowser?
    /// Called on the main queue with the address of every speaker currently announced.
    func start(onHosts: @escaping (Set<String>) -> Void, onProblem: @escaping (String) -> Void) {
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: "_sonos._tcp", domain: nil), using: .tcp)
        self.browser = browser
        browser.browseResultsChangedHandler = { results, _ in
            onHosts(Set(results.compactMap { r in
                guard case .bonjour(let txt) = r.metadata, let loc = txt["location"] else { return nil }
                return URL(string: loc)?.host
            }))
        }
        browser.stateUpdateHandler = { [weak self, weak browser] state in
            switch state {
            case .waiting, .failed:
                onProblem("Can't search your network. Check System Settings > Privacy & Security > Local Network.")
                // Start again, so the app recovers once permission is granted or the network returns.
                browser?.stateUpdateHandler = nil
                browser?.cancel()
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                    self?.start(onHosts: onHosts, onProblem: onProblem)
                }
            default: break
            }
        }
        browser.start(queue: .main)
    }
}
