import Foundation
import Network
import Security

// The ICE onboard portal API. Undocumented; field notes in ../../API.md.

struct Status: Decodable {
    let speed: Double
    let gpsStatus: String?
    let internet: String?
    let series: String?
    let tzn: String?
    let trainType: String?
    let wagonClass: String?
}

struct TripResponse: Decodable {
    let trip: Trip
}

struct Trip: Decodable {
    let tripDate: String?
    let trainType: String?
    let vzn: String?
    let totalDistance: Double?   // no distances at all in the newer format
    let distanceFromLastStop: Double?
    let stopInfo: StopInfo
    let stops: [Stop]
}

struct StopInfo: Decodable {
    let actualNext: String?
    let actualLast: String?
    let finalStationName: String?
}

struct Stop: Decodable {
    struct Station: Decodable { let evaNr: String; let name: String }
    struct Timetable: Decodable {
        let scheduledArrivalTime: Double?
        let actualArrivalTime: Double?
        let scheduledDepartureTime: Double?
        let actualDepartureTime: Double?
        let arrivalDelay: String?
        let departureDelay: String?
    }
    struct Track: Decodable { let scheduled: String?; let actual: String? }
    struct Info: Decodable { let passed: Bool?; let distanceFromStart: Double? }
    struct DelayReason: Decodable { let text: String? }

    let station: Station
    let timetable: Timetable
    let track: Track
    let info: Info
    let delayReasons: [DelayReason]?
    let cancelled: Bool?         // only the newer format says so
}

/// The flat answer newer trains give at `trip`. No distances, one time per stop.
struct NewerTrip: Decodable {
    struct Stop: Decodable {
        let stationName: String
        let stationEvaNumber: String?
        let scheduledTime: String?
        let actualTime: String?
        let scheduledPlatform: String?
        let actualPlatform: String?
        let cancelled: Bool?
        let notifications: [Notification]?
    }
    /// Only ever seen empty, so any shape is accepted: a string, or an object with a text.
    struct Notification: Decodable {
        enum Key: CodingKey { case text, message }
        let text: String?
        init(from decoder: Decoder) throws {
            let object = try? decoder.container(keyedBy: Key.self)
            text = (try? decoder.singleValueContainer().decode(String.self))
                ?? (try? object?.decode(String.self, forKey: .text))
                ?? (try? object?.decode(String.self, forKey: .message))
        }
    }
    /// A string here, but `status` sends the same field as a number, so either will do.
    struct TrainNumber: Decodable {
        let text: String?
        init(from decoder: Decoder) throws {
            let value = try decoder.singleValueContainer()
            text = (try? value.decode(String.self)) ?? (try? value.decode(Int.self)).map(String.init)
        }
    }

    let displayValue: String?    // "ICE 2000"
    let vzn: TrainNumber?
    let actualNextStop: Int?     // index into stops
    let actualCurrentStop: Int?
    let stops: [Stop]
}

extension Trip {
    init(_ newer: NewerTrip, now: Date = Date()) {
        let all = newer.stops
        // A cancelled stop is never the next one, the last one or the destination.
        let served = all.indices.filter { all[$0].cancelled != true }
        /// Whether the clock puts the train past a stop; nil when the stop has no time.
        func isDue(_ i: Int) -> Bool? {
            (Self.milliseconds(all[i].actualTime) ?? Self.milliseconds(all[i].scheduledTime))
                .map { $0 < now.timeIntervalSince1970 * 1000 }
        }
        // Without a usable index the clock decides, as it does for the train's place on the bar.
        let index = (newer.actualNextStop ?? newer.actualCurrentStop).flatMap { all.indices.contains($0) ? $0 : nil }
        let next = index.map { i in served.first { $0 >= i } ?? i } ?? served.first { isDue($0) == false }
        let last = served.last { i in next.map { i < $0 } ?? (isDue(i) == true) }
        /// Cancelled stops between the last one and the next go by the clock: the index skips them.
        func passed(_ i: Int) -> Bool {
            i <= last ?? -1 || (i < next ?? all.count && isDue(i) == true)
        }
        // The app finds stops by id, so a second call at the same station needs its own.
        let stations = all.map { $0.stationEvaNumber ?? $0.stationName }
        func id(_ i: Int) -> String {
            stations[..<i].contains(stations[i]) ? "\(stations[i])#\(i)" : stations[i]
        }

        let name = (newer.displayValue ?? "").split(separator: " ", maxSplits: 1).map(String.init)
        trainType = name.first
        vzn = name.count > 1 ? name[1] : newer.vzn?.text
        // The format has no trip date. This only keys the saved marks, so the UTC day will do.
        tripDate = all.lazy.compactMap(\.scheduledTime).first.map { String($0.prefix(10)) }
        totalDistance = nil
        distanceFromLastStop = nil
        stopInfo = StopInfo(
            actualNext: next.map(id),
            actualLast: last.map(id),
            finalStationName: (served.last ?? all.indices.last).map { all[$0].stationName })
        stops = all.indices.map { i in
            let s = all[i]
            let scheduled = Self.milliseconds(s.scheduledTime), actual = Self.milliseconds(s.actualTime)
            return Stop(
                station: .init(evaNr: id(i), name: s.stationName),
                timetable: .init(scheduledArrivalTime: scheduled, actualArrivalTime: actual,
                                 scheduledDepartureTime: nil, actualDepartureTime: nil,
                                 arrivalDelay: Self.delay(scheduled: scheduled, actual: actual), departureDelay: nil),
                track: .init(scheduled: s.scheduledPlatform, actual: s.actualPlatform),
                info: .init(passed: passed(i), distanceFromStart: nil),
                delayReasons: s.notifications?.map { .init(text: $0.text) },
                cancelled: s.cancelled)
        }
    }

    private static func milliseconds(_ iso: String?) -> Double? {
        guard let iso else { return nil }
        let date = (try? Date(iso, strategy: .iso8601))
            ?? (try? Date(iso, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
        return date.map { $0.timeIntervalSince1970 * 1000 }
    }

    /// "+6" as the older format sends it, in whole minutes; nil when on time or unknown.
    private static func delay(scheduled: Double?, actual: Double?) -> String? {
        guard let scheduled, let actual else { return nil }
        let minutes = Int(((actual - scheduled) / 60_000).rounded(.down))
        return minutes == 0 ? nil : String(format: "%+d", minutes)
    }
}

/// The portal answered, but not with anything usable.
struct NoTrainData: Error {}

/// Where portal JSON comes from: the train, or saved responses for working off the train.
enum PortalSource {
    /// Servers in the order they are tried until one has train data.
    case live([URL])
    case fixtures(URL)

    var isFixtures: Bool {
        switch self {
        case .live: return false
        case .fixtures: return true
        }
    }

    /// The onboard server's own address comes second: on some trains the onboard DNS sends
    /// iceportal.de to DB's public site, which has no train data, while this one still does.
    static let train = PortalSource.live([URL(string: "https://iceportal.de")!, URL(string: "https://172.18.1.110")!])

    /// The server that last had train data. It is asked first, and the trip comes from it.
    @MainActor private static var answering: URL?

    // Off ICE WiFi the host does not resolve or hangs; on it, a single request can take 4 s+.
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 6
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.waitsForConnectivity = false
        return URLSession(configuration: config, delegate: ProvesPortal(), delegateQueue: nil)
    }()

    @MainActor
    func status() async throws -> Status {
        guard case .live(let servers) = self else {
            return try await load(Status.self, live: "status", fixture: "status.json")
        }
        var failure: Error?
        let last = Self.answering
        for server in servers.filter({ $0 == last }) + servers.filter({ $0 != last }) {
            do {
                let status = try await PortalSource.live([server]).load(Status.self, live: "status", fixture: "")
                Self.answering = server
                return status
            } catch {
                // One server answering, even without data, is enough to say the portal answered.
                if !(failure is NoTrainData) { failure = error }
            }
        }
        throw failure ?? NoTrainData()
    }

    /// Newer trains answer at `trip`; older ones have a 404 there and answer at `tripInfo/trip`.
    @MainActor
    func trip() async throws -> Trip {
        if case .live(let servers) = self, servers.count > 1, let server = Self.answering {
            return try await PortalSource.live([server]).trip()
        }
        if let newer = try? await load(NewerTrip.self, live: "trip", fixture: "trip.json"), !newer.stops.isEmpty {
            return Trip(newer)
        }
        return try await load(TripResponse.self, live: "tripInfo/trip", fixture: "trip.json").trip
    }

    private func load<T: Decodable>(_ type: T.Type, live path: String, fixture: String) async throws -> T {
        let data: Data
        switch self {
        case .live(let servers):
            guard let portal = servers.first else { throw NoTrainData() }
            var request = URLRequest(url: portal.appendingPathComponent("api1/rs/\(path)"))
            // Asked by address, the server refuses unless the request names the site.
            if portal.isBareAddress { request.setValue("iceportal.de", forHTTPHeaderField: "Host") }
            let (body, response) = try await Self.session.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw NoTrainData() }
            data = body
        case .fixtures(let dir):
            data = try Data(contentsOf: dir.appendingPathComponent(fixture))
        }
        guard let value = try? JSONDecoder().decode(T.self, from: data) else { throw NoTrainData() }
        return value
    }
}

private extension String {
    var isBareAddress: Bool { IPv4Address(self) != nil || IPv6Address(self) != nil }
}

private extension URL {
    var isBareAddress: Bool { host()?.isBareAddress ?? false }
}

/// A server asked by bare address has to show iceportal.de's certificate, so a stranger's
/// machine at the same address on another network is never taken for the train.
private final class ProvesPortal: NSObject, URLSessionDelegate {
    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge)
        async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        let space = challenge.protectionSpace
        guard space.authenticationMethod == NSURLAuthenticationMethodServerTrust, let trust = space.serverTrust,
              space.host.isBareAddress
        else { return (.performDefaultHandling, nil) }
        SecTrustSetPolicies(trust, SecPolicyCreateSSL(true, "iceportal.de" as CFString))
        return SecTrustEvaluateWithError(trust, nil)
            ? (.useCredential, URLCredential(trust: trust)) : (.cancelAuthenticationChallenge, nil)
    }
}
