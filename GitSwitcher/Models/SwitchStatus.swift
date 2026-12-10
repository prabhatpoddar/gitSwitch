import Foundation

/// Live state read from the local `git` config and `gh` CLI.
struct SystemGitState: Equatable, Sendable {
    var gitUserName: String?
    var gitUserEmail: String?
    var ghActiveUser: String?
    var ghAuthenticatedUsers: [String]
    var gitCredentialUser: String?
    var gitPath: String?
    var ghPath: String?
    var gitVersion: String?
    var ghVersion: String?

    static let empty = SystemGitState(
        gitUserName: nil,
        gitUserEmail: nil,
        ghActiveUser: nil,
        ghAuthenticatedUsers: [],
        gitCredentialUser: nil,
        gitPath: nil,
        ghPath: nil,
        gitVersion: nil,
        ghVersion: nil
    )

    var isGitAvailable: Bool { gitPath != nil }
    var isGHAvailable: Bool { ghPath != nil }

    var isGitCredentialMismatched: Bool {
        guard let ghActiveUser, let gitCredentialUser else { return false }
        return ghActiveUser.caseInsensitiveCompare(gitCredentialUser) != .orderedSame
    }
}

/// Visual status banner shown in the menu-bar popover after actions.
enum SwitchBannerState: Equatable, Sendable {
    case idle
    case switching(profileName: String)
    case success(message: String)
    case error(title: String, detail: String, suggestedCommand: String?)
}

/// Account metadata and credential returned after a GitHub browser OAuth sign-in.
struct BrowserAuthenticatedAccount: Equatable, Sendable {
    let githubUsername: String
    let gitUsername: String
    let gitEmail: String
    let token: String?
}

/// Live progress of an interactive browser-based GitHub CLI authentication flow.
enum BrowserLoginPhase: Equatable, Sendable {
    case idle
    case starting
    case waitingForAuthorization(code: String?, verificationURL: URL)
    case fetchingProfileDetails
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
        default:
            return nil
        }
    }
}
