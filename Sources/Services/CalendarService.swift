import AppKit
import EventKit
import Observation

/// The next timed event in the next 24 hours, from the Mac's calendars (local, asks for access once).
@Observable
final class CalendarService {
    struct Next: Equatable {
        let id: String
        let title: String
        let start: Date
        let end: Date
        let color: NSColor?
        let link: URL?
    }

    private(set) var next: Next?
    /// Fired once per event, about 5 minutes before it starts.
    @ObservationIgnored var onSoon: ((Next) -> Void)?
    @ObservationIgnored private let store = EKEventStore()
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var observer: NSObjectProtocol?
    @ObservationIgnored private var alerted: Set<String> = []

    func setEnabled(_ on: Bool) {
        if on, timer == nil {
            store.requestFullAccessToEvents { granted, _ in
                guard granted else { return }
                DispatchQueue.main.async { MainActor.assumeIsolated { Hub.shared.calendar.refresh() } }
            }
            observer = NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: store, queue: .main) { _ in
                MainActor.assumeIsolated { Hub.shared.calendar.refresh() }
            }
            timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { _ in MainActor.assumeIsolated { self.refresh() } }
            timer?.tolerance = 5
            refresh()
        } else if !on {
            timer?.invalidate()
            timer = nil
            observer.map(NotificationCenter.default.removeObserver)
            observer = nil
            next = nil
        }
    }

    func refresh() {
        guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else { next = nil; return }
        let now = Date()
        let predicate = store.predicateForEvents(withStart: now.addingTimeInterval(-12 * 3600), end: now.addingTimeInterval(24 * 3600), calendars: nil)
        let event = store.events(matching: predicate)
            .filter { !$0.isAllDay && $0.endDate > now && $0.status != .canceled
                && $0.attendees?.first(where: \.isCurrentUser)?.participantStatus != .declined }
            .min { $0.startDate < $1.startDate }
        let found = event.map {
            Next(id: ($0.calendarItemExternalIdentifier ?? $0.title ?? "") + "\($0.startDate.timeIntervalSince1970)",
                 title: $0.title ?? "Evento", start: $0.startDate, end: $0.endDate, color: $0.calendar?.color,
                 link: MeetingLink.find(in: [$0.url?.absoluteString, $0.location, $0.notes]))
        }
        if found != next { next = found }
        if let n = found, n.start > now, n.start.timeIntervalSince(now) <= 330, alerted.insert(n.id).inserted { onSoon?(n) }
    }
}
