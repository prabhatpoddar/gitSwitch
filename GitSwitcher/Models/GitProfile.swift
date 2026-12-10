import Foundation

/// Supported Git hosting providers for identity, CLI, and HTTPS credential switching.
enum GitProvider: String, Codable, CaseIterable, Identifiable, Sendable {
    case github
    case gitlab
    case bitbucket

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .github:
            return "GitHub"
        case .gitlab:
            return "GitLab"
        case .bitbucket:
            return "Bitbucket"
        }
    }

    var shortLabel: String {
        switch self {
        case .github:
            return "gh"
        case .gitlab:
            return "glab"
        case .bitbucket:
            return "bitbucket"
        }
    }

    var defaultHost: String {
        switch self {
        case .github:
            return "github.com"
        case .gitlab:
            return "gitlab.com"
        case .bitbucket:
            return "bitbucket.org"
        }
    }

    var cliToolName: String? {
        switch self {
        case .github:
            return "gh"
        case .gitlab:
            return "glab"
        case .bitbucket:
            return nil
        }
    }

    var usernameFieldLabel: String {
        switch self {
        case .github:
            return "GitHub Username"
        case .gitlab:
            return "GitLab Username"
        case .bitbucket:
            return "Bitbucket Username"
        }
    }

    var usernamePlaceholder: String {
        switch self {
        case .github:
            return "janedoe"
        case .gitlab:
            return "janedoe"
        case .bitbucket:
            return "janedoe (or Atlassian email)"
        }
    }

    var tokenFieldLabel: String {
        switch self {
        case .github:
            return "GitHub Token (Optional)"
        case .gitlab:
            return "GitLab Token (PAT)"
        case .bitbucket:
            return "Bitbucket API Token / App Password"
        }
    }

    var tokenPlaceholder: String {
        switch self {
        case .github:
            return "Stored in macOS Keychain (never plain text)"
        case .gitlab:
            return "PAT for HTTPS & multi-account switching"
        case .bitbucket:
            return "API token / App password for HTTPS switching"
        }
    }

    var tokenHelpText: String? {
        switch self {
        case .github:
            return nil
        case .gitlab:
            return "Stored in macOS Keychain. Required to switch between multiple accounts on the same GitLab host or without glab CLI."
        case .bitbucket:
            return "Stored in macOS Keychain to switch Bitbucket HTTPS credentials via Git credential helper. Leave empty if using SSH keys."
        }
    }

    var supportsBrowserLogin: Bool {
        switch self {
        case .github, .gitlab:
            return true
        case .bitbucket:
            return false
        }
    }

    var browserSignInTitle: String {
        switch self {
        case .github:
            return "Sign in with GitHub in Browser"
        case .gitlab:
            return "Sign in with GitLab in Browser"
        case .bitbucket:
            return ""
        }
    }
}

/// Represents a saved Git and hosting provider account profile.
/// Sensitive credentials (such as PATs or Bitbucket App Passwords) are never stored in this struct;
/// they are stored separately in the macOS Keychain keyed by `id`.
struct GitProfile: Identifiable, Codable, Equatable, Hashable, Sendable {
    let id: UUID
    var name: String
    var provider: GitProvider
    var host: String
    var gitUsername: String
    var gitEmail: String
    var accountUsername: String
    var createdAt: Date
    var updatedAt: Date

    /// Compatibility alias for GitHub-specific call sites and tests.
    var githubUsername: String {
        get { accountUsername }
        set { accountUsername = newValue }
    }

    init(
        id: UUID = UUID(),
        name: String,
        provider: GitProvider = .github,
        host: String? = nil,
        gitUsername: String,
        gitEmail: String,
        accountUsername: String,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.provider = provider
        self.host = Self.normalizeHost(host ?? provider.defaultHost, fallback: provider.defaultHost)
        self.gitUsername = gitUsername
        self.gitEmail = gitEmail
        self.accountUsername = accountUsername
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    /// Compatibility initializer preserving the original `githubUsername:` label.
    init(
        id: UUID = UUID(),
        name: String,
        gitUsername: String,
        gitEmail: String,
        githubUsername: String,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.init(
            id: id,
            name: name,
            provider: .github,
            host: GitProvider.github.defaultHost,
            gitUsername: gitUsername,
            gitEmail: gitEmail,
            accountUsername: githubUsername,
            createdAt: createdAt,
            updatedAt: updatedAt
        )
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case name
        case provider
        case host
        case gitUsername
        case gitEmail
        case accountUsername
        case githubUsername
        case createdAt
        case updatedAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        let decodedProvider = try container.decodeIfPresent(GitProvider.self, forKey: .provider) ?? .github
        provider = decodedProvider
        let rawHost = try container.decodeIfPresent(String.self, forKey: .host) ?? decodedProvider.defaultHost
        host = Self.normalizeHost(rawHost, fallback: decodedProvider.defaultHost)
        gitUsername = try container.decode(String.self, forKey: .gitUsername)
        gitEmail = try container.decode(String.self, forKey: .gitEmail)
        if let account = try container.decodeIfPresent(String.self, forKey: .accountUsername) {
            accountUsername = account
        } else {
            accountUsername = try container.decodeIfPresent(String.self, forKey: .githubUsername) ?? ""
        }
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        updatedAt = try container.decode(Date.self, forKey: .updatedAt)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(provider, forKey: .provider)
        try container.encode(host, forKey: .host)
        try container.encode(gitUsername, forKey: .gitUsername)
        try container.encode(gitEmail, forKey: .gitEmail)
        try container.encode(accountUsername, forKey: .accountUsername)
        try container.encode(createdAt, forKey: .createdAt)
        try container.encode(updatedAt, forKey: .updatedAt)
    }

    /// Normalizes a hostname input (trimming whitespace, protocol prefixes, and trailing paths).
    static func normalizeHost(_ rawHost: String, fallback: String) -> String {
        var cleaned = rawHost.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        for prefix in ["https://", "http://"] {
            if cleaned.hasPrefix(prefix) {
                cleaned = String(cleaned.dropFirst(prefix.count))
            }
        }
        if let slashIndex = cleaned.firstIndex(of: "/") {
            cleaned = String(cleaned[..<slashIndex])
        }
        cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? fallback : cleaned
    }

    /// Returns a trimmed copy of the profile fields.
    func trimmed() -> GitProfile {
        GitProfile(
            id: id,
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            provider: provider,
            host: Self.normalizeHost(host, fallback: provider.defaultHost),
            gitUsername: gitUsername.trimmingCharacters(in: .whitespacesAndNewlines),
            gitEmail: gitEmail.trimmingCharacters(in: .whitespacesAndNewlines),
            accountUsername: accountUsername.trimmingCharacters(in: .whitespacesAndNewlines),
            createdAt: createdAt,
            updatedAt: updatedAt
        )
    }

    /// Validates all profile fields for safety and completeness.
    /// Returns an error description if invalid, or `nil` when valid.
    func validationError() -> String? {
        let candidate = trimmed()
        let fields = [
            candidate.name,
            candidate.host,
            candidate.gitUsername,
            candidate.gitEmail,
            candidate.accountUsername
        ]

        for field in fields {
            if field.contains("\0") || field.contains("\n") || field.contains("\r") {
                return "Profile fields cannot contain newline or control characters."
            }
        }

        if candidate.name.isEmpty {
            return "Profile name is required (for example, Personal or Company)."
        }
        if !Self.isValidHost(candidate.host) {
            return "Host must be a valid domain name (for example, \(candidate.provider.defaultHost))."
        }
        if candidate.gitUsername.isEmpty {
            return "Git username (user.name) is required."
        }
        if candidate.gitEmail.isEmpty || !candidate.gitEmail.contains("@") || candidate.gitEmail.contains(" ") {
            return "A valid Git email address is required."
        }

        switch candidate.provider {
        case .github:
            if !Self.isValidGitHubUsername(candidate.accountUsername) {
                return "GitHub username must be 1–39 alphanumeric or hyphen characters, without leading or trailing hyphens."
            }
        case .gitlab:
            if !Self.isValidGitLabUsername(candidate.accountUsername) {
                return "GitLab username must be 1–255 alphanumeric, hyphen, underscore, or dot characters, without leading/trailing hyphens or dots."
            }
        case .bitbucket:
            if !Self.isValidBitbucketUsername(candidate.accountUsername) {
                return "Bitbucket username is required and cannot contain spaces or start with '-'."
            }
        }

        return nil
    }

    /// Checks whether the profile matches the live Git, provider CLI, and Git HTTPS credential state.
    func matchesSystemState(_ state: SystemGitState) -> Bool {
        let candidate = trimmed()
        guard matchesGitIdentity(state) else {
            return false
        }

        let credentialUser = state.gitCredentialUser(forHost: candidate.host)
        if let credentialUser,
           credentialUser.caseInsensitiveCompare(candidate.accountUsername) != .orderedSame {
            return false
        }

        switch candidate.provider {
        case .github:
            guard let currentGH = state.ghActiveUser(forHost: candidate.host) else {
                return false
            }
            return currentGH.caseInsensitiveCompare(candidate.accountUsername) == .orderedSame

        case .gitlab:
            if let currentGLab = state.glabActiveUser(forHost: candidate.host) {
                return currentGLab.caseInsensitiveCompare(candidate.accountUsername) == .orderedSame
            }
            if let credentialUser {
                return credentialUser.caseInsensitiveCompare(candidate.accountUsername) == .orderedSame
            }
            return false

        case .bitbucket:
            if let credentialUser {
                return credentialUser.caseInsensitiveCompare(candidate.accountUsername) == .orderedSame
            }
            return true
        }
    }

    /// Checks whether only the global Git identity matches this profile (even if CLI/credentials differ).
    func matchesGitIdentity(_ state: SystemGitState) -> Bool {
        let candidate = trimmed()
        return state.gitUserName == candidate.gitUsername
            && state.gitUserEmail == candidate.gitEmail
    }

    static func isValidHost(_ host: String) -> Bool {
        guard !host.isEmpty, host.count <= 253 else { return false }
        if host.hasPrefix("-") || host.hasPrefix(".") || host.hasSuffix(".") { return false }
        if host.contains("..") || host.contains(" ") || host.contains("/") { return false }
        return host.unicodeScalars.allSatisfy { scalar in
            CharacterSet.alphanumerics.contains(scalar) || scalar == "-" || scalar == "." || scalar == ":"
        }
    }

    static func isValidGitHubUsername(_ username: String) -> Bool {
        guard !username.isEmpty, username.count <= 39 else { return false }
        if username.hasPrefix("-") || username.hasSuffix("-") { return false }
        return username.unicodeScalars.allSatisfy { scalar in
            CharacterSet.alphanumerics.contains(scalar) || scalar == "-"
        }
    }

    static func isValidGitLabUsername(_ username: String) -> Bool {
        guard !username.isEmpty, username.count <= 255 else { return false }
        if username.hasPrefix("-") || username.hasSuffix("-") || username.hasPrefix(".") || username.hasSuffix(".") {
            return false
        }
        return username.unicodeScalars.allSatisfy { scalar in
            CharacterSet.alphanumerics.contains(scalar) || scalar == "-" || scalar == "_" || scalar == "."
        }
    }

    static func isValidBitbucketUsername(_ username: String) -> Bool {
        guard !username.isEmpty, username.count <= 255 else { return false }
        if username.hasPrefix("-") { return false }
        return username.unicodeScalars.allSatisfy { scalar in
            CharacterSet.alphanumerics.contains(scalar)
                || scalar == "-"
                || scalar == "_"
                || scalar == "."
                || scalar == "@"
                || scalar == "+"
        }
    }
}
