## [LRN-20261203-001] Kap2 native tests with Command Line Tools

**Logged:** 2026-12-03
**Priority:** medium
**Status:** active
**Area:** tests

### Summary

The Command Line Tools 26.2 installation ships `Testing.framework` outside SwiftPM's default framework search path. It also declares a Foundation cross-import overlay whose Swift module is absent in that installation. Full Xcode is the CI toolchain.

### Details

With Command Line Tools 26.2, add its framework search path and runtime path, disable cross-import overlays for the local build, and use the Swift Testing runner.

```sh
frameworks=/Library/Developer/CommandLineTools/Library/Developer/Frameworks
KAP2_TEST_MEDIA=/absolute/path/to/fixture.mp4 xcrun swift test --package-path src-tauri \
  --disable-xctest -Xswiftc -F -Xswiftc "$frameworks" \
  -Xswiftc -Xfrontend -Xswiftc -disable-cross-import-overlays \
  -Xlinker -rpath -Xlinker "$frameworks"
```

### Suggested Action

Use the plain SwiftPM invocation under full Xcode. If a local Swift build reports duplicate localization resources, check whether its native test target is accidentally scanning Tauri's generated `target/` directory.
