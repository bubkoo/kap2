import { useEffect, useState } from "react";
import { invoke } from "@tauri-apps/api/core";
import { listen } from "@tauri-apps/api/event";
import "./App.css";

type Appearance = "system" | "light" | "dark";

const appearances = [
  { value: "system", label: "System" },
  { value: "light", label: "Light" },
  { value: "dark", label: "Dark" },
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

    subscription
      .then(() => invoke<T>(command))
      .then((initial) => { if (mounted && !receivedChange) setValue(initial); })
      .catch(() => { if (mounted) onError("Could not load preferences."); });

    return () => {
      mounted = false;
      void subscription.then((unlisten) => unlisten()).catch(() => {});
    };
  }, [command, event, onError]);

  return value;
}

export default function App() {
  const [error, setError] = useState("");
  const appearance = usePreference<Appearance>("appearance_preference", "appearance-changed", setError);
  const sources = usePreference<number>("audio_preferences", "audio-preferences-changed", setError);

  useEffect(() => {
    document.documentElement.dataset.appearance = appearance ?? "system";
  }, [appearance]);

  async function perform(command: string, args?: Record<string, unknown>) {
    setError("");
    try {
      await invoke(command, args);
    } catch {
      setError("Could not complete the action. Please try again.");
    }
  }

  return (
    <main>
      <fieldset className="settings-card">
        <legend>Appearance</legend>
        <div className="appearance-options">
          {appearances.map(({ value, label }) => (
            <label key={value}>
              <input type="radio" name="appearance" value={value}
                disabled={appearance === undefined} checked={appearance === value}
                onChange={() => void perform("set_appearance", { appearance: value })} />
              <span>{label}</span>
            </label>
          ))}
        </div>
      </fieldset>
      <fieldset className="settings-card">
        <legend>Recording Audio</legend>
        {[{ source: 1, label: "System Audio" }, { source: 2, label: "Microphone" }].map(({ source, label }) => (
          <label className="audio-option" key={source}>
            {label}
            <input type="checkbox" disabled={sources === undefined} checked={Boolean((sources ?? 0) & source)}
              onChange={(event) => void perform("set_audio_preferences", { source, enabled: event.currentTarget.checked })} />
          </label>
        ))}
      </fieldset>
      <div className="library-actions">
        <button onClick={() => void perform("choose_video")}>Open Video…</button>
        <button onClick={() => void perform("show_history")}>History</button>
        <button onClick={() => void perform("show_recovery")}>Recovery</button>
        <button onClick={() => void perform("show_plugins")}>Plugins…</button>
      </div>
      {error && <p role="alert">{error}</p>}
    </main>
  );
}
