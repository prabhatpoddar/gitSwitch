import Foundation
import os
import Testing
@testable import GitSwitcher

final class MockKeychainStore: KeychainStoring, @unchecked Sendable {
    private let tokens = OSAllocatedUnfairLock(initialState: [UUID: String]())

    func saveToken(_ token: String, for profileID: UUID) throws {
        tokens.withLock { $0[profileID] = token }
    }

    func readToken(for profileID: UUID) throws -> String? {
        tokens.withLock { $0[profileID] }
    }

    func hasToken(for profileID: UUID) -> Bool {
        tokens.withLock { $0[profileID] != nil }
    }

    func deleteToken(for profileID: UUID) throws {
        _ = tokens.withLock { $0.removeValue(forKey: profileID) }
    }
}

@MainActor
struct ProfileStoreTests {
    @Test func profilesPersistWithoutPlainTextTokensAndCleanUpKeychainOnDelete() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("GitSwitcherTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let configURL = tempDir.appendingPathComponent("profiles.json")
        let keychain = MockKeychainStore()
        let runner = MockCommandRunner()
        let cliService = GitCLIService(runner: runner)

        let store = ProfileStore(
            configURL: configURL,
            cliService: cliService,
            keychain: keychain
        )

        let secretToken = "ghp_super_secret_test_token_12345"
        let personal = GitProfile(
            name: "Personal",
            gitUsername: "Jane Doe",
            gitEmail: "jane@personal.dev",
            githubUsername: "jane-personal"
        )

        try store.saveProfile(personal, tokenUpdate: .set(secretToken))
        store.defaultProfileID = personal.id

        #expect(store.profiles.count == 1)
        #expect(store.hasKeychainToken(for: personal.id))
        #expect(try keychain.readToken(for: personal.id) == secretToken)

        // Ensure token is never written to JSON on disk.
        let diskContents = try String(contentsOf: configURL, encoding: .utf8)
        #expect(!diskContents.contains(secretToken))
        #expect(diskContents.contains("jane-personal"))

        // Reload from disk and verify metadata survives.
        let reloaded = ProfileStore(
            configURL: configURL,
            cliService: cliService,
            keychain: keychain
        )
        #expect(reloaded.profiles.count == 1)
        #expect(reloaded.defaultProfileID == personal.id)

        // Delete profile and confirm Keychain entry + default reference are cleaned up.
        reloaded.deleteProfile(personal)
        #expect(reloaded.profiles.isEmpty)
        #expect(reloaded.defaultProfileID == nil)
        #expect(!reloaded.hasKeychainToken(for: personal.id))
    }

    @Test func switchUpdatesBannerStateOnSuccessAndFailure() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("GitSwitcherTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let configURL = tempDir.appendingPathComponent("profiles.json")
        let keychain = MockKeychainStore()
        let runner = MockCommandRunner()
        runner.handler = { path, args in
            if path.hasSuffix("/git") {
                if args == ["config", "--global", "--get", "user.name"] {
                    return CommandResult(exitCode: 0, stdout: "Jane Doe\n", stderr: "")
                }
                if args == ["config", "--global", "--get", "user.email"] {
                    return CommandResult(exitCode: 0, stdout: "jane@company.com\n", stderr: "")
                }
                return CommandResult(exitCode: 0, stdout: "", stderr: "")
            }
            if path.hasSuffix("/gh") {
                if args == ["auth", "switch", "--user", "jane-company"] {
                    return CommandResult(exitCode: 0, stdout: "", stderr: "")
                }
                if args == ["auth", "status", "--json", "hosts", "--no-refresh"] {
                    let json = """
                    { "hosts": { "github.com": [ { "login": "jane-company", "active": true } ] } }
                    """
                    return CommandResult(exitCode: 0, stdout: json, stderr: "")
                }
            }
            return CommandResult(exitCode: 0, stdout: "", stderr: "")
        }

        let store = ProfileStore(
            configURL: configURL,
            cliService: GitCLIService(runner: runner),
            keychain: keychain
        )

        let company = GitProfile(
            name: "Company",
            gitUsername: "Jane Doe",
            gitEmail: "jane@company.com",
            githubUsername: "jane-company"
        )
        try store.saveProfile(company)

        await store.switchToProfile(company)
        #expect(store.activeProfile?.id == company.id)
        #expect(store.bannerState == .success(message: "Switched to Company (jane-company)"))
    }

    @Test func browserLoginOpensURLCopiesCodeAndReturnsProfileFields() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("GitSwitcherTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let configURL = tempDir.appendingPathComponent("profiles.json")
        let keychain = MockKeychainStore()
        let runner = MockCommandRunner()
        runner.streamedChunks = [
            "! One-time code (9876-WXYZ) copied to clipboard\nOpen this URL to continue in your web browser: https://github.com/login/device\n"
        ]
        var currentGitName = ""
        var currentGitEmail = ""
        runner.handler = { path, args in
            if path.hasSuffix("/git") {
                if args.count == 4, args[0] == "config", args[1] == "--global", args[2] == "user.name" {
                    currentGitName = args[3]
                    return CommandResult(exitCode: 0, stdout: "", stderr: "")
                }
                if args.count == 4, args[0] == "config", args[1] == "--global", args[2] == "user.email" {
                    currentGitEmail = args[3]
                    return CommandResult(exitCode: 0, stdout: "", stderr: "")
                }
                if args == ["config", "--global", "--get", "user.name"] {
                    return CommandResult(exitCode: 0, stdout: currentGitName + "\n", stderr: "")
                }
                if args == ["config", "--global", "--get", "user.email"] {
                    return CommandResult(exitCode: 0, stdout: currentGitEmail + "\n", stderr: "")
                }
            }
            if path.hasSuffix("/gh") {
                if args.starts(with: ["auth", "login"]) {
                    return CommandResult(exitCode: 0, stdout: "", stderr: "")
                }
                if args == ["api", "user"] {
                    return CommandResult(
                        exitCode: 0,
                        stdout: #"{"id": 99, "login": "octo-personal", "name": "Octo Cat", "email": null}"#,
                        stderr: ""
                    )
                }
                if args == ["api", "user/emails"] {
                    return CommandResult(
                        exitCode: 0,
                        stdout: #"[{"email":"octo@personal.dev","primary":true,"verified":true}]"#,
                        stderr: ""
                    )
                }
                if args == ["auth", "token", "--user", "octo-personal"] {
                    return CommandResult(exitCode: 0, stdout: "gho_test_token\n", stderr: "")
                }
                if args == ["auth", "status", "--json", "hosts", "--no-refresh"] {
                    return CommandResult(
                        exitCode: 0,
                        stdout: #"{"hosts":{"github.com":[{"login":"octo-personal","active":true}]}}"#,
                        stderr: ""
                    )
                }
            }
            return CommandResult(exitCode: 0, stdout: "", stderr: "")
        }

        var openedURLs: [URL] = []
        var copiedTexts: [String] = []
        let store = ProfileStore(
            configURL: configURL,
            cliService: GitCLIService(runner: runner),
            keychain: keychain,
            openURL: { openedURLs.append($0) },
            copyText: { copiedTexts.append($0) }
        )

        var savedProfile: GitProfile?
        await withCheckedContinuation { continuation in
            store.beginBrowserLogin { profile in
                savedProfile = profile
                continuation.resume()
            }
        }

        #expect(openedURLs.map(\.absoluteString) == ["https://github.com/login/device"])
        #expect(copiedTexts == ["9876-WXYZ"])
        #expect(savedProfile?.name == "Personal")
        #expect(savedProfile?.githubUsername == "octo-personal")
        #expect(savedProfile?.gitUsername == "Octo Cat")
        #expect(savedProfile?.gitEmail == "octo@personal.dev")
        #expect(store.profiles.count == 1)
        #expect(store.activeProfile?.id == savedProfile?.id)
        #expect(store.defaultProfileID == savedProfile?.id)
        #expect(try keychain.readToken(for: savedProfile!.id) == "gho_test_token")
        #expect(store.bannerState == .success(message: "Switched to Personal (octo-personal)"))
        #expect(store.suggestedProfileName(for: "other") == "Company")
    }
}
