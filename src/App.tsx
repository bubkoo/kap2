import { useCallback, useEffect, useId, useLayoutEffect, useRef, useState, type KeyboardEvent, type ReactNode } from "react";
import { invoke, isTauri } from "@tauri-apps/api/core";
import { listen } from "@tauri-apps/api/event";
import ShortcutInput, { type RecordingShortcut } from "./ShortcutInput";
import PluginPreferences, { type PluginNavigation } from "./PluginPreferences";
import { AppLanguage, resolveLanguage, translator, type MessageKey } from "./localization";
import "./App.css";

type Appearance = "system" | "light" | "dark";
type Section = "general" | "recording" | "export" | "plugins";

type AppOptions = {
  language: string;
  languagePreference: string;
  languageRequiresRestart: boolean;
  showCursor: boolean;
  highlightClicks: boolean;
  captureFPS: number;
  recordingCountdown: boolean;
  microphoneID: string;
  microphones: { id: string; title: string }[];
  loopExports: boolean;
  lossyGIF: boolean;
  shortcutsEnabled: boolean;
  shortcut: RecordingShortcut;
  pauseShortcut?: RecordingShortcut;
  shortcutReference: { title: string; commands: { title: string; keys: string }[] }[];
  shortcutIssue?: string;
  exportFolder: string;
  loginStatus: "enabled" | "requiresApproval" | "off" | "unavailable";
  issue?: string;
};

const appearances = [
  { value: "system", label: "appearance.system" },
  { value: "light", label: "appearance.light" },
  { value: "dark", label: "appearance.dark" },
] as const;

const sections = [
  { value: "general", label: "preferences.general" },
  { value: "recording", label: "preferences.recording" },
  { value: "export", label: "preferences.export" },
  { value: "plugins", label: "preferences.plugins" },
] as const;

function usePreference<T>(command: string, event: string, onError: () => void, onChange?: () => void) {
  const [value, setValue] = useState<T>();

  useEffect(() => {
    let mounted = true;
    let receivedChange = false;
    const subscription = listen<T>(event, ({ payload }) => {
      receivedChange = true;
      if (mounted) {
        setValue(payload);
        onChange?.();
      }
    });
    subscription.then(() => invoke<T>(command))
      .then((initial) => {
        if (mounted && !receivedChange) setValue(initial);
      })
      .catch(() => {
        if (mounted) onError();
      });
    return () => {
      mounted = false;
      void subscription.then((unlisten) => unlisten()).catch(() => {});
    };
  }, [command, event, onError, onChange]);

  return value;
}

function Group({ title, children }: { title: string; children: ReactNode }) {
  const titleID = useId();
  return <section className="settings-group" aria-labelledby={titleID}>
    <h2 id={titleID}>{title}</h2>
    <div className="settings-card">{children}</div>
  </section>;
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
  const [webSection, setWebSection] = useState<Section>("general");
  const [pluginNavigation, setPluginNavigation] = useState<PluginNavigation>();
  const [error, setError] = useState<{ key: MessageKey } | { message: string }>();
  const [options, setOptions] = useState<AppOptions>();
  const [optionsFailed, setOptionsFailed] = useState(false);
  const language = resolveLanguage(options?.language);
  const t = translator(language);
  const ready = options !== undefined || optionsFailed;
  const viewportRef = useRef<HTMLDivElement>(null);
  const recordingPanelRef = useRef<HTMLElement>(null);
  const reportPreferenceError = useCallback(() => setError({ key: "preferences.error.load" }), []);
  const clearPreferenceError = useCallback(() => setError(undefined), []);
  const appearance = usePreference<Appearance>("appearance_preference", "appearance-changed", reportPreferenceError);
  const sources = usePreference<number>("audio_preferences", "audio-preferences-changed", reportPreferenceError);
  const nativeSection = usePreference<Section | null>("preferences_sidebar_section", "preferences-section-changed",
    reportPreferenceError, clearPreferenceError);
  const hasNativeSidebar = nativeSection != null;
  const section = nativeSection ?? webSection;

  useLayoutEffect(() => {
    viewportRef.current?.scrollTo(0, 0);
  }, [section]);

  useLayoutEffect(() => {
    const viewport = viewportRef.current;
    const recording = recordingPanelRef.current;
    const panels = recording?.parentElement;
    if (!viewport || !recording || !panels || !isTauri()) return;

    let requestedHeight = 0;
    const fit = () => {
      const { paddingTop, paddingBottom } = getComputedStyle(panels);
      const titlebarHeight = window.innerHeight - viewport.getBoundingClientRect().height;
      const height = Math.ceil(titlebarHeight + recording.getBoundingClientRect().height
        + Number.parseFloat(paddingTop) + Number.parseFloat(paddingBottom));
      if (height === requestedHeight) return;
      requestedHeight = height;
      void invoke("resize_preferences", { height }).catch((error) => {
        console.error("Could not fit the preferences window.", error);
      });
    };
    const observer = new ResizeObserver(fit);
    observer.observe(recording, { box: "border-box" });
    observer.observe(viewport);
    fit();
    return () => observer.disconnect();
  }, [ready]);

  useEffect(() => {
    let mounted = true;
    const subscription = listen<AppOptions>("app-options-changed", ({ payload }) => {
      if (mounted) {
        setOptions(payload);
        if (payload.issue) setError({ message: payload.issue });
      }
    });
    subscription.then(() => invoke("request_app_options"))
      .catch(() => {
        if (!mounted) return;
        setOptionsFailed(true);
        setError({ key: "preferences.error.loadOptions" });
      });
    return () => {
      mounted = false;
      void subscription.then((unlisten) => unlisten()).catch(() => {});
    };
  }, []);

  useEffect(() => {
    document.documentElement.dataset.appearance = appearance ?? "system";
  }, [appearance]);

  useLayoutEffect(() => {
    document.documentElement.lang = language;
  }, [language]);

  useEffect(() => {
    let mounted = true;
    const openPlugins = async () => {
      try {
        const request = await invoke<PluginNavigation | null>("take_plugin_navigation");
        if (mounted && request) {
          setWebSection("plugins");
          setError(undefined);
          setPluginNavigation(request);
        }
      } catch { if (mounted) setError({ key: "preferences.error.openPlugins" }); }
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
    setError(undefined);
    try { await invoke(command, args); }
    catch { setError({ key: "preferences.error.action" }); }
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
    setWebSection(next);
    clearPreferenceError();
  }

  function moveTab(event: KeyboardEvent<HTMLButtonElement>, index: number) {
    const length = sections.length;
    let next: number;
    switch (event.key) {
      case "ArrowUp":
      case "ArrowLeft": next = (index + length - 1) % length; break;
      case "ArrowDown":
      case "ArrowRight": next = (index + 1) % length; break;
      case "Home": next = 0; break;
      case "End": next = length - 1; break;
      default: return;
    }
    event.preventDefault();
    const value = sections[next].value;
    selectSection(value);
    document.getElementById(`preferences-tab-${value}`)?.focus({ preventScroll: true });
  }

  const microphone = Boolean((sources ?? 0) & 2);
  const microphoneMissing = Boolean(options?.microphoneID &&
    !options.microphones.some((device) => device.id === options.microphoneID));

  if (isTauri() && !ready) return null;

  function panelAccessibility(value: Section, label: MessageKey) {
    return hasNativeSidebar ? { "aria-label": t(label) }
      : { role: "tabpanel", "aria-labelledby": `preferences-tab-${value}` };
  }

  return (
    <AppLanguage.Provider value={language}>
    <main className={hasNativeSidebar ? "native-sidebar" : undefined}>
      <header className="settings-titlebar" data-tauri-drag-region="deep">
        <h1>{t("preferences.title")}</h1>
      </header>
      {!hasNativeSidebar && <div className="settings-navigation" role="tablist" aria-orientation="vertical" aria-label={t("preferences.sections")}>
        {sections.map(({ value, label }, index) => (
          <button className="settings-tab" type="button" key={value} id={`preferences-tab-${value}`} role="tab"
            aria-selected={section === value} aria-controls={`preferences-panel-${value}`} tabIndex={section === value ? 0 : -1}
            onClick={() => selectSection(value)} onKeyDown={(event) => moveTab(event, index)}>
            <span className="settings-tab-icon" data-icon={value} aria-hidden="true" />
            {t(label)}
          </button>
        ))}
      </div>}
      <div className="settings-content" ref={viewportRef}>
      <div className="settings-panels">
      {error && <p className="preferences-error" role="alert">{"key" in error ? t(error.key) : error.message}</p>}
      <section className="settings-section recording-panel" id="preferences-panel-recording"
        {...panelAccessibility("recording", "preferences.recording")} ref={recordingPanelRef} hidden={section !== "recording"}
        inert={section !== "recording"}>
        <Group title={t("preferences.capture")}>
          <Toggle title={t("recording.countdown")} description={t("preferences.countdown.hint")}
            enabled={options?.recordingCountdown ?? true} disabled={!options}
            onChange={(enabled) => option("recordingCountdown", enabled)} />
          <Toggle title={t("preferences.cursor")} enabled={options?.showCursor ?? true} disabled={!options}
            onChange={(enabled) => option("showCursor", enabled)} />
          <Toggle title={t("preferences.clicks")} enabled={options?.highlightClicks ?? false} disabled={!options?.showCursor}
            onChange={(enabled) => option("highlightClicks", enabled)} />
          <div className="option-row">
            <span className="option-label">{t("preferences.frameRate")}</span>
            <div className="segments frame-rate-options" role="group" aria-label={t("preferences.frameRate")}>
              {[30, 60].map((fps) => <button className="segment" key={fps} disabled={!options}
                aria-pressed={(options?.captureFPS ?? 30) === fps}
                onClick={() => option("captureFPS", fps)}>{fps} FPS</button>)}
            </div>
          </div>
        </Group>
        <Group title={t("preferences.recordingAudio")}>
          <Toggle title={t("audio.system")} enabled={Boolean((sources ?? 0) & 1)} disabled={sources === undefined}
            onChange={(enabled) => void perform("set_audio_preferences", { source: 1, enabled })} />
          <Toggle title={t("audio.microphone")} enabled={microphone} disabled={sources === undefined}
            onChange={(enabled) => void perform("set_audio_preferences", { source: 2, enabled })} />
          <label className="option-row">
            <span className="option-label">{t("preferences.inputDevice")}
              {microphoneMissing && <small>{t("preferences.deviceUnavailable")}</small>}
            </span>
            <select aria-label={t("preferences.microphoneInput")} value={microphoneMissing ? "" : options?.microphoneID ?? ""}
              disabled={!options || !microphone}
              onChange={(event) => option("microphoneID", event.currentTarget.value)}>
              <option value="">{t("audio.systemDefault")}</option>
              {options?.microphones.map(({ id, title }) => <option key={id} value={id}>{title}</option>)}
            </select>
          </label>
        </Group>
        <div className="library-actions">
          <button onClick={() => void perform("choose_video")}>{t("menu.openVideo")}</button>
          <button onClick={() => void perform("show_history")}>{t("history.recording.title")}</button>
          <button onClick={() => void perform("show_recovery")}>{t("recovery.shortTitle")}</button>
        </div>
      </section>
      <section className="settings-section" id="preferences-panel-export"
        {...panelAccessibility("export", "preferences.export")} hidden={section !== "export"}>
        <Group title={t("preferences.exportDefaults")}>
          <Toggle title={t("preferences.loopExports")} description={t("preferences.loopExports.hint")}
            enabled={options?.loopExports ?? true} disabled={!options}
            onChange={(enabled) => option("loopExports", enabled)} />
          <Toggle title={t("preferences.lossyGIF")} description={t("preferences.lossyGIF.hint")}
            enabled={options?.lossyGIF ?? false} disabled={!options}
            onChange={(enabled) => option("lossyGIF", enabled)} />
          <div className="option-row">
            <div className="option-label folder-label">{t("preferences.saveTo")}
              {options && <button type="button" className="folder-link" title={options.exportFolder}
                onClick={() => action("revealFolder")}>{options.exportFolder}</button>}
            </div>
            <button type="button" disabled={!options} onClick={() => action("chooseFolder")}>{t("common.choose")}</button>
          </div>
        </Group>
        <button className="history-button" onClick={() => action("exports")}>{t("history.export.title")}</button>
      </section>
      <section className="settings-section" id="preferences-panel-general"
        {...panelAccessibility("general", "preferences.general")} hidden={section !== "general"}>
        <div className="settings-card">
          <div className="option-row">
            <span className="option-label">{t("preferences.appearance")}</span>
            <div className="segments appearance-options" role="radiogroup" aria-label={t("preferences.appearance")}>
              {appearances.map(({ value, label }) => (
                <label key={value}>
                  <input type="radio" name="appearance" value={value}
                    disabled={appearance === undefined} checked={appearance === value}
                    onChange={() => void perform("set_appearance", { appearance: value })} />
                  <span>{t(label)}</span>
                </label>
              ))}
            </div>
          </div>
          <label className="option-row">
            <span className="option-label">
              {t("preferences.language")}
              {options?.languageRequiresRestart && <small id="app-language-restart" role="status">
                {t("preferences.language.restart")}
              </small>}
            </span>
            <select aria-label={t("preferences.language")} disabled={!options}
              aria-describedby={options?.languageRequiresRestart ? "app-language-restart" : undefined}
              value={options?.languagePreference ?? "system"}
              onChange={(event) => option("languagePreference", event.currentTarget.value)}>
              <option value="system">{t("preferences.language.system")}</option>
              <option value="en" lang="en">English</option>
              <option value="zh-Hans" lang="zh-Hans">简体中文</option>
            </select>
          </label>
        </div>
        <Group title={t("preferences.shortcuts")}>
          <Toggle title={t("preferences.globalShortcut")} enabled={options?.shortcutsEnabled ?? true} disabled={!options}
            onChange={(enabled) => option("shortcutsEnabled", enabled)} />
          {options?.shortcutsEnabled && <div className="option-row shortcut-row">
            <span className="option-label">{t("preferences.toggleRecording")}
              <small className="shortcut-hint" id="recording-shortcut-hint">{t("preferences.shortcut.hint")}</small>
            </span>
            <ShortcutInput shortcut={options.shortcut} describedBy="recording-shortcut-hint"
              onChange={(value) => option("shortcut", value)} />
          </div>}
          {options?.shortcutsEnabled && <div className="option-row shortcut-row">
            <span className="option-label">{t("preferences.pauseRecording")}
              <small className="shortcut-hint" id="pause-shortcut-hint">{t("preferences.shortcut.hint")}</small>
            </span>
            <div className="shortcut-config">
              <ShortcutInput shortcut={options.pauseShortcut} label={t("preferences.pauseRecording")}
                describedBy="pause-shortcut-hint" onChange={(value) => option("pauseShortcut", value)} />
              {options.pauseShortcut && <button type="button" aria-label={t("preferences.shortcut.clearPause")}
                onClick={() => option("pauseShortcut", false)}>{t("preferences.shortcut.clear")}</button>}
            </div>
          </div>}
          {options?.shortcutIssue && <p className="option-note">{options.shortcutIssue}</p>}
          {options?.shortcutReference?.length ? <details className="shortcut-reference">
            <summary>{t("preferences.shortcut.reference")}</summary>
            {options.shortcutReference.map((group) => <div className="shortcut-reference-group" key={group.title}>
              <h3>{group.title}</h3>
              <dl>{group.commands.map(({ title, keys }) => <div key={title}>
                <dt>{title}</dt><dd><kbd>{keys}</kbd></dd>
              </div>)}</dl>
            </div>)}
          </details> : null}
        </Group>
        <div className="settings-card">
          <Toggle title={t("preferences.openAtLogin")} description={t("preferences.openAtLogin.hint")}
            enabled={options?.loginStatus === "enabled" || options?.loginStatus === "requiresApproval"}
            disabled={!options || options.loginStatus === "unavailable"}
            onChange={(enabled) => option("openAtLogin", enabled)} />
          {options?.loginStatus === "requiresApproval" && <div className="option-row">
            <span className="option-label">{t("preferences.loginApproval")}</span>
            <button onClick={() => action("loginItems")}>{t("permissions.openSettings")}</button>
          </div>}
          {options?.loginStatus === "unavailable" && <p className="option-note">{t("preferences.loginUnavailable")}</p>}
        </div>
      </section>
      <PluginPreferences active={section === "plugins"} navigation={pluginNavigation}
        accessibility={panelAccessibility("plugins", "preferences.plugins")} />
      </div>
      </div>
    </main>
    </AppLanguage.Provider>
  );
}
