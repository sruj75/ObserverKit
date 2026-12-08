/// Window-title indicators of incognito / private browsing: a port of screenpipe's
/// `incognito/titles.rs` (strings from Chromium's `.xtb` and Firefox's `.ftl` translations).
///
/// The list errs broad: skipping a normal window costs less than recording a private one.
/// Bare words like "private" are avoided so titles such as "Private API docs" still record.
enum PrivateBrowsingTitles {
    static func contains(_ title: String) -> Bool {
        guard !title.isEmpty else { return false }
        let lower = title.lowercased()
        return english.contains { lower.contains($0) }
            || localized.contains { lower.contains($0) }
            || cjk.contains { title.contains($0) }
    }

    /// Chrome, Firefox, Edge, Brave and Safari; matched against the lowercased title.
    static let english = [
        "incognito",
        "inprivate",
        "private browsing",
        "private window",
        "private mode",
        "- private",
        "(private)",
        "brave private",
    ]

    /// Lowercase localized strings; matched against the lowercased title.
    static let localized = [
        // German
        "inkognito", "privater modus", "privates fenster",
        // French
        "navigation privée", "navigation privee",
        // Spanish
        "incógnito", "navegación privada", "navegacion privada",
        // Portuguese
        "navegação privada", "navegacao privada", "anônima", "anonima",
        // Italian
        "navigazione anonima",
        // Dutch
        "incognitovenster", "privévenster", "privevenster",
        // Polish
        "przeglądanie prywatne", "przegladanie prywatne",
        // Turkish
        "gizli sekme", "gizli gezinme",
        // Russian
        "инкогнито", "приватное окно",
        // Ukrainian
        "інкогніто", "приватне вікно",
        // Arabic
        "تصفح متخفي", "تصفح خاص",
        // Hindi
        "गुप्त",
        // Thai
        "ไม่ระบุตัวตน",
        // Vietnamese
        "ẩn danh",
        // Czech
        "anonymní", "soukromé prohlížení",
        // Romanian
        "navigare privată",
        // Hungarian
        "inkognitó", "privát böngészés",
        // Swedish
        "inkognitofönster", "privat surfning",
        // Norwegian
        "inkognitovindu", "privat nettlesing",
        // Danish
        "inkognitovindue", "privat browsing",
        // Finnish
        "incognito-ikkuna", "yksityinen selaus",
        // Greek
        "ανώνυμη περιήγηση", "ιδιωτική περιήγηση",
        // Hebrew
        "גלישה בסתר", "גלישה פרטית",
    ]

    /// Scripts without case; matched against the original title.
    static let cjk = [
        // Japanese
        "シークレット", "プライベートブラウジング",
        // Chinese Simplified
        "无痕", "隐身", "隐私浏览",
        // Chinese Traditional
        "無痕", "隱私瀏覽",
        // Korean
        "시크릿", "사생활 보호",
    ]
}
