import Foundation

/// The app's registrations with Google and Microsoft, for "Sign in with…". They come from
/// Config/Secrets.xcconfig (not in git; copy Secrets.example.xcconfig): the client IDs through
/// Info.plist, Google's client secret through a generated Swift file (the "Generate OAuth
/// Secret" build phase), since macOS logs an app's whole Info.plist when it launches.
/// Until a provider's client ID is filled in, its sign-in button says it isn't set up yet.
///
/// None of these is a secret in the usual sense: an app installed on people's Macs can't keep
/// one, which is why the sign-in uses PKCE. Google still asks desktop apps to send the
/// "client secret" it shows, so it's passed along too. They stay out of git so the repository
/// doesn't trip secret scanners.
nonisolated enum OAuthClients {
    /// Looks like "1234567890-abc123def456.apps.googleusercontent.com".
    static let googleClientID = value("DMGoogleClientID")
    /// "GOCSPX-…".
    static let googleClientSecret = OAuthSecret.google.trimmingCharacters(in: .whitespaces)
    /// A UUID like "11111111-2222-3333-4444-555555555555".
    static let microsoftClientID = value("DMMicrosoftClientID")

    private static func value(_ key: String) -> String {
        (Bundle.main.object(forInfoDictionaryKey: key) as? String)?
            .trimmingCharacters(in: .whitespaces) ?? ""
    }
}
