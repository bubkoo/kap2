# Learnings

## [LRN-20261128-001] Link Swift capture code into the Tauri app

- **Category**: best_practice
- **Status**: applied
- **Area**: macOS recording

Use `xcrun swiftc -emit-library -static` to build the capture bridge for the same macOS deployment target as the app. The Mach-O link resolves Swift and Apple framework dependencies with the macOS SDK Swift library search path. Running capture inside Kap2 puts the permission request and app identity in one process and avoids delivering a separate architecture-specific helper.

The installed app launched and showed Kap2's permission-recovery dialog on macOS 26.5.2. Screen recording after granting permission still requires verification.
