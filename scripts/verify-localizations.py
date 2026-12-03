"""Check language selection and fallback using the built app's resources."""

import plistlib
import shutil
import subprocess
import sys
import tempfile
import uuid
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
PROBE = r'''
import Foundation

@main
struct LocalizationProbe {
    struct ExportError: Kap2DisplayError {
        var localizationKey: String { "export.error.encode" }
    }

    static func main() throws {
        let expected = CommandLine.arguments[1]
        let preference = CommandLine.arguments[3]
        let arguments = CommandLine.arguments.dropFirst(4)
        let chinese = expected == "zh-Hans"
        precondition(L10n.language == expected, L10n.language)
        precondition(L10n.languagePreference == preference, L10n.languagePreference)
        precondition(!L10n.languageRequiresRestart)
        let openVideo = chinese && !arguments.contains("missing-key") ? "打开视频…" : "Open Video…"
        precondition(L10n.text("menu.openVideo") == openVideo)
        precondition(L10n.text("history.recording.title") == (chinese ? "录制历史" : "Recording History"))
        if preference == "system" {
            let purpose = Bundle.main.object(forInfoDictionaryKey: "NSCameraUsageDescription") as? String
            precondition(purpose == L10n.text("permissions.purpose.camera"))
        }
        precondition(L10n.pluginHostMessages["requiresFFmpeg"] ==
            (chinese ? "此编辑插件需要 FFmpeg。" : "This edit plugin requires FFmpeg."))

        let error = ExportError()
        precondition(error.localizedDescription == "Could not encode this video.")
        precondition(L10n.describe(error) == (chinese ? "无法编码此视频。" : "Could not encode this video."))
        let issue = L10n.Message("recovery.saveFailed", error: error)
        let decoded = try JSONDecoder().decode(L10n.Message.self, from: JSONEncoder().encode(issue))
        precondition(decoded.localized.contains(L10n.describe(error)))
        precondition(decoded.english.contains(error.localizedDescription))

        precondition(!L10n.setLanguagePreference("unsupported"))
        precondition(L10n.languagePreference == preference)
        if let change = arguments.first(where: { $0.hasPrefix("set=") }) {
            let next = String(change.dropFirst(4))
            precondition(L10n.setLanguagePreference(next))
            precondition(L10n.languagePreference == next)
            precondition(L10n.language == expected)
            precondition(L10n.languageRequiresRestart == arguments.contains("restart-required"))
            precondition(L10n.text("menu.openVideo") == openVideo)
        }
        print("PASS \(CommandLine.arguments[2]) → \(expected) (\(preference))")
    }
}
'''


def verify(app):
    with tempfile.TemporaryDirectory(prefix="kap2-localization-") as folder:
        root = Path(folder)
        contents = root / "Probe.app/Contents"
        resources = contents / "Resources"
        executable = contents / "MacOS/probe"
        executable.parent.mkdir(parents=True)
        shutil.copytree(app / "Contents/Resources", resources)
        info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
        info["CFBundleExecutable"] = "probe"
        identifier = f"com.bubkoo.kap2.localization-probe.{uuid.uuid4().hex}"
        info["CFBundleIdentifier"] = identifier
        (contents / "Info.plist").write_bytes(plistlib.dumps(info))
        source = root / "Probe.swift"
        source.write_text(PROBE)
        subprocess.run(["xcrun", "swiftc", "-swift-version", "6", "-target", "arm64-apple-macosx15.0",
                        ROOT / "src-tauri/native/Localization.swift", source, "-o", executable], check=True)

        def probe(language, label, *arguments, preference="system"):
            subprocess.run([executable, language, label, preference, *arguments], check=True)

        for requested, expected in [("en", "en"), ("zh-Hans", "zh-Hans"), ("zh-CN", "zh-Hans"), ("de", "en")]:
            probe(expected, requested, "-AppleLanguages", f"({requested})")

        try:
            subprocess.run(["defaults", "write", identifier, "AppleLanguages", "-array", "zh-Hans"], check=True)
            probe("zh-Hans", "per-app macOS preference", "set=zh-Hans")
            probe("zh-Hans", "choose English", "set=en", "restart-required", preference="zh-Hans")
            probe("en", "saved English", "set=system", "restart-required", preference="en")
            probe("zh-Hans", "returned to macOS per-app preference")

            subprocess.run(["defaults", "write", identifier, "AppleLanguages", "-array", "en"], check=True)
            probe("en", "choose Simplified Chinese", "set=zh-Hans", "restart-required")
            probe("zh-Hans", "saved Simplified Chinese", preference="zh-Hans")
        finally:
            subprocess.run(["defaults", "delete", identifier], check=True)

        table = resources / "zh-Hans.lproj/Localizable.strings"
        entries = table.read_text().splitlines(keepends=True)
        table.write_text("".join(line for line in entries if not line.startswith('"menu.openVideo" =')))
        probe("zh-Hans", "missing Chinese entry uses English", "-AppleLanguages", "(zh-Hans)", "missing-key")


if __name__ == "__main__":
    verify(Path(sys.argv[1]))
