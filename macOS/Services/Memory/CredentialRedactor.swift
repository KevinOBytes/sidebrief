import Foundation

/// Removes likely credentials from text before it is indexed or sent to a model.
/// Detection is best effort: it catches common formats, not every secret.
enum CredentialRedactor {
    static let replacement = "[removed credential]"

    private static let patterns = [
        // Private key blocks
        #"-----BEGIN [A-Z ]*PRIVATE KEY-----[\s\S]*?(-----END [A-Z ]*PRIVATE KEY-----|$)"#,
        // Keys with a well-known prefix
        #"\b(?:(?:sk|pk|rk|glpat|xox[abprs])[-_]|(?:gh[pousr]|github_pat|hf|npm)_|AIza|ya29\.)[A-Za-z0-9_\-.]{16,}"#,
        #"\b(AKIA|ASIA)[A-Z0-9]{16}\b"#,
        // JSON Web Tokens
        #"\beyJ[A-Za-z0-9_\-]{8,}\.[A-Za-z0-9_\-]{8,}\.[A-Za-z0-9_\-]*"#,
        // Passwords inside connection strings
        #"(?<=://)[^\s:/@]+:[^\s@]+(?=@)"#,
        #"(?i)\bbearer\s+[A-Za-z0-9_\-.=+/]{12,}"#,
        // name=value and "name": "value"
        #"(?i)\b[A-Z0-9_\-]*(api[_-]?key|secret|token|password|passwd)["']?\s*[:=]\s*["']?[^\s"',;]{8,}"#
    ]

    private static let expressions = patterns.compactMap { try? NSRegularExpression(pattern: $0) }

    static func redact(_ text: String) -> String {
        expressions.reduce(text) { result, expression in
            expression.stringByReplacingMatches(
                in: result,
                range: NSRange(result.startIndex..., in: result),
                withTemplate: NSRegularExpression.escapedTemplate(for: replacement)
            )
        }
    }
}
