import Foundation
import Testing
@testable import ObserverCore

/// Ports of screenpipe's `pii_removal.rs` tests. The `text_json` tests (no such API here) and the
/// timing tests (flaky on shared CI) are left out.
@Suite struct PIIRedactorTests {
    private func redact(_ text: String) -> String { PIIRedactor.redact(text) }
    private func containsPII(_ text: String) -> Bool { PIIRedactor.containsPII(text) }
    private func piiType(_ text: String) -> String? { PIIRedactor.piiType(text) }

    // MARK: Basics

    @Test func removesMixedPII() {
        #expect(
            redact("My card is 1234-5678-9012-3456 and SSN is 123-45-6789. Email: test@example.com")
                == "My card is [CREDIT_CARD] and SSN is [SSN]. Email: [EMAIL]"
        )
    }

    @Test(arguments: [
        "Hello World", "1234", "not an email", "Room 1234", "Version 1.2.3",
        "The quick brown fox jumps over the lazy dog.", "café — naïve 日本語 🎉",
    ])
    func textWithoutPIIIsUnchanged(text: String) {
        #expect(!containsPII(text))
        #expect(redact(text) == text)
    }

    @Test func creditCards() {
        #expect(containsPII("4532-1234-5678-9012"))
        #expect(containsPII("4532 1234 5678 9012"))
        #expect(containsPII("4532123456789012"))
    }

    @Test func ssnAndEmail() {
        #expect(containsPII("123-45-6789"))
        #expect(containsPII("test@example.com"))
        #expect(containsPII("user.name+tag@domain.co.uk"))
    }

    /// A pipe in the TLD position is not an email (screenpipe fixed `[A-Z|a-z]`).
    @Test func emailTLDIsLettersOnly() {
        #expect(!containsPII("x@y.c|m"))
        #expect(!containsPII("user@host.a|b"))
        #expect(piiType("x@y.c|m") == nil)
    }

    @Test func piiTypes() {
        #expect(piiType("4532-1234-5678-9012") == "CREDIT_CARD")
        #expect(piiType("123-45-6789") == "SSN")
        #expect(piiType("test@example.com") == "EMAIL")
        #expect(piiType("Hello World") == nil)
        #expect(piiType("234-567-8901") == "PHONE")
        #expect(piiType("192.168.1.1") == "IP_ADDRESS")
        #expect(piiType("sk-abcdefghijklmnopqrst") == "OPENAI_KEY")
        #expect(piiType("AKIAIOSFODNN7EXAMPLE") == "AWS_KEY")
        #expect(piiType("ghp_xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx") == "GITHUB_TOKEN")
    }

    // MARK: Phone numbers

    @Test func phoneNumbersNeedFormatting() {
        #expect(containsPII("Call me at 234-567-8901"))
        #expect(containsPII("Phone: (234) 567-8901"))
        #expect(containsPII("Cell: 234.567.8901"))
        #expect(containsPII("+1-234-567-8901"))
        #expect(containsPII("+12345678901"))
        #expect(!containsPII("2345678901"))
        #expect(!containsPII("Room 1234"))
        #expect(!containsPII("Order #12345"))
    }

    @Test func removesPhoneNumbers() {
        #expect(redact("Call me at 234-567-8901") == "Call me at [PHONE]")
        #expect(redact("Phone: (555) 123-4567") == "Phone: [PHONE]")
        #expect(redact("Reach me at +1-800-555-1234") == "Reach me at [PHONE]")
    }

    @Test(arguments: [
        "Call 234-567-8901", "Phone: (234) 567-8901", "Cell: 234.567.8901", "+1-234-567-8901",
        "+1 234 567 8901", "Reach me at (800) 555-1234", "fax: 555-123-4567", "+12345678901",
    ])
    func formattedPhoneNumbersAreRedacted(text: String) {
        #expect(redact(text).contains("[PHONE]"))
    }

    @Test func accessibilityBoundsAreNotPhones() {
        let bounds = #"{"left": 47692, "top": 111658, "width": 44767, "height": 39496}"#
        #expect(redact(bounds) == bounds)
        for value in ["47692", "111658", "44767", "39496", "62796", "16272"] {
            #expect(!containsPII(value))
        }
        let structured = #""left_bound": 47692, "top_bound": 111658, "width_bound": 44767"#
        #expect(redact(structured) == structured)
    }

    @Test(arguments: [
        "frame_id: 549130407", "monitor 605818409", "hash=5542957767813040527", "pid: 25616",
        "elapsed=100.4287155s", "rows_returned=1434", "age: 2624s", "poll=300s", "meeting started (id=68)",
        "2880x1800", "1920x1080",
        "snapshot compaction: 59 frames, 22.2MB to 8.9MB (2.5x), 59 JPEGs deleted",
        "LinkedAccountId: 215805592", "user_id: 3847561290", "order #2581473960", "Account 215805592",
        "Transaction: 9182736450", "frame_id=4829371650", "entity/2581473960/details", "Row 847392",
        "PID: 29384", "build 20250301142530", "2345678901",
        "https://app.example.com/users/3847561290/settings",
        "created_at: 1709312530", "modified: 1709400000", "id: 20250301142530",
    ])
    func numericIDsAreNotRedacted(text: String) {
        #expect(redact(text) == text)
    }

    @Test func clipboardIDsSurvive() {
        let clipboard = "LinkedAccountId: 215805592\nSessionToken: abc123\nTimestamp: 1709312530"
        #expect(redact(clipboard).contains("215805592"))
    }

    // MARK: IP addresses

    @Test func ipAddresses() {
        #expect(containsPII("Server IP: 192.168.1.1"))
        #expect(containsPII("Connect to 10.0.0.1"))
        #expect(containsPII("8.8.8.8"))
        #expect(containsPII("255.255.255.0"))
        #expect(!containsPII("Version 1.2.3"))
        #expect(!containsPII("999.999.999.999"))
        #expect(redact("Server at 192.168.1.100") == "Server at [IP_ADDRESS]")
        #expect(redact("DNS: 8.8.8.8 and 8.8.4.4") == "DNS: [IP_ADDRESS] and [IP_ADDRESS]")
    }

    // MARK: API keys

    @Test func apiKeys() {
        #expect(containsPII("sk-1234567890abcdefghij"))
        #expect(containsPII("api_key_abcdefghijklmnopqrst"))
        #expect(containsPII("token-abcdefghijklmnopqrstuvwx"))
        #expect(containsPII("AKIAIOSFODNN7EXAMPLE"))
        #expect(containsPII("ghp_xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx"))
        #expect(!containsPII("sk-short"))
        #expect(!containsPII("api_key"))
    }

    @Test func removesAPIKeys() {
        #expect(redact("Use key sk-proj-1234567890abcdefghijklmnop") == "Use key [OPENAI_KEY]")
        #expect(redact("AWS: AKIAIOSFODNN7EXAMPLE") == "AWS: [AWS_KEY]")
        #expect(redact("GitHub token: ghp_abcdefghijklmnopqrstuvwxyz1234567890") == "GitHub token: [GITHUB_TOKEN]")
    }

    @Test func mixedNewPatterns() {
        let result = redact("Contact: 555-123-4567, server 10.0.0.1, key sk-abcdefghijklmnopqrstuvwxyz")
        #expect(result.contains("[PHONE]"))
        #expect(result.contains("[IP_ADDRESS]"))
        #expect(result.contains("[OPENAI_KEY]"))
        #expect(!result.contains("555-123-4567"))
        #expect(!result.contains("10.0.0.1"))
        #expect(!result.contains("sk-"))
    }

    // MARK: Password context

    @Test(arguments: [
        ("password: secret123", "password: [PASSWORD]"),
        ("Password: MyP@ssw0rd!", "Password: [PASSWORD]"),
        ("PASSWORD: test", "PASSWORD: [PASSWORD]"),
        ("master password: myMasterSecret", "master password: [PASSWORD]"),
        ("Master Password: bitwarden123", "Master Password: [PASSWORD]"),
        ("passcode: 123456", "passcode: [PASSWORD]"),
        ("PIN: 1234", "PIN: [PASSWORD]"),
        ("secret key: abc123xyz", "secret key: [PASSWORD]"),
        ("unlock code: 9876", "unlock code: [PASSWORD]"),
        ("security code: 789", "security code: [PASSWORD]"),
        ("password=secret123", "password=[PASSWORD]"),
        ("PASSWORD = mypass", "PASSWORD = [PASSWORD]"),
    ])
    func passwordContextKeepsKeyword(input: String, expected: String) {
        #expect(redact(input) == expected)
    }

    /// Only the first token after the keyword is redacted, to avoid over-redacting.
    @Test func passphraseRedactsFirstToken() {
        #expect(redact("passphrase: correct horse battery staple").contains("passphrase: [PASSWORD]"))
    }

    @Test func passwordContextInSentence() {
        let result = redact("Please enter your password: hunter2 to continue")
        #expect(result.contains("password: [PASSWORD]"))
        #expect(result.contains("to continue"))
        #expect(!result.contains("hunter2"))
    }

    @Test func multiplePasswordContexts() {
        let result = redact("password: pass1 and PIN: 1234")
        #expect(result.contains("password: [PASSWORD]"))
        #expect(result.contains("PIN: [PASSWORD]"))
    }

    @Test(arguments: ["I forgot my password", "password manager app", "reset password link"])
    func passwordWordWithoutValueIsKept(text: String) {
        #expect(redact(text) == text)
    }

    @Test func passwordContextWithOtherPII() {
        let result = redact("Email: test@example.com, password: secret123, phone: 555-123-4567")
        #expect(result.contains("[EMAIL]"))
        #expect(result.contains("[PASSWORD]"))
        #expect(result.contains("[PHONE]"))
        #expect(!result.contains("secret123"))
    }

    // MARK: Tokens and keys

    @Test func jwt() {
        let jwt = "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.dozjgNryP4J3jVmNHl0w5N_XgL0n3I9PlFUP0THsR8U"
        #expect(piiType(jwt) == "JWT_TOKEN")
        let result = redact("Token: \(jwt)")
        #expect(result.contains("[JWT_TOKEN]"))
        #expect(!result.contains("eyJ"))
    }

    @Test func stripe() {
        #expect(piiType("whsec_BnlsS222bkRvslineRtsak70Nxo10467") == "STRIPE_KEY")
        #expect(containsPII("sk_live_51ABC123def456GHI789"))
        #expect(containsPII("sk_test_abcdefghijklmnop"))
        #expect(containsPII("pk_live_abcdefghijklmnop"))
        #expect(containsPII("rk_live_abcdefghijklmnop"))
        let result = redact("STRIPE_WEBHOOK_SECRET=whsec_BnlsS222bkRvslineRtsak70Nxo10467")
        #expect(result.contains("[STRIPE_KEY]") || result.contains("[ENV_SECRET]"))
        #expect(!result.contains("BnlsS222"))
    }

    @Test func supabase() {
        #expect(containsPII("sb_publishable_ltaNA123456789"))
        #expect(containsPII("sb_secret_YpotE123456789abcdef"))
        #expect(redact("Key: sb_publishable_ltaNA123456789").contains("[SUPABASE_KEY]"))
    }

    private static let bareProviderTokens: [(String, String)] = [
        ("sk_" + String(repeating: "a", count: 48), "ELEVENLABS_KEY"),
        ("AQ." + String(repeating: "Ab0_-", count: 12) + "A", "GOOGLE_OAUTH_TOKEN"),
        ("phx_" + String(repeating: "A0_", count: 15), "POSTHOG_KEY"),
        ("vcp_" + String(repeating: "Ab0_", count: 8), "VERCEL_TOKEN"),
        ("pat-na2-aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee", "HUBSPOT_TOKEN"),
        ("GOCSPX-" + String(repeating: "Ab0_-", count: 6) + "A", "GOOGLE_OAUTH_CLIENT_SECRET"),
    ]

    @Test(arguments: bareProviderTokens)
    func bareProviderTokensAreRedacted(token: String, tag: String) {
        #expect(piiType(token) == tag)
        #expect(redact(token) == "[\(tag)]")
    }

    @Test(arguments: ["sk_short", "AQ.example", "phx_join", "vcp_cache", "pat-na2-demo", "GOCSPX-example"])
    func providerPrefixLookalikesAreKept(text: String) {
        #expect(redact(text) == text)
    }

    private static let delimitedTokens: [(String, String)] = [
        ("AQ." + String(repeating: "a", count: 39) + "-", "GOOGLE_OAUTH_TOKEN"),
        ("GOCSPX-" + String(repeating: "a", count: 19) + "-", "GOOGLE_OAUTH_CLIENT_SECRET"),
        ("vcp_" + String(repeating: "a", count: 19) + "-", "VERCEL_TOKEN"),
        ("phx_" + String(repeating: "a", count: 42) + "_", "POSTHOG_KEY"),
    ]

    /// These patterns consume the delimiter after the token; the redactor writes it back.
    @Test(arguments: delimitedTokens)
    func providerTokenBoundaryKeepsDelimiter(token: String, tag: String) {
        #expect(redact("key=\(token), next") == "key=[\(tag)], next")
    }

    @Test func overlongProviderTokensAreKept() {
        let elevenLabs = "sk_" + String(repeating: "a", count: 49)
        let postHog = "phx_" + String(repeating: "a", count: 49)
        #expect(redact(elevenLabs) == elevenLabs)
        #expect(redact(postHog) == postHog)
    }

    @Test func envSecrets() {
        #expect(containsPII("STRIPE_SECRET_KEY=sk_live_abc123def456"))
        #expect(containsPII("DATABASE_PASSWORD=mydbpassword123"))
        #expect(containsPII("API_TOKEN=abcdefghijklmnop"))
        #expect(containsPII("SUPABASE_ACCESS_TOKEN=eyJhbGciOi"))
        let result = redact("export STRIPE_SECRET_KEY=sk_live_abc123def456ghi")
        #expect(result.contains("[ENV_SECRET]") || result.contains("[STRIPE_KEY]"))
    }

    @Test func openAI() {
        #expect(containsPII("sk-proj-abcdefghijklmnopqrstuvwxyz"))
        #expect(containsPII("sk-abcdefghijklmnopqrstuvwxyz123"))
        let result = redact("OPENAI_API_KEY=sk-proj-abc123def456ghi789jkl")
        #expect(result.contains("[OPENAI_KEY]") || result.contains("[ENV_SECRET]"))
    }

    @Test func authorizationHeaders() {
        #expect(containsPII("Authorization: Bearer abc123def456ghi789jkl012"))
        #expect(containsPII("bearer eyJhbGciOiJIUzI1NiIsInR5cCI"))
        let result = redact("Authorization: Bearer abc123def456ghi789jkl012mno")
        #expect(result.contains("[AUTH_TOKEN]") || result.contains("[JWT_TOKEN]"))
    }

    @Test func passwordDots() {
        #expect(containsPII("••••••••"))
        #expect(containsPII("●●●●●●●●"))
        #expect(containsPII(".........."))
        #expect(containsPII("****************"))
        let result = redact("Password: ••••••••••")
        #expect(result.contains("[PASSWORD_DOTS]") || result.contains("[PASSWORD]"))
    }

    @Test func passwordFieldsFromOCR() {
        #expect(containsPII("encryption password hesaasasdd"))
        #expect(containsPII("confirm password mySecret123"))
        #expect(containsPII("enter password testpass"))
        #expect(containsPII("set your password newpass123"))
        #expect(redact("encryption password hesaasasdd").contains("[PASSWORD_FIELD]"))
    }

    @Test func combinedNewPatterns() {
        let input = "JWT: eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.abc "
            + "Stripe: whsec_abc123def456ghi789 Supabase: sb_publishable_xyz789 Password: ••••••••"
        let result = redact(input)
        #expect(!result.contains("eyJ"))
        #expect(!result.contains("whsec_"))
        #expect(!result.contains("sb_publishable_"))
        #expect(!result.contains("••••"))
    }

    @Test func realWorldLeaks() {
        #expect(containsPII("whsec_BnlsS222bkRvslineRtsak70Nxo10467"))
        #expect(containsPII("eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSJ9.abc123"))
        #expect(containsPII("encryption password hesaasasdd"))
    }

    @Test(arguments: ["RSA", "OPENSSH", "PGP", "EC", "DSA"])
    func privateKeyHeaders(kind: String) {
        #expect(containsPII("-----BEGIN \(kind) PRIVATE KEY-----"))
    }

    @Test func privateKeyIsRedacted() {
        #expect(redact("Key: -----BEGIN RSA PRIVATE KEY-----").contains("[PRIVATE_KEY]"))
    }

    @Test(arguments: [
        "postgres://user:password123@localhost:5432/mydb", "postgresql://admin:secret@db.example.com/prod",
        "mysql://root:pass@127.0.0.1:3306/database", "mongodb://user:pass@cluster.mongodb.net/db",
        "mongodb+srv://admin:secret@cluster.mongodb.net", "redis://:password@redis.example.com:6379",
        "rediss://:secret@secure-redis.com:6380",
    ])
    func connectionStrings(text: String) {
        #expect(containsPII(text))
    }

    @Test func connectionStringIsRedacted() {
        let result = redact("DATABASE_URL=postgres://user:secret@host/db")
        #expect(result.contains("[CONNECTION_STRING]") || result.contains("[URL_WITH_CREDENTIALS]"))
        #expect(!result.contains("secret"))
    }

    @Test func urlWithCredentials() {
        #expect(containsPII("https://user:password@api.example.com/endpoint"))
        #expect(containsPII("ftp://admin:secret@ftp.server.com/files"))
        #expect(!redact("API: https://apikey:secret@service.com/v1").contains("secret"))
    }

    @Test func slack() {
        #expect(containsPII("xoxb-123456789012-1234567890123-abcdefghijklmnop"))
        #expect(containsPII("xoxp-123456789012-1234567890123-abcdefghijklmnop"))
        #expect(containsPII("xapp-1-A12345678-1234567890123-abcdef"))
        let result = redact("SLACK_TOKEN=xoxb-123456789012-1234567890123-abc")
        #expect(result.contains("[SLACK_TOKEN]") || result.contains("[ENV_SECRET]"))
    }

    @Test func discord() {
        #expect(containsPII("NTk0NzU2NTIxMzc3Nzk2NDEy.XQ0bXQ.vHc7MzY3NDk0NzU2NTIxMzc3Nzk"))
    }

    @Test func gitLab() {
        #expect(containsPII("glpat-xxxxxxxxxxxxxxxxxxxx"))
        #expect(containsPII("glcbt-xxxxxxxxxxxxxxxxxxxx"))
        let result = redact("GITLAB_TOKEN=glpat-abc123def456ghi789jkl012")
        #expect(result.contains("[GITLAB_TOKEN]") || result.contains("[ENV_SECRET]"))
    }

    @Test func npmAndPyPI() {
        #expect(containsPII("npm_abcdefghijklmnopqrstuvwxyz1234567890"))
        #expect(containsPII("pypi-AgEIcHlwaS5vcmcCJGNmNjk2MTZmLWY4MjMtNGNlYy1hMTlmLWMxMWE1MGMz"))
    }

    @Test func telegram() {
        #expect(containsPII("123456789:ABCdefGHIjklMNOpqrsTUVwxyz123456789"))
        #expect(containsPII("9876543210:abcdefghijklmnopqrstuvwxyz123456789"))
    }

    @Test func sendGrid() {
        #expect(containsPII("SG.abcdefghijklmnopqrstuv.wxyz1234567890abcdefghijklmnopqrstuvwxyz123"))
    }

    @Test func anthropic() {
        #expect(containsPII("sk-ant-api03-abcdefghijklmnopqrstuvwxyz"))
        let result = redact("ANTHROPIC_API_KEY=sk-ant-api03-abcdef123456")
        #expect(result.contains("[ANTHROPIC_KEY]") || result.contains("[ENV_SECRET]"))
    }

    @Test func awsSecret() {
        let secret = "aws_secret_access_key = wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY"
        #expect(containsPII(secret))
        #expect(redact(secret).contains("[AWS_SECRET]"))
    }

    @Test(arguments: ["DE89370400440532013000", "GB82WEST12345698765432", "FR7630006000011234567890189"])
    func iban(text: String) {
        #expect(containsPII(text))
        #expect(!redact("Bank account: \(text)").contains(text))
    }

    @Test func seedPhrases() {
        let seed = "seed phrase: abandon ability able about above absent absorb abstract absurd abuse access accident"
        #expect(containsPII(seed))
        #expect(containsPII("recovery words: witch collapse practice feed shame open despair creek road again ice least"))
        #expect(redact(seed).contains("[SEED_PHRASE]"))
    }

    @Test func backupCodes() {
        #expect(containsPII("backup codes: 1234-5678 8765-4321 1111-2222"))
        #expect(containsPII("recovery codes: ABCD1234 EFGH5678 IJKL9012"))
        #expect(containsPII("2fa codes: 12345678 87654321 11112222"))
    }

    @Test func passwordManagerScenarios() {
        #expect(containsPII("password: MyS3cr3tP@ssw0rd!"))
        #expect(containsPII("Master Password: hunter2"))
        #expect(containsPII("••••••••••••"))
        #expect(containsPII("encryption password MyS3cretPass123"))
    }

    // MARK: Coverage of the remaining tags

    /// One sample per tag not exercised by the ported screenpipe tests above.
    @Test(arguments: [
        ("AIza" + String(repeating: "A", count: 35), "GOOGLE_API_KEY"),
        ("hf_" + String(repeating: "a", count: 34), "HUGGINGFACE_TOKEN"),
        ("v1.0-" + String(repeating: "a", count: 40), "CLOUDFLARE_TOKEN"),
        ("dop_v1_" + String(repeating: "a", count: 64), "DIGITALOCEAN_TOKEN"),
        ("SK" + String(repeating: "a", count: 32), "TWILIO_KEY"),
        (String(repeating: "a", count: 32) + "-us6", "MAILCHIMP_KEY"),
        ("AZURE_STORAGE_KEY: " + String(repeating: "A", count: 44), "AZURE_KEY"),
        (#""private_key": "-----BEGIN"#, "GCP_KEY"),
        (#""private_key_id": ""# + String(repeating: "a", count: 40) + #"""#, "GCP_KEY"),
        ("sk-ant-api03-" + String(repeating: "a", count: 40), "ANTHROPIC_KEY"),
    ])
    func remainingTags(text: String, tag: String) {
        #expect(redact("x \(text) y").contains("[\(tag)]"))
    }

    // MARK: Spec scenarios

    @Test func typedEmailIsRedacted() {
        #expect(redact("mail me at jane@example.com") == "mail me at [EMAIL]")
    }

    @Test func copiedGitHubTokenIsRedacted() {
        let token = "ghp_" + String(repeating: "A1b2", count: 9)
        let event = UIEvent.clipboard(.copy, content: "token \(token)", context: context(), stamp: stamp(0))
        guard case .clipboard(_, let content?) = event.kind else {
            Issue.record("expected clipboard content")
            return
        }
        #expect(content.contains("[GITHUB_TOKEN]"))
        #expect(!content.contains(token))
    }
}

/// `PIIRedactor.redact` is the default `redact` hook of the event model.
@Suite struct DefaultRedactionHookTests {
    @Test func elementValueAndAncestorNamesAreRedactedByDefault() {
        let element = ElementContext(
            role: "AXTextField",
            name: "jane@example.com",
            value: "reply to jane@example.com",
            ancestors: [AncestorHop(role: "AXWindow", name: "Inbox — jane@example.com")]
        )
        #expect(element.value == "reply to [EMAIL]")
        #expect(element.ancestors == [AncestorHop(role: "AXWindow", name: "Inbox — [EMAIL]")])
        // Screenpipe does not redact element names.
        #expect(element.name == "jane@example.com")
    }

    @Test func clipboardIsRedactedAfterTruncationByDefault() {
        let content = String(repeating: "a", count: 990) + " jane@example.com"
        let event = UIEvent.clipboard(.copy, content: content, context: context(), stamp: stamp(0))
        // Truncation cuts the address first, so the remainder is no longer an email.
        guard case .clipboard(_, let stored?) = event.kind else {
            Issue.record("expected clipboard content")
            return
        }
        #expect(stored.utf8.count == 1_000)
        #expect(stored.hasSuffix(" jane@e..."))
        let short = UIEvent.clipboard(.copy, content: "jane@example.com", context: context(), stamp: stamp(0))
        #expect(short.kind == .clipboard(.copy, content: "[EMAIL]"))
    }

    @Test func typedTextIsRedactedAtFlush() {
        var buffer = TextBuffer()
        let now = ContinuousClock.now
        _ = buffer.push(.text("mail me at jane@example.com"), context: context(), stamp: stamp(0), now: now)
        let event = buffer.flush()
        #expect(event?.kind == .text("mail me at [EMAIL]"))
        #expect(event?.columns.textLength == 18)
    }
}
