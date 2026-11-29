import { useEffect, useLayoutEffect, useRef, useState, type KeyboardEvent, type ReactNode } from "react";
import { invoke } from "@tauri-apps/api/core";
import { listen } from "@tauri-apps/api/event";
import ShortcutInput, { type RecordingShortcut } from "./ShortcutInput";
import PluginPreferences, { type PluginNavigation } from "./PluginPreferences";
import "./App.css";

type Appearance = "system" | "light" | "dark";
type Section = "general" | "recording" | "export" | "plugins";

type AppOptions = {
  showCursor: boolean;
  highlightClicks: boolean;
  captureFPS: number;
  microphoneID: string;
  microphones: { id: string; title: string }[];
  loopExports: boolean;
  lossyGIF: boolean;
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
  { value: "general", label: "General" },
  { value: "recording", label: "Recording" },
  { value: "export", label: "Export" },
  { value: "plugins", label: "Plugins" },
] as const;

const pluginContentHeightLimit = 580;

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
  const [section, setSection] = useState<Section>("general");
  const [pluginNavigation, setPluginNavigation] = useState<PluginNavigation>();
  const [error, setError] = useState("");
  const [options, setOptions] = useState<AppOptions>();
  const viewportRef = useRef<HTMLDivElement>(null);
  const panelsRef = useRef<HTMLDivElement>(null);
  const [pluginRows, setPluginRows] = useState<HTMLUListElement | null>(null);
  const appearance = usePreference<Appearance>("appearance_preference", "appearance-changed", setError);
  const sources = usePreference<number>("audio_preferences", "audio-preferences-changed", setError);

  useLayoutEffect(() => {
    const viewport = viewportRef.current;
    const panels = panelsRef.current;
    if (!viewport || !panels) return;
    viewport.scrollTop = 0;

    const list = section === "plugins" ? pluginRows?.parentElement : undefined;
    let requestedHeight = 0;
    const fit = () => {
      // Add back the rows clipped by the plugin list so it can grow with its contents.
      const listOverflow = list ? list.scrollHeight - list.clientHeight : 0;
      const chrome = window.innerHeight - viewport.getBoundingClientRect().height;
      const panelHeight = Math.max(panels.getBoundingClientRect().height, panels.scrollHeight);
      const fittedHeight = Math.ceil(chrome + panelHeight + listOverflow);
      const height = section === "plugins" ? Math.min(fittedHeight, pluginContentHeightLimit) : fittedHeight;
      if (height === requestedHeight) return;
      requestedHeight = height;
      void invoke("resize_preferences", { height }).catch((error) => {
        console.error("Could not fit the preferences window.", error);
      });
    };
    const observer = new ResizeObserver(fit);
    observer.observe(panels);
    if (list && pluginRows) observer.observe(pluginRows);
    fit();
    return () => observer.disconnect();
  }, [section, pluginRows]);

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

  useEffect(() => {
    let mounted = true;
    const openPlugins = async () => {
      try {
        const request = await invoke<PluginNavigation | null>("take_plugin_navigation");
        if (mounted && request) {
          setSection("plugins");
          setError("");
          setPluginNavigation(request);
        }
      } catch { if (mounted) setError("Could not open plugin preferences."); }
    };
    const subscription = listen("open-plugin-preferences", () => { if (mounted) void openPlugins(); });
    subscription.then(() => { if (mounted) void openPlugins(); })
      .catch(() => { if (mounted) void openPlugins(); });
    return () => {
      mounted = false;
      void subscription.then((unlisten) => unlisten()).catch(() => {});
    };
  }, []);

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

  function action(action: "chooseFolder" | "revealFolder" | "loginItems" | "exports") {
    void perform("app_options_action", { action });
  }

  function selectSection(next: Section) {
    setSection(next);
    setError("");
  }

  function moveTab(event: KeyboardEvent<HTMLButtonElement>, index: number) {
    const length = sections.length;
    let next: number;
    switch (event.key) {
      case "ArrowLeft": next = (index + length - 1) % length; break;
      case "ArrowRight": next = (index + 1) % length; break;
      case "Home": next = 0; break;
      case "End": next = length - 1; break;
      default: return;
    }
    event.preventDefault();
    const value = sections[next].value;
    selectSection(value);
    document.getElementById(`preferences-tab-${value}`)?.focus();
  }

  const microphone = Boolean((sources ?? 0) & 2);
  const microphoneMissing = Boolean(options?.microphoneID &&
    !options.microphones.some((device) => device.id === options.microphoneID));

  return (
    <main>
      <div className="segments settings-navigation" role="tablist" aria-label="Preference sections">
        {sections.map(({ value, label }, index) => (
          <button className="segment" key={value} id={`preferences-tab-${value}`} role="tab"
            aria-selected={section === value} aria-controls={`preferences-panel-${value}`} tabIndex={section === value ? 0 : -1}
            onClick={() => selectSection(value)} onKeyDown={(event) => moveTab(event, index)}>{label}</button>
        ))}
      </div>
      <div className="settings-content" ref={viewportRef}>
      <div className="settings-panels" ref={panelsRef}>
      {error && <p className="preferences-error" role="alert">{error}</p>}
      <section className="settings-section" role="tabpanel" id="preferences-panel-recording"
        aria-labelledby="preferences-tab-recording" hidden={section !== "recording"}>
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
      </section>
      <section className="settings-section" role="tabpanel" id="preferences-panel-export"
        aria-labelledby="preferences-tab-export" hidden={section !== "export"}>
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
      </section>
      <section className="settings-section" role="tabpanel" id="preferences-panel-general"
        aria-labelledby="preferences-tab-general" hidden={section !== "general"}>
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
        <Group title="Startup">
          <Toggle title="Start Automatically" description="Open Kap2 when you log in."
            enabled={options?.loginStatus === "enabled" || options?.loginStatus === "requiresApproval"}
            disabled={!options || options.loginStatus === "unavailable"}
            onChange={(enabled) => option("openAtLogin", enabled)} />
          {options?.loginStatus === "requiresApproval" && <div className="option-row">
            <span className="option-label">Approve Kap2 in Login Items.</span>
            <button onClick={() => action("loginItems")}>Open System Settings</button>
          </div>}
          {options?.loginStatus === "unavailable" && <p className="option-note">Login Items is unavailable for this build.</p>}
        </Group>
      </section>
      <PluginPreferences active={section === "plugins"} navigation={pluginNavigation} listRef={setPluginRows} />
      </div>
      </div>
    </main>
  );
}
