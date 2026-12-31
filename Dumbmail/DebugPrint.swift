/// `print` in this app writes only in Debug builds, to Xcode's console. A Release build, the one
/// people run, prints nothing: no error text, file paths or server answers anywhere. What a
/// Release build records goes to the system log (Keychain.swift, AuthLog.swift, OwnerCheck.swift),
/// never with secrets or raw error text.
nonisolated func print(_ items: Any..., separator: String = " ", terminator: String = "\n") {
    #if DEBUG
    Swift.print(items.map { "\($0)" }.joined(separator: separator), terminator: terminator)
    #endif
}
