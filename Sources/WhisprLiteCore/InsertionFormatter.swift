import Foundation

/// Only boundary information leaves the Accessibility reader. Command-V replaces
/// the selection, so the two neighbours are outside it.
struct InsertionContext: Sendable {
    let continuesSentence: Bool
    let needsLeadingSpace: Bool
    let needsTrailingSpace: Bool
    let followingPunctuation: Character?
    let hasContinuation: Bool

    init(before: String, after: String) {
        let left = before.last { !$0.isWhitespace || $0.isNewline }
        let right = after.first { !$0.isWhitespace || $0.isNewline }
        continuesSentence = left.map { $0.isLetter || $0.isNumber || ",;".contains($0) } ?? false
        needsLeadingSpace = before.last.map {
            $0.isSpacedWordBoundary || ".,!?;:)]}”’…".contains($0)
        } ?? false
        needsTrailingSpace = after.first?.isSpacedWordBoundary == true
        followingPunctuation = right.flatMap { ".,!?;:…".contains($0) ? $0 : nil }
        hasContinuation = right.map { !$0.isNewline && !$0.isUppercase } ?? false
    }
}

private extension Character {
    // Avoid introducing spaces into uncased scripts such as Chinese and Japanese.
    var isSpacedWordBoundary: Bool { isUppercase || isLowercase || isNumber }
}

/// Only adjusts the paste. History and recovery keep the standalone transcript.
struct InsertionFormatter: Sendable {
    private let protectedTerms: [String: [String]]

    init(dictionary: String = "") {
        let terms = DictionaryEntries(dictionary).entries.map { DictionaryEntries.correction($0)?.written ?? $0 }
        protectedTerms = Dictionary(grouping: terms) { $0.prefix(while: { $0.isLetter }).lowercased() }
    }

    // A capital alone cannot distinguish a name from sentence case. Limit changes to
    // common English starters, preserving unfamiliar words, "I", mixed case and acronyms.
    private static let starters = Set("""
        a about after again all also an and another any are as at back be because before but by
        can check come could did do does doing down each even every few find first for from get give
        go good great had has have he hello help here his how if in into is it just last let like
        look make more much my need new next no not now of on one only or other our out over please
        put quick really right say see send she should so some something still take tell test than
        that the their them then there these they think this those through time to today tomorrow
        too try up us use very want was we well were what when where which who why with without
        work world would you your zero two three four five six seven eight nine ten eleven twelve
        """.split(whereSeparator: \.isWhitespace).map(String.init))

    private func canLowercase(_ text: String) -> Bool {
        let word = text.prefix { $0.isLetter || $0.isNumber || $0 == "_" }
        let lower = word.lowercased()
        guard word.dropFirst().allSatisfy(\.isLowercase), Self.starters.contains(lower) else { return false }
        if let terms = protectedTerms[lower], terms.contains(where: text.hasPrefix) { return false }
        // Preserve initials and likely multi-word names such as "New York".
        let remainder = text[word.endIndex...]
        if word == "A", remainder.first == "." { return false }
        if remainder.first == " ", remainder.dropFirst().first?.isUppercase == true,
           remainder.dropFirst(2).first?.isLowercase == true { return false }
        return true
    }

    func format(_ text: String, context: InsertionContext) -> String {
        guard let first = text.first, let last = text.last else { return text }
        var result = text
        if context.continuesSentence, first.isUppercase, canLowercase(text) {
            result = first.lowercased() + text.dropFirst()
        }
        // Never replace a selection with an empty string. Preserve ellipses and
        // dotted initials before continuing prose, but share a matching mark at the caret.
        let duplicate = last == context.followingPunctuation
        let redundantStop = last == "." && context.hasContinuation
            && !result.hasSuffix("..") && !result.dropLast(2).hasSuffix(".")
        if (duplicate || redundantStop), !result.dropFirst().isEmpty {
            result.removeLast()
        }
        if context.needsLeadingSpace, first.isSpacedWordBoundary || "([{“".contains(first) {
            result.insert(" ", at: result.startIndex)
        }
        if context.needsTrailingSpace, result.last?.isWhitespace == false {
            result.append(" ")
        }
        return result
    }
}
