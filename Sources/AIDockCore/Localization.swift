import Foundation

/// Localized UI text. The key is the English text itself; translations live in
/// `Support/Localization/<lang>.lproj/Localizable.strings` and are copied into the app bundle.
///
/// - Every user-visible string goes through `L(...)`, so `scripts/check-l10n.py` can find all keys.
/// - With arguments, the key is a `String(format:)` pattern: `L("%d apps in %@", count, name)`.
/// - Outside the app bundle (tests, command-line rendering) there are no translations: the English key is returned.
public func L(_ key: String, _ arguments: CVarArg...) -> String {
    let format = Bundle.main.localizedString(forKey: key, value: key, table: nil)
    return arguments.isEmpty ? format : String(format: format, locale: Locale.current, arguments: arguments)
}
