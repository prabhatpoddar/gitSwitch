import Foundation
import os

/// Captured output from executing a local binary without a shell.
struct CommandResult: Equatable, Sendable {
    let exitCode: Int32
    let stdout: String
    let stderr: String
}

/// Errors emitted when locating or launching a CLI executable.
enum CommandRunnerError: LocalizedError, Equatable, Sendable {
    case executableNotFound(name: String, searchedPaths: [String])
    case launchFailed(executable: String, reason: String)
    case invalidArgument(reason: String)

    var errorDescription: String? {
        switch self {
        case .executableNotFound(let name, let paths):
            return "Executable '\(name)' not found in: \(paths.joined(separator: ", "))."
        case .launchFailed(let executable, let reason):
            return "Failed to launch '\(executable)': \(reason)"
        case .invalidArgument(let reason):
            return reason
        }
    }
}

/// Abstraction for safe process execution (never via a shell), enabling deterministic unit testing.
protocol CommandRunning: Sendable {
    func resolveExecutable(named name: String) -> String?
    func run(executablePath: String, arguments: [String], stdinText: String?) async throws -> CommandResult
    func runStreaming(
        executablePath: String,
        arguments: [String],
        environmentOverrides: [String: String?],
        onOutputChunk: @escaping @Sendable (String) -> Void
    ) async throws -> CommandResult
}

extension CommandRunning {
    func run(executablePath: String, arguments: [String]) async throws -> CommandResult {
        try await run(executablePath: executablePath, arguments: arguments, stdinText: nil)
    }
}

/// Executes binaries directly via `Foundation.Process` with explicit argument arrays.
/// Never invokes `/bin/sh` or `/bin/zsh`, preventing shell-injection vulnerabilities.
final class ProcessCommandRunner: CommandRunning, Sendable {
    private static let fallbackSearchDirectories: [String] = [
        "/opt/homebrew/bin",
        "/usr/local/bin",
        "/usr/bin",
        "/bin",
        "/opt/homebrew/sbin",
        "/usr/local/sbin"
    ]

    init() {}

    func resolveExecutable(named name: String) -> String? {
        guard !name.isEmpty, !name.contains("/"), !name.contains("\0") else {
            return nil
        }

        let fileManager = FileManager.default
        for directory in searchDirectories() {
            let candidate = URL(fileURLWithPath: directory).appendingPathComponent(name).path
            if fileManager.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }
        return nil
    }

    func run(executablePath: String, arguments: [String], stdinText: String? = nil) async throws -> CommandResult {
        try validateArguments(arguments)

        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: executablePath)
                process.arguments = arguments

                let stdinPipe: Pipe?
                if let stdinText, let inputData = stdinText.data(using: .utf8) {
                    let pipe = Pipe()
                    process.standardInput = pipe
                    stdinPipe = pipe
                    DispatchQueue.global(qos: .userInitiated).async {
                        pipe.fileHandleForWriting.write(inputData)
                        try? pipe.fileHandleForWriting.close()
                    }
                } else {
                    process.standardInput = FileHandle.nullDevice
                    stdinPipe = nil
                }
                _ = stdinPipe
                process.environment = Self.buildEnvironment(overrides: [:])

                let stdoutPipe = Pipe()
                let stderrPipe = Pipe()
                process.standardOutput = stdoutPipe
                process.standardError = stderrPipe

                do {
                    try process.run()
                } catch {
                    continuation.resume(
                        throwing: CommandRunnerError.launchFailed(
                            executable: executablePath,
                            reason: error.localizedDescription
                        )
                    )
                    return
                }

                let stdoutBox = OSAllocatedUnfairLock(initialState: Data())
                let stderrBox = OSAllocatedUnfairLock(initialState: Data())
                let readGroup = DispatchGroup()

                readGroup.enter()
                DispatchQueue.global(qos: .userInitiated).async {
                    let data = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
                    stdoutBox.withLock { $0 = data }
                    readGroup.leave()
                }

                readGroup.enter()
                DispatchQueue.global(qos: .userInitiated).async {
                    let data = stderrPipe.fileHandleForReading.readDataToEndOfFile()
                    stderrBox.withLock { $0 = data }
                    readGroup.leave()
                }

                process.waitUntilExit()
                readGroup.wait()

                let stdout = stdoutBox.withLock { String(data: $0, encoding: .utf8) ?? "" }
                let stderr = stderrBox.withLock { String(data: $0, encoding: .utf8) ?? "" }
                continuation.resume(
                    returning: CommandResult(
                        exitCode: process.terminationStatus,
                        stdout: stdout,
                        stderr: stderr
                    )
                )
            }
        }
    }

    func runStreaming(
        executablePath: String,
        arguments: [String],
        environmentOverrides: [String: String?],
        onOutputChunk: @escaping @Sendable (String) -> Void
    ) async throws -> CommandResult {
        try validateArguments(arguments)

        let activeProcess = OSAllocatedUnfairLock<Process?>(initialState: nil)

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    let process = Process()
                    process.executableURL = URL(fileURLWithPath: executablePath)
                    process.arguments = arguments

                    // Keep an open pipe on stdin so non-TTY browser login flows don't see immediate EOF.
                    let stdinPipe = Pipe()
                    process.standardInput = stdinPipe
                    process.environment = Self.buildEnvironment(overrides: environmentOverrides)

                    let stdoutPipe = Pipe()
                    let stderrPipe = Pipe()
                    process.standardOutput = stdoutPipe
                    process.standardError = stderrPipe

                    let stdoutData = OSAllocatedUnfairLock(initialState: Data())
                    let stderrData = OSAllocatedUnfairLock(initialState: Data())

                    stdoutPipe.fileHandleForReading.readabilityHandler = { handle in
                        let data = handle.availableData
                        guard !data.isEmpty else { return }
                        stdoutData.withLock { $0.append(data) }
                        if let text = String(data: data, encoding: .utf8), !text.isEmpty {
                            onOutputChunk(text)
                        }
                    }

                    stderrPipe.fileHandleForReading.readabilityHandler = { handle in
                        let data = handle.availableData
                        guard !data.isEmpty else { return }
                        stderrData.withLock { $0.append(data) }
                        if let text = String(data: data, encoding: .utf8), !text.isEmpty {
                            onOutputChunk(text)
                        }
                    }

                    activeProcess.withLock { $0 = process }

                    do {
                        try process.run()
                    } catch {
                        stdoutPipe.fileHandleForReading.readabilityHandler = nil
                        stderrPipe.fileHandleForReading.readabilityHandler = nil
                        activeProcess.withLock { $0 = nil }
                        continuation.resume(
                            throwing: CommandRunnerError.launchFailed(
                                executable: executablePath,
                                reason: error.localizedDescription
                            )
                        )
                        return
                    }

                    if Task.isCancelled {
                        process.terminate()
                    }

                    process.waitUntilExit()

                    stdoutPipe.fileHandleForReading.readabilityHandler = nil
                    stderrPipe.fileHandleForReading.readabilityHandler = nil
                    try? stdinPipe.fileHandleForWriting.close()
                    activeProcess.withLock { $0 = nil }

                    let remainingOut = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
                    if !remainingOut.isEmpty {
                        stdoutData.withLock { $0.append(remainingOut) }
                        if let text = String(data: remainingOut, encoding: .utf8), !text.isEmpty {
                            onOutputChunk(text)
                        }
                    }

                    let remainingErr = stderrPipe.fileHandleForReading.readDataToEndOfFile()
                    if !remainingErr.isEmpty {
                        stderrData.withLock { $0.append(remainingErr) }
                        if let text = String(data: remainingErr, encoding: .utf8), !text.isEmpty {
                            onOutputChunk(text)
                        }
                    }

                    let stdout = stdoutData.withLock { String(data: $0, encoding: .utf8) ?? "" }
                    let stderr = stderrData.withLock { String(data: $0, encoding: .utf8) ?? "" }
                    continuation.resume(
                        returning: CommandResult(
                            exitCode: process.terminationStatus,
                            stdout: stdout,
                            stderr: stderr
                        )
                    )
                }
            }
        } onCancel: {
            activeProcess.withLock { $0?.terminate() }
        }
    }

    private func validateArguments(_ arguments: [String]) throws {
        for argument in arguments where argument.contains("\0") {
            throw CommandRunnerError.invalidArgument(reason: "Command argument contained an invalid null byte.")
        }
    }

    private static func buildEnvironment(overrides: [String: String?]) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        let currentPath = env["PATH"] ?? ""
        let requiredPrefixes = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]
        let existingParts = currentPath.split(separator: ":").map(String.init)
        let mergedPath = (requiredPrefixes + existingParts).reduce(into: [String]()) { result, part in
            if !part.isEmpty && !result.contains(part) {
                result.append(part)
            }
        }
        env["PATH"] = mergedPath.joined(separator: ":")
        env["GH_PROMPT_DISABLED"] = "1"
        env["GIT_TERMINAL_PROMPT"] = "0"

        for (key, value) in overrides {
            if let value {
                env[key] = value
            } else {
                env.removeValue(forKey: key)
            }
        }
        return env
    }

    private func searchDirectories() -> [String] {
        let envPath = ProcessInfo.processInfo.environment["PATH"] ?? ""
        let envDirs = envPath.split(separator: ":").map(String.init)
        return (Self.fallbackSearchDirectories + envDirs).reduce(into: [String]()) { result, dir in
            if !dir.isEmpty && !result.contains(dir) {
                result.append(dir)
            }
        }
    }
}
