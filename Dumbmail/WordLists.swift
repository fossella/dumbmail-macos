import Foundation
import os

/// Word lists you can edit (bundles' guesses, the tone check), stored only where they differ
/// from the defaults, as JSON (list name → terms) under `key`. What's made from them is kept
/// at hand, since they're read for every message laid out, or every keystroke in Compose.
nonisolated final class EditedWordLists<Value: Sendable>: Sendable {
    let key: String
    /// UserDefaults is safe to use from any thread, though not marked Sendable.
    nonisolated(unsafe) private let defaults: UserDefaults
    private let make: @Sendable ([String: [String]]) -> Value
    private let cache = OSAllocatedUnfairLock<(edited: [String: [String]], value: Value)?>(initialState: nil)

    init(key: String, defaults: UserDefaults = .standard, make: @escaping @Sendable ([String: [String]]) -> Value) {
        self.key = key
        self.defaults = defaults
        self.make = make
    }

    /// The lists as edited (a list not in it is as it came).
    var edited: [String: [String]] { load().edited }

    /// What's made from the lists now.
    var value: Value { load().value }

    /// A list's terms from now on (nil, or the defaults: as it came).
    func set(_ name: String, to terms: [String]?, defaults: [String]) {
        var edited = edited
        edited[name] = terms == defaults ? nil : terms
        save(edited)
    }

    /// Every list as it came.
    func restoreDefaults() { save([:]) }

    private func load() -> (edited: [String: [String]], value: Value) {
        cache.withLock { cached in
            if let cached { return cached }
            var edited: [String: [String]] = [:]
            if let data = defaults.data(forKey: key),
               let decoded = try? JSONDecoder().decode([String: [String]].self, from: data) { edited = decoded }
            let loaded = (edited: edited, value: make(edited))
            cached = loaded
            return loaded
        }
    }

    private func save(_ edited: [String: [String]]) {
        if edited.isEmpty {
            defaults.removeObject(forKey: key)
        } else if let data = try? JSONEncoder().encode(edited) {
            defaults.set(data, forKey: key)
        }
        let value = make(edited)
        cache.withLock { $0 = (edited: edited, value: value) }
    }
}

/// Terms as typed in Settings (separated by commas or new lines), each as `normalize` makes it,
/// without blanks or repeats.
nonisolated func parseTerms(_ text: String, normalize: (String) -> String) -> [String] {
    var seen: Set<String> = []
    return text.split(whereSeparator: { $0 == "," || $0.isNewline }).compactMap { piece in
        let term = normalize(piece.trimmingCharacters(in: .whitespaces))
        guard !term.isEmpty, seen.insert(term).inserted else { return nil }
        return term
    }
}
