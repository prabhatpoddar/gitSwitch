# Contributing to GitSwitcher

Thank you for your interest in contributing to GitSwitcher!

## Prerequisites

- macOS 14.0 (Sonoma) or later
- Xcode 16+ (Swift 6 toolchain)
- `git` and GitHub CLI (`gh`) installed locally for manual app testing
- Optional: [XcodeGen](https://github.com/yonaskolb/XcodeGen) if you modify `project.yml`

## Getting Started

1. Fork the repository and create a new branch from `main`:
   ```bash
   git checkout -b feat/your-feature-name
   ```
2. Open `GitSwitcher.xcodeproj` in Xcode, or build and test from the command line:
   ```bash
   xcodebuild -project GitSwitcher.xcodeproj \
     -scheme GitSwitcher \
     -derivedDataPath ./build \
     test
   ```
   *(If `xcode-select` points to Command Line Tools rather than Xcode, prefix with `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`.)*

3. If you add, rename, or remove source files or targets in `project.yml`, regenerate the Xcode project:
   ```bash
   xcodegen generate
   ```

## Guidelines

- **Keep CLI execution safe**: Never build shell command strings for `/bin/sh` or `zsh`; pass explicit argument arrays to `CommandRunning` (`Foundation.Process`).
- **Keep credentials secure**: Never persist tokens or secrets to `UserDefaults` or JSON files. Use `KeychainService` (`Security.framework`).
- **Write unit tests**: Add or update tests in `GitSwitcherTests/` using mocked `CommandRunning` / in-memory `KeychainServiceProtocol` so tests run deterministically without mutating the host's Git or `gh` state.
- **Keep PRs focused**: Include a clear description of the problem, your solution, and how you verified it.

## License

By contributing, you agree that your contributions will be licensed under the [MIT License](LICENSE).
