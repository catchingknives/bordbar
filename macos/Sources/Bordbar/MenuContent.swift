import Foundation

/// Everything the menu bar shows, worked out from the two portal responses.
/// Pure, so `Bordbar --once` prints exactly what the menu renders.
struct MenuContent {
    /// A stop worth a card: the next one, and the one you marked to get off at.
    struct StopCard {
        let id: String
        let name: String
        let time: String?
        let delay: String?        // "+5", nil when on time or unknown
        let platform: String?
        let platformWas: String?  // set when the platform changed
        let eta: String?          // "in 25 min"
        let distance: String?     // "87 km", nil when the portal sends no distances
        let cancelled: Bool
    }

    enum StopState { case passed, next, upcoming }

    struct StopRow: Identifiable {
        let id: String
        let time: String
        let delay: String?
        let name: String
        let platform: String?
        let state: StopState
        let fraction: Double      // position along the route, 0...1
        let isStart: Bool
        let isExit: Bool
        let cancelled: Bool
    }

    var speed: Int?               // nil when there is no train data
    var emptySymbol = "wifi.slash"
    var emptyTitle = "Not on ICE WiFi"
    var emptyHint = "Connect to WIFIonICE and the speed appears in the menu bar."
    var train = ""
    var destination: String?
    var detail = ""
    var wifi: String?
    var next: StopCard?
    var exit: StopCard?           // nil when unmarked or already passed
    var progress = 0.0
    var startFraction = 0.0       // where your part of the route begins on the bar
    var hasStart = false
    var progressText: String?
    var remainingText: String?
    var journeyPercent = 0
    var stops: [StopRow] = []
    var delayReasons: String?
    var updated: Date?

    /// Train data is coming in; without it the menu bar icon carries an x.
    var connected: Bool { speed != nil }
    var title: String? { speed.map { "\($0) km/h" } }

    static let offline = MenuContent()
    // An empty answer looks the same on a train and at home, so this claims neither.
    static let noTrainData = MenuContent(
        emptySymbol: "train.side.front.car",
        emptyTitle: "No train data",
        emptyHint: "The ICE portal answered, but without speed or trip. Bordbar keeps checking.")

    static func make(status: Status, trip: Trip?, startStop: String? = nil, exitStop: String? = nil,
                     now: Date, updated: Date) -> MenuContent {
        var c = MenuContent()
        c.speed = Int(status.speed.rounded())
        c.updated = updated
        c.train = [trip?.trainType ?? status.trainType, trip?.vzn].compactMap { $0 }.joined(separator: " ")
        c.destination = trip?.stopInfo.finalStationName
        c.detail = [
            status.series.map { "BR \($0)" },
            ["FIRST": "1st class", "SECOND": "2nd class"][status.wagonClass ?? ""],
        ].compactMap { $0 }.joined(separator: " · ")
        c.wifi = status.internet?.lowercased()

        guard let trip else { return c }
        let route = Route(trip, now: now)
        let pos = route.position
        // The bar always draws the whole route; the numbers cover your part of it: from where
        // you got on (else the first stop) to where you get off (else the terminus). They stay
        // on your stop after the train passes it, at 100 %, instead of jumping to the terminus
        // while you step off.
        let from = route.offset(startStop) ?? 0
        let exitEntry = trip.stops.first { $0.station.evaNr == exitStop && route.offset(exitStop) ?? 0 > from }
        let to = route.offset(exitEntry?.station.evaNr) ?? route.total
        let journey = max(1, to - from)
        let travelled = min(journey, max(0, pos - from))
        c.progress = route.fraction(pos)
        c.startFraction = route.fraction(from)
        c.hasStart = startStop != nil && from > 0
        // Truncated, so 100 % means arrived, not 2 km out.
        c.journeyPercent = Int(travelled / journey * 100)
        if route.total > 0 {
            c.progressText = route.byTime
                ? "\(hours(travelled)) of \(hours(journey)) h travel time" : "\(km(travelled)) of \(km(journey))"
            c.remainingText = route.byTime
                ? "\(hours(max(0, to - pos))) h to go" : "\(km(max(0, to - pos))) to go"
        }

        func card(_ s: Stop) -> StopCard {
            let at = arrival(s)
            let cancelled = s.cancelled ?? false
            let (platform, was) = cancelled ? (nil, nil) : platforms(s)
            return StopCard(
                id: s.station.evaNr,
                name: s.station.name,
                time: at.map(hhmm),
                delay: cancelled ? nil : nonEmpty(s.timetable.arrivalDelay),
                platform: platform,
                platformWas: was,
                eta: cancelled ? nil : at.map { minutes(until: $0, now: now) },
                distance: route.byTime ? nil : km(max(0, (route.offset(s.station.evaNr) ?? 0) - pos)),
                cancelled: cancelled)
        }
        c.next = trip.stops.first { $0.station.evaNr == trip.stopInfo.actualNext }.map(card)
        // The card goes once the train has moved on past your stop. Decided by position, not the
        // portal's `passed` flag, which can flip while the train still stands at the platform.
        c.exit = exitEntry.flatMap { to >= pos ? card($0) : nil }

        c.stops = trip.stops.map { s in
            let tt = s.timetable
            let cancelled = s.cancelled ?? false
            return StopRow(
                id: s.station.evaNr,
                time: (tt.scheduledArrivalTime ?? tt.scheduledDepartureTime).map { hhmm(date($0)) } ?? "–",
                delay: cancelled ? nil : nonEmpty(tt.arrivalDelay) ?? nonEmpty(tt.departureDelay),
                name: s.station.name,
                platform: cancelled ? nil : platforms(s).0,
                state: s.station.evaNr == trip.stopInfo.actualNext ? .next : (s.info.passed ?? false) ? .passed : .upcoming,
                fraction: route.fraction(route.offset(s.station.evaNr) ?? 0),
                isStart: s.station.evaNr == startStop,
                isExit: s.station.evaNr == exitStop,
                cancelled: cancelled)
        }

        let reasons = trip.stops.flatMap { $0.delayReasons ?? [] }.compactMap(\.text)
        if !reasons.isEmpty {
            c.delayReasons = NSOrderedSet(array: reasons).array.compactMap { $0 as? String }.joined(separator: "; ")
        }
        return c
    }

    /// Where the stops and the train are along the route: in metres, or in seconds of travel
    /// time when the portal sends no distances.
    struct Route {
        let byTime: Bool
        let total: Double
        let position: Double
        private let offsets: [String: Double]

        func offset(_ evaNr: String?) -> Double? { evaNr.flatMap { offsets[$0] } }
        func fraction(_ offset: Double) -> Double { total > 0 ? offset / total : 0 }

        init(_ trip: Trip, now: Date) {
            let ids = trip.stops.map(\.station.evaNr)
            let distances = trip.stops.compactMap(\.info.distanceFromStart)
            let last = trip.stopInfo.actualLast ?? "", next = trip.stopInfo.actualNext ?? ""
            if let length = trip.totalDistance, length > 0, distances.count == ids.count {
                byTime = false
                total = length
                offsets = Dictionary(zip(ids, distances), uniquingKeysWith: { first, _ in first })
                // The portal's own actualPosition lags badly (API.md); the last stop's offset plus
                // the distance travelled since it does not.
                position = min((offsets[last] ?? 0) + (trip.distanceFromLastStop ?? 0), offsets[next] ?? length, length)
            } else {
                byTime = true
                let start = trip.stops.lazy.filter { $0.cancelled != true }.compactMap(arrival).first ?? now
                // A stop without a time, or with one before its predecessor's, sits on its
                // predecessor. Cancelled stops do not move the ones after them.
                var reached = 0.0
                let times = trip.stops.map { stop in
                    let time = max(reached, arrival(stop)?.timeIntervalSince(start) ?? 0)
                    if stop.cancelled != true { reached = time }
                    return time
                }
                let end = reached
                total = end
                offsets = Dictionary(zip(ids, times.map { min($0, end) }), uniquingKeysWith: { first, _ in first })
                // The clock says how far along the train is, but never short of the last stop
                // or beyond the next one.
                position = min(max(now.timeIntervalSince(start), offsets[last] ?? 0), offsets[next] ?? end)
            }
        }
    }

    private static func arrival(_ s: Stop) -> Date? {
        let tt = s.timetable
        return (tt.actualArrivalTime ?? tt.scheduledArrivalTime ?? tt.actualDepartureTime ?? tt.scheduledDepartureTime).map(date)
    }

    /// Current platform, plus the scheduled one when it changed.
    private static func platforms(_ s: Stop) -> (String?, String?) {
        let actual = nonEmpty(s.track.actual), scheduled = nonEmpty(s.track.scheduled)
        if let actual, let scheduled, actual != scheduled { return (actual, scheduled) }
        return (actual ?? scheduled, nil)
    }

    private static func minutes(until at: Date, now: Date) -> String {
        let mins = Int((at.timeIntervalSince(now) / 60).rounded())
        if mins <= 0 { return "arriving" }
        return mins < 60 ? "in \(mins) min" : "in \(mins / 60) h \(mins % 60) min"
    }

    private static func nonEmpty(_ s: String?) -> String? { (s?.isEmpty ?? true) ? nil : s }
    private static func date(_ ms: Double) -> Date { Date(timeIntervalSince1970: ms / 1000) }
    private static func hhmm(_ d: Date) -> String { hourMinute.string(from: d) }
    static func km(_ m: Double) -> String { m < 10_000 ? String(format: "%.1f km", m / 1000) : "\(Int((m / 1000).rounded())) km" }

    /// Seconds as "1:05".
    private static func hours(_ s: Double) -> String {
        let mins = Int((s / 60).rounded())
        return String(format: "%d:%02d", mins / 60, mins % 60)
    }

    private static let hourMinute: DateFormatter = { let f = DateFormatter(); f.dateFormat = "HH:mm"; return f }()
}

extension MenuContent {
    func printed() {
        print("MENU BAR: \(title ?? "(symbol with x)")")
        guard speed != nil else { print("\(emptyTitle)\n\(emptyHint)"); return }
        print("\(train) → \(destination ?? "?")  |  \(detail)  |  WiFi \(wifi ?? "?")")
        if let n = next {
            print("NEXT: \(n.name)  \(n.time ?? "–") \(n.cancelled ? "cancelled" : n.delay ?? "")  Gl. \(n.platform ?? "–")\(n.platformWas.map { " (was \($0))" } ?? "")  \(n.eta ?? "")  \(n.distance ?? "")")
        }
        if let e = exit { print("EXIT: \(e.name)  \(e.time ?? "–") \(e.cancelled ? "cancelled" : e.delay ?? "")  Gl. \(e.platform ?? "–")  \(e.eta ?? "")  \(e.distance ?? "")") }
        print("PROGRESS: bar \(Int((progress * 100).rounded()))%  journey \(journeyPercent)%  \(progressText ?? "")  \(remainingText ?? "")")
        for s in stops { print("  [\(s.state)\(s.isStart ? ",START" : "")\(s.isExit ? ",EXIT" : "")] \(s.time) \(s.delay ?? "  ") \(s.name)  \(s.cancelled ? "cancelled" : "Gl. \(s.platform ?? "–")")  @\(String(format: "%.2f", s.fraction))") }
        if let delayReasons { print("DELAY: \(delayReasons)") }
    }
}
