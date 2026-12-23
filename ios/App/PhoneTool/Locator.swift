import CoreLocation
import MapKit
import SubaCore

/// Where the iPhone is, once. iOS only says it to an app on the screen.
@MainActor
final class Locator: NSObject {
    private let manager = CLLocationManager()
    private var decision: CheckedContinuation<Void, Never>?
    private var search: CheckedContinuation<CLLocation, any Error>?

    /// Throws a `PhoneProblem`, or what CoreLocation says when it does not find it.
    func position() async throws -> [String: JSON] {
        manager.delegate = self
        if manager.authorizationStatus == .notDetermined {
            await withCheckedContinuation { decision in
                self.decision = decision
                manager.requestWhenInUseAuthorization()
            }
        }
        guard [.authorizedWhenInUse, .authorizedAlways].contains(manager.authorizationStatus) else { throw PhoneProblem.notAllowed }
        manager.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
        let found = try await withCheckedThrowingContinuation { search in
            self.search = search
            manager.requestLocation()
        }
        var told: [String: JSON] = [
            "latitude": .number(found.coordinate.latitude), "longitude": .number(found.coordinate.longitude),
            "accuracy_m": .number(found.horizontalAccuracy.rounded()),
        ]
        if let address = await address(of: found) { told["address"] = .string(address) }
        return told
    }

    /// From Apple. Null when it takes too long: the position is enough.
    private func address(of place: CLLocation) async -> String? {
        guard let request = MKReverseGeocodingRequest(location: place) else { return nil }
        let limit = Task {
            try await Task.sleep(for: .seconds(5))
            request.cancel()
        }
        defer { limit.cancel() }
        let address = try? await request.mapItems.first?.address?.fullAddress
        return address?.split(whereSeparator: \.isNewline).joined(separator: ", ")
    }
}

extension Locator: @MainActor CLLocationManagerDelegate {
    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        guard manager.authorizationStatus != .notDetermined else { return }
        decision?.resume()
        decision = nil
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let last = locations.last else { return }
        search?.resume(returning: last)
        search = nil
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: any Error) {
        search?.resume(throwing: error)
        search = nil
    }
}
