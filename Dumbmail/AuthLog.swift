import os

/// Refused logins, refused API permissions, and errors while checking them, in the system log
/// (subsystem `app.dumbmail`, category `auth`). Every one ends in the request being denied.
/// Never a password or token, and never an error's text: only its type, a host, or a status.
nonisolated enum AuthLog {
    static let log = Logger(subsystem: "app.dumbmail", category: "auth")
}
