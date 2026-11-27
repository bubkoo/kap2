import { useState } from "react";
import { invoke } from "@tauri-apps/api/core";
import "./App.css";

type Action = "choose_region" | "stop_recording" | "open_recordings";

export default function App() {
  const [error, setError] = useState("");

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
      <button className="primary" onClick={() => void perform("choose_region")}>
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
