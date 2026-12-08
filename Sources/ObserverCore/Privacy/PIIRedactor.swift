import Foundation

/// Removes personal data and secrets from captured text: a port of screenpipe's `pii_removal.rs`
/// (`remove_pii`).
///
/// Each match is replaced with its bracketed tag, such as `[EMAIL]`. A password keyword followed by
/// `:` or `=` keeps the keyword, and only the value becomes `[PASSWORD]`.
///
/// The patterns and their order are copied verbatim, including screenpipe's duplicate GitHub,
/// OpenAI and Anthropic entries, because the order decides which tag wins when patterns overlap.
/// They run on ICU (`NSRegularExpression`), whose `\b`, `\d` and leftmost-first alternation behave
/// like Rust's `regex` crate for these patterns.
public enum PIIRedactor {
    /// Returns `text` with every PII match replaced by its tag, or `text` unchanged when nothing matches.
    ///
    /// Screenpipe's algorithm:
    /// 1. Find which patterns match the original text (its `RegexSet` pass).
    /// 2. Replace password-context values with `[PASSWORD]`.
    /// 3. Run each pattern that matched in step 1, in list order, on the progressively sanitized text.
    ///
    /// A pattern that only matches after an earlier replacement is therefore not applied, as in screenpipe.
    public static func redact(_ text: String) -> String {
        let matched = patterns.filter { $0.regex.matches(text) }
        guard !matched.isEmpty else { return text }

        var sanitized = passwordContext.replacing(in: text, template: "$1[PASSWORD]")
        for pattern in matched where pattern.tag != passwordContextTag {
            // These patterns consume the delimiter after the token, because Rust's regex has no
            // look-around. Screenpipe writes that delimiter back after the tag.
            let template = delimiterCapturingTags.contains(pattern.tag) ? "[\(pattern.tag)]$1" : "[\(pattern.tag)]"
            sanitized = pattern.regex.replacing(in: sanitized, template: template)
        }
        return sanitized
    }

    /// Whether any pattern matches (screenpipe's `contains_pii`).
    static func containsPII(_ text: String) -> Bool {
        patterns.contains { $0.regex.matches(text) }
    }

    /// The tag of the first pattern that matches (screenpipe's `get_pii_type`).
    static func piiType(_ text: String) -> String? {
        patterns.first { $0.regex.matches(text) }?.tag
    }

    // MARK: - Patterns

    struct Pattern: Sendable {
        let regex: NSRegularExpression
        let tag: String
    }

    private static let passwordContextTag = "PASSWORD_CONTEXT"

    private static let delimiterCapturingTags: Set<String> = [
        "ELEVENLABS_KEY", "GOOGLE_OAUTH_TOKEN", "GOOGLE_OAUTH_CLIENT_SECRET",
        "POSTHOG_KEY", "VERCEL_TOKEN", "HUBSPOT_TOKEN",
    ]

    /// Like `PASSWORD_CONTEXT` in `patterns`, with the keyword and separator captured so they can be kept.
    private static let passwordContext = compile(
        #"(?i)((?:master\s+)?(?:password|passcode|passphrase|pin|secret\s*key|unlock\s*code|security\s*code)[\s]*[:=][\s]*)(\S+)"#
    )

    /// Screenpipe's `PII_PATTERNS`, in order.
    static let patterns: [Pattern] = [
        // Financial
        (#"\b(?:\d{4}[-\s]?){3}\d{4}\b"#, "CREDIT_CARD"),
        // Government IDs
        (#"\b\d{3}-\d{2}-\d{4}\b"#, "SSN"),
        // Contact info
        (#"\b[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}\b"#, "EMAIL"),
        // Phone numbers need a country code, a parenthesized area code, or separators;
        // bare digit runs are IDs, not phones (screenpipe #2340).
        (#"\+\d{1,3}[-.\s]?\(?[2-9]\d{2}\)?[-.\s]?\d{3}[-.\s]?\d{4}|\(?[2-9]\d{2}\)[-.\s]?\d{3}[-.\s]?\d{4}|[2-9]\d{2}[-.\s]\d{3}[-.\s]\d{4}"#, "PHONE"),
        // IPv4
        (#"\b(?:(?:25[0-5]|2[0-4][0-9]|[01]?[0-9][0-9]?)\.){3}(?:25[0-5]|2[0-4][0-9]|[01]?[0-9][0-9]?)\b"#, "IP_ADDRESS"),
        // JWT
        (#"\beyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+"#, "JWT_TOKEN"),
        // Private keys
        (#"-----BEGIN[A-Z\s]+PRIVATE KEY-----"#, "PRIVATE_KEY"),
        (#"-----BEGIN[A-Z\s]+SECRET-----"#, "PRIVATE_KEY"),
        // Database connection strings with credentials
        (#"(?i)(?:postgres|postgresql|mysql|mariadb|mongodb|mongodb\+srv|redis|rediss|amqp|amqps)://[^:]+:[^@]+@[^\s]+"#, "CONNECTION_STRING"),
        // Any URL with user:pass@host
        (#"[a-z][a-z0-9+.-]*://[^:]+:[^@]+@[^\s]+"#, "URL_WITH_CREDENTIALS"),
        // Stripe
        (#"\b(?:sk_live|sk_test|pk_live|pk_test|whsec|rk_live|rk_test)_[A-Za-z0-9]{10,}"#, "STRIPE_KEY"),
        // Anthropic
        (#"\bsk-ant-(?:api|admin)\d{2}-[A-Za-z0-9_-]{40,}"#, "ANTHROPIC_KEY"),
        // OpenAI
        (#"\bsk-(?:proj-|svcacct-)?[A-Za-z0-9_-]{40,}\b"#, "OPENAI_KEY"),
        // Google API keys
        (#"\bAIza[A-Za-z0-9_-]{35}\b"#, "GOOGLE_API_KEY"),
        // Bare provider tokens; the trailing group captures the delimiter (see `delimiterCapturingTags`).
        (#"\bsk_[a-f0-9]{48}([^a-f0-9]|$)"#, "ELEVENLABS_KEY"),
        (#"\bAQ\.[A-Za-z0-9_-]{40,}([^A-Za-z0-9_-]|$)"#, "GOOGLE_OAUTH_TOKEN"),
        (#"\bGOCSPX-[A-Za-z0-9_-]{20,}([^A-Za-z0-9_-]|$)"#, "GOOGLE_OAUTH_CLIENT_SECRET"),
        (#"\bphx_[A-Za-z0-9_]{43,48}([^A-Za-z0-9_]|$)"#, "POSTHOG_KEY"),
        (#"\bvcp_[A-Za-z0-9_-]{20,}([^A-Za-z0-9_-]|$)"#, "VERCEL_TOKEN"),
        (#"\bpat-[a-z]{2}\d-[A-Fa-f0-9]{8}(?:-[A-Fa-f0-9]{4}){3}-[A-Fa-f0-9]{12}([^A-Fa-f0-9-]|$)"#, "HUBSPOT_TOKEN"),
        // Hugging Face
        (#"\bhf_[A-Za-z0-9]{34}\b"#, "HUGGINGFACE_TOKEN"),
        // GitHub modern tokens
        (#"\bgh[pousr]_[A-Za-z0-9]{36,40}\b"#, "GITHUB_TOKEN"),
        // Cloudflare
        (#"\bv1\.0-[A-Za-z0-9_-]{40,}\b"#, "CLOUDFLARE_TOKEN"),
        // Supabase
        (#"\bsb_(?:publishable|secret)_[A-Za-z0-9_-]{5,}"#, "SUPABASE_KEY"),
        // Slack
        (#"\b(?:xoxb|xoxp|xoxe|xoxa|xoxs|xapp)-[A-Za-z0-9-]{10,}"#, "SLACK_TOKEN"),
        // Discord
        (#"\b[A-Za-z0-9_-]{24}\.[A-Za-z0-9_-]{6}\.[A-Za-z0-9_-]{27}"#, "DISCORD_TOKEN"),
        // GitLab
        (#"\b(?:glpat|glcbt|gloas|glsoat)-[A-Za-z0-9_-]{20,}"#, "GITLAB_TOKEN"),
        // npm
        (#"\bnpm_[A-Za-z0-9]{36,}"#, "NPM_TOKEN"),
        // PyPI
        (#"\bpypi-[A-Za-z0-9_-]{50,}"#, "PYPI_TOKEN"),
        // DigitalOcean
        (#"\bdop_v1_[A-Za-z0-9]{64}"#, "DIGITALOCEAN_TOKEN"),
        // Telegram bots
        (#"\b\d{8,10}:[A-Za-z0-9_-]{35}"#, "TELEGRAM_TOKEN"),
        // Twilio
        (#"\bSK[A-Za-z0-9]{32}"#, "TWILIO_KEY"),
        // SendGrid
        (#"\bSG\.[A-Za-z0-9_-]{22}\.[A-Za-z0-9_-]{43}"#, "SENDGRID_KEY"),
        // Mailchimp
        (#"\b[A-Fa-f0-9]{32}-us\d{1,2}"#, "MAILCHIMP_KEY"),
        // AWS
        (#"\bAKIA[0-9A-Z]{16}\b"#, "AWS_KEY"),
        (#"(?i)(?:aws_secret|secret_access_key|aws_secret_access_key)\s*[=:]\s*[A-Za-z0-9/+=]{40}"#, "AWS_SECRET"),
        // Azure
        (#"(?i)(?:azure|az)[_-]?(?:storage|account|key|secret|connection)[_-]?(?:key|string)?\s*[=:]\s*[A-Za-z0-9+/=]{40,}"#, "AZURE_KEY"),
        // Google Cloud service account JSON
        (#""private_key"\s*:\s*"-----BEGIN"#, "GCP_KEY"),
        (#""private_key_id"\s*:\s*"[a-f0-9]{40}""#, "GCP_KEY"),
        // GitHub (older, broader entry)
        (#"\b(?:ghp|gho|ghu|ghs|ghr)_[A-Za-z0-9]{36,}"#, "GITHUB_TOKEN"),
        // OpenAI (older, broader entry)
        (#"\bsk-(?:proj-)?[A-Za-z0-9_-]{20,}"#, "OPENAI_KEY"),
        // Anthropic (older, broader entry)
        (#"\bsk-ant-[A-Za-z0-9_-]{20,}"#, "ANTHROPIC_KEY"),
        // Generic prefixed keys: api_key_xxx, token-xxx
        (#"\b(?:api|key|token|secret|bearer)[-_][A-Za-z0-9_-]{20,}"#, "API_KEY"),
        // Authorization headers
        (#"(?i)\b(?:authorization|bearer)\s*[:\s]\s*[A-Za-z0-9_-]{20,}"#, "AUTH_TOKEN"),
        // SCREAMING_CASE env assignments with sensitive names
        (#"\b[A-Z][A-Z0-9_]*(?:SECRET|TOKEN|KEY|PASSWORD|CREDENTIAL)[A-Z0-9_]*\s*=\s*[^\s,;]{8,}"#, "ENV_SECRET"),
        // IBAN
        (#"\b[A-Z]{2}\d{2}[A-Z0-9]{4}\d{7}(?:[A-Z0-9]?){0,16}\b"#, "IBAN"),
        // Labeled seed phrases (12–24 words)
        (#"(?i)\b(?:seed|recovery|mnemonic|backup)\s*(?:phrase|words?)?\s*[:\s]\s*(?:[a-z]+\s+){11,23}[a-z]+"#, "SEED_PHRASE"),
        // 2FA backup codes
        (#"(?i)(?:backup|recovery|2fa|totp)\s*(?:code|key)s?\s*[:\s]\s*(?:[A-Z0-9]{4,8}[-\s]?){2,}"#, "BACKUP_CODE"),
        // "password: value" and friends; replaced by `passwordContext`, keeping the keyword.
        (#"(?i)(?:master\s+)?(?:password|passcode|passphrase|pin|secret\s*key|unlock\s*code|security\s*code)[\s]*[:=][\s]*\S+"#, passwordContextTag),
        // Masked password dots from OCR
        (#"[•·●○◦⦁⁃]{4,}|\.{8,}|\*{8,}"#, "PASSWORD_DOTS"),
        // Password labels followed by a value with no separator
        (#"(?i)(?:encryption|confirm|enter|your)\s+password\s*[A-Za-z0-9!@#$%^&*]{4,}"#, "PASSWORD_FIELD"),
    ].map { Pattern(regex: compile($0.0), tag: $0.1) }

    private static func compile(_ pattern: String) -> NSRegularExpression {
        do {
            return try NSRegularExpression(pattern: pattern)
        } catch {
            preconditionFailure("Invalid PII pattern \(pattern): \(error)")
        }
    }
}

private extension NSRegularExpression {
    func matches(_ text: String) -> Bool {
        firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    func replacing(in text: String, template: String) -> String {
        stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: template)
    }
}
