import Foundation

/// Turns ALL-CAPS song titles and artists from the API into normal capitalization.
/// Text that already has lowercase letters is never changed.
enum NameCase {

    // MARK: Public

    /// A title: word conversion if it is all caps, otherwise unchanged.
    static func title(_ text: String) -> String {
        isShouty(text) ? convertWords(text) : text
    }

    /// An artist: remembered spellings and known names first, then word conversion.
    /// A normally written artist is remembered so the same artist in caps can be written the same way.
    static func artist(_ text: String) -> String {
        guard isShouty(text) else {
            memory.learn(text)
            return text
        }
        if let known = lookup(text) { return known }
        return split(text).map { token in
            switch token {
            case .separator(let sep): return sep
            case .part(let part): return lookup(part) ?? convertWords(part)
            }
        }.joined()
    }

    /// At least two letters and none of them lowercase.
    static func isShouty(_ text: String) -> Bool {
        var letters = 0
        for ch in text where ch.isLetter {
            if ch.isLowercase { return false }
            letters += 1
        }
        return letters >= 2
    }

    // MARK: Lookups

    private static func key(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespaces).uppercased()
    }

    private static func lookup(_ text: String) -> String? {
        let k = key(text)
        return memory.spelling(for: k) ?? exceptions[k]
    }

    /// Artists whose capitals are intended, or whose spelling word conversion can't guess.
    private static let exceptions: [String: String] = {
        let names = [
            "ABBA", "AJR", "ALMA", "ARTBAT", "ATB", "ATC", "AURORA", "BANKS", "BLACKPINK", "BØRNS",
            "CHVRCHES", "CNCO", "DNCE", "ENHYPEN", "EXO", "GAYLE", "HAIM", "HONNE", "HUGEL", "ILLENIUM",
            "INXS", "JENNIE", "JISOO", "JVKE", "KSI", "LANY", "LISA", "LMFAO", "MEDUZA", "MIKA", "MKTO",
            "MNEK", "MØ", "MUNA", "NERVO", "NSYNC", "OMI", "PSY", "RAYE", "ROSÉ", "SEVENTEEN", "SZA",
            "TWICE", "VIZE", "YUNGBLUD", "ZAYN", "ZHU", "ATEEZ", "ITZY", "ABC", "ELO", "ELP", "EMF",
            "KISS", "OMD", "REO Speedwagon", "UFO", "BAP", "EAV", "PUR", "MIA.", "OK Kid", "RAF Camora",
            "a-ha", "will.i.am", "P!nk", "Ne-Yo", "CeeLo Green", "OutKast", "Run-DMC", "DJ BoBo",
            "DJ Ötzi", "KC and the Sunshine Band", "deadmau5", "CamelPhat", "NewJeans", "FKA twigs",
            "SAINt JHN", "MOTi", "Des'ree", "k.d. lang", "Tiësto", "Rosalía", "AnnenMayKantereit",
            "t.A.T.u.", "Seeed", "blink-182", "LL Cool J", "MC Hammer",
        ]
        var map: [String: String] = [:]
        for name in names { map[name.uppercased()] = name }
        map["TIESTO"] = "Tiësto"
        return map
    }()

    // MARK: Credits

    private enum Token {
        case part(String)
        case separator(String)
    }

    /// Separators between credited artists (matched ignoring case) and how they are written.
    private static let separators: [(match: [Character], output: String)] = [
        (" FEAT. ", " feat. "), (" FEAT ", " feat. "), (" FT. ", " ft. "), (" FT ", " ft. "),
        (" & ", " & "), (" X ", " x "), (", ", ", "),
    ].map { (Array($0.0), $0.1) }

    private static func split(_ text: String) -> [Token] {
        let chars = Array(text)
        var tokens: [Token] = []
        var current: [Character] = []
        var i = 0
        outer: while i < chars.count {
            for sep in separators where i + sep.match.count <= chars.count {
                var matches = true
                for k in 0..<sep.match.count where String(chars[i + k]).uppercased() != String(sep.match[k]) {
                    matches = false
                    break
                }
                if matches {
                    tokens.append(.part(String(current)))
                    tokens.append(.separator(sep.output))
                    current = []
                    i += sep.match.count
                    continue outer
                }
            }
            current.append(chars[i])
            i += 1
        }
        tokens.append(.part(String(current)))
        return tokens
    }

    /// The credited parts of an artist string, without separators.
    fileprivate static func parts(_ text: String) -> [String] {
        split(text).compactMap { token in
            if case .part(let part) = token { return part }
            return nil
        }
    }

    // MARK: Word conversion

    private static func convertWords(_ text: String) -> String {
        let words = text.components(separatedBy: " ")
        return words.enumerated().map { index, word in
            // A lone X between two names is a credit ("A X B" → "A x B").
            if word == "X", index > 0, index < words.count - 1,
               !words[index - 1].isEmpty, !words[index + 1].isEmpty {
                return "x"
            }
            if let credit = creditWord(word) { return credit }
            return convertWord(word)
        }.joined(separator: " ")
    }

    /// FEAT. / FEAT / FT. / FT as a whole word (an opening bracket before it is kept).
    private static func creditWord(_ word: String) -> String? {
        let prefix = word.prefix { !$0.isLetter && !$0.isNumber }
        let core = word.dropFirst(prefix.count)
        switch core.uppercased() {
        case "FEAT.", "FEAT": return String(prefix) + "feat."
        case "FT.", "FT": return String(prefix) + "ft."
        default: return nil
        }
    }

    /// Short forms without a vowel that are still words (MR. → Mr.).
    private static let titleAbbreviations: Set<String> = ["MR", "MRS", "DR", "JR", "SR", "ST"]

    private static func convertWord(_ word: String) -> String {
        let chars = Array(word)
        guard chars.contains(where: \.isLetter) else { return word }
        if chars.contains(where: \.isNumber) { return word }
        // AC/DC, R.E.M., K.I.Z: a dot or slash between two letters.
        if chars.count >= 3 {
            for i in 1..<(chars.count - 1) where (chars[i] == "." || chars[i] == "/")
                && chars[i - 1].isLetter && chars[i + 1].isLetter {
                return word
            }
        }
        if word.contains("-") {
            return word.components(separatedBy: "-").map(convertWord).joined(separator: "-")
        }
        let letters = String(chars.filter(\.isLetter)).uppercased()
        let isAbbreviation = titleAbbreviations.contains(letters) || (letters == "MS" && word.hasSuffix("."))
        if !isAbbreviation && !chars.filter(\.isLetter).contains(where: isVowel) { return word }
        return capitalize(chars)
    }

    private static func isVowel(_ ch: Character) -> Bool {
        let base = String(ch).folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
        return base.contains { "aeiouyøæœ".contains($0) }
    }

    private static let apostrophes: Set<Character> = ["'", "’", "`", "´"]

    /// Lowercase, then capitalize the first letter, a letter after a one-letter prefix and
    /// apostrophe (O'Connor, but Don't and I'm), and the letter after a leading Mc (McCartney).
    private static func capitalize(_ chars: [Character]) -> String {
        var out = chars.map { String($0).lowercased() }
        guard let first = chars.firstIndex(where: \.isLetter) else { return out.joined() }
        out[first] = out[first].uppercased()

        var lettersBefore = 0
        for i in chars.indices {
            if chars[i].isLetter {
                lettersBefore += 1
            } else if apostrophes.contains(chars[i]), lettersBefore == 1, out[first] != "I",
                      i + 1 < chars.count, chars[i + 1].isLetter {
                out[i + 1] = out[i + 1].uppercased()
            }
        }

        let letterIndices = chars.indices.filter { chars[$0].isLetter }
        if letterIndices.count > 2, letterIndices[0] == first,
           out[letterIndices[0]] == "M", out[letterIndices[1]] == "c" {
            out[letterIndices[2]] = out[letterIndices[2]].uppercased()
        }
        return out.joined()
    }

    // MARK: Remembered spellings

    private static let memory = SpellingMemory()

    /// Artist spellings seen written normally, keyed by their uppercased form.
    private final class SpellingMemory: @unchecked Sendable {
        private let lock = NSLock()
        private let defaultsKey = "learnedArtistSpellings"
        private let limit = 3000
        private var spellings: [String: String]

        init() {
            spellings = UserDefaults.standard.dictionary(forKey: defaultsKey) as? [String: String] ?? [:]
        }

        func spelling(for key: String) -> String? {
            lock.lock()
            defer { lock.unlock() }
            return spellings[key]
        }

        func learn(_ artist: String) {
            let candidates = ([artist] + NameCase.parts(artist))
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { value in !NameCase.isShouty(value) && value.contains(where: \.isLowercase) }
            guard !candidates.isEmpty else { return }

            lock.lock()
            var changed = false
            for value in candidates {
                let key = value.uppercased()
                guard spellings[key] != value else { continue }
                // At the limit, keep updating known artists but stop adding new ones.
                guard spellings[key] != nil || spellings.count < limit else { continue }
                spellings[key] = value
                changed = true
            }
            let snapshot = changed ? spellings : nil
            lock.unlock()
            if let snapshot { UserDefaults.standard.set(snapshot, forKey: defaultsKey) }
        }
    }
}
