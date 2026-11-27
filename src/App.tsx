import { useEffect, useState } from "react";
import { invoke } from "@tauri-apps/api/core";
import "./App.css";

type Action = "choose_region" | "stop_recording" | "open_recordings";

export default function App() {
  const [error, setError] = useState("");

  const [sources, setSources] = useState(0);
  const [updatingAudio, setUpdatingAudio] = useState(true);

  useEffect(() => {
    invoke<number>("audio_preferences")
      .then(setSources)
      .catch(() => setError("无法读取录音设置。"))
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
      setError("无法保存录音设置，请重试。");
    } finally {
      setUpdatingAudio(false);
    }
  }

  async function perform(action: Action) {
    setError("");
    try {
      await invoke(action);
    } catch {
      setError("操作暂时不可用，请从菜单栏重试。");
    }
  }

  return (
    <main>
      <header>
        <span className="record-mark" aria-hidden="true" />
        <h1>Kap2</h1>
      </header>
      <div className="audio-options" aria-label="录制音频">
        <label>
          <input type="checkbox" checked={Boolean(sources & 1)} disabled={updatingAudio}
            onChange={(event) => void updateAudio(1, event.currentTarget.checked)} />
          系统声音
        </label>
        <label>
          <input type="checkbox" checked={Boolean(sources & 2)} disabled={updatingAudio}
            onChange={(event) => void updateAudio(2, event.currentTarget.checked)} />
          麦克风
        </label>
      </div>
      <button className="primary" disabled={updatingAudio} onClick={() => void perform("choose_region")}>
        框选并录制
      </button>
      <div className="actions">
        <button onClick={() => void perform("stop_recording")}>停止录制</button>
        <button onClick={() => void perform("open_recordings")}>录制文件</button>
      </div>
      {error && <p role="alert">{error}</p>}
    </main>
  );
}
