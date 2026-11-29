import { useEffect, useState, type ReactNode } from "react";
import { invoke } from "@tauri-apps/api/core";
import { listen } from "@tauri-apps/api/event";
import ShortcutInput, { type RecordingShortcut } from "./ShortcutInput";
import "./App.css";

type Appearance = "system" | "light" | "dark";
type Section = "recording" | "export" | "general";

type AppOptions = {
  showCursor: boolean;
  highlightClicks: boolean;
  captureFPS: number;
  microphoneID: string;
  microphones: { id: string; title: string }[];
  loopExports: boolean;
  lossyGIF: boolean;
  allowAnalytics: boolean;
  shortcutsEnabled: boolean;
  shortcut: RecordingShortcut;
  shortcutIssue?: string;
  exportFolder: string;
  loginStatus: "enabled" | "requiresApproval" | "off" | "unavailable";
  issue?: string;
};

const appearances = [
  { value: "system", label: "System" },
  { value: "light", label: "Light" },
  { value: "dark", label: "Dark" },
] as const;

const sections = [
  { value: "recording", label: "Recording" },
  { value: "export", label: "Export" },
  { value: "general", label: "General" },
] as const;

function usePreference<T>(command: string, event: string, onError: (message: string) => void) {
  const [value, setValue] = useState<T>();

  useEffect(() => {
    let mounted = true;
    let receivedChange = false;
    const subscription = listen<T>(event, ({ payload }) => {
      receivedChange = true;
      if (mounted) setValue(payload);
    });
    subscription.then(() => invoke<T>(command))
      .then((initial) => {
        if (mounted && !receivedChange) setValue(initial);
      })
      .catch(() => {
        if (mounted) onError("Could not load preferences.");
      });
    return () => {
      mounted = false;
      void subscription.then((unlisten) => unlisten()).catch(() => {});
    };
  }, [command, event, onError]);

  return value;
}

function Group({ title, children }: { title: string; children: ReactNode }) {
  return <fieldset className="settings-card"><legend>{title}</legend>{children}</fieldset>;
}

function Toggle({ title, description, enabled, disabled, onChange }: {
  title: string;
  description?: string;
  enabled: boolean;
  disabled?: boolean;
  onChange: (next: boolean) => void;
}) {
  return <label className="option-row">
    <span className="option-label">{title}{description && <small>{description}</small>}</span>
    <input type="checkbox" role="switch" aria-label={title} checked={enabled} disabled={disabled}
      onChange={(event) => onChange(event.currentTarget.checked)} />
  </label>;
}

export default function App() {
  const [section, setSection] = useState<Section>("recording");
  const [error, setError] = useState("");
  const [options, setOptions] = useState<AppOptions>();
  const appearance = usePreference<Appearance>("appearance_preference", "appearance-changed", setError);
  const sources = usePreference<number>("audio_preferences", "audio-preferences-changed", setError);

  useEffect(() => {
    let mounted = true;
    const subscription = listen<AppOptions>("app-options-changed", ({ payload }) => {
      if (mounted) {
        setOptions(payload);
        if (payload.issue) setError(payload.issue);
      }
    });
    subscription.then(() => invoke("request_app_options"))
      .catch(() => { if (mounted) setError("Could not load recording and export preferences."); });
    return () => {
      mounted = false;
      void subscription.then((unlisten) => unlisten()).catch(() => {});
    };
  }, []);

  useEffect(() => {
    document.documentElement.dataset.appearance = appearance ?? "system";
  }, [appearance]);

  async function perform(command: string, args?: Record<string, unknown>) {
    setError("");
    try { await invoke(command, args); }
    catch { setError("Could not complete the action. Please try again."); }
  }

  function option(field: string, value: boolean | number | string | RecordingShortcut) {
    const key = typeof value === "boolean" ? "boolean"
      : typeof value === "number" ? "integer"
      : typeof value === "string" ? "string" : "shortcut";
    void perform("update_app_option", { payload: { field, [key]: value } });
  }

  function action(action: "chooseFolder" | "revealFolder" | "loginItems" | "plugins" | "exports") {
    void perform("app_options_action", { action });
  }

  const microphone = Boolean((sources ?? 0) & 2);
  const microphoneMissing = Boolean(options?.microphoneID &&
    !options.microphones.some((device) => device.id === options.microphoneID));

  return (
    <main>
      <div className="settings-navigation">
        <div className="segments" role="group" aria-label="Preference sections">
          {sections.map(({ value, label }) => (
            <button className="segment" key={value} aria-pressed={section === value}
              onClick={() => { setSection(value); setError(""); }}>{label}</button>
          ))}
        </div>
        <button onClick={() => action("plugins")}>Plugins…</button>
      </div>
      {error && <p role="alert">{error}</p>}
      {section === "recording" && <>
        <Group title="Screen Capture">
          <Toggle title="Show Cursor" enabled={options?.showCursor ?? true} disabled={!options}
            onChange={(enabled) => option("showCursor", enabled)} />
          <Toggle title="Highlight Clicks" enabled={options?.highlightClicks ?? false} disabled={!options?.showCursor}
            onChange={(enabled) => option("highlightClicks", enabled)} />
          <div className="option-row">
            <span className="option-label">Capture Frame Rate</span>
            <div className="segments frame-rate-options" role="group" aria-label="Capture Frame Rate">
              {[30, 60].map((fps) => <button className="segment" key={fps} disabled={!options}
                aria-pressed={(options?.captureFPS ?? 30) === fps}
                onClick={() => option("captureFPS", fps)}>{fps} FPS</button>)}
            </div>
          </div>
        </Group>
        <Group title="Recording Audio">
          <Toggle title="System Audio" enabled={Boolean((sources ?? 0) & 1)} disabled={sources === undefined}
            onChange={(enabled) => void perform("set_audio_preferences", { source: 1, enabled })} />
          <Toggle title="Microphone" enabled={microphone} disabled={sources === undefined}
            onChange={(enabled) => void perform("set_audio_preferences", { source: 2, enabled })} />
          <label className="option-row">
            <span className="option-label">Input Device
              {microphoneMissing && <small>Saved device unavailable. Using System Default.</small>}
            </span>
            <select aria-label="Microphone Input Device" value={microphoneMissing ? "" : options?.microphoneID ?? ""}
              disabled={!options || !microphone}
              onChange={(event) => option("microphoneID", event.currentTarget.value)}>
              <option value="">System Default</option>
              {options?.microphones.map(({ id, title }) => <option key={id} value={id}>{title}</option>)}
            </select>
          </label>
        </Group>
        <div className="library-actions">
          <button onClick={() => void perform("choose_video")}>Open Video…</button>
          <button onClick={() => void perform("show_history")}>Recording History</button>
          <button onClick={() => void perform("show_recovery")}>Recovery</button>
        </div>
      </>}
      {section === "export" && <>
        <Group title="Export Defaults">
          <Toggle title="Loop Exports" description="Repeat GIF and APNG animations by default."
            enabled={options?.loopExports ?? true} disabled={!options}
            onChange={(enabled) => option("loopExports", enabled)} />
          <Toggle title="Lossy GIF Compression" description="Reduce the number of colors to make GIFs smaller."
            enabled={options?.lossyGIF ?? false} disabled={!options}
            onChange={(enabled) => option("lossyGIF", enabled)} />
          <div className="option-row">
            <div className="option-label folder-label">Save to…
              {options && <button type="button" className="folder-link" title={options.exportFolder}
                onClick={() => action("revealFolder")}>{options.exportFolder}</button>}
            </div>
            <button type="button" disabled={!options} onClick={() => action("chooseFolder")}>Choose…</button>
          </div>
        </Group>
        <button className="history-button" onClick={() => action("exports")}>Export History</button>
      </>}
      {section === "general" && <>
        <Group title="Appearance">
          <div className="segments appearance-options">
            {appearances.map(({ value, label }) => (
              <label key={value}>
                <input type="radio" name="appearance" value={value}
                  disabled={appearance === undefined} checked={appearance === value}
                  onChange={() => void perform("set_appearance", { appearance: value })} />
                <span>{label}</span>
              </label>
            ))}
          </div>
        </Group>
        <Group title="Keyboard Shortcuts">
          <Toggle title="Enable Global Shortcut" enabled={options?.shortcutsEnabled ?? true} disabled={!options}
            onChange={(enabled) => option("shortcutsEnabled", enabled)} />
          {options?.shortcutsEnabled && <div className="option-row">
            <span className="option-label">Toggle Recording<small>Press a key combination or paste an accelerator.</small></span>
            <ShortcutInput shortcut={options.shortcut} onChange={(value) => option("shortcut", value)} />
          </div>}
          {options?.shortcutIssue && <p className="option-note">{options.shortcutIssue}</p>}
        </Group>
        <Group title="Startup and Privacy">
          <Toggle title="Start Automatically" description="Open Kap2 when you log in."
            enabled={options?.loginStatus === "enabled" || options?.loginStatus === "requiresApproval"}
            disabled={!options || options.loginStatus === "unavailable"}
            onChange={(enabled) => option("openAtLogin", enabled)} />
          {options?.loginStatus === "requiresApproval" && <div className="option-row">
            <span className="option-label">Approve Kap2 in Login Items.</span>
            <button onClick={() => action("loginItems")}>Open System Settings</button>
          </div>}
          {options?.loginStatus === "unavailable" && <p className="option-note">Login Items is unavailable for this build.</p>}
          <Toggle title="Allow Analytics" description="Write anonymous usage events to this Mac’s system log."
            enabled={options?.allowAnalytics ?? false} disabled={!options}
            onChange={(enabled) => option("allowAnalytics", enabled)} />
        </Group>
      </>}
    </main>
  );
}
