import { useEffect, useState } from "react";
import { invoke } from "@tauri-apps/api/core";
import { listen } from "@tauri-apps/api/event";
import "./App.css";

type Action = "choose_region" | "toggle_pause" | "stop_recording" | "show_history" | "show_recovery";

const states = {
  idle: { label: "Ready", action: "choose_region", button: "Select Area & Record" },
  recovery: { label: "Recovery Available", action: "choose_region", button: "Select Area & Record" },
  selecting: { label: "Selecting Area" },
  starting: { label: "Starting…" },
  recording: { label: "Recording", action: "toggle_pause", button: "Pause Recording" },
  pausing: { label: "Pausing…" },
  paused: { label: "Paused", action: "toggle_pause", button: "Resume Recording" },
  resuming: { label: "Resuming…" },
  stopping: { label: "Stopping…" },
  saving: { label: "Saving…" },
  "start-delayed": { label: "Start Delayed", action: "show_recovery", button: "View Recovery…" },
  "pause-delayed": { label: "Pause Delayed", action: "show_recovery", button: "View Recovery…" },
  "stop-delayed": { label: "Stop Delayed", action: "show_recovery", button: "View Recovery…" },
  "save-delayed": { label: "Save Delayed", action: "show_recovery", button: "View Recovery…" },
} satisfies Record<string, { label: string; action?: Action; button?: string }>;

type RecordingStatus = keyof typeof states;

export default function App() {
  const [error, setError] = useState("");
  const [status, setStatus] = useState<RecordingStatus>("idle");

  const [sources, setSources] = useState(0);
  const [updatingAudio, setUpdatingAudio] = useState(true);

  useEffect(() => {
    invoke<number>("audio_preferences")
      .then(setSources)
      .catch(() => setError("Could not load audio settings."))
      .finally(() => setUpdatingAudio(false));
  }, []);

  useEffect(() => {
    let mounted = true;
    let receivedUpdate = false;
    const subscription = listen<RecordingStatus>("recording-status", ({ payload }) => {
      receivedUpdate = true;
      if (mounted) setStatus(payload);
    });
    subscription
      .then(() => invoke<RecordingStatus>("recording_status"))
      .then((value) => { if (mounted && !receivedUpdate) setStatus(value); })
      .catch(() => { if (mounted) setError("Could not load recording status."); });
    return () => {
      mounted = false;
      void subscription.then((unlisten) => unlisten()).catch(() => {});
    };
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

  const current: { label: string; action?: Action; button?: string } = states[status];
  const ready = status === "idle" || status === "recovery";
  const showRecovery = status === "stopping" || status === "saving" ||
    status === "stop-delayed" || status === "save-delayed";

  return (
    <main>
      <header>
        <span className="record-mark" aria-hidden="true" />
        <h1>Kap2</h1>
        <span className="record-status" role="status">{current.label}</span>
      </header>
      <div className="audio-options" aria-label="Recording Audio">
        <label>
          <input type="checkbox" checked={Boolean(sources & 1)} disabled={updatingAudio || !ready}
            onChange={(event) => void updateAudio(1, event.currentTarget.checked)} />
          System Audio
        </label>
        <label>
          <input type="checkbox" checked={Boolean(sources & 2)} disabled={updatingAudio || !ready}
            onChange={(event) => void updateAudio(2, event.currentTarget.checked)} />
          Microphone
        </label>
      </div>
      <button className="primary" disabled={!current.action || (ready && updatingAudio)}
        onClick={() => { if (current.action) void perform(current.action); }}>
        {current.button ?? current.label}
      </button>
      <div className="actions">
        <button disabled={ready} onClick={() => void perform(showRecovery ? "show_recovery" : "stop_recording")}>
          {status === "selecting" ? "Cancel Selection" : showRecovery ? "View Recovery" : "Stop Recording"}
        </button>
        <button onClick={() => void perform("show_history")}>Recording History</button>
      </div>
      <button className="recovery" onClick={() => void perform("show_recovery")}>
        Recording Recovery
      </button>
      <p className="drop-hint">Drop an MP4 to edit</p>
      {error && <p role="alert">{error}</p>}
    </main>
  );
}
