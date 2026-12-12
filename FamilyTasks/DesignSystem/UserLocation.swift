import SwiftUI
import MapKit
import CoreLocation
import Combine

/// The person's own position for the maps (blue dot, "start where I am", locate button).
/// Stays on this phone: it is never sent to the Famtas server or to place search.
@MainActor
final class UserLocation: NSObject, ObservableObject {
    @Published private(set) var authorization: CLAuthorizationStatus
    @Published private(set) var location: CLLocation?

    private let manager = CLLocationManager()
    private var waiters: [CheckedContinuation<CLLocation?, Never>] = []

    var isAllowed: Bool { [.authorizedWhenInUse, .authorizedAlways].contains(authorization) }

    override init() {
        authorization = manager.authorizationStatus
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
        if isAllowed { location = manager.location }
    }

    /// Asks "while using" the first time; later calls do nothing (iOS shows the prompt once).
    func askIfNeeded() {
        if manager.authorizationStatus == .notDetermined { manager.requestWhenInUseAuthorization() }
    }

    /// A current position: the last known one if recent, otherwise one fresh fix (up to ~10 s).
    func current() async -> CLLocation? {
        guard isAllowed else { return nil }
        if let last = manager.location, -last.timestamp.timeIntervalSinceNow < 120 {
            location = last
            return last
        }
        return await withCheckedContinuation { continuation in
            waiters.append(continuation)
            manager.requestLocation()
            Task {
                try? await Task.sleep(nanoseconds: 10_000_000_000)
                self.finish(self.manager.location)
            }
        }
    }

    private func finish(_ found: CLLocation?) {
        if let found { location = found }
        let pending = waiters
        waiters = []
        pending.forEach { $0.resume(returning: found ?? location) }
    }
}

extension UserLocation: CLLocationManagerDelegate {
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor in
            self.authorization = status
            if !self.isAllowed { self.finish(nil) }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        let latest = locations.last
        Task { @MainActor in self.finish(latest) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in self.finish(nil) }
    }
}

extension View {
    /// Opens the map where the person is, like other map apps: once, as soon as a position is
    /// known, and only while `enabled` (e.g. nothing has been picked yet). Asks "while using"
    /// location the first time.
    func startAtUserLocation(_ region: Binding<MKCoordinateRegion>, enabled: Bool,
                             span: CLLocationDistance = 900,
                             onMove: @escaping (MKCoordinateRegion) -> Void = { _ in }) -> some View {
        modifier(StartAtUserLocation(region: region, enabled: enabled, span: span, onMove: onMove))
    }
}

private struct StartAtUserLocation: ViewModifier {
    @Binding var region: MKCoordinateRegion
    let enabled: Bool
    let span: CLLocationDistance
    let onMove: (MKCoordinateRegion) -> Void
    @StateObject private var here = UserLocation()
    @State private var done = false

    func body(content: Content) -> some View {
        content
            .onAppear { if enabled { here.askIfNeeded() } }
            // Something was picked meanwhile: never jump away from it.
            .onChange(of: enabled) { if !$0 { done = true } }
            .task(id: here.isAllowed) {
                guard here.isAllowed, !done, enabled else { return }
                // Instant first move from the last known position, then a fresh fix if that was old.
                if let last = here.location { move(to: last) }
                guard let fresh = await here.current(), enabled, !done else { return }
                move(to: fresh)
                done = true
            }
    }

    private func move(to location: CLLocation) {
        guard !done else { return }
        let new = MKCoordinateRegion(center: location.coordinate, latitudinalMeters: span, longitudinalMeters: span)
        region = new
        onMove(new)
    }
}
