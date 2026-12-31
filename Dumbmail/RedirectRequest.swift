import Foundation

/// Reading a request to the sign-in listener (`LoopbackRedirect` in OAuthProvider.swift).
/// Self-contained (Foundation only), so tests can build it on its own (tests/oauth).
nonisolated enum RedirectRequest {
    /// What a request to the listener was.
    enum Kind: Equatable {
        /// The browser's answer: a `code` or an `error`, every parameter once and well-formed.
        case answer([String: String])
        /// Meant as an answer, but a parameter is repeated, conflicts, or isn't well-formed.
        case malformed
        /// Anything else (the browser asking for /favicon.ico, say): not found.
        case other
    }

    /// "GET /?code=…&state=… HTTP/1.1" → .answer(["code": …, "state": …]). Strict, since any
    /// program on this Mac can send here:
    /// - only a GET for "/" (the redirect URI's path) counts;
    /// - a parameter given twice, even with different capitals or the same value, makes the
    ///   request malformed; one value is never picked over another;
    /// - `code` and `error` together conflict, and are malformed too;
    /// - `code`, `state`, `error` and `error_description` must have the expected characters
    ///   and length. Other parameters (Google's `scope`, Microsoft's `session_state`) are
    ///   checked for repeats only, and never used.
    /// The answer is then used only if its `state` matches the one sent (`OAuthSignIn`).
    static func parse(_ request: Data) -> Kind {
        let text = String(decoding: request.prefix(8192), as: UTF8.self)
        guard let firstLine = text.split(separator: "\r\n", maxSplits: 1).first else { return .other }
        let parts = firstLine.split(separator: " ", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0] == "GET", parts[2].hasPrefix("HTTP/1."),
              let components = URLComponents(string: "http://localhost" + parts[1]),
              components.path == "/" || components.path.isEmpty else { return .other }
        var parameters: [String: String] = [:]
        var seen: Set<String> = []
        for item in components.queryItems ?? [] {
            guard seen.insert(item.name.lowercased()).inserted else { return .malformed }
            parameters[item.name] = item.value ?? ""
        }
        let code = parameters["code"], error = parameters["error"]
        guard code != nil || error != nil else { return .other }
        guard (code == nil) != (error == nil) else { return .malformed }
        for (name, isValid) in rules {
            if let value = parameters[name], !isValid(value) { return .malformed }
        }
        return .answer(parameters)
    }

    /// What each parameter the sign-in reads may hold.
    private static let rules: [String: (String) -> Bool] = [
        // Google's and Microsoft's codes: printable ASCII with no spaces or quotes.
        "code": { $0.count <= 4096 && !$0.isEmpty && $0.unicodeScalars.allSatisfy { (0x21...0x7E).contains($0.value) && !"\"'<>\\`".unicodeScalars.contains($0) } },
        // The state sent was 43 base64url characters (PKCE.verifier); it must match exactly.
        "state": { $0.count <= 128 && !$0.isEmpty && $0.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) && $0.isASCII || $0 == "-" || $0 == "_" } },
        // RFC 6749 error codes: "access_denied", "invalid_scope", …
        "error": { $0.count <= 64 && !$0.isEmpty && $0.unicodeScalars.allSatisfy { ($0.isASCII && CharacterSet.alphanumerics.contains($0)) || $0 == "_" } },
        // Shown to the person as the reason: short, and no control characters.
        "error_description": { $0.count <= 512 && !$0.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) } },
    ]
}
