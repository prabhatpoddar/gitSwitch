import Foundation
import os
import Testing
@testable import GitSwitcher

final class MockCommandRunner: CommandRunning, @unchecked Sendable {
    struct Invocation: Equatable {
        let executablePath: String
        let arguments: [String]
    }

    struct RecordedCall: Equatable {
        let executablePath: String
        let arguments: [String]
        let stdinText: String?
    }

    var executables: [String: String] = [
        "git": "/usr/bin/git",
        "gh": "/opt/homebrew/bin/gh"
    ]

    private let stateLock = OSAllocatedUnfairLock(initialState: [Invocation]())
    private let callLock = OSAllocatedUnfairLock(initialState: [RecordedCall]())
    var invocations: [Invocation] {
        stateLock.withLock { $0 }
    }
    var recordedCalls: [RecordedCall] {
        callLock.withLock { $0 }
    }
    var handler: (@Sendable (String, [String]) -> CommandResult)?
    var handlerWithStdin: (@Sendable (String, [String], String?) -> CommandResult)?
    var streamedChunks: [String] = []

    func resolveExecutable(named name: String) -> String? {
        executables[name]
    }

    func run(executablePath: String, arguments: [String], stdinText: String?) async throws -> CommandResult {
        stateLock.withLock {
            $0.append(Invocation(executablePath: executablePath, arguments: arguments))
        }
        callLock.withLock {
            $0.append(RecordedCall(executablePath: executablePath, arguments: arguments, stdinText: stdinText))
        }

        if let handlerWithStdin {
            return handlerWithStdin(executablePath, arguments, stdinText)
        }
        if let handler {
            return handler(executablePath, arguments)
        }
        return CommandResult(exitCode: 0, stdout: "", stderr: "")
    }

    func runStreaming(
        executablePath: String,
        arguments: [String],
        environmentOverrides: [String: String?],
        onOutputChunk: @escaping @Sendable (String) -> Void
    ) async throws -> CommandResult {
        for chunk in streamedChunks {
            onOutputChunk(chunk)
        }
        return try await run(executablePath: executablePath, arguments: arguments)
    }
}

struct GitCLIServiceTests {
    @Test func successfulSwitchUpdatesGitAndGHAndVerifies() async {
        let runner = MockCommandRunner()
        struct State {
            var currentGitName = "Old Name"
            var currentGitEmail = "old@example.com"
            var currentGHUser = "olduser"
            var setupGitConfigured = false
        }
        let state = OSAllocatedUnfairLock(initialState: State())

        runner.handler = { path, args in
            state.withLock { s in
                if path.hasSuffix("/git") {
                    if args == ["--version"] {
                        return CommandResult(exitCode: 0, stdout: "git version 2.47.0\n", stderr: "")
                    }
                    if args == ["config", "--global", "--get", "user.name"] {
                        return CommandResult(exitCode: 0, stdout: s.currentGitName + "\n", stderr: "")
                    }
                    if args == ["config", "--global", "--get", "user.email"] {
                        return CommandResult(exitCode: 0, stdout: s.currentGitEmail + "\n", stderr: "")
                    }
                    if args == ["config", "--global", "--get-all", "credential.https://github.com.helper"] {
                        if s.setupGitConfigured {
                            return CommandResult(exitCode: 0, stdout: "\n!/opt/homebrew/bin/gh auth git-credential\n", stderr: "")
                        }
                        return CommandResult(exitCode: 1, stdout: "", stderr: "")
                    }
                    if args == ["credential", "fill"] {
                        let resolvedUser = s.setupGitConfigured ? s.currentGHUser : "olduser"
                        return CommandResult(
                            exitCode: 0,
                            stdout: "protocol=https\nhost=github.com\nusername=\(resolvedUser)\n",
                            stderr: ""
                        )
                    }
                    if args.count == 4, args[0] == "config", args[1] == "--global", args[2] == "user.name" {
                        s.currentGitName = args[3]
                        return CommandResult(exitCode: 0, stdout: "", stderr: "")
                    }
                    if args.count == 4, args[0] == "config", args[1] == "--global", args[2] == "user.email" {
                        s.currentGitEmail = args[3]
                        return CommandResult(exitCode: 0, stdout: "", stderr: "")
                    }
                }

                if path.hasSuffix("/gh") {
                    if args == ["--version"] {
                        return CommandResult(exitCode: 0, stdout: "gh version 2.65.0\n", stderr: "")
                    }
                    if args == ["auth", "switch", "--user", "acme-jane"] {
                        s.currentGHUser = "acme-jane"
                        return CommandResult(exitCode: 0, stdout: "✓ Switched active account for github.com to acme-jane\n", stderr: "")
                    }
                    if args == ["auth", "setup-git", "--hostname", "github.com"] {
                        s.setupGitConfigured = true
                        return CommandResult(exitCode: 0, stdout: "", stderr: "")
                    }
                    if args == ["auth", "status", "--json", "hosts", "--no-refresh"] {
                        let json = """
                        {
                          "hosts": {
                            "github.com": [
                              { "login": "personal-jane", "active": \(s.currentGHUser == "personal-jane"), "host": "github.com" },
                              { "login": "acme-jane", "active": \(s.currentGHUser == "acme-jane"), "host": "github.com" }
                            ]
                          }
                        }
                        """
                        return CommandResult(exitCode: 0, stdout: json, stderr: "")
                    }
                }

                return CommandResult(exitCode: 1, stdout: "", stderr: "Unexpected command: \(args)")
            }
        }

        let service = GitCLIService(runner: runner)
        let company = GitProfile(
            name: "Company",
            gitUsername: "Jane Doe",
            gitEmail: "jane@acme.com",
            githubUsername: "acme-jane"
        )

        let result = await service.switchProfile(company)
        switch result {
        case .success(let state):
            #expect(state.gitUserName == "Jane Doe")
            #expect(state.gitUserEmail == "jane@acme.com")
            #expect(state.ghActiveUser == "acme-jane")
            #expect(state.gitCredentialUser == "acme-jane")
            #expect(state.ghAuthenticatedUsers == ["personal-jane", "acme-jane"])
        case .failure(let error):
            Issue.record("Expected success, got error: \(error)")
        }

        #expect(runner.invocations.contains(.init(executablePath: "/usr/bin/git", arguments: ["config", "--global", "user.name", "Jane Doe"])))
        #expect(runner.invocations.contains(.init(executablePath: "/usr/bin/git", arguments: ["config", "--global", "user.email", "jane@acme.com"])))
        #expect(runner.invocations.contains(.init(executablePath: "/opt/homebrew/bin/gh", arguments: ["auth", "switch", "--user", "acme-jane"])))
        #expect(runner.invocations.contains(.init(executablePath: "/opt/homebrew/bin/gh", arguments: ["auth", "setup-git", "--hostname", "github.com"])))
    }

    @Test func staleGitCredentialHelperMismatchFailsVerification() async {
        let runner = MockCommandRunner()
        runner.handler = { path, args in
            if path.hasSuffix("/git") {
                if args == ["config", "--global", "--get", "user.name"] {
                    return CommandResult(exitCode: 0, stdout: "Jane Doe\n", stderr: "")
                }
                if args == ["config", "--global", "--get", "user.email"] {
                    return CommandResult(exitCode: 0, stdout: "jane@acme.com\n", stderr: "")
                }
                if args == ["credential", "fill"] {
                    return CommandResult(
                        exitCode: 0,
                        stdout: "protocol=https\nhost=github.com\nusername=stale-osxkeychain-user\n",
                        stderr: ""
                    )
                }
                return CommandResult(exitCode: 0, stdout: "", stderr: "")
            }
            if path.hasSuffix("/gh") {
                if args == ["auth", "status", "--json", "hosts", "--no-refresh"] {
                    let json = """
                    { "hosts": { "github.com": [ { "login": "acme-jane", "active": true } ] } }
                    """
                    return CommandResult(exitCode: 0, stdout: json, stderr: "")
                }
                return CommandResult(exitCode: 0, stdout: "", stderr: "")
            }
            return CommandResult(exitCode: 0, stdout: "", stderr: "")
        }

        let service = GitCLIService(runner: runner)
        let profile = GitProfile(
            name: "Company",
            gitUsername: "Jane Doe",
            gitEmail: "jane@acme.com",
            githubUsername: "acme-jane"
        )

        let result = await service.switchProfile(profile)
        guard case .failure(.verificationFailed(let detail)) = result else {
            Issue.record("Expected verificationFailed when git credential fill is stale, got \(result)")
            return
        }
        #expect(detail.contains("stale-osxkeychain-user"))
    }

    @Test func missingGitHubCLIFailsExplicitlyWithoutSilentSuccess() async {
        let runner = MockCommandRunner()
        runner.executables.removeValue(forKey: "gh")

        let service = GitCLIService(runner: runner)
        let profile = GitProfile(
            name: "Personal",
            gitUsername: "Jane Doe",
            gitEmail: "jane@personal.dev",
            githubUsername: "janedoe"
        )

        let result = await service.switchProfile(profile)
        #expect(result == .failure(.ghNotInstalled(gitUpdated: true)))
    }

    @Test func unauthenticatedGHAccountReturnsHelpfulError() async {
        let runner = MockCommandRunner()
        runner.handler = { path, args in
            if path.hasSuffix("/git") {
                return CommandResult(exitCode: 0, stdout: "", stderr: "")
            }
            if path.hasSuffix("/gh") {
                if args == ["auth", "switch", "--user", "missing-user"] {
                    return CommandResult(exitCode: 1, stdout: "", stderr: "no accounts found for github.com matching missing-user")
                }
                if args == ["auth", "status", "--json", "hosts", "--no-refresh"] {
                    let json = """
                    { "hosts": { "github.com": [ { "login": "other-user", "active": true } ] } }
                    """
                    return CommandResult(exitCode: 0, stdout: json, stderr: "")
                }
            }
            return CommandResult(exitCode: 0, stdout: "", stderr: "")
        }

        let service = GitCLIService(runner: runner)
        let profile = GitProfile(
            name: "Work",
            gitUsername: "Jane Doe",
            gitEmail: "jane@work.com",
            githubUsername: "missing-user"
        )

        let result = await service.switchProfile(profile)
        guard case .failure(let error) = result else {
            Issue.record("Expected failure when account is not authenticated")
            return
        }
        guard case .ghAccountNotAuthenticated(let username, let gitUpdated, _) = error else {
            Issue.record("Expected ghAccountNotAuthenticated, got \(error)")
            return
        }
        #expect(username == "missing-user")
        #expect(gitUpdated == true)
        #expect(error.suggestedTerminalCommand == "gh auth login --hostname github.com")
    }

    @Test func verificationDetectsMismatchEvenWhenCommandsExitZero() async {
        let runner = MockCommandRunner()
        runner.handler = { path, args in
            if path.hasSuffix("/git") {
                if args == ["config", "--global", "--get", "user.name"] {
                    return CommandResult(exitCode: 0, stdout: "Jane Doe\n", stderr: "")
                }
                if args == ["config", "--global", "--get", "user.email"] {
                    return CommandResult(exitCode: 0, stdout: "jane@work.com\n", stderr: "")
                }
                return CommandResult(exitCode: 0, stdout: "", stderr: "")
            }
            if path.hasSuffix("/gh") {
                if args == ["auth", "status", "--json", "hosts", "--no-refresh"] {
                    let json = """
                    { "hosts": { "github.com": [ { "login": "wrong-account", "active": true } ] } }
                    """
                    return CommandResult(exitCode: 0, stdout: json, stderr: "")
                }
                return CommandResult(exitCode: 0, stdout: "", stderr: "")
            }
            return CommandResult(exitCode: 0, stdout: "", stderr: "")
        }

        let service = GitCLIService(runner: runner)
        let profile = GitProfile(
            name: "Work",
            gitUsername: "Jane Doe",
            gitEmail: "jane@work.com",
            githubUsername: "expected-account"
        )

        let result = await service.switchProfile(profile)
        guard case .failure(.verificationFailed(let detail)) = result else {
            Issue.record("Expected verificationFailed, got \(result)")
            return
        }
        #expect(detail.contains("wrong-account"))
        #expect(detail.contains("expected-account"))
    }

    @Test func textFallbackParsesLegacyGHAuthStatus() async {
        let runner = MockCommandRunner()
        runner.handler = { path, args in
            if path.hasSuffix("/gh") {
                if args == ["auth", "status", "--json", "hosts", "--no-refresh"] {
                    return CommandResult(exitCode: 1, stdout: "", stderr: "unknown flag: --json")
                }
                if args == ["auth", "status"] {
                    let text = """
                    github.com
                      ✓ Logged in to github.com account personal-user (keyring)
                      - Active account: false
                      ✓ Logged in to github.com account work-user (keyring)
                      - Active account: true
                    """
                    return CommandResult(exitCode: 0, stdout: text, stderr: "")
                }
            }
            return CommandResult(exitCode: 0, stdout: "", stderr: "")
        }

        let service = GitCLIService(runner: runner)
        let state = await service.fetchSystemState()
        #expect(state.ghActiveUser == "work-user")
        #expect(state.ghAuthenticatedUsers == ["personal-user", "work-user"])
    }

    @Test func profileValidationPreventsFlagInjectionAndMalformedInputs() {
        let leadingHyphen = GitProfile(
            name: "Bad",
            gitUsername: "Jane",
            gitEmail: "jane@example.com",
            githubUsername: "-evilflag"
        )
        #expect(leadingHyphen.validationError() != nil)

        let newlineAttempt = GitProfile(
            name: "Bad",
            gitUsername: "Jane\nDoe",
            gitEmail: "jane@example.com",
            githubUsername: "janedoe"
        )
        #expect(newlineAttempt.validationError() != nil)

        let valid = GitProfile(
            name: "Personal",
            gitUsername: "Jane Doe",
            gitEmail: "jane@example.com",
            githubUsername: "jane-doe"
        )
        #expect(valid.validationError() == nil)
    }

    @Test func parsesDeviceFlowCodeAndVerificationURL() {
        let output = """
        ! One-time code (4FDD-FBAB) copied to clipboard
        Open this URL to continue in your web browser: https://github.com/login/device
        """
        let parsed = GitCLIService.parseDeviceFlowPrompt(from: output)
        #expect(parsed.code == "4FDD-FBAB")
        #expect(parsed.url?.absoluteString == "https://github.com/login/device")
    }

    @Test func browserLoginFetchesUserProfilePrimaryEmailAndToken() async {
        let runner = MockCommandRunner()
        runner.streamedChunks = [
            "! One-time code (ABCD-1234) copied to clipboard\n",
            "Open this URL to continue in your web browser: https://github.com/login/device\n"
        ]

        runner.handler = { path, args in
            if path.hasSuffix("/gh") {
                if args.starts(with: ["auth", "login"]) {
                    #expect(args.contains("user:email,workflow"))
                    return CommandResult(exitCode: 0, stdout: "Logged in as jane-work\n", stderr: "")
                }
                if args == ["api", "user"] {
                    return CommandResult(
                        exitCode: 0,
                        stdout: #"{"id": 42, "login": "jane-work", "name": "Jane Doe", "email": null}"#,
                        stderr: ""
                    )
                }
                if args == ["api", "user/emails"] {
                    return CommandResult(
                        exitCode: 0,
                        stdout: #"[{"email":"secondary@example.com","primary":false,"verified":true},{"email":"jane@company.com","primary":true,"verified":true}]"#,
                        stderr: ""
                    )
                }
                if args == ["auth", "token", "--user", "jane-work"] {
                    return CommandResult(exitCode: 0, stdout: "gho_browser_oauth_token\n", stderr: "")
                }
            }
            return CommandResult(exitCode: 1, stdout: "", stderr: "Unexpected command: \(args)")
        }

        let capturedPrompt = OSAllocatedUnfairLock<(String?, URL?)>(initialState: (nil, nil))
        let didFetchProfile = OSAllocatedUnfairLock<Bool>(initialState: false)
        let service = GitCLIService(runner: runner)

        let result = await service.loginWithBrowser(
            onPrompt: { code, url in
                capturedPrompt.withLock { $0 = (code, url) }
            },
            onFetchingProfile: {
                didFetchProfile.withLock { $0 = true }
            }
        )

        let prompt = capturedPrompt.withLock { $0 }
        #expect(prompt.0 == "ABCD-1234")
        #expect(prompt.1?.absoluteString == "https://github.com/login/device")
        #expect(didFetchProfile.withLock { $0 } == true)

        switch result {
        case .success(let account):
            #expect(account.githubUsername == "jane-work")
            #expect(account.gitUsername == "Jane Doe")
            #expect(account.gitEmail == "jane@company.com")
            #expect(account.token == "gho_browser_oauth_token")
        case .failure(let error):
            Issue.record("Expected browser login success, got \(error)")
        }
    }

    @Test func gitlabSwitchWithKeychainTokenUpdatesGLabAndVerifies() async {
        let runner = MockCommandRunner()
        runner.executables["glab"] = "/opt/homebrew/bin/glab"

        struct State {
            var currentGitName = ""
            var currentGitEmail = ""
            var currentGLabUser = "old-gitlab-user"
            var glabHelperConfigured = false
        }
        let state = OSAllocatedUnfairLock(initialState: State())

        runner.handlerWithStdin = { path, args, stdinText in
            state.withLock { s in
                if path.hasSuffix("/git") {
                    if args.count == 4, args[0] == "config", args[1] == "--global", args[2] == "user.name" {
                        s.currentGitName = args[3]
                        return CommandResult(exitCode: 0, stdout: "", stderr: "")
                    }
                    if args.count == 4, args[0] == "config", args[1] == "--global", args[2] == "user.email" {
                        s.currentGitEmail = args[3]
                        return CommandResult(exitCode: 0, stdout: "", stderr: "")
                    }
                    if args == ["config", "--global", "--get", "user.name"] {
                        return CommandResult(exitCode: 0, stdout: s.currentGitName + "\n", stderr: "")
                    }
                    if args == ["config", "--global", "--get", "user.email"] {
                        return CommandResult(exitCode: 0, stdout: s.currentGitEmail + "\n", stderr: "")
                    }
                    if args == ["config", "--global", "--get-all", "credential.https://gitlab.company.com.helper"] {
                        if s.glabHelperConfigured {
                            return CommandResult(exitCode: 0, stdout: "\n!/opt/homebrew/bin/glab auth git-credential\n", stderr: "")
                        }
                        return CommandResult(exitCode: 1, stdout: "", stderr: "")
                    }
                    if args == ["config", "--global", "--add", "credential.https://gitlab.company.com.helper", ""] {
                        return CommandResult(exitCode: 0, stdout: "", stderr: "")
                    }
                    if args == ["config", "--global", "--add", "credential.https://gitlab.company.com.helper", "!/opt/homebrew/bin/glab auth git-credential"] {
                        s.glabHelperConfigured = true
                        return CommandResult(exitCode: 0, stdout: "", stderr: "")
                    }
                    if args == ["credential", "fill"] {
                        if stdinText?.contains("host=gitlab.company.com") == true {
                            return CommandResult(
                                exitCode: 0,
                                stdout: "protocol=https\nhost=gitlab.company.com\nusername=\(s.currentGLabUser)\n",
                                stderr: ""
                            )
                        }
                        return CommandResult(exitCode: 1, stdout: "", stderr: "")
                    }
                    return CommandResult(exitCode: 0, stdout: "", stderr: "")
                }

                if path.hasSuffix("/glab") {
                    if args == ["--version"] {
                        return CommandResult(exitCode: 0, stdout: "glab version 1.52.0\n", stderr: "")
                    }
                    if args == ["auth", "login", "--hostname", "gitlab.company.com", "--api-protocol", "https", "--git-protocol", "https", "--stdin"] {
                        #expect(stdinText == "glpat-work-secret\n")
                        s.currentGLabUser = "jane.work"
                        return CommandResult(exitCode: 0, stdout: "", stderr: "")
                    }
                    if args == ["auth", "status", "--all", "--output", "json"] {
                        let json = """
                        {
                          "hosts": [
                            { "host": "gitlab.company.com", "state": "logged-in", "user": "\(s.currentGLabUser)" }
                          ]
                        }
                        """
                        return CommandResult(exitCode: 0, stdout: json, stderr: "")
                    }
                }

                return CommandResult(exitCode: 1, stdout: "", stderr: "Unexpected command: \(path) \(args)")
            }
        }

        let service = GitCLIService(runner: runner)
        let profile = GitProfile(
            name: "Company GitLab",
            provider: .gitlab,
            host: "https://gitlab.company.com/",
            gitUsername: "Jane Doe",
            gitEmail: "jane@company.com",
            accountUsername: "jane.work"
        )

        let result = await service.switchProfile(profile, token: "glpat-work-secret")
        switch result {
        case .success(let state):
            #expect(state.gitUserName == "Jane Doe")
            #expect(state.gitUserEmail == "jane@company.com")
            #expect(state.glabActiveUser(forHost: "gitlab.company.com") == "jane.work")
            #expect(state.gitCredentialUser(forHost: "gitlab.company.com") == "jane.work")
        case .failure(let error):
            Issue.record("Expected GitLab switch success, got \(error)")
        }

        // Ensure token was never passed as a CLI argument.
        let passedTokenInArgs = runner.invocations.contains { $0.arguments.contains("glpat-work-secret") }
        #expect(passedTokenInArgs == false)
    }

    @Test func gitlabSwitchWithKeychainTokenWithoutGLabUsesGitCredentialHelper() async {
        let runner = MockCommandRunner()
        runner.executables.removeValue(forKey: "glab")

        struct State {
            var currentGitName = ""
            var currentGitEmail = ""
            var storedCredentialUser: String? = "stale-gitlab-user"
        }
        let state = OSAllocatedUnfairLock(initialState: State())

        runner.handlerWithStdin = { path, args, stdinText in
            state.withLock { s in
                if path.hasSuffix("/git") {
                    if args.count == 4, args[0] == "config", args[1] == "--global", args[2] == "user.name" {
                        s.currentGitName = args[3]
                        return CommandResult(exitCode: 0, stdout: "", stderr: "")
                    }
                    if args.count == 4, args[0] == "config", args[1] == "--global", args[2] == "user.email" {
                        s.currentGitEmail = args[3]
                        return CommandResult(exitCode: 0, stdout: "", stderr: "")
                    }
                    if args == ["config", "--global", "--get", "user.name"] {
                        return CommandResult(exitCode: 0, stdout: s.currentGitName + "\n", stderr: "")
                    }
                    if args == ["config", "--global", "--get", "user.email"] {
                        return CommandResult(exitCode: 0, stdout: s.currentGitEmail + "\n", stderr: "")
                    }
                    if args == ["config", "--get-all", "credential.helper"] {
                        return CommandResult(exitCode: 0, stdout: "osxkeychain\n", stderr: "")
                    }
                    if args == ["credential", "reject"] {
                        s.storedCredentialUser = nil
                        return CommandResult(exitCode: 0, stdout: "", stderr: "")
                    }
                    if args == ["credential", "approve"] {
                        if let stdinText, stdinText.contains("host=gitlab.com"),
                           stdinText.contains("username=alice-gl"),
                           stdinText.contains("password=glpat-personal") {
                            s.storedCredentialUser = "alice-gl"
                            return CommandResult(exitCode: 0, stdout: "", stderr: "")
                        }
                        return CommandResult(exitCode: 1, stdout: "", stderr: "invalid approve payload")
                    }
                    if args == ["credential", "fill"] {
                        if stdinText?.contains("host=gitlab.com") == true, let user = s.storedCredentialUser {
                            return CommandResult(
                                exitCode: 0,
                                stdout: "protocol=https\nhost=gitlab.com\nusername=\(user)\n",
                                stderr: ""
                            )
                        }
                        return CommandResult(exitCode: 1, stdout: "", stderr: "")
                    }
                    return CommandResult(exitCode: 1, stdout: "", stderr: "")
                }
                return CommandResult(exitCode: 0, stdout: "", stderr: "")
            }
        }

        let service = GitCLIService(runner: runner)
        let profile = GitProfile(
            name: "Personal GitLab",
            provider: .gitlab,
            gitUsername: "Alice",
            gitEmail: "alice@example.com",
            accountUsername: "alice-gl"
        )

        let result = await service.switchProfile(profile, token: "glpat-personal")
        switch result {
        case .success(let state):
            #expect(state.gitCredentialUser(forHost: "gitlab.com") == "alice-gl")
            #expect(profile.matchesSystemState(state))
        case .failure(let error):
            Issue.record("Expected GitLab Keychain credential switch to succeed without glab, got \(error)")
        }
    }

    @Test func gitlabSwitchWithoutTokenAndWithoutGLabFailsWithHelpfulError() async {
        let runner = MockCommandRunner()
        runner.executables.removeValue(forKey: "glab")

        let service = GitCLIService(runner: runner)
        let profile = GitProfile(
            name: "Personal GitLab",
            provider: .gitlab,
            gitUsername: "Alice",
            gitEmail: "alice@example.com",
            accountUsername: "alice-gl"
        )

        let result = await service.switchProfile(profile, token: nil)
        #expect(
            result == .failure(
                .providerCredentialsMissing(
                    provider: .gitlab,
                    host: "gitlab.com",
                    username: "alice-gl",
                    gitUpdated: true
                )
            )
        )
    }

    @Test func gitlabSwitchWithoutTokenChecksExistingGLabSession() async {
        let runner = MockCommandRunner()
        runner.executables["glab"] = "/opt/homebrew/bin/glab"
        runner.handler = { path, args in
            if path.hasSuffix("/glab") {
                if args == ["auth", "status", "--all", "--output", "json"] {
                    let json = #"{"hosts":[{"host":"gitlab.com","state":"logged-in","user":"other-user"}]}"#
                    return CommandResult(exitCode: 0, stdout: json, stderr: "")
                }
            }
            return CommandResult(exitCode: 0, stdout: "", stderr: "")
        }

        let service = GitCLIService(runner: runner)
        let profile = GitProfile(
            name: "Personal GitLab",
            provider: .gitlab,
            gitUsername: "Alice",
            gitEmail: "alice@example.com",
            accountUsername: "alice-gl"
        )

        let result = await service.switchProfile(profile, token: nil)
        guard case .failure(.providerAccountNotAuthenticated(let provider, let host, let username, let gitUpdated, _)) = result else {
            Issue.record("Expected providerAccountNotAuthenticated, got \(result)")
            return
        }
        #expect(provider == .gitlab)
        #expect(host == "gitlab.com")
        #expect(username == "alice-gl")
        #expect(gitUpdated == true)
    }

    @Test func gitlabBrowserLoginFetchesUserAndEmail() async {
        let runner = MockCommandRunner()
        runner.executables["glab"] = "/opt/homebrew/bin/glab"
        runner.streamedChunks = [
            "- Opening browser to https://gitlab.com/-/oauth/authorize?client_id=abc\n"
        ]

        runner.handler = { path, args in
            if path.hasSuffix("/glab") {
                if args.starts(with: ["auth", "login"]) {
                    return CommandResult(exitCode: 0, stdout: "✓ Logged in as alice-gl\n", stderr: "")
                }
                if args == ["api", "user"] {
                    return CommandResult(
                        exitCode: 0,
                        stdout: #"{"id": 7, "username": "alice-gl", "name": "Alice", "commit_email": "alice@gitlab.example"}"#,
                        stderr: ""
                    )
                }
            }
            return CommandResult(exitCode: 1, stdout: "", stderr: "Unexpected command: \(args)")
        }

        let capturedURL = OSAllocatedUnfairLock<URL?>(initialState: nil)
        let service = GitCLIService(runner: runner)
        let result = await service.loginWithBrowser(
            provider: .gitlab,
            onPrompt: { _, url in
                capturedURL.withLock { $0 = url }
            },
            onFetchingProfile: {}
        )

        #expect(capturedURL.withLock { $0 }?.absoluteString == "https://gitlab.com/-/oauth/authorize?client_id=abc")
        switch result {
        case .success(let account):
            #expect(account.provider == .gitlab)
            #expect(account.host == "gitlab.com")
            #expect(account.accountUsername == "alice-gl")
            #expect(account.gitUsername == "Alice")
            #expect(account.gitEmail == "alice@gitlab.example")
        case .failure(let error):
            Issue.record("Expected GitLab browser login success, got \(error)")
        }
    }

    @Test func bitbucketSwitchWithKeychainTokenUpdatesGitCredentialsAndVerifies() async {
        let runner = MockCommandRunner()
        struct State {
            var currentGitName = ""
            var currentGitEmail = ""
            var bitbucketCredentialUser: String? = "old-bb-user"
        }
        let state = OSAllocatedUnfairLock(initialState: State())

        runner.handlerWithStdin = { path, args, stdinText in
            state.withLock { s in
                if path.hasSuffix("/git") {
                    if args.count == 4, args[0] == "config", args[1] == "--global", args[2] == "user.name" {
                        s.currentGitName = args[3]
                        return CommandResult(exitCode: 0, stdout: "", stderr: "")
                    }
                    if args.count == 4, args[0] == "config", args[1] == "--global", args[2] == "user.email" {
                        s.currentGitEmail = args[3]
                        return CommandResult(exitCode: 0, stdout: "", stderr: "")
                    }
                    if args == ["config", "--global", "--get", "user.name"] {
                        return CommandResult(exitCode: 0, stdout: s.currentGitName + "\n", stderr: "")
                    }
                    if args == ["config", "--global", "--get", "user.email"] {
                        return CommandResult(exitCode: 0, stdout: s.currentGitEmail + "\n", stderr: "")
                    }
                    if args == ["config", "--get-all", "credential.helper"] {
                        return CommandResult(exitCode: 0, stdout: "osxkeychain\n", stderr: "")
                    }
                    if args == ["credential", "reject"] {
                        if stdinText?.contains("host=bitbucket.org") == true {
                            s.bitbucketCredentialUser = nil
                        }
                        return CommandResult(exitCode: 0, stdout: "", stderr: "")
                    }
                    if args == ["credential", "approve"] {
                        if let stdinText,
                           stdinText.contains("host=bitbucket.org"),
                           stdinText.contains("username=acme-bb"),
                           stdinText.contains("password=bb_app_password_secret") {
                            s.bitbucketCredentialUser = "acme-bb"
                            return CommandResult(exitCode: 0, stdout: "", stderr: "")
                        }
                        return CommandResult(exitCode: 1, stdout: "", stderr: "bad approve")
                    }
                    if args == ["credential", "fill"] {
                        if stdinText?.contains("host=bitbucket.org") == true, let user = s.bitbucketCredentialUser {
                            return CommandResult(
                                exitCode: 0,
                                stdout: "protocol=https\nhost=bitbucket.org\nusername=\(user)\n",
                                stderr: ""
                            )
                        }
                        return CommandResult(exitCode: 1, stdout: "", stderr: "")
                    }
                    return CommandResult(exitCode: 1, stdout: "", stderr: "")
                }
                return CommandResult(exitCode: 0, stdout: "", stderr: "")
            }
        }

        let service = GitCLIService(runner: runner)
        let profile = GitProfile(
            name: "Work Bitbucket",
            provider: .bitbucket,
            gitUsername: "Jane Doe",
            gitEmail: "jane@acme.com",
            accountUsername: "acme-bb"
        )

        let result = await service.switchProfile(profile, token: "bb_app_password_secret")
        switch result {
        case .success(let state):
            #expect(state.gitUserName == "Jane Doe")
            #expect(state.gitUserEmail == "jane@acme.com")
            #expect(state.gitCredentialUser(forHost: "bitbucket.org") == "acme-bb")
            #expect(profile.matchesSystemState(state))
        case .failure(let error):
            Issue.record("Expected Bitbucket switch success, got \(error)")
        }
    }

    @Test func bitbucketSwitchWithoutTokenAllowsSSHAndCatchesStaleHTTPSMismatch() async {
        let runner = MockCommandRunner()
        struct State {
            var currentGitName = ""
            var currentGitEmail = ""
            var cachedBitbucketUser: String? = nil
        }
        let state = OSAllocatedUnfairLock(initialState: State())

        runner.handlerWithStdin = { path, args, stdinText in
            state.withLock { s in
                if path.hasSuffix("/git") {
                    if args.count == 4, args[0] == "config", args[1] == "--global", args[2] == "user.name" {
                        s.currentGitName = args[3]
                        return CommandResult(exitCode: 0, stdout: "", stderr: "")
                    }
                    if args.count == 4, args[0] == "config", args[1] == "--global", args[2] == "user.email" {
                        s.currentGitEmail = args[3]
                        return CommandResult(exitCode: 0, stdout: "", stderr: "")
                    }
                    if args == ["config", "--global", "--get", "user.name"] {
                        return CommandResult(exitCode: 0, stdout: s.currentGitName + "\n", stderr: "")
                    }
                    if args == ["config", "--global", "--get", "user.email"] {
                        return CommandResult(exitCode: 0, stdout: s.currentGitEmail + "\n", stderr: "")
                    }
                    if args == ["credential", "fill"] {
                        if stdinText?.contains("host=bitbucket.org") == true, let user = s.cachedBitbucketUser {
                            return CommandResult(
                                exitCode: 0,
                                stdout: "protocol=https\nhost=bitbucket.org\nusername=\(user)\n",
                                stderr: ""
                            )
                        }
                        return CommandResult(exitCode: 1, stdout: "", stderr: "")
                    }
                }
                return CommandResult(exitCode: 0, stdout: "", stderr: "")
            }
        }

        let service = GitCLIService(runner: runner)
        let profile = GitProfile(
            name: "SSH Bitbucket",
            provider: .bitbucket,
            gitUsername: "Jane Doe",
            gitEmail: "jane@ssh.dev",
            accountUsername: "jane-bb"
        )

        // SSH profile with no cached HTTPS credential succeeds.
        let sshResult = await service.switchProfile(profile, token: nil)
        guard case .success = sshResult else {
            Issue.record("Expected Bitbucket SSH switch to succeed, got \(sshResult)")
            return
        }

        // Stale HTTPS credential cached for another Bitbucket user fails verification cleanly.
        state.withLock { $0.cachedBitbucketUser = "stale-bb-user" }
        let mismatchResult = await service.switchProfile(profile, token: nil)
        guard case .failure(.verificationFailed(let detail)) = mismatchResult else {
            Issue.record("Expected verificationFailed on stale Bitbucket HTTPS credential, got \(mismatchResult)")
            return
        }
        #expect(detail.contains("stale-bb-user"))
    }

    @Test func parsesGLabAuthStatusTextAndValidatesMultiProviderProfiles() {
        let text = """
        gitlab.com
          ✓ Logged in to gitlab.com as alice-gl (/Users/alice/.config/glab-cli/config.yml)
        gitlab.company.com
          ✓ Logged in to gitlab.company.com as alice.work (/Users/alice/.config/glab-cli/config.yml)
        """
        let parsed = GitCLIService.parseGLabAuthStatusText(text)
        #expect(parsed["gitlab.com"]?.activeUser == "alice-gl")
        #expect(parsed["gitlab.company.com"]?.activeUser == "alice.work")

        let validGitLab = GitProfile(
            name: "Work GitLab",
            provider: .gitlab,
            host: "https://GITLAB.COMPANY.COM/team/repo",
            gitUsername: "Alice",
            gitEmail: "alice@company.com",
            accountUsername: "alice.work_1"
        )
        #expect(validGitLab.host == "gitlab.company.com")
        #expect(validGitLab.validationError() == nil)

        let validBitbucketEmail = GitProfile(
            name: "Work Bitbucket",
            provider: .bitbucket,
            gitUsername: "Alice",
            gitEmail: "alice@company.com",
            accountUsername: "alice@company.com"
        )
        #expect(validBitbucketEmail.validationError() == nil)

        let invalidHost = GitProfile(
            name: "Bad Host",
            provider: .gitlab,
            host: "-evil.host",
            gitUsername: "Alice",
            gitEmail: "alice@company.com",
            accountUsername: "alice"
        )
        #expect(invalidHost.validationError() != nil)
    }
}
