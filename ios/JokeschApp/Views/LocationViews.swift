import CoreLocation
import MapKit
import SwiftUI

/// Ermittelt den aktuellen Standort einmalig (fragt beim ersten Mal nach der Erlaubnis).
@MainActor
final class OneShotLocation: NSObject, CLLocationManagerDelegate {
    enum Failure: LocalizedError {
        case denied
        var errorDescription: String? {
            "Standortzugriff ist nicht erlaubt. Du kannst ihn in den Einstellungen unter Jokesch freigeben."
        }
    }

    private let manager = CLLocationManager()
    private var continuation: CheckedContinuation<CLLocation, Error>?

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
    }

    func current() async throws -> CLLocation {
        try await withCheckedThrowingContinuation { c in
            continuation = c
            handleAuthorization()
        }
    }

    private func handleAuthorization() {
        switch manager.authorizationStatus {
        case .notDetermined: manager.requestWhenInUseAuthorization()
        case .denied, .restricted: finish(.failure(Failure.denied))
        default: manager.requestLocation()
        }
    }

    private func finish(_ result: Result<CLLocation, Error>) {
        continuation?.resume(with: result)
        continuation = nil
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in
            if self.continuation != nil, self.manager.authorizationStatus != .notDetermined { self.handleAuthorization() }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let last = locations.last else { return }
        Task { @MainActor in self.finish(.success(last)) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in self.finish(.failure(error)) }
    }
}

/// Blatt vor dem Senden: zeigt den aktuellen Standort auf einer Karte.
struct LocationShareSheet: View {
    let onSend: (ChatLocation) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var locator = OneShotLocation()
    @State private var location: ChatLocation?
    @State private var error: String?
    @State private var sending = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                if let location {
                    Map(initialPosition: .region(MKCoordinateRegion(
                        center: CLLocationCoordinate2D(latitude: location.latitude, longitude: location.longitude),
                        latitudinalMeters: 400, longitudinalMeters: 400))) {
                        Marker("Mein Standort", coordinate: CLLocationCoordinate2D(latitude: location.latitude, longitude: location.longitude))
                            .tint(Color.jkBlue)
                    }
                    .frame(height: 280)
                    .clipShape(RoundedRectangle(cornerRadius: 20))
                    Text(location.address ?? String(format: "%.5f, %.5f", location.latitude, location.longitude))
                        .font(JKFont.regular(15)).foregroundStyle(Color.jkText)
                        .multilineTextAlignment(.center)
                } else if let error {
                    ContentUnavailableView("Kein Standort", systemImage: "location.slash", description: Text(error))
                } else {
                    ProgressView("Standort wird ermittelt …").font(JKFont.light(14)).frame(maxHeight: .infinity)
                }
                Spacer(minLength: 0)
                Button {
                    guard let location else { return }
                    sending = true
                    Task {
                        do { try await onSend(location); dismiss() } catch { self.error = error.localizedDescription }
                        sending = false
                    }
                } label: {
                    Label("Standort senden", systemImage: "location.fill")
                        .font(JKFont.semibold(16)).frame(maxWidth: .infinity).padding(.vertical, 14)
                        .background(Color.jkBlue, in: RoundedRectangle(cornerRadius: 20))
                        .foregroundStyle(Color.jkText)
                }
                .disabled(location == nil || sending)
                .opacity(location == nil ? 0.4 : 1)
            }
            .padding(20)
            .jkScreen()
            .navigationTitle("Standort teilen")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Abbrechen") { dismiss() } }
            }
            .task { await locate() }
        }
        .presentationDetents([.medium, .large])
    }

    private func locate() async {
        do {
            let loc = try await locator.current()
            var result = ChatLocation(latitude: loc.coordinate.latitude, longitude: loc.coordinate.longitude)
            location = result
            if let p = try? await CLGeocoder().reverseGeocodeLocation(loc).first {
                let street = [p.thoroughfare, p.subThoroughfare].compactMap { $0 }.joined(separator: " ")
                let city = [p.postalCode, p.locality].compactMap { $0 }.joined(separator: " ")
                let text = [street, city].filter { !$0.isEmpty }.joined(separator: ", ")
                if !text.isEmpty { result.address = text; location = result }
            }
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// Standort in einer Chat-Nachricht: kleine Karte plus Adresse, Tippen öffnet Apple Karten.
struct LocationBubbleContent: View {
    let location: ChatLocation
    @Environment(\.openURL) private var openURL

    private var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: location.latitude, longitude: location.longitude)
    }

    var body: some View {
        Button {
            if let url = location.mapsURL { openURL(url) }
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                Map(initialPosition: .region(MKCoordinateRegion(center: coordinate, latitudinalMeters: 500, longitudinalMeters: 500)),
                    interactionModes: []) {
                    Marker("", coordinate: coordinate).tint(Color.jkBlue)
                }
                .frame(width: 220, height: 130)
                .clipShape(RoundedRectangle(cornerRadius: 14))
                .allowsHitTesting(false)
                Label(location.address ?? "Geteilter Standort", systemImage: "mappin.and.ellipse")
                    .font(JKFont.medium(13)).foregroundStyle(Color.jkText)
                    .lineLimit(2)
                    .frame(maxWidth: 220, alignment: .leading)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Standort in Karten öffnen")
    }
}
