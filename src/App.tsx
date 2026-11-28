import { useEffect, useState } from "react";
import { invoke } from "@tauri-apps/api/core";
import "./App.css";

type Action = "choose_region" | "stop_recording" | "open_recordings" | "show_history";

export default function App() {
  const [error, setError] = useState("");

  const [sources, setSources] = useState(0);
  const [updatingAudio, setUpdatingAudio] = useState(true);

  useEffect(() => {
    invoke<number>("audio_preferences")
      .then(setSources)
      .catch(() => setError("Could not load audio settings."))
      .finally(() => setUpdatingAudio(false));
  }, []);

  async function updateAudio(source: number, enabled: boolean) {
    const next = enabled ? sources | source : sources & ~source;
    setUpdatingAudio(true);
    setError("");
    try {
      setSources(await invoke<number>("set_audio_preferences", {
        system: Boolean(next & 1),
        microphone: Boolean(next & 2),
      }));
    } catch {
      setError("Could not save audio settings. Please try again.");
    } finally {
      setUpdatingAudio(false);
    }
  }

  async function perform(action: Action) {
    setError("");
    try {
      await invoke(action);
    } catch {
      setError("Action unavailable. Please try again from the menu bar.");
    }
  }

  return (
    <main>
      <header>
        <span className="record-mark" aria-hidden="true" />
        <h1>Kap2</h1>
      </header>
      <div className="audio-options" aria-label="Recording Audio">
        <label>
          <input type="checkbox" checked={Boolean(sources & 1)} disabled={updatingAudio}
            onChange={(event) => void updateAudio(1, event.currentTarget.checked)} />
          System Audio
        </label>
        <label>
          <input type="checkbox" checked={Boolean(sources & 2)} disabled={updatingAudio}
            onChange={(event) => void updateAudio(2, event.currentTarget.checked)} />
          Microphone
        </label>
      </div>
      <button className="primary" disabled={updatingAudio} onClick={() => void perform("choose_region")}>
        Select Area & Record
      </button>
      <div className="actions">
        <button onClick={() => void perform("stop_recording")}>Stop Recording</button>
        <button onClick={() => void perform("show_history")}>Recording History</button>
      </div>
      <p className="drop-hint">Drop an MP4 to edit</p>
      {error && <p role="alert">{error}</p>}
    </main>
  );
}
