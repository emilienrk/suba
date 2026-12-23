import AVFAudio
import CoreLocation
import EventKit
import Photos
import SubaUI
import SwiftUI
import UserNotifications

/// What iOS lets the app do. Only its own settings change it.
struct PermissionsPage: View {
    @Environment(\.scenePhase) private var phase
    @State private var states: [Permission: Permission.State] = [:]

    var body: some View {
        SettingsForm {
            Section {
                ForEach(Permission.allCases, id: \.self) { permission in
                    LabeledContent {
                        if let state = states[permission] { Text(state.name).foregroundStyle(state == .denied ? Palette.danger : Palette.muted) }
                    } label: {
                        Label(permission.name, systemImage: permission.symbol)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("permission")
                }
            } footer: {
                Text("Suba demande chaque autorisation la première fois qu’elle sert, jamais avant.").foregroundStyle(Palette.muted)
            }
            Section {
                if let settings = URL(string: UIApplication.openSettingsURLString) { Link("Ouvrir les réglages d’iOS", destination: settings) }
            }
        }
        .navigationTitle("Autorisations")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: phase) { for permission in Permission.allCases { states[permission] = await permission.state } }
    }
}

private enum Permission: CaseIterable {
    case microphone, photos, notifications, calendar, reminders, location

    enum State {
        case unasked, allowed, limited, denied

        var name: LocalizedStringKey {
            switch self {
            case .unasked: "Pas encore demandé"
            case .allowed: "Autorisé"
            case .limited: "En partie"
            case .denied: "Refusé"
            }
        }
    }

    var name: LocalizedStringKey {
        switch self {
        case .microphone: "Micro"
        case .photos: "Photos"
        case .notifications: "Notifications"
        case .calendar: "Calendrier"
        case .reminders: "Rappels"
        case .location: "Position"
        }
    }

    var symbol: String {
        switch self {
        case .microphone: "mic"
        case .photos: "photo"
        case .notifications: "bell"
        case .calendar: "calendar"
        case .reminders: "checklist"
        case .location: "location"
        }
    }

    @MainActor var state: State {
        get async {
            switch self {
            case .microphone:
                switch AVAudioApplication.shared.recordPermission {
                case .granted: .allowed
                case .undetermined: .unasked
                default: .denied
                }
            case .photos:
                switch PHPhotoLibrary.authorizationStatus(for: .readWrite) {
                case .authorized: .allowed
                case .limited: .limited
                case .notDetermined: .unasked
                default: .denied
                }
            case .notifications:
                switch await UNUserNotificationCenter.current().notificationSettings().authorizationStatus {
                case .authorized: .allowed
                case .notDetermined: .unasked
                case .denied: .denied
                default: .limited
                }
            case .calendar: Self.state(EKEventStore.authorizationStatus(for: .event))
            case .reminders: Self.state(EKEventStore.authorizationStatus(for: .reminder))
            case .location:
                switch CLLocationManager().authorizationStatus {
                case .authorizedAlways, .authorizedWhenInUse: .allowed
                case .notDetermined: .unasked
                default: .denied
                }
            }
        }
    }

    private static func state(_ status: EKAuthorizationStatus) -> State {
        switch status {
        case .fullAccess: .allowed
        case .writeOnly: .limited
        case .notDetermined: .unasked
        default: .denied
        }
    }
}
