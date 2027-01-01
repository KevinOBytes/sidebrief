import Foundation

/// What the user tells the assistant about themselves. Every part is optional.
public struct UserProfile: Sendable, Equatable {
    public var role: String
    public var organization: String
    public var work: String
    public var focus: String
    /// Anything else that helps, such as age, background or how the user likes to come across.
    public var other: String

    public init(role: String = "", organization: String = "", work: String = "", focus: String = "", other: String = "") {
        self.role = role
        self.organization = organization
        self.work = work
        self.focus = focus
        self.other = other
    }

    public var isEmpty: Bool { lines.isEmpty }

    /// The profile as the assistant reads it, or nothing when the user left it empty.
    public func text(for name: String) -> String {
        lines.isEmpty ? "" : "About \(name):\n" + lines.joined(separator: "\n")
    }

    private var lines: [String] {
        [("Role", role), ("Works at", organization), ("What they do", work), ("Focus right now", focus), ("Also", other)]
            .map { ($0, $1.trimmingCharacters(in: .whitespacesAndNewlines)) }
            .filter { !$1.isEmpty }
            .map { "- \($0): \($1)" }
    }
}
