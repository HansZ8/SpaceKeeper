import Foundation

// Respect the system or per-app preferred language, including zh-Hans-US.
nonisolated func localized(_ english: String, _ simplified: String) -> String {
    Language.simplified ? simplified : english
}

private enum Language {
    nonisolated static let simplified = Bundle.preferredLocalizations(
        from: ["en", "zh-Hans"], forPreferences: Locale.preferredLanguages
    ).first == "zh-Hans"
}
