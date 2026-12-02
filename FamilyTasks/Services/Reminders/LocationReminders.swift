import CoreLocation
import Foundation
import UserNotifications

/// "Arriving" / "Leaving" reminders for this phone's own open tasks.
///
/// Device-only, by design: arriving or leaving is never sent to the server or to anyone in the
/// family (not even parents). The creator hears about it only when the task is marked done.
///
/// iOS watches at most 20 regions per app. With more places than that, the 19 nearest are watched
/// and the 20th is a "boundary" circle around the person; leaving it wakes the app (even if it was
/// closed) and the nearest 19 are picked again. Adapted from SafeguardNote's LocationReminderManager.
///
/// The list of places is saved on the phone (`Spot`s in UserDefaults), so a region event that
/// relaunches the app in the background can remind without loading the family.
@MainActor
final class LocationReminders: NSObject {
    static let shared = LocationReminders()

    /// One task's place, as much as a reminder needs.
    struct Spot: Codable, Equatable {
        let taskID: UUID
        let taskTitle: String
        let placeName: String
        let latitude: Double
        let longitude: Double
        let radius: Double
        let trigger: PlaceTrigger
        let urgent: Bool

        var regionID: String { LocationReminders.regionPrefix + taskID.uuidString }
        var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: latitude, longitude: longitude) }
    }

    nonisolated static let regionLimit = 20
    private static let regionPrefix = "loc."
    private static let boundaryID = "kinflo-boundary"
    private static let spotsKey = "locationReminders.spots"
    private static let insideKey = "locationReminders.inside"
    /// iOS ignores smaller circles in practice (and fires late for them).
    private static let minRadius: CLLocationDistance = 100

    private let manager = CLLocationManager()
    private var isWatchingSignificantChanges = false
    /// Regions just registered whose current inside/outside state is still wanted.
    private var pendingInitialState: Set<String> = []
    private var authorizationWaiters: [CheckedContinuation<Void, Never>] = []

    private override init() {
        super.init()
        manager.delegate = self
    }

    /// Call at launch, so region events that relaunch the app reach the delegate.
    func start() {
        refreshRegions()
    }

    // MARK: - Tasks → spots

    /// The member's open tasks that have a place. Rebuilt after every change, like `TaskReminders`.
    static func spots(family: Family, tasks: [FamilyTask], memberID: UUID) -> [Spot] {
        let places = Dictionary(family.places.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return tasks
            .filter { $0.status == .open && $0.assigneeIDs.contains(memberID) }
            .compactMap { task in
                guard let reminder = task.location,
                      let place = reminder.custom ?? reminder.placeID.flatMap({ places[$0] }) else { return nil }
                return Spot(taskID: task.id, taskTitle: task.title,
                            placeName: "\(place.emoji) \(place.name)".trimmingCharacters(in: .whitespaces),
                            latitude: place.latitude, longitude: place.longitude, radius: place.radius,
                            trigger: reminder.trigger, urgent: task.priority == .urgent)
            }
    }

    func sync(family: Family, tasks: [FamilyTask], memberID: UUID) {
        let spots = Self.spots(family: family, tasks: tasks, memberID: memberID)
        guard spots != storedSpots else { return }
        storedSpots = spots
        let live = Set(spots.map(\.regionID))
        insideIDs = insideIDs.filter { live.contains($0) }
        refreshRegions()
    }

    /// Signed out: stop watching everything.
    func clearAll() {
        storedSpots = []
        insideIDs = []
        refreshRegions()
    }

    private var storedSpots: [Spot] {
        get {
            guard let data = UserDefaults.standard.data(forKey: Self.spotsKey) else { return [] }
            return (try? JSONDecoder().decode([Spot].self, from: data)) ?? []
        }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: Self.spotsKey) }
    }

    /// Places the person is inside right now (so re-registering a region during rotation doesn't
    /// remind again, and "Leaving" knows they were there).
    private var insideIDs: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: Self.insideKey) ?? []) }
        set { UserDefaults.standard.set(Array(newValue), forKey: Self.insideKey) }
    }

    // MARK: - Permission

    var authorization: CLAuthorizationStatus { manager.authorizationStatus }

    /// Asks for "Always" (needed to remind while the app is closed). Returns once answered.
    func requestAlways() async {
        guard manager.authorizationStatus == .notDetermined || manager.authorizationStatus == .authorizedWhenInUse else { return }
        await withCheckedContinuation { continuation in
            authorizationWaiters.append(continuation)
            manager.requestAlwaysAuthorization()
            // The upgrade prompt from "While Using" may not appear at all (iOS shows it once).
            Task {
                try? await Task.sleep(nanoseconds: 8_000_000_000)
                self.finishAuthorizationWaiters()
            }
        }
    }

    private func finishAuthorizationWaiters() {
        let waiters = authorizationWaiters
        authorizationWaiters = []
        waiters.forEach { $0.resume() }
    }

    // MARK: - Regions

    struct Selection: Equatable {
        var watched: [Spot]
        var boundaryRadius: CLLocationDistance?
    }

    /// Which spots to watch, plus the boundary radius around `location` when not all fit. Pure.
    nonisolated static func select(_ spots: [Spot], near location: CLLocation?, limit: Int = regionLimit,
                       maxBoundary: CLLocationDistance = 100_000) -> Selection {
        guard spots.count > limit else { return Selection(watched: spots) }
        guard let location else { return Selection(watched: Array(spots.prefix(limit - 1))) }
        func edgeDistance(_ s: Spot) -> CLLocationDistance {
            max(0, location.distance(from: CLLocation(latitude: s.latitude, longitude: s.longitude)) - s.radius)
        }
        let sorted = spots.sorted { edgeDistance($0) < edgeDistance($1) }
        // The boundary must end before the nearest unwatched place begins.
        let boundary = min(max(edgeDistance(sorted[limit - 1]), 100), maxBoundary)
        return Selection(watched: Array(sorted.prefix(limit - 1)), boundaryRadius: boundary)
    }

    private func refreshRegions(near location: CLLocation? = nil) {
        let spots = storedSpots
        let canMonitor = CLLocationManager.isMonitoringAvailable(for: CLCircularRegion.self)
            && [.authorizedAlways, .authorizedWhenInUse].contains(manager.authorizationStatus)
        let userLocation = location ?? manager.location
        let maxRadius = manager.maximumRegionMonitoringDistance
        let selection = canMonitor
            ? Self.select(spots, near: userLocation, maxBoundary: min(100_000, maxRadius))
            : Selection(watched: [])

        let current = manager.monitoredRegions.compactMap { $0 as? CLCircularRegion }
        var wanted: [String: CLCircularRegion] = [:]
        for spot in selection.watched {
            let region = CLCircularRegion(center: spot.coordinate,
                                          radius: min(max(spot.radius, Self.minRadius), maxRadius),
                                          identifier: spot.regionID)
            region.notifyOnEntry = true
            region.notifyOnExit = true
            wanted[spot.regionID] = region
        }

        for region in current where region.identifier != Self.boundaryID {
            if let new = wanted[region.identifier], Self.same(new, region) {
                wanted[region.identifier] = nil // already watched as is
            } else {
                manager.stopMonitoring(for: region)
            }
        }
        for region in wanted.values {
            manager.startMonitoring(for: region)
            pendingInitialState.insert(region.identifier)
        }

        for region in current where region.identifier == Self.boundaryID { manager.stopMonitoring(for: region) }
        if let radius = selection.boundaryRadius, let center = userLocation?.coordinate {
            let boundary = CLCircularRegion(center: center, radius: radius, identifier: Self.boundaryID)
            boundary.notifyOnEntry = false
            boundary.notifyOnExit = true
            manager.startMonitoring(for: boundary)
            if !isWatchingSignificantChanges, CLLocationManager.significantLocationChangeMonitoringAvailable() {
                manager.startMonitoringSignificantLocationChanges()
                isWatchingSignificantChanges = true
            }
        } else {
            if canMonitor && spots.count > Self.regionLimit { manager.requestLocation() } // no fix yet
            if isWatchingSignificantChanges && spots.count <= Self.regionLimit {
                manager.stopMonitoringSignificantLocationChanges()
                isWatchingSignificantChanges = false
            }
        }
    }

    private static func same(_ a: CLCircularRegion, _ b: CLCircularRegion) -> Bool {
        a.radius == b.radius && a.center.latitude == b.center.latitude && a.center.longitude == b.center.longitude
    }

    // MARK: - Events

    private func spot(for region: CLRegion) -> Spot? {
        storedSpots.first { $0.regionID == region.identifier }
    }

    private func entered(_ region: CLRegion) {
        guard let spot = spot(for: region) else { return }
        let wasInside = insideIDs.contains(region.identifier)
        insideIDs.insert(region.identifier)
        if spot.trigger == .arriving && !wasInside { remind(spot) }
    }

    private func exited(_ region: CLRegion) {
        guard let spot = spot(for: region) else { return }
        let wasInside = insideIDs.contains(region.identifier)
        insideIDs.remove(region.identifier)
        if spot.trigger == .leaving && wasInside { remind(spot) }
    }

    private func remind(_ spot: Spot) {
        let call = TaskReminders.UrgentCall(
            taskID: spot.taskID,
            title: spot.trigger == .arriving ? "📍 You're at \(spot.placeName)" : "📍 Leaving \(spot.placeName)",
            body: spot.taskTitle
        )
        let content = TaskReminders.makeContent(call, urgent: spot.urgent, ring: false)
        let request = UNNotificationRequest(identifier: "\(Self.regionPrefix)\(spot.taskID.uuidString)",
                                            content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }
}

extension LocationReminders: @preconcurrency CLLocationManagerDelegate {
    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        refreshRegions()
        if manager.authorizationStatus != .notDetermined { finishAuthorizationWaiters() }
        ReminderPermissions.shared.refreshLocation()
    }

    func locationManager(_ manager: CLLocationManager, didStartMonitoringFor region: CLRegion) {
        guard pendingInitialState.contains(region.identifier) else { return }
        manager.requestState(for: region)
    }

    func locationManager(_ manager: CLLocationManager, didDetermineState state: CLRegionState, for region: CLRegion) {
        // Only the first answer after registering; later changes arrive as enter/exit events.
        guard pendingInitialState.remove(region.identifier) != nil else { return }
        switch state {
        case .inside: entered(region)  // already there: an "Arriving" reminder fires now
        case .outside: insideIDs.remove(region.identifier)
        default: break
        }
    }

    func locationManager(_ manager: CLLocationManager, didEnterRegion region: CLRegion) {
        guard region.identifier != Self.boundaryID else { return }
        entered(region)
    }

    func locationManager(_ manager: CLLocationManager, didExitRegion region: CLRegion) {
        if region.identifier == Self.boundaryID {
            refreshRegions(near: manager.location) // a different set may be nearest now
        } else {
            exited(region)
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let latest = locations.last else { return }
        refreshRegions(near: latest)
    }

    func locationManager(_ manager: CLLocationManager, monitoringDidFailFor region: CLRegion?, withError error: Error) {}
    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {}
}
