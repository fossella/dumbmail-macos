import Foundation
import LocalAuthentication
import os

/// Asks the Mac's owner to prove it's them (Touch ID, Apple Watch, or the Mac's login password)
/// just before an action that changes a login, weakens security, or moves private keys: saving
/// an account's login or server, removing an account, turning off cache encryption, setting
/// the backup passphrase, backing up private keys, restoring, deleting your own PGP key.
/// Someone at an unlocked Mac can read mail, but not do these without the password.
///
/// Each answer goes to the system log (subsystem `app.dumbmail`, category `security`).
enum OwnerCheck {
    private static let log = Logger(subsystem: "app.dumbmail", category: "security")

    /// True if the owner confirmed. `reason` finishes macOS's sentence "dumbmail is trying
    /// to …", so it starts with a verb: "remove the account Work". `action` names it in the
    /// log, without the account names or addresses `reason` may have.
    @MainActor
    static func confirm(_ action: StaticString, reason: String) async -> Bool {
        // Fails closed: true only when macOS says the owner proved it's them, or in the one
        // case below. Any other answer or error is a no.
        let context = LAContext()
        var unavailable: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &unavailable) else {
            // A Mac account with no login password has nothing to check against; refusing
            // would lock its owner out of their own settings. Only that; any other reason the
            // check can't run (locked out, unavailable) is a no.
            if unavailable?.domain == LAErrorDomain, unavailable?.code == LAError.passcodeNotSet.rawValue {
                log.notice("no login password on this Mac; allowed: \(action, privacy: .public)")
                return true
            }
            log.error("owner check couldn\u{2019}t run (\(unavailable?.code ?? 0)); denied: \(action, privacy: .public)")
            return false
        }
        do {
            try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
            log.notice("owner confirmed: \(action, privacy: .public)")
            return true
        } catch {
            log.notice("owner check not passed (\((error as NSError).code)); denied: \(action, privacy: .public)")
            return false
        }
    }
}
