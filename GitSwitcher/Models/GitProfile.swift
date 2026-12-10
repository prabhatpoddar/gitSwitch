import Foundation

/// Represents a saved Git and GitHub account profile.
/// Sensitive credentials (such as optional PATs) are never stored in this struct;
/// they are stored separately in the macOS Keychain keyed by `id`.
struct GitProfile: Identifiable, Codable, Equatable, Hashable, Sendable {
    let id: UUID
    var name: String
    var gitUsername: String
    var gitEmail: String
    var githubUsername: String
    var createdAt: Date
    var updatedAt: Date

    init(
        id: UUID = UUID(),
        name: String,
        gitUsername: String,
        gitEmail: String,
        githubUsername: String,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.gitUsername = gitUsername
        self.gitEmail = gitEmail
        self.githubUsername = githubUsername
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    /// Returns a trimmed copy of the profile fields.
    func trimmed() -> GitProfile {
        GitProfile(
            id: id,
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            gitUsername: gitUsername.trimmingCharacters(in: .whitespacesAndNewlines),
            gitEmail: gitEmail.trimmingCharacters(in: .whitespacesAndNewlines),
            githubUsername: githubUsername.trimmingCharacters(in: .whitespacesAndNewlines),
            createdAt: createdAt,
            updatedAt: updatedAt
        )
    }

    /// Validates all profile fields for safety and completeness.
    /// Returns an error description if invalid, or `nil` when valid.
    func validationError() -> String? {
        let candidate = trimmed()
        let fields = [candidate.name, candidate.gitUsername, candidate.gitEmail, candidate.githubUsername]

        for field in fields {
            if field.contains("\0") || field.contains("\n") || field.contains("\r") {
                return "Profile fields cannot contain newline or control characters."
            }
        }

        if candidate.name.isEmpty {
            return "Profile name is required (for example, Personal or Company)."
        }
        if candidate.gitUsername.isEmpty {
            return "Git username (user.name) is required."
        }
        if candidate.gitEmail.isEmpty || !candidate.gitEmail.contains("@") || candidate.gitEmail.contains(" ") {
            return "A valid Git email address is required."
        }
        if !Self.isValidGitHubUsername(candidate.githubUsername) {
            return "GitHub username must be 1–39 alphanumeric or hyphen characters, without leading or trailing hyphens."
        }

        return nil
    }

    /// Checks whether the profile matches the live Git, GitHub CLI, and Git HTTPS credential state.
    func matchesSystemState(_ state: SystemGitState) -> Bool {
        let candidate = trimmed()
        guard let currentName = state.gitUserName,
              let currentEmail = state.gitUserEmail,
              let currentGH = state.ghActiveUser else {
            return false
        }

        let credentialMatches: Bool
        if let credentialUser = state.gitCredentialUser {
            credentialMatches = credentialUser.caseInsensitiveCompare(candidate.githubUsername) == .orderedSame
        } else {
            credentialMatches = true
        }

        return currentName == candidate.gitUsername
            && currentEmail == candidate.gitEmail
            && currentGH.caseInsensitiveCompare(candidate.githubUsername) == .orderedSame
            && credentialMatches
    }

    /// Checks whether only the global Git identity matches this profile (even if `gh` differs).
    func matchesGitIdentity(_ state: SystemGitState) -> Bool {
        let candidate = trimmed()
        return state.gitUserName == candidate.gitUsername
            && state.gitUserEmail == candidate.gitEmail
    }

    static func isValidGitHubUsername(_ username: String) -> Bool {
        guard !username.isEmpty, username.count <= 39 else { return false }
        if username.hasPrefix("-") || username.hasSuffix("-") { return false }
        return username.unicodeScalars.allSatisfy { scalar in
            CharacterSet.alphanumerics.contains(scalar) || scalar == "-"
        }
    }
}
