import SwiftUI
import MapKit

/// A map with a pin fixed in the centre and a dashed ring showing the radius.
/// Drag the map to move the pin (when `isInteractive`).
struct RadiusMap: View {
    @Binding var region: MKCoordinateRegion
    let radius: Double
    var showsPin = true
    var isInteractive = true
    var pinColor: Color = Theme.ink
    var placeholder: String? = nil
    /// The person's own position as a blue dot (when location is allowed).
    var showsUserLocation = true
    /// A "my location" button that moves the map to the person (interactive maps only).
    var showsLocateButton: Bool? = nil

    @StateObject private var here = UserLocation()
    @State private var wantsLocation = false

    private var locateButtonShown: Bool { showsLocateButton ?? isInteractive }

    var body: some View {
        GeometryReader { geo in
            let metersPerPoint = region.span.latitudeDelta * 111_000 / max(geo.size.height, 1)
            let diameter = min(CGFloat(radius * 2 / max(metersPerPoint, 0.0001)), geo.size.width * 2)
            ZStack {
                Map(coordinateRegion: $region, interactionModes: isInteractive ? .all : [],
                    showsUserLocation: showsUserLocation && here.isAllowed)
                if showsPin {
                    Circle()
                        .fill(Theme.done.opacity(0.16))
                        .overlay(Circle().strokeBorder(Theme.done, style: StrokeStyle(lineWidth: 2, dash: [5, 4])))
                        .frame(width: diameter, height: diameter)
                        .allowsHitTesting(false)
                    Image(systemName: "mappin.circle.fill")
                        .font(.system(size: 30))
                        .foregroundStyle(.white, pinColor)
                        .offset(y: -15)
                        .allowsHitTesting(false)
                } else if let placeholder {
                    Text(placeholder)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.ink)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(.regularMaterial, in: Capsule())
                        .allowsHitTesting(false)
                }
            }
            .overlay(alignment: .topTrailing) {
                if locateButtonShown { locateButton }
            }
        }
        // Tapped the button before location was allowed: move once it is.
        .onChange(of: here.isAllowed) { allowed in
            if allowed && wantsLocation {
                wantsLocation = false
                centerOnUser()
            }
        }
    }

    private var locateButton: some View {
        Button {
            if here.isAllowed {
                centerOnUser()
            } else if here.authorization == .notDetermined {
                wantsLocation = true
                here.askIfNeeded()
            } else if let settings = URL(string: UIApplication.openSettingsURLString) {
                // Turned off earlier: only Settings can turn it back on.
                UIApplication.shared.open(settings)
            }
        } label: {
            Image(systemName: here.isAllowed ? "location.fill" : "location")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Color(red: 0.10, green: 0.45, blue: 0.91))
                .frame(width: 36, height: 36)
                .background(.regularMaterial, in: Circle())
                .shadow(color: .black.opacity(0.12), radius: 3, y: 1)
        }
        .buttonStyle(PressableStyle())
        .padding(10)
        .accessibilityLabel("Show my location")
    }

    private func centerOnUser() {
        Task {
            guard let location = await here.current() else { return }
            withAnimation(.easeInOut(duration: 0.4)) {
                region = MKCoordinateRegion(center: location.coordinate, latitudinalMeters: 700, longitudinalMeters: 700)
            }
        }
    }

    /// A region that comfortably shows `radius` around `center`.
    static func region(around center: CLLocationCoordinate2D, radius: Double) -> MKCoordinateRegion {
        MKCoordinateRegion(center: center,
                           latitudinalMeters: max(radius * 5, 600),
                           longitudinalMeters: max(radius * 5, 600))
    }
}

extension Place {
    var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: latitude, longitude: longitude) }
}

func radiusText(_ radius: Double) -> String {
    radius >= 1000 ? String(format: "%.1f km", radius / 1000) : "\(Int(radius)) m"
}
