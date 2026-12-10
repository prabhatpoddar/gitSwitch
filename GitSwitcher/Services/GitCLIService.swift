import Foundation
import os

/// Reads and updates local `git` global config and `gh` CLI authentication safely via `CommandRunning`.
final class GitCLIService: Sendable {
    private let runner: CommandRunning

    init(runner: CommandRunning = ProcessCommandRunner()) {
        self.runner = runner
    }

    /// Reads current `git` config, `gh` active/authenticated accounts, and installed binary info.
    func fetchSystemState() async -> SystemGitState {
        var state = SystemGitState.empty

        let gitPath = runner.resolveExecutable(named: "git")
        let ghPath = runner.resolveExecutable(named: "gh")
        state.gitPath = gitPath
        state.ghPath = ghPath

        if let gitPath {
            async let versionResult = try? runner.run(executablePath: gitPath, arguments: ["--version"])
            async let nameResult = try? runner.run(executablePath: gitPath, arguments: ["config", "--global", "--get", "user.name"])
            async let emailResult = try? runner.run(executablePath: gitPath, arguments: ["config", "--global", "--get", "user.email"])
            async let credentialUser = fetchGitCredentialUser(gitPath: gitPath)

            if let ver = await versionResult, ver.exitCode == 0 {
                state.gitVersion = firstNonEmptyLine(ver.stdout)
            }
            if let name = await nameResult, name.exitCode == 0 {
                state.gitUserName = nonEmptyTrimmed(name.stdout)
            }
            if let email = await emailResult, email.exitCode == 0 {
                state.gitUserEmail = nonEmptyTrimmed(email.stdout)
            }
            state.gitCredentialUser = await credentialUser
        }

        if let ghPath {
            async let ghVerResult = try? runner.run(executablePath: ghPath, arguments: ["--version"])
            async let ghStatus = fetchGHAuthAccounts(ghPath: ghPath)

            if let ver = await ghVerResult, ver.exitCode == 0 {
                state.ghVersion = firstNonEmptyLine(ver.stdout)
            }
            let authInfo = await ghStatus
            state.ghActiveUser = authInfo.activeUser
            state.ghAuthenticatedUsers = authInfo.authenticatedUsers
        }

        return state
    }

    /// Switches global Git identity and GitHub CLI authentication, then verifies both succeeded.
    func switchProfile(_ profile: GitProfile) async -> Result<SystemGitState, GitSwitchError> {
        let candidate = profile.trimmed()
        if let validationError = candidate.validationError() {
            return .failure(.invalidProfile(reason: validationError))
        }

        guard let gitPath = runner.resolveExecutable(named: "git") else {
            return .failure(.gitNotInstalled)
        }

        // Step 1: Update global Git identity (`user.name` and `user.email`).
        do {
            try await setGlobalGitConfig(gitPath: gitPath, key: "user.name", value: candidate.gitUsername)
            try await setGlobalGitConfig(gitPath: gitPath, key: "user.email", value: candidate.gitEmail)
        } catch let error as GitSwitchError {
            return .failure(error)
        } catch {
            return .failure(.gitConfigFailed(detail: error.localizedDescription))
        }

        // Step 2: Switch GitHub CLI authentication (`gh auth switch --user USERNAME`).
        guard let ghPath = runner.resolveExecutable(named: "gh") else {
            return .failure(.ghNotInstalled(gitUpdated: true))
        }

        do {
            let switchResult = try await runner.run(
                executablePath: ghPath,
                arguments: ["auth", "switch", "--user", candidate.githubUsername]
            )

            if switchResult.exitCode != 0 {
                let detail = bestErrorMessage(from: switchResult)
                let authInfo = await fetchGHAuthAccounts(ghPath: ghPath)
                let isKnownAccount = authInfo.authenticatedUsers.contains {
                    $0.caseInsensitiveCompare(candidate.githubUsername) == .orderedSame
                }

                if !isKnownAccount || indicatesUnauthenticated(detail) {
                    return .failure(
                        .ghAccountNotAuthenticated(
                            username: candidate.githubUsername,
                            gitUpdated: true,
                            detail: detail
                        )
                    )
                }

                return .failure(.ghSwitchFailed(gitUpdated: true, detail: detail))
            }

            // Ensure Git delegates `https://github.com` HTTPS credentials to `gh` instead of stale osxkeychain.
            try await ensureGHGitCredentialHelper(gitPath: gitPath, ghPath: ghPath)
        } catch let error as GitSwitchError {
            return .failure(error)
        } catch {
            return .failure(.ghSwitchFailed(gitUpdated: true, detail: error.localizedDescription))
        }

        // Step 3: Verify Git identity, GitHub CLI active account, and Git HTTPS credential all switched.
        let verifiedState = await fetchSystemState()
        var mismatches: [String] = []

        if verifiedState.gitUserName != candidate.gitUsername {
            mismatches.append(
                "Git user.name is '\(verifiedState.gitUserName ?? "unset")' (expected '\(candidate.gitUsername)')."
            )
        }
        if verifiedState.gitUserEmail != candidate.gitEmail {
            mismatches.append(
                "Git user.email is '\(verifiedState.gitUserEmail ?? "unset")' (expected '\(candidate.gitEmail)')."
            )
        }
        let activeGH = verifiedState.ghActiveUser ?? ""
        if activeGH.caseInsensitiveCompare(candidate.githubUsername) != .orderedSame {
            mismatches.append(
                "GitHub CLI active account is '\(verifiedState.ghActiveUser ?? "none")' (expected '\(candidate.githubUsername)')."
            )
        }
        if let credentialUser = verifiedState.gitCredentialUser,
           credentialUser.caseInsensitiveCompare(candidate.githubUsername) != .orderedSame {
            mismatches.append(
                "Git HTTPS credential for github.com resolved to '\(credentialUser)' (expected '\(candidate.githubUsername)')."
            )
        }

        if !mismatches.isEmpty {
            return .failure(.verificationFailed(detail: mismatches.joined(separator: " ")))
        }

        return .success(verifiedState)
    }

    /// Launches `gh auth login --web` so the user authenticates in their browser, then fetches
    /// their GitHub username, display name, primary email, and keyring token automatically.
    func loginWithBrowser(
        onPrompt: @escaping @Sendable (String?, URL) -> Void,
        onFetchingProfile: @escaping @Sendable () -> Void
    ) async -> Result<BrowserAuthenticatedAccount, GitSwitchError> {
        guard let ghPath = runner.resolveExecutable(named: "gh") else {
            return .failure(.ghNotInstalled(gitUpdated: false))
        }

        let promptState = OSAllocatedUnfairLock<(buffer: String, lastCode: String?, lastURL: URL?)>(
            initialState: ("", nil, nil)
        )

        let loginResult: CommandResult
        do {
            loginResult = try await runner.runStreaming(
                executablePath: ghPath,
                arguments: [
                    "auth", "login",
                    "--hostname", "github.com",
                    "--git-protocol", "https",
                    "--skip-ssh-key",
                    "--web",
                    "--scopes", "user:email",
                    "--clipboard"
                ],
                environmentOverrides: [
                    "GH_PROMPT_DISABLED": nil,
                    "BROWSER": "/usr/bin/true"
                ],
                onOutputChunk: { chunk in
                    let update: (String?, URL)? = promptState.withLock { state in
                        state.buffer += chunk
                        let parsed = Self.parseDeviceFlowPrompt(from: state.buffer)
                        guard let url = parsed.url else { return nil }
                        if parsed.code != state.lastCode || url != state.lastURL {
                            state.lastCode = parsed.code
                            state.lastURL = url
                            return (parsed.code, url)
                        }
                        return nil
                    }
                    if let update {
                        onPrompt(update.0, update.1)
                    }
                }
            )
        } catch {
            return .failure(.ghSwitchFailed(gitUpdated: false, detail: error.localizedDescription))
        }

        if Task.isCancelled {
            return .failure(.ghSwitchFailed(gitUpdated: false, detail: "Browser sign-in was cancelled."))
        }

        guard loginResult.exitCode == 0 else {
            return .failure(.ghSwitchFailed(gitUpdated: false, detail: bestErrorMessage(from: loginResult)))
        }

        onFetchingProfile()
        return await fetchAuthenticatedUserDetails(ghPath: ghPath)
    }

    /// Fetches profile metadata (`login`, `name`, primary email) and current token from `gh` after login.
    func fetchAuthenticatedUserDetails(ghPath: String) async -> Result<BrowserAuthenticatedAccount, GitSwitchError> {
        let userResult: CommandResult
        do {
            userResult = try await runner.run(executablePath: ghPath, arguments: ["api", "user"])
        } catch {
            return .failure(.ghSwitchFailed(gitUpdated: false, detail: error.localizedDescription))
        }

        guard userResult.exitCode == 0,
              let user = Self.parseGHUserJSON(userResult.stdout) else {
            let detail = userResult.exitCode == 0
                ? "Could not parse GitHub user profile response."
                : bestErrorMessage(from: userResult)
            return .failure(.ghSwitchFailed(gitUpdated: false, detail: detail))
        }

        async let emailsResult = try? runner.run(executablePath: ghPath, arguments: ["api", "user/emails"])
        async let tokenResult = try? runner.run(executablePath: ghPath, arguments: ["auth", "token", "--user", user.login])

        let emailsJSON = await emailsResult
        let primaryEmail: String
        if let emailsJSON, emailsJSON.exitCode == 0,
           let resolvedEmail = Self.selectBestEmail(fromJSON: emailsJSON.stdout) {
            primaryEmail = resolvedEmail
        } else if let publicEmail = nonEmptyTrimmed(user.email ?? "") {
            primaryEmail = publicEmail
        } else if let userId = user.id {
            primaryEmail = "\(userId)+\(user.login)@users.noreply.github.com"
        } else {
            primaryEmail = "\(user.login)@users.noreply.github.com"
        }

        let displayName = nonEmptyTrimmed(user.name ?? "") ?? user.login
        let tokenOutput = await tokenResult
        let token = (tokenOutput?.exitCode == 0) ? nonEmptyTrimmed(tokenOutput?.stdout ?? "") : nil

        return .success(
            BrowserAuthenticatedAccount(
                githubUsername: user.login,
                gitUsername: displayName,
                gitEmail: primaryEmail,
                token: token
            )
        )
    }

    // MARK: - Helpers

    private func fetchGitCredentialUser(gitPath: String) async -> String? {
        guard let result = try? await runner.run(
            executablePath: gitPath,
            arguments: ["credential", "fill"],
            stdinText: "protocol=https\nhost=github.com\n\n"
        ), result.exitCode == 0 else {
            return nil
        }

        // Extract only `username=` and discard all other credential attributes immediately.
        for rawLine in result.stdout.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.hasPrefix("username=") {
                let username = String(line.dropFirst("username=".count))
                return username.isEmpty ? nil : username
            }
        }
        return nil
    }

    private func ensureGHGitCredentialHelper(gitPath: String, ghPath: String) async throws {
        let existing = try? await runner.run(
            executablePath: gitPath,
            arguments: ["config", "--global", "--get-all", "credential.https://github.com.helper"]
        )

        if let existing, existing.exitCode == 0 {
            let lines = existing.stdout
                .components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            // Drop trailing empty line caused by final newline in stdout.
            let helpers = (lines.last == "") ? Array(lines.dropLast()) : lines
            if helpers.first == "",
               let lastHelper = helpers.last,
               lastHelper.contains("gh auth git-credential") {
                return
            }

            // Reset stale `credential.https://github.com.helper` ordering before running setup-git.
            _ = try? await runner.run(
                executablePath: gitPath,
                arguments: ["config", "--global", "--unset-all", "credential.https://github.com.helper"]
            )
        }

        let setupResult = try await runner.run(
            executablePath: ghPath,
            arguments: ["auth", "setup-git", "--hostname", "github.com"]
        )
        if setupResult.exitCode != 0 {
            throw GitSwitchError.ghSwitchFailed(
                gitUpdated: true,
                detail: "Could not configure Git credential helper for github.com: \(bestErrorMessage(from: setupResult))"
            )
        }
    }

    private func setGlobalGitConfig(gitPath: String, key: String, value: String) async throws {
        let baseArgs = value.hasPrefix("-")
            ? ["config", "--global", "--", key, value]
            : ["config", "--global", key, value]

        let result = try await runner.run(executablePath: gitPath, arguments: baseArgs)
        if result.exitCode == 0 {
            return
        }

        // Exit code 5 means multiple values exist for this key; replace all cleanly.
        if result.exitCode == 5 {
            let replaceArgs = value.hasPrefix("-")
                ? ["config", "--global", "--replace-all", "--", key, value]
                : ["config", "--global", "--replace-all", key, value]
            let retry = try await runner.run(executablePath: gitPath, arguments: replaceArgs)
            if retry.exitCode == 0 {
                return
            }
            throw GitSwitchError.gitConfigFailed(detail: bestErrorMessage(from: retry))
        }

        throw GitSwitchError.gitConfigFailed(detail: bestErrorMessage(from: result))
    }

    private struct GHAuthInfo: Sendable {
        var activeUser: String?
        var authenticatedUsers: [String]
    }

    private func fetchGHAuthAccounts(ghPath: String) async -> GHAuthInfo {
        // Prefer structured JSON output when supported by `gh`.
        if let jsonResult = try? await runner.run(
            executablePath: ghPath,
            arguments: ["auth", "status", "--json", "hosts", "--no-refresh"]
        ), jsonResult.exitCode == 0,
           let parsed = Self.parseGHAuthStatusJSON(jsonResult.stdout) {
            return parsed
        }

        // Fallback for older `gh` CLI versions without `--json hosts`.
        if let textResult = try? await runner.run(
            executablePath: ghPath,
            arguments: ["auth", "status"]
        ) {
            let combined = [textResult.stdout, textResult.stderr]
                .filter { !$0.isEmpty }
                .joined(separator: "\n")
            return Self.parseGHAuthStatusText(combined)
        }

        return GHAuthInfo(activeUser: nil, authenticatedUsers: [])
    }

    // MARK: - Parsers (internal for testing)

    private struct GHStatusResponse: Decodable {
        struct AccountEntry: Decodable {
            let login: String?
            let active: Bool?
            let host: String?
        }
        let hosts: [String: [AccountEntry]]?
    }

    private static func parseGHAuthStatusJSON(_ jsonString: String) -> GHAuthInfo? {
        guard let data = jsonString.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(GHStatusResponse.self, from: data),
              let hosts = decoded.hosts else {
            return nil
        }

        // Prefer github.com entries if present, otherwise inspect all hosts.
        let entries: [GHStatusResponse.AccountEntry]
        if let githubCom = hosts["github.com"] {
            entries = githubCom
        } else {
            entries = hosts.values.flatMap { $0 }
        }

        var activeUser: String?
        var users: [String] = []
        for entry in entries {
            guard let login = entry.login?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !login.isEmpty else {
                continue
            }
            if !users.contains(where: { $0.caseInsensitiveCompare(login) == .orderedSame }) {
                users.append(login)
            }
            if entry.active == true, activeUser == nil {
                activeUser = login
            }
        }

        return GHAuthInfo(activeUser: activeUser, authenticatedUsers: users)
    }

    private static func parseGHAuthStatusText(_ text: String) -> GHAuthInfo {
        var users: [String] = []
        var activeUser: String?
        var lastSeenUser: String?

        let lines = text.components(separatedBy: .newlines)
        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }

            // Matches e.g. "✓ Logged in to github.com account octocat (keyring)"
            // or older format "✓ Logged in to github.com as octocat (...)"
            if let user = extractUsername(fromLoggedInLine: line) {
                lastSeenUser = user
                if !users.contains(where: { $0.caseInsensitiveCompare(user) == .orderedSame }) {
                    users.append(user)
                }
            } else if line.contains("Active account: true"), let lastSeenUser {
                activeUser = lastSeenUser
            }
        }

        // Single-account older `gh` versions omit the "Active account:" line.
        if activeUser == nil, users.count == 1 {
            activeUser = users[0]
        }

        return GHAuthInfo(activeUser: activeUser, authenticatedUsers: users)
    }

    private static func extractUsername(fromLoggedInLine line: String) -> String? {
        for marker in [" account ", " as "] {
            if let range = line.range(of: marker) {
                let remainder = line[range.upperBound...]
                let token = remainder.split(whereSeparator: { $0.isWhitespace }).first.map(String.init)
                if let token, !token.isEmpty {
                    return token
                }
            }
        }
        return nil
    }

    private func indicatesUnauthenticated(_ message: String) -> Bool {
        let lower = message.lowercased()
        return lower.contains("not logged")
            || lower.contains("no accounts")
            || lower.contains("could not find")
            || lower.contains("no account")
            || lower.contains("not authenticated")
            || lower.contains("auth login")
    }

    private func bestErrorMessage(from result: CommandResult) -> String {
        let stderr = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        if !stderr.isEmpty { return stderr }
        let stdout = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        if !stdout.isEmpty { return stdout }
        return "Command exited with status \(result.exitCode)."
    }

    private func firstNonEmptyLine(_ text: String) -> String? {
        text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
    }

    private func nonEmptyTrimmed(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    // MARK: - Browser OAuth Parsers

    private struct GHAPIUser: Decodable {
        let id: Int?
        let login: String
        let name: String?
        let email: String?
    }

    private struct GHAPIEmail: Decodable {
        let email: String
        let primary: Bool
        let verified: Bool
    }

    static func parseDeviceFlowPrompt(from text: String) -> (code: String?, url: URL?) {
        var detectedCode: String?
        if let codeRange = text.range(of: #"\b[A-Z0-9]{4}-[A-Z0-9]{4}\b"#, options: .regularExpression) {
            detectedCode = String(text[codeRange])
        }

        var detectedURL: URL?
        if let urlRange = text.range(of: #"https://[^\s]+"#, options: .regularExpression) {
            let rawURL = String(text[urlRange]).trimmingCharacters(in: CharacterSet(charactersIn: ".,)"))
            detectedURL = URL(string: rawURL)
        }

        return (detectedCode, detectedURL)
    }

    private static func parseGHUserJSON(_ json: String) -> GHAPIUser? {
        guard let data = json.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(GHAPIUser.self, from: data)
    }

    static func selectBestEmail(fromJSON json: String) -> String? {
        guard let data = json.data(using: .utf8),
              let emails = try? JSONDecoder().decode([GHAPIEmail].self, from: data) else {
            return nil
        }

        if let primaryVerified = emails.first(where: { $0.primary && $0.verified }) {
            return primaryVerified.email
        }
        if let primary = emails.first(where: { $0.primary }) {
            return primary.email
        }
        if let verified = emails.first(where: { $0.verified }) {
            return verified.email
        }
        return emails.first?.email
    }
}
