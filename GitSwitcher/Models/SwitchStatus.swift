import Foundation

/// Authentication state for a single provider host (such as `github.com` or `gitlab.com`).
struct ProviderAuthInfo: Equatable, Sendable {
    var activeUser: String?
    var authenticatedUsers: [String]
}

/// Live state read from local `git` config, `gh` CLI, `glab` CLI, and `git credential`.
struct SystemGitState: Equatable, Sendable {
    var gitUserName: String?
    var gitUserEmail: String?
    var ghAuthByHost: [String: ProviderAuthInfo]
    var glabAuthByHost: [String: ProviderAuthInfo]
    var gitCredentialsByHost: [String: String]
    var gitPath: String?
    var ghPath: String?
    var glabPath: String?
    var gitVersion: String?
    var ghVersion: String?
    var glabVersion: String?

    init(
        gitUserName: String? = nil,
        gitUserEmail: String? = nil,
        ghAuthByHost: [String: ProviderAuthInfo] = [:],
        glabAuthByHost: [String: ProviderAuthInfo] = [:],
        gitCredentialsByHost: [String: String] = [:],
        gitPath: String? = nil,
        ghPath: String? = nil,
        glabPath: String? = nil,
        gitVersion: String? = nil,
        ghVersion: String? = nil,
        glabVersion: String? = nil
    ) {
        self.gitUserName = gitUserName
        self.gitUserEmail = gitUserEmail
        self.ghAuthByHost = ghAuthByHost
        self.glabAuthByHost = glabAuthByHost
        self.gitCredentialsByHost = gitCredentialsByHost
        self.gitPath = gitPath
        self.ghPath = ghPath
        self.glabPath = glabPath
        self.gitVersion = gitVersion
        self.ghVersion = ghVersion
        self.glabVersion = glabVersion
    }

    static let empty = SystemGitState()

    var isGitAvailable: Bool { gitPath != nil }
    var isGHAvailable: Bool { ghPath != nil }
    var isGLabAvailable: Bool { glabPath != nil }

    var ghActiveUser: String? {
        get { ghActiveUser(forHost: GitProvider.github.defaultHost) }
        set {
            let key = GitProvider.github.defaultHost
            var info = ghAuthByHost[key] ?? ProviderAuthInfo(activeUser: nil, authenticatedUsers: [])
            info.activeUser = newValue
            ghAuthByHost[key] = info
        }
    }

    var ghAuthenticatedUsers: [String] {
        get {
            if let githubCom = ghAuthByHost[GitProvider.github.defaultHost] {
                return githubCom.authenticatedUsers
            }
            return ghAuthByHost.values.flatMap(\.authenticatedUsers)
        }
        set {
            let key = GitProvider.github.defaultHost
            var info = ghAuthByHost[key] ?? ProviderAuthInfo(activeUser: nil, authenticatedUsers: [])
            info.authenticatedUsers = newValue
            ghAuthByHost[key] = info
        }
    }

    var glabActiveUser: String? {
        glabActiveUser(forHost: GitProvider.gitlab.defaultHost)
    }

    var glabAuthenticatedUsers: [String] {
        if let gitlabCom = glabAuthByHost[GitProvider.gitlab.defaultHost] {
            return gitlabCom.authenticatedUsers
        }
        return glabAuthByHost.values.flatMap(\.authenticatedUsers)
    }

    var gitCredentialUser: String? {
        get { gitCredentialUser(forHost: GitProvider.github.defaultHost) }
        set {
            let key = GitProvider.github.defaultHost
            if let newValue {
                gitCredentialsByHost[key] = newValue
            } else {
                gitCredentialsByHost.removeValue(forKey: key)
            }
        }
    }

    func ghActiveUser(forHost host: String) -> String? {
        let normalized = host.lowercased()
        return ghAuthByHost[normalized]?.activeUser
    }

    func ghAuthenticatedUsers(forHost host: String) -> [String] {
        let normalized = host.lowercased()
        return ghAuthByHost[normalized]?.authenticatedUsers ?? []
    }

    func glabActiveUser(forHost host: String) -> String? {
        let normalized = host.lowercased()
        return glabAuthByHost[normalized]?.activeUser
    }

    func gitCredentialUser(forHost host: String) -> String? {
        gitCredentialsByHost[host.lowercased()]
    }

    var isGitCredentialMismatched: Bool {
        if let ghActiveUser, let gitCredentialUser,
           ghActiveUser.caseInsensitiveCompare(gitCredentialUser) != .orderedSame {
            return true
        }
        if let glabActiveUser,
           let glabCred = gitCredentialUser(forHost: GitProvider.gitlab.defaultHost),
           glabActiveUser.caseInsensitiveCompare(glabCred) != .orderedSame {
            return true
        }
        return false
    }
}

/// Visual status banner shown in the menu-bar popover after actions.
enum SwitchBannerState: Equatable, Sendable {
    case idle
    case switching(profileName: String)
    case success(message: String)
    case error(title: String, detail: String, suggestedCommand: String?)
}

/// Account metadata and credential returned after a provider browser OAuth sign-in.
struct BrowserAuthenticatedAccount: Equatable, Sendable {
    let provider: GitProvider
    let host: String
    let accountUsername: String
    let gitUsername: String
    let gitEmail: String
    let token: String?

    var githubUsername: String { accountUsername }

    init(
        provider: GitProvider = .github,
        host: String? = nil,
        accountUsername: String,
        gitUsername: String,
        gitEmail: String,
        token: String?
    ) {
        self.provider = provider
        self.host = GitProfile.normalizeHost(host ?? provider.defaultHost, fallback: provider.defaultHost)
        self.accountUsername = accountUsername
        self.gitUsername = gitUsername
        self.gitEmail = gitEmail
        self.token = token
    }

    init(
        githubUsername: String,
        gitUsername: String,
        gitEmail: String,
        token: String?
    ) {
        self.init(
            provider: .github,
            host: GitProvider.github.defaultHost,
            accountUsername: githubUsername,
            gitUsername: gitUsername,
            gitEmail: gitEmail,
            token: token
        )
    }
}

/// Live progress of an interactive browser-based provider CLI authentication flow.
enum BrowserLoginPhase: Equatable, Sendable {
    case idle
    case starting(provider: GitProvider)
    case waitingForAuthorization(provider: GitProvider, code: String?, verificationURL: URL)
    case fetchingProfileDetails(provider: GitProvider)
    case completed(BrowserAuthenticatedAccount)
    case failed(String)
}

/// Specific errors raised during profile switching and verification.
enum GitSwitchError: LocalizedError, Equatable, Sendable {
    case invalidProfile(reason: String)
    case gitNotInstalled
    case gitConfigFailed(detail: String)
    case ghNotInstalled(gitUpdated: Bool)
    case ghAccountNotAuthenticated(username: String, gitUpdated: Bool, detail: String)
    case ghSwitchFailed(gitUpdated: Bool, detail: String)
    case glabNotInstalled(gitUpdated: Bool)
    case providerCredentialsMissing(provider: GitProvider, host: String, username: String, gitUpdated: Bool)
    case providerAccountNotAuthenticated(provider: GitProvider, host: String, username: String, gitUpdated: Bool, detail: String)
    case providerSwitchFailed(provider: GitProvider, gitUpdated: Bool, detail: String)
    case verificationFailed(detail: String)

    var title: String {
        switch self {
        case .invalidProfile:
            return "Invalid Profile"
        case .gitNotInstalled:
            return "Git Not Found"
        case .gitConfigFailed:
            return "Git Config Failed"
        case .ghNotInstalled:
            return "GitHub CLI Not Installed"
        case .ghAccountNotAuthenticated:
            return "GitHub Account Not Authenticated"
        case .ghSwitchFailed:
            return "GitHub CLI Switch Failed"
        case .glabNotInstalled:
            return "GitLab CLI Not Installed"
        case .providerCredentialsMissing(let provider, _, _, _):
            return "\(provider.displayName) Credentials Missing"
        case .providerAccountNotAuthenticated(let provider, _, _, _, _):
            return "\(provider.displayName) Account Not Authenticated"
        case .providerSwitchFailed(let provider, _, _):
            return "\(provider.displayName) Switch Failed"
        case .verificationFailed:
            return "Verification Failed"
        }
    }

    var errorDescription: String? {
        switch self {
        case .invalidProfile(let reason):
            return reason
        case .gitNotInstalled:
            return "Git could not be found on this Mac. Install Xcode Command Line Tools or Git via Homebrew."
        case .gitConfigFailed(let detail):
            return "Could not update global Git config: \(detail)"
        case .ghNotInstalled(let gitUpdated):
            let prefix = gitUpdated
                ? "Git identity was updated, but GitHub CLI (gh) is not installed. "
                : "GitHub CLI (gh) is not installed. "
            return prefix + "Install it with 'brew install gh' and sign in using 'gh auth login'."
        case .ghAccountNotAuthenticated(let username, let gitUpdated, _):
            let prefix = gitUpdated
                ? "Git identity was updated, but GitHub account '\(username)' is not authenticated in GitHub CLI. "
                : "GitHub account '\(username)' is not authenticated in GitHub CLI. "
            return prefix + "Run 'gh auth login' in Terminal to authenticate '\(username)', then try switching again."
        case .ghSwitchFailed(let gitUpdated, let detail):
            let prefix = gitUpdated
                ? "Git identity was updated, but 'gh auth switch' failed: "
                : "'gh auth switch' failed: "
            return prefix + detail
        case .glabNotInstalled(let gitUpdated):
            let prefix = gitUpdated
                ? "Git identity was updated, but GitLab CLI (glab) is not installed. "
                : "GitLab CLI (glab) is not installed. "
            return prefix + "Install it with 'brew install glab' or add a GitLab Personal Access Token in Edit Profile."
        case .providerCredentialsMissing(let provider, let host, let username, let gitUpdated):
            let prefix = gitUpdated ? "Git identity was updated, but " : ""
            switch provider {
            case .github:
                return prefix + "GitHub CLI (gh) is not installed."
            case .gitlab:
                return prefix + "GitLab CLI (glab) is not installed and no Personal Access Token is stored for '\(username)' on \(host). Add a GitLab PAT in Edit Profile or install glab ('brew install glab')."
            case .bitbucket:
                return prefix + "no Bitbucket API Token / App Password is stored for '\(username)' on \(host). Add one in Edit Profile to switch HTTPS credentials."
            }
        case .providerAccountNotAuthenticated(let provider, let host, let username, let gitUpdated, _):
            let prefix = gitUpdated ? "Git identity was updated, but " : ""
            switch provider {
            case .github:
                return prefix + "GitHub account '\(username)' is not authenticated for \(host)."
            case .gitlab:
                return prefix + "GitLab account '\(username)' is not authenticated in glab for \(host) and no Personal Access Token is stored in Keychain. Run 'glab auth login --hostname \(host)' or add a PAT in Edit Profile."
            case .bitbucket:
                return prefix + "Bitbucket account '\(username)' is not authenticated for \(host)."
            }
        case .providerSwitchFailed(let provider, let gitUpdated, let detail):
            let prefix = gitUpdated
                ? "Git identity was updated, but \(provider.displayName) credential setup failed: "
                : "\(provider.displayName) credential setup failed: "
            return prefix + detail
        case .verificationFailed(let detail):
            return detail
        }
    }

    var suggestedTerminalCommand: String? {
        switch self {
        case .ghNotInstalled:
            return "brew install gh && gh auth login"
        case .ghAccountNotAuthenticated:
            return "gh auth login --hostname github.com"
        case .glabNotInstalled:
            return "brew install glab && glab auth login"
        case .providerCredentialsMissing(let provider, let host, _, _):
            if provider == .gitlab {
                return "brew install glab && glab auth login --hostname \(host)"
            }
            return nil
        case .providerAccountNotAuthenticated(let provider, let host, _, _, _):
            if provider == .gitlab {
                return "glab auth login --hostname \(host)"
            }
            if provider == .github {
                return "gh auth login --hostname \(host)"
            }
            return nil
        default:
            return nil
        }
    }
}
