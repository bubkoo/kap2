import AppKit

let command = CommandLine.arguments[1]
let path = URL(fileURLWithPath: CommandLine.arguments[2]).resolvingSymlinksInPath()
let identifier = "com.bubkoo.kap2"

func installedApp() -> NSRunningApplication? {
    NSRunningApplication.runningApplications(withBundleIdentifier: identifier).first {
        $0.bundleURL?.resolvingSymlinksInPath().path == path.path && !$0.isTerminated
    }
}

func waitFor(_ ready: () -> Bool) -> Bool {
    let deadline = ContinuousClock.now.advanced(by: .seconds(15))
    while .now < deadline {
        if ready() { return true }
        Thread.sleep(forTimeInterval: 0.1)
    }
    return false
}

func require(_ condition: Bool, _ message: String) {
    guard condition else {
        FileHandle.standardError.write(Data((message + "\n").utf8))
        exit(1)
    }
}

switch command {
case "start":
    require(NSRunningApplication.runningApplications(withBundleIdentifier: identifier).isEmpty,
                 "Close other instances of Kap2 before running the installer smoke test")
    let open = Process()
    open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    open.arguments = ["-n", path.path]
    try open.run()
    open.waitUntilExit()
    require(open.terminationStatus == 0, "Launch Services could not open the installed app")
    require(waitFor { installedApp()?.isFinishedLaunching == true }, "Kap2 did not finish launching")
    Thread.sleep(forTimeInterval: 1)
    require(installedApp() != nil, "Kap2 exited after launching")
    print("PASS Kap2 launched from the copy installed from the DMG")
case "stop":
    if let app = installedApp() {
        _ = app.terminate()
        if !waitFor({ installedApp() == nil }) {
            _ = app.forceTerminate()
            require(waitFor { installedApp() == nil }, "Installed Kap2 did not terminate")
        }
    }
default:
    fatalError("Use start or stop")
}
