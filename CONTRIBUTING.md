# Contributing to OrbitStage

Thank you for your interest in contributing to **OrbitStage**!

## Development Setup

1. Ensure you are running **macOS 14.0+** with **Xcode** (Swift 5.10+) installed.
2. Clone the repository and build locally:
   ```bash
   git clone https://github.com/JuoCode/OrbitStage.git
   cd OrbitStage
   swift build
   ```
3. To test the packaged menu-bar `.app` bundle:
   ```bash
   ./build_app.sh
   open /Applications/OrbitStage.app
   ```

## Guidelines

- Keep OrbitStage lightweight, native (Swift + AppKit/SwiftUI), and zero-dependency.
- Avoid breaking macOS Accessibility or Screen Recording privacy flows.
- Add localized strings via `L10n.t("English", "中文")` for all user-facing UI text.
- Run `swift build -c release` before submitting a PR to verify zero compiler warnings or errors.

## Reporting Bugs

When filing a bug report, please include:
- Your macOS version and display setup (single/multi-monitor, scaling)
- Which app(s) triggered the issue (especially non-AppKit apps like Electron/Qt)
- Steps to reproduce
