import AppKit
import CaptureCore
import Combine

/// The user's settings, kept in UserDefaults as one JSON value. Views bind to `settings`; every change is saved
/// and announced to the controller (which re-registers shortcuts and so on).
final class AppModel: ObservableObject {
    private let defaults: UserDefaults
    private static let key = "settings"

    @Published var settings: Settings {
        didSet {
            guard settings != oldValue else { return }
            defaults.set(settings.encoded(), forKey: AppModel.key)
            onChange(oldValue, settings)
        }
    }

    /// Called after each change with the old and new values.
    var onChange: (Settings, Settings) -> Void = { _, _ in }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        settings = Settings.decode(defaults.data(forKey: AppModel.key))
    }
}
