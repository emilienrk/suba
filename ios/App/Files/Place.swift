import CoreLocation
import MapKit

/// Where the iPhone is, in the words that an agent reads.
enum Place {
    enum Problem: Error { case refused, unknown }

    /// Close enough to find a street. After a few seconds, the best that came will do.
    private static let precision: CLLocationAccuracy = 40, patience: Duration = .seconds(6)

    static func current() async throws -> String {
        let session = CLServiceSession(authorization: .whenInUse)
        defer { session.invalidate() }
        let location = try await location()
        let place = coordinates(location), accuracy = "à \(Int(max(location.horizontalAccuracy, 1).rounded())) m près"
        var lines = ["\(place), \(accuracy)", "https://maps.apple.com/?ll=\(place.replacing(" ", with: ""))"]
        if let address = await address(location) { lines.insert(address, at: 0) }
        lines[0] = "Ma position : \(lines[0])"
        return lines.joined(separator: "\n")
    }

    private static func location() async throws -> CLLocation {
        let start = ContinuousClock.now
        var best: CLLocation?
        for try await update in CLLocationUpdate.liveUpdates() {
            if update.locationUnavailable, best == nil { throw Problem.unknown }
            if update.authorizationDenied || update.authorizationDeniedGlobally || update.authorizationRestricted { throw Problem.refused }
            if let location = update.location, location.horizontalAccuracy >= 0, location.horizontalAccuracy <= best?.horizontalAccuracy ?? .infinity {
                best = location
            }
            if let best, best.horizontalAccuracy <= precision || ContinuousClock.now - start > patience { return best }
        }
        throw Problem.unknown
    }

    private static func address(_ location: CLLocation) async -> String? {
        guard let request = MKReverseGeocodingRequest(location: location) else { return nil }
        return try? await request.mapItems.first?.address?.fullAddress.replacing("\n", with: ", ")
    }

    private static func coordinates(_ location: CLLocation) -> String {
        let format = FloatingPointFormatStyle<Double>(locale: Locale(identifier: "en_US_POSIX")).precision(.fractionLength(5)).grouping(.never)
        return "\(location.coordinate.latitude.formatted(format)), \(location.coordinate.longitude.formatted(format))"
    }
}
