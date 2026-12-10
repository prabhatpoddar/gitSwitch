import Foundation
import os

/// Reads and updates local `git` global config, provider CLI authentication (`gh`, `glab`),
/// and `git credential` state safely via `CommandRunning`.
final class GitCLIService: Sendable {
    private let runner: CommandRunning

    init(runner: CommandRunning = ProcessCommandRunner()) {
        self.runner = runner
    }

    /// Reads current `git` config, `gh` & `glab` authenticated accounts, Git HTTPS credentials,
    /// and installed binary metadata.
    func fetchSystemState(additionalHosts: [String] = []) async -> SystemGitState {
        var state = SystemGitState.empty

        let gitPath = runner.resolveExecutable(named: "git")
        let ghPath = runner.resolveExecutable(named: "gh")
        let glabPath = runner.resolveExecutable(named: "glab")
        state.gitPath = gitPath
        state.ghPath = ghPath
        state.glabPath = glabPath

        let hostsToInspect = Self.normalizedUniqueHosts(
            [
                GitProvider.github.defaultHost,
                GitProvider.gitlab.defaultHost,
                GitProvider.bitbucket.defaultHost
            ] + additionalHosts
        )

        if let gitPath {
            async let versionResult = try? runner.run(executablePath: gitPath, arguments: ["--version"])
            async let nameResult = try? runner.run(executablePath: gitPath, arguments: ["config", "--global", "--get", "user.name"])
            async let emailResult = try? runner.run(executablePath: gitPath, arguments: ["config", "--global", "--get", "user.email"])
            async let credentialsByHost = fetchGitCredentialUsers(gitPath: gitPath, hosts: hostsToInspect)

            if let ver = await versionResult, ver.exitCode == 0 {
                state.gitVersion = firstNonEmptyLine(ver.stdout)
            }
            if let name = await nameResult, name.exitCode == 0 {
                state.gitUserName = nonEmptyTrimmed(name.stdout)
            }
            if let email = await emailResult, email.exitCode == 0 {
                state.gitUserEmail = nonEmptyTrimmed(email.stdout)
            }
            state.gitCredentialsByHost = await credentialsByHost
        }

        if let ghPath {
            async let ghVerResult = try? runner.run(executablePath: ghPath, arguments: ["--version"])
            async let ghStatus = fetchGHAuthAccounts(ghPath: ghPath)

            if let ver = await ghVerResult, ver.exitCode == 0 {
                state.ghVersion = firstNonEmptyLine(ver.stdout)
            }
            state.ghAuthByHost = await ghStatus
        }

        if let glabPath {
            async let glabVerResult = try? runner.run(executablePath: glabPath, arguments: ["--version"])
            async let glabStatus = fetchGLabAuthAccounts(glabPath: glabPath)

            if let ver = await glabVerResult, ver.exitCode == 0 {
                state.glabVersion = firstNonEmptyLine(ver.stdout)
            }
            state.glabAuthByHost = await glabStatus
        }

        return state
    }

    /// Switches global Git identity and provider authentication/credentials, then verifies both succeeded.
    func switchProfile(_ profile: GitProfile, token: String? = nil) async -> Result<SystemGitState, GitSwitchError> {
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

        let cleanToken = nonEmptyTrimmed(token ?? "")

        // Step 2: Switch provider authentication / Git HTTPS credentials.
        do {
            switch candidate.provider {
            case .github:
                try await switchGitHub(candidate: candidate, gitPath: gitPath)
            case .gitlab:
                try await switchGitLab(candidate: candidate, gitPath: gitPath, token: cleanToken)
            case .bitbucket:
                try await switchBitbucket(candidate: candidate, gitPath: gitPath, token: cleanToken)
            }
        } catch let error as GitSwitchError {
            return .failure(error)
        } catch {
            return .failure(.providerSwitchFailed(provider: candidate.provider, gitUpdated: true, detail: error.localizedDescription))
        }

        // Step 3: Verify Git identity, provider CLI active account, and Git HTTPS credential all switched.
        let verifiedState = await fetchSystemState(additionalHosts: [candidate.host])
        let mismatches = verifySwitch(candidate: candidate, state: verifiedState, hasToken: cleanToken != nil)

        if !mismatches.isEmpty {
            return .failure(.verificationFailed(detail: mismatches.joined(separator: " ")))
        }

        return .success(verifiedState)
    }

    /// Launches browser OAuth sign-in (`gh auth login --web` or `glab auth login --web`)
    /// and fetches the authenticated username, display name, primary email, and token automatically.
    func loginWithBrowser(
        provider: GitProvider = .github,
        host: String? = nil,
        onPrompt: @escaping @Sendable (String?, URL) -> Void,
        onFetchingProfile: @escaping @Sendable () -> Void
    ) async -> Result<BrowserAuthenticatedAccount, GitSwitchError> {
        let resolvedHost = GitProfile.normalizeHost(host ?? provider.defaultHost, fallback: provider.defaultHost)

        switch provider {
        case .github:
            return await loginGitHubWithBrowser(
                host: resolvedHost,
                onPrompt: onPrompt,
                onFetchingProfile: onFetchingProfile
            )
        case .gitlab:
            return await loginGitLabWithBrowser(
                host: resolvedHost,
                onPrompt: onPrompt,
                onFetchingProfile: onFetchingProfile
            )
        case .bitbucket:
            return .failure(
                .providerSwitchFailed(
                    provider: .bitbucket,
                    gitUpdated: false,
                    detail: "Bitbucket does not support CLI browser OAuth sign-in. Enter your Bitbucket username and API Token / App Password manually."
                )
            )
        }
    }

    /// Fetches profile metadata (`login`, `name`, primary email) and current token from `gh` after login.
    func fetchAuthenticatedUserDetails(
        ghPath: String,
        host: String = GitProvider.github.defaultHost
    ) async -> Result<BrowserAuthenticatedAccount, GitSwitchError> {
        let apiArgs: [String] = host == GitProvider.github.defaultHost
            ? ["api", "user"]
            : ["api", "--hostname", host, "user"]

        let userResult: CommandResult
        do {
            userResult = try await runner.run(executablePath: ghPath, arguments: apiArgs)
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

        let emailArgs: [String] = host == GitProvider.github.defaultHost
            ? ["api", "user/emails"]
            : ["api", "--hostname", host, "user/emails"]
        let tokenArgs: [String] = host == GitProvider.github.defaultHost
            ? ["auth", "token", "--user", user.login]
            : ["auth", "token", "--hostname", host, "--user", user.login]

        async let emailsResult = try? runner.run(executablePath: ghPath, arguments: emailArgs)
        async let tokenResult = try? runner.run(executablePath: ghPath, arguments: tokenArgs)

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
                provider: .github,
                host: host,
                accountUsername: user.login,
                gitUsername: displayName,
                gitEmail: primaryEmail,
                token: token
            )
        )
    }

    /// Fetches profile metadata (`username`, `name`, email) from `glab` after browser login.
    func fetchAuthenticatedGitLabUserDetails(
        glabPath: String,
        host: String = GitProvider.gitlab.defaultHost
    ) async -> Result<BrowserAuthenticatedAccount, GitSwitchError> {
        let userArgs: [String] = host == GitProvider.gitlab.defaultHost
            ? ["api", "user"]
            : ["api", "--hostname", host, "user"]

        let userResult: CommandResult
        do {
            userResult = try await runner.run(executablePath: glabPath, arguments: userArgs)
        } catch {
            return .failure(.providerSwitchFailed(provider: .gitlab, gitUpdated: false, detail: error.localizedDescription))
        }

        guard userResult.exitCode == 0,
              let user = Self.parseGLabUserJSON(userResult.stdout) else {
            let detail = userResult.exitCode == 0
                ? "Could not parse GitLab user profile response."
                : bestErrorMessage(from: userResult)
            return .failure(.providerSwitchFailed(provider: .gitlab, gitUpdated: false, detail: detail))
        }

        let emailArgs: [String] = host == GitProvider.gitlab.defaultHost
            ? ["api", "user/emails"]
            : ["api", "--hostname", host, "user/emails"]
        let emailsResult = try? await runner.run(executablePath: glabPath, arguments: emailArgs)

        let resolvedEmail: String
        if let commitEmail = nonEmptyTrimmed(user.commitEmail ?? "") {
            resolvedEmail = commitEmail
        } else if let primary = nonEmptyTrimmed(user.email ?? "") {
            resolvedEmail = primary
        } else if let publicEmail = nonEmptyTrimmed(user.publicEmail ?? "") {
            resolvedEmail = publicEmail
        } else if let emailsResult, emailsResult.exitCode == 0,
                  let fallback = Self.selectBestGitLabEmail(fromJSON: emailsResult.stdout) {
            resolvedEmail = fallback
        } else {
            resolvedEmail = ""
        }

        let displayName = nonEmptyTrimmed(user.name ?? "") ?? user.username
        return .success(
            BrowserAuthenticatedAccount(
                provider: .gitlab,
                host: host,
                accountUsername: user.username,
                gitUsername: displayName,
                gitEmail: resolvedEmail,
                token: nil
            )
        )
    }

    // MARK: - Provider Switching

    private func switchGitHub(candidate: GitProfile, gitPath: String) async throws {
        guard let ghPath = runner.resolveExecutable(named: "gh") else {
            throw GitSwitchError.ghNotInstalled(gitUpdated: true)
        }

        let switchArgs: [String] = candidate.host == GitProvider.github.defaultHost
            ? ["auth", "switch", "--user", candidate.accountUsername]
            : ["auth", "switch", "--hostname", candidate.host, "--user", candidate.accountUsername]

        let switchResult: CommandResult
        do {
            switchResult = try await runner.run(executablePath: ghPath, arguments: switchArgs)
        } catch {
            throw GitSwitchError.ghSwitchFailed(gitUpdated: true, detail: error.localizedDescription)
        }

        if switchResult.exitCode != 0 {
            let detail = bestErrorMessage(from: switchResult)
            let authByHost = await fetchGHAuthAccounts(ghPath: ghPath)
            let knownUsers = authByHost[candidate.host]?.authenticatedUsers ?? []
            let isKnownAccount = knownUsers.contains {
                $0.caseInsensitiveCompare(candidate.accountUsername) == .orderedSame
            }

            if !isKnownAccount || indicatesUnauthenticated(detail) {
                throw GitSwitchError.ghAccountNotAuthenticated(
                    username: candidate.accountUsername,
                    gitUpdated: true,
                    detail: detail
                )
            }

            throw GitSwitchError.ghSwitchFailed(gitUpdated: true, detail: detail)
        }

        try await ensureGHGitCredentialHelper(gitPath: gitPath, ghPath: ghPath, host: candidate.host)
    }

    private func switchGitLab(candidate: GitProfile, gitPath: String, token: String?) async throws {
        let glabPath = runner.resolveExecutable(named: "glab")

        if let token {
            if let glabPath {
                let loginResult = try await runner.run(
                    executablePath: glabPath,
                    arguments: [
                        "auth", "login",
                        "--hostname", candidate.host,
                        "--api-protocol", "https",
                        "--git-protocol", "https",
                        "--stdin"
                    ],
                    stdinText: "\(token)\n"
                )
                if loginResult.exitCode != 0 {
                    throw GitSwitchError.providerSwitchFailed(
                        provider: .gitlab,
                        gitUpdated: true,
                        detail: bestErrorMessage(from: loginResult)
                    )
                }

                try await ensureGLabGitCredentialHelper(gitPath: gitPath, glabPath: glabPath, host: candidate.host)
            } else {
                try await clearConflictingCLIHelper(gitPath: gitPath, host: candidate.host, matchingSubstring: "glab auth git-credential")
                try await updateGitHTTPSCredential(
                    gitPath: gitPath,
                    host: candidate.host,
                    username: candidate.accountUsername,
                    token: token,
                    provider: .gitlab
                )
            }
            return
        }

        guard let glabPath else {
            throw GitSwitchError.providerCredentialsMissing(
                provider: .gitlab,
                host: candidate.host,
                username: candidate.accountUsername,
                gitUpdated: true
            )
        }

        let authByHost = await fetchGLabAuthAccounts(glabPath: glabPath)
        let activeUser = authByHost[candidate.host]?.activeUser
        guard let activeUser,
              activeUser.caseInsensitiveCompare(candidate.accountUsername) == .orderedSame else {
            let detail = activeUser.map { "Active glab user on \(candidate.host) is '\($0)'." }
                ?? "No active glab session found for \(candidate.host)."
            throw GitSwitchError.providerAccountNotAuthenticated(
                provider: .gitlab,
                host: candidate.host,
                username: candidate.accountUsername,
                gitUpdated: true,
                detail: detail
            )
        }

        try await ensureGLabGitCredentialHelper(gitPath: gitPath, glabPath: glabPath, host: candidate.host)
    }

    private func switchBitbucket(candidate: GitProfile, gitPath: String, token: String?) async throws {
        guard let token else {
            return
        }

        try await updateGitHTTPSCredential(
            gitPath: gitPath,
            host: candidate.host,
            username: candidate.accountUsername,
            token: token,
            provider: .bitbucket
        )
    }

    private func verifySwitch(candidate: GitProfile, state: SystemGitState, hasToken: Bool) -> [String] {
        var mismatches: [String] = []

        if state.gitUserName != candidate.gitUsername {
            mismatches.append(
                "Git user.name is '\(state.gitUserName ?? "unset")' (expected '\(candidate.gitUsername)')."
            )
        }
        if state.gitUserEmail != candidate.gitEmail {
            mismatches.append(
                "Git user.email is '\(state.gitUserEmail ?? "unset")' (expected '\(candidate.gitEmail)')."
            )
        }

        let credentialUser = state.gitCredentialUser(forHost: candidate.host)

        switch candidate.provider {
        case .github:
            let activeGH = state.ghActiveUser(forHost: candidate.host) ?? ""
            if activeGH.caseInsensitiveCompare(candidate.accountUsername) != .orderedSame {
                mismatches.append(
                    "GitHub CLI active account is '\(state.ghActiveUser(forHost: candidate.host) ?? "none")' (expected '\(candidate.accountUsername)')."
                )
            }
            if let credentialUser,
               credentialUser.caseInsensitiveCompare(candidate.accountUsername) != .orderedSame {
                mismatches.append(
                    "Git HTTPS credential for \(candidate.host) resolved to '\(credentialUser)' (expected '\(candidate.accountUsername)')."
                )
            }

        case .gitlab:
            if let activeGLab = state.glabActiveUser(forHost: candidate.host),
               activeGLab.caseInsensitiveCompare(candidate.accountUsername) != .orderedSame {
                mismatches.append(
                    "GitLab CLI active account on \(candidate.host) is '\(activeGLab)' (expected '\(candidate.accountUsername)')."
                )
            } else if hasToken && !state.isGLabAvailable {
                if let credentialUser {
                    if credentialUser.caseInsensitiveCompare(candidate.accountUsername) != .orderedSame {
                        mismatches.append(
                            "Git HTTPS credential for \(candidate.host) resolved to '\(credentialUser)' (expected '\(candidate.accountUsername)')."
                        )
                    }
                } else {
                    mismatches.append(
                        "Git HTTPS credential for \(candidate.host) did not resolve to '\(candidate.accountUsername)'."
                    )
                }
            }

            if let credentialUser,
               credentialUser.caseInsensitiveCompare(candidate.accountUsername) != .orderedSame {
                mismatches.append(
                    "Git HTTPS credential for \(candidate.host) resolved to '\(credentialUser)' (expected '\(candidate.accountUsername)')."
                )
            }

        case .bitbucket:
            if hasToken {
                if let credentialUser {
                    if credentialUser.caseInsensitiveCompare(candidate.accountUsername) != .orderedSame {
                        mismatches.append(
                            "Git HTTPS credential for \(candidate.host) resolved to '\(credentialUser)' (expected '\(candidate.accountUsername)')."
                        )
                    }
                } else {
                    mismatches.append(
                        "Git HTTPS credential for \(candidate.host) did not resolve to '\(candidate.accountUsername)'."
                    )
                }
            } else if let credentialUser,
                      credentialUser.caseInsensitiveCompare(candidate.accountUsername) != .orderedSame {
                mismatches.append(
                    "Git HTTPS credential for \(candidate.host) is cached as '\(credentialUser)' (expected '\(candidate.accountUsername)'). Add an API Token / App Password in Edit Profile to switch HTTPS credentials."
                )
            }
        }

        return mismatches
    }

    // MARK: - Browser Login Flows

    private func loginGitHubWithBrowser(
        host: String,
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
                    "--hostname", host,
                    "--git-protocol", "https",
                    "--skip-ssh-key",
                    "--web",
                    "--scopes", "user:email,workflow",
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
        return await fetchAuthenticatedUserDetails(ghPath: ghPath, host: host)
    }

    private func loginGitLabWithBrowser(
        host: String,
        onPrompt: @escaping @Sendable (String?, URL) -> Void,
        onFetchingProfile: @escaping @Sendable () -> Void
    ) async -> Result<BrowserAuthenticatedAccount, GitSwitchError> {
        guard let glabPath = runner.resolveExecutable(named: "glab") else {
            return .failure(.glabNotInstalled(gitUpdated: false))
        }

        let promptState = OSAllocatedUnfairLock<(buffer: String, lastCode: String?, lastURL: URL?)>(
            initialState: ("", nil, nil)
        )

        let loginResult: CommandResult
        do {
            loginResult = try await runner.runStreaming(
                executablePath: glabPath,
                arguments: [
                    "auth", "login",
                    "--hostname", host,
                    "--git-protocol", "https",
                    "--web"
                ],
                environmentOverrides: [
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
            return .failure(.providerSwitchFailed(provider: .gitlab, gitUpdated: false, detail: error.localizedDescription))
        }

        if Task.isCancelled {
            return .failure(.providerSwitchFailed(provider: .gitlab, gitUpdated: false, detail: "Browser sign-in was cancelled."))
        }

        guard loginResult.exitCode == 0 else {
            return .failure(.providerSwitchFailed(provider: .gitlab, gitUpdated: false, detail: bestErrorMessage(from: loginResult)))
        }

        onFetchingProfile()
        return await fetchAuthenticatedGitLabUserDetails(glabPath: glabPath, host: host)
    }

    // MARK: - Git Credential & Config Helpers

    private func fetchGitCredentialUsers(gitPath: String, hosts: [String]) async -> [String: String] {
        var resolved: [String: String] = [:]
        for host in hosts {
            if let user = await fetchGitCredentialUser(gitPath: gitPath, host: host) {
                resolved[host] = user
            }
        }
        return resolved
    }

    private func fetchGitCredentialUser(gitPath: String, host: String) async -> String? {
        guard let result = try? await runner.run(
            executablePath: gitPath,
            arguments: ["credential", "fill"],
            stdinText: "protocol=https\nhost=\(host)\n\n"
        ), result.exitCode == 0 else {
            return nil
        }

        // Extract `host=` and `username=` and discard all other credential attributes immediately.
        var returnedHost: String?
        var username: String?
        for rawLine in result.stdout.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.hasPrefix("host=") {
                returnedHost = String(line.dropFirst("host=".count)).lowercased()
            } else if line.hasPrefix("username=") {
                let value = String(line.dropFirst("username=".count))
                if !value.isEmpty {
                    username = value
                }
            }
        }

        if let returnedHost, returnedHost != host.lowercased() {
            return nil
        }
        return username
    }

    private func updateGitHTTPSCredential(
        gitPath: String,
        host: String,
        username: String,
        token: String,
        provider: GitProvider
    ) async throws {
        try await ensureCredentialHelperConfigured(gitPath: gitPath, host: host)

        // Evict any stale credential cached for this host before approving the active profile's credential.
        _ = try? await runner.run(
            executablePath: gitPath,
            arguments: ["credential", "reject"],
            stdinText: "protocol=https\nhost=\(host)\n\n"
        )

        let approveResult = try await runner.run(
            executablePath: gitPath,
            arguments: ["credential", "approve"],
            stdinText: "protocol=https\nhost=\(host)\nusername=\(username)\npassword=\(token)\n\n"
        )
        if approveResult.exitCode != 0 {
            throw GitSwitchError.providerSwitchFailed(
                provider: provider,
                gitUpdated: true,
                detail: "Could not store HTTPS credential for \(host): \(bestErrorMessage(from: approveResult))"
            )
        }
    }

    private func ensureCredentialHelperConfigured(gitPath: String, host: String) async throws {
        let hostHelperKey = "credential.https://\(host).helper"
        let hostHelper = try? await runner.run(
            executablePath: gitPath,
            arguments: ["config", "--global", "--get-all", hostHelperKey]
        )
        if let hostHelper, hostHelper.exitCode == 0, nonEmptyTrimmed(hostHelper.stdout) != nil {
            return
        }

        let globalHelper = try? await runner.run(
            executablePath: gitPath,
            arguments: ["config", "--get-all", "credential.helper"]
        )
        if let globalHelper, globalHelper.exitCode == 0, nonEmptyTrimmed(globalHelper.stdout) != nil {
            return
        }

        // Fall back to macOS keychain helper scoped only to this host when no helper is configured.
        try await setGlobalGitConfig(gitPath: gitPath, key: hostHelperKey, value: "osxkeychain")
    }

    private func clearConflictingCLIHelper(gitPath: String, host: String, matchingSubstring: String) async throws {
        let key = "credential.https://\(host).helper"
        guard let existing = try? await runner.run(
            executablePath: gitPath,
            arguments: ["config", "--global", "--get-all", key]
        ), existing.exitCode == 0, existing.stdout.contains(matchingSubstring) else {
            return
        }

        _ = try? await runner.run(
            executablePath: gitPath,
            arguments: ["config", "--global", "--unset-all", key]
        )
    }

    private func ensureGHGitCredentialHelper(gitPath: String, ghPath: String, host: String) async throws {
        let key = "credential.https://\(host).helper"
        let existing = try? await runner.run(
            executablePath: gitPath,
            arguments: ["config", "--global", "--get-all", key]
        )

        if let existing, existing.exitCode == 0 {
            let lines = existing.stdout
                .components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            let helpers = (lines.last == "") ? Array(lines.dropLast()) : lines
            if helpers.first == "",
               let lastHelper = helpers.last,
               lastHelper.contains("gh auth git-credential") {
                return
            }

            _ = try? await runner.run(
                executablePath: gitPath,
                arguments: ["config", "--global", "--unset-all", key]
            )
        }

        let setupResult = try await runner.run(
            executablePath: ghPath,
            arguments: ["auth", "setup-git", "--hostname", host]
        )
        if setupResult.exitCode != 0 {
            throw GitSwitchError.ghSwitchFailed(
                gitUpdated: true,
                detail: "Could not configure Git credential helper for \(host): \(bestErrorMessage(from: setupResult))"
            )
        }
    }

    private func ensureGLabGitCredentialHelper(gitPath: String, glabPath: String, host: String) async throws {
        let key = "credential.https://\(host).helper"
        let existing = try? await runner.run(
            executablePath: gitPath,
            arguments: ["config", "--global", "--get-all", key]
        )

        if let existing, existing.exitCode == 0 {
            let lines = existing.stdout
                .components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            let helpers = (lines.last == "") ? Array(lines.dropLast()) : lines
            if helpers.first == "",
               let lastHelper = helpers.last,
               lastHelper.contains("glab auth git-credential") {
                return
            }

            _ = try? await runner.run(
                executablePath: gitPath,
                arguments: ["config", "--global", "--unset-all", key]
            )
        }

        let resetResult = try await runner.run(
            executablePath: gitPath,
            arguments: ["config", "--global", "--add", key, ""]
        )
        let helperResult = try await runner.run(
            executablePath: gitPath,
            arguments: ["config", "--global", "--add", key, "!\(glabPath) auth git-credential"]
        )
        if resetResult.exitCode != 0 || helperResult.exitCode != 0 {
            throw GitSwitchError.providerSwitchFailed(
                provider: .gitlab,
                gitUpdated: true,
                detail: "Could not configure Git credential helper for \(host)."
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

    // MARK: - Auth Status Fetchers & Parsers

    private func fetchGHAuthAccounts(ghPath: String) async -> [String: ProviderAuthInfo] {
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

        return [:]
    }

    private func fetchGLabAuthAccounts(glabPath: String) async -> [String: ProviderAuthInfo] {
        for args in [
            ["auth", "status", "--all", "--output", "json"],
            ["auth", "status", "--output", "json"]
        ] {
            if let jsonResult = try? await runner.run(executablePath: glabPath, arguments: args),
               jsonResult.exitCode == 0,
               let parsed = Self.parseGLabAuthStatusJSON(jsonResult.stdout) {
                return parsed
            }
        }

        if let textResult = try? await runner.run(
            executablePath: glabPath,
            arguments: ["auth", "status", "--all"]
        ) {
            let combined = [textResult.stdout, textResult.stderr]
                .filter { !$0.isEmpty }
                .joined(separator: "\n")
            let parsed = Self.parseGLabAuthStatusText(combined)
            if !parsed.isEmpty {
                return parsed
            }
        }

        if let textResult = try? await runner.run(
            executablePath: glabPath,
            arguments: ["auth", "status"]
        ) {
            let combined = [textResult.stdout, textResult.stderr]
                .filter { !$0.isEmpty }
                .joined(separator: "\n")
            return Self.parseGLabAuthStatusText(combined)
        }

        return [:]
    }

    private struct GHStatusResponse: Decodable {
        struct AccountEntry: Decodable {
            let login: String?
            let active: Bool?
            let host: String?
        }
        let hosts: [String: [AccountEntry]]?
    }

    static func parseGHAuthStatusJSON(_ jsonString: String) -> [String: ProviderAuthInfo]? {
        guard let data = jsonString.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(GHStatusResponse.self, from: data),
              let hosts = decoded.hosts else {
            return nil
        }

        var result: [String: ProviderAuthInfo] = [:]
        for (rawHost, entries) in hosts {
            let host = rawHost.lowercased()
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
            if !users.isEmpty || activeUser != nil {
                result[host] = ProviderAuthInfo(activeUser: activeUser, authenticatedUsers: users)
            }
        }

        return result
    }

    static func parseGHAuthStatusText(_ text: String) -> [String: ProviderAuthInfo] {
        var currentHost = GitProvider.github.defaultHost
        var usersByHost: [String: [String]] = [:]
        var activeByHost: [String: String] = [:]
        var lastSeenUser: (host: String, user: String)?

        let lines = text.components(separatedBy: .newlines)
        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }

            if !rawLine.hasPrefix(" "), !line.contains(" "), line.contains(".") {
                currentHost = line.lowercased()
                continue
            }

            // Matches e.g. "✓ Logged in to github.com account octocat (keyring)"
            // or older format "✓ Logged in to github.com as octocat (...)"
            if let extracted = extractHostAndUsername(fromLoggedInLine: line) {
                let host = extracted.host ?? currentHost
                currentHost = host
                lastSeenUser = (host, extracted.user)
                var users = usersByHost[host] ?? []
                if !users.contains(where: { $0.caseInsensitiveCompare(extracted.user) == .orderedSame }) {
                    users.append(extracted.user)
                }
                usersByHost[host] = users
            } else if line.contains("Active account: true"), let lastSeenUser {
                activeByHost[lastSeenUser.host] = lastSeenUser.user
            }
        }

        var result: [String: ProviderAuthInfo] = [:]
        for (host, users) in usersByHost {
            let active = activeByHost[host] ?? (users.count == 1 ? users[0] : nil)
            result[host] = ProviderAuthInfo(activeUser: active, authenticatedUsers: users)
        }
        return result
    }

    private struct GLabStatusResponse: Decodable {
        struct HostEntry: Decodable {
            let host: String?
            let state: String?
            let user: String?
            let error: String?
        }
        let hosts: [HostEntry]?
    }

    static func parseGLabAuthStatusJSON(_ jsonString: String) -> [String: ProviderAuthInfo]? {
        guard let data = jsonString.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(GLabStatusResponse.self, from: data),
              let hosts = decoded.hosts else {
            return nil
        }

        var result: [String: ProviderAuthInfo] = [:]
        for entry in hosts {
            guard let rawHost = entry.host?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !rawHost.isEmpty,
                  let user = entry.user?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !user.isEmpty else {
                continue
            }

            if let error = entry.error?.trimmingCharacters(in: .whitespacesAndNewlines), !error.isEmpty {
                continue
            }
            if let state = entry.state?.lowercased(),
               state.contains("fail") || state.contains("error") || state.contains("not logged") {
                continue
            }

            let host = rawHost.lowercased()
            var info = result[host] ?? ProviderAuthInfo(activeUser: nil, authenticatedUsers: [])
            if !info.authenticatedUsers.contains(where: { $0.caseInsensitiveCompare(user) == .orderedSame }) {
                info.authenticatedUsers.append(user)
            }
            if info.activeUser == nil {
                info.activeUser = user
            }
            result[host] = info
        }
        return result
    }

    static func parseGLabAuthStatusText(_ text: String) -> [String: ProviderAuthInfo] {
        var result: [String: ProviderAuthInfo] = [:]
        var currentHost = GitProvider.gitlab.defaultHost

        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }

            if !rawLine.hasPrefix(" "), !line.contains(" "), line.contains(".") {
                currentHost = line.lowercased()
                continue
            }

            if line.lowercased().contains("logged in to"),
               let extracted = extractHostAndUsername(fromLoggedInLine: line) {
                let host = extracted.host ?? currentHost
                currentHost = host
                var info = result[host] ?? ProviderAuthInfo(activeUser: nil, authenticatedUsers: [])
                if !info.authenticatedUsers.contains(where: { $0.caseInsensitiveCompare(extracted.user) == .orderedSame }) {
                    info.authenticatedUsers.append(extracted.user)
                }
                if info.activeUser == nil {
                    info.activeUser = extracted.user
                }
                result[host] = info
            }
        }
        return result
    }

    private static func extractHostAndUsername(fromLoggedInLine line: String) -> (host: String?, user: String)? {
        var detectedHost: String?
        if let toRange = line.range(of: "Logged in to ", options: .caseInsensitive) {
            let afterTo = line[toRange.upperBound...]
            if let hostToken = afterTo.split(whereSeparator: { $0.isWhitespace }).first {
                detectedHost = String(hostToken).lowercased()
            }
        }

        for marker in [" account ", " as "] {
            if let range = line.range(of: marker) {
                let remainder = line[range.upperBound...]
                let token = remainder.split(whereSeparator: { $0.isWhitespace }).first.map(String.init)
                if let token, !token.isEmpty {
                    return (detectedHost, token)
                }
            }
        }
        return nil
    }

    private static func normalizedUniqueHosts(_ hosts: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for raw in hosts {
            let normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !normalized.isEmpty, !seen.contains(normalized) else { continue }
            seen.insert(normalized)
            result.append(normalized)
        }
        return result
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

    private struct GLabAPIUser: Decodable {
        let id: Int?
        let username: String
        let name: String?
        let email: String?
        let commitEmail: String?
        let publicEmail: String?

        private enum CodingKeys: String, CodingKey {
            case id
            case username
            case name
            case email
            case commitEmail = "commit_email"
            case publicEmail = "public_email"
        }
    }

    private struct GLabAPIEmail: Decodable {
        let email: String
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

    private static func parseGLabUserJSON(_ json: String) -> GLabAPIUser? {
        guard let data = json.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(GLabAPIUser.self, from: data)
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

    static func selectBestGitLabEmail(fromJSON json: String) -> String? {
        guard let data = json.data(using: .utf8),
              let emails = try? JSONDecoder().decode([GLabAPIEmail].self, from: data) else {
            return nil
        }
        return emails.first?.email
    }
}
