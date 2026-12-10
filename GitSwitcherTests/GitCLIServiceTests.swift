import Foundation
import os
import Testing
@testable import GitSwitcher

final class MockCommandRunner: CommandRunning, @unchecked Sendable {
    struct Invocation: Equatable {
        let executablePath: String
        let arguments: [String]
    }

    var executables: [String: String] = [
        "git": "/usr/bin/git",
        "gh": "/opt/homebrew/bin/gh"
    ]

    private let stateLock = OSAllocatedUnfairLock(initialState: [Invocation]())
    var invocations: [Invocation] {
        stateLock.withLock { $0 }
    }
    var handler: ((String, [String]) -> CommandResult)?
    var streamedChunks: [String] = []

    func resolveExecutable(named name: String) -> String? {
        executables[name]
    }

    func run(executablePath: String, arguments: [String], stdinText: String?) async throws -> CommandResult {
        stateLock.withLock {
            $0.append(Invocation(executablePath: executablePath, arguments: arguments))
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
        var currentGitName = "Old Name"
        var currentGitEmail = "old@example.com"
        var currentGHUser = "olduser"
        var setupGitConfigured = false

        runner.handler = { path, args in
            if path.hasSuffix("/git") {
                if args == ["--version"] {
                    return CommandResult(exitCode: 0, stdout: "git version 2.47.0\n", stderr: "")
                }
                if args == ["config", "--global", "--get", "user.name"] {
                    return CommandResult(exitCode: 0, stdout: currentGitName + "\n", stderr: "")
                }
                if args == ["config", "--global", "--get", "user.email"] {
                    return CommandResult(exitCode: 0, stdout: currentGitEmail + "\n", stderr: "")
                }
                if args == ["config", "--global", "--get-all", "credential.https://github.com.helper"] {
                    if setupGitConfigured {
                        return CommandResult(exitCode: 0, stdout: "\n!/opt/homebrew/bin/gh auth git-credential\n", stderr: "")
                    }
                    return CommandResult(exitCode: 1, stdout: "", stderr: "")
                }
                if args == ["credential", "fill"] {
                    let resolvedUser = setupGitConfigured ? currentGHUser : "olduser"
                    return CommandResult(
                        exitCode: 0,
                        stdout: "protocol=https\nhost=github.com\nusername=\(resolvedUser)\n",
                        stderr: ""
                    )
                }
                if args.count == 4, args[0] == "config", args[1] == "--global", args[2] == "user.name" {
                    currentGitName = args[3]
                    return CommandResult(exitCode: 0, stdout: "", stderr: "")
                }
                if args.count == 4, args[0] == "config", args[1] == "--global", args[2] == "user.email" {
                    currentGitEmail = args[3]
                    return CommandResult(exitCode: 0, stdout: "", stderr: "")
                }
            }

            if path.hasSuffix("/gh") {
                if args == ["--version"] {
                    return CommandResult(exitCode: 0, stdout: "gh version 2.65.0\n", stderr: "")
                }
                if args == ["auth", "switch", "--user", "acme-jane"] {
                    currentGHUser = "acme-jane"
                    return CommandResult(exitCode: 0, stdout: "✓ Switched active account for github.com to acme-jane\n", stderr: "")
                }
                if args == ["auth", "setup-git", "--hostname", "github.com"] {
                    setupGitConfigured = true
                    return CommandResult(exitCode: 0, stdout: "", stderr: "")
                }
                if args == ["auth", "status", "--json", "hosts", "--no-refresh"] {
                    let json = """
                    {
                      "hosts": {
                        "github.com": [
                          { "login": "personal-jane", "active": \(currentGHUser == "personal-jane"), "host": "github.com" },
                          { "login": "acme-jane", "active": \(currentGHUser == "acme-jane"), "host": "github.com" }
                        ]
                      }
                    }
                    """
                    return CommandResult(exitCode: 0, stdout: json, stderr: "")
                }
            }

            return CommandResult(exitCode: 1, stdout: "", stderr: "Unexpected command: \(args)")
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
}
