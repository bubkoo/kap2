import { useState } from "react";

type Values = Record<string, unknown>;

type Field = {
  name: string;
  title: string;
  type: string;
  required: boolean;
  options?: unknown[];
  description?: string;
};

export type PluginSettings = {
  values: Values;
  groups: { title: string; description?: string; fields: Field[] }[];
};

function inputText(value: unknown): string {
  if (typeof value === "string") return value;
  return value == null ? "" : JSON.stringify(value);
}

function readField(field: Field, text: string): unknown {
  if (["number", "integer", "object", "array"].includes(field.type) && !text.trim()) return undefined;
  if (field.type === "number" || field.type === "integer") {
    const value = Number(text);
    if (field.type === "integer" && !Number.isSafeInteger(value)) {
      throw new Error(`${field.title} needs a whole number.`);
    }
    if (!Number.isFinite(value)) throw new Error(`${field.title} needs a number.`);
    return value;
  }
  if (field.type === "object" || field.type === "array") {
    try { return JSON.parse(text); }
    catch { throw new Error(`${field.title} needs valid JSON.`); }
  }
  return text;
}

function readSettings(json: string): Values {
  try {
    const value: unknown = JSON.parse(json);
    if (value && typeof value === "object" && !Array.isArray(value)) return value as Values;
  } catch { /* Use the same message for an invalid value or invalid syntax. */ }
  throw new Error("Enter a JSON object.");
}

function colorValue(value: unknown): string {
  const hex = typeof value === "string" ? value.replace(/^#/, "") : "";
  if (/^[\da-f]{3}$/i.test(hex)) return `#${[...hex].map((character) => character.repeat(2)).join("")}`;
  return /^[\da-f]{6}$/i.test(hex) ? `#${hex}` : "#000000";
}

export default function PluginConfiguration({ name, settings, onBack, onSave }: {
  name: string;
  settings: PluginSettings;
  onBack: () => void;
  onSave: (json: string) => Promise<void>;
}) {
  const [values, setValues] = useState(settings.values);
  const [drafts, setDrafts] = useState(() => new Map<string, { field: Field; text: string }>());
  const [groupIndex, setGroupIndex] = useState(0);
  const [editingJSON, setEditingJSON] = useState(settings.groups.length === 0);
  const [json, setJSON] = useState(() => JSON.stringify(settings.values, null, 2));
  const [error, setError] = useState("");
  const [saving, setSaving] = useState(false);
  const group = settings.groups[groupIndex];

  function collect(): Values {
    if (editingJSON) return readSettings(json);
    const result = new Map(Object.entries(values));
    for (const { field, text } of drafts.values()) {
      if (text === inputText(values[field.name])) continue;
      const value = readField(field, text);
      if (value === undefined) result.delete(field.name);
      else result.set(field.name, value);
    }
    return Object.fromEntries(result);
  }

  function switchMode() {
    setError("");
    try {
      const current = collect();
      setValues(current);
      setDrafts(new Map());
      if (!editingJSON) setJSON(JSON.stringify(current, null, 2));
      setEditingJSON(!editingJSON);
    } catch (error) { setError(error instanceof Error ? error.message : String(error)); }
  }

  async function save() {
    setError("");
    try {
      const current = collect();
      setSaving(true);
      await onSave(JSON.stringify(current));
    } catch (error) {
      setError(error instanceof Error ? error.message : String(error));
      setSaving(false);
    }
  }

  function updateField(field: Field, value: unknown) {
    setValues((previous) => ({ ...previous, [field.name]: value }));
  }

  function control(field: Field) {
    const value = values[field.name];
    if (field.options?.length) {
      const selected = field.options.findIndex((item) => JSON.stringify(item) === JSON.stringify(value));
      return <select aria-label={field.title} value={selected} onChange={(event) => {
        const option = field.options?.[Number(event.currentTarget.value)];
        if (option !== undefined) updateField(field, option);
      }}>
        <option value={-1} disabled>Select…</option>
        {field.options.map((item, index) => <option key={index} value={index}>{inputText(item) || String(item)}</option>)}
      </select>;
    }
    if (field.type === "boolean") {
      return <input type="checkbox" role="switch" aria-label={field.title} checked={value === true}
        onChange={(event) => updateField(field, event.currentTarget.checked)} />;
    }
    if (field.type === "hexColor") {
      return <input type="color" aria-label={field.title} value={colorValue(value)}
        onChange={(event) => updateField(field, event.currentTarget.value)} />;
    }
    return <input type="text" className="plugin-input" aria-label={field.title}
      placeholder={field.type === "keyboardShortcut" ? "Command+Shift+K" : undefined}
      value={drafts.get(field.name)?.text ?? inputText(value)}
      onChange={(event) => {
        const text = event.currentTarget.value;
        setDrafts((previous) => new Map(previous).set(field.name, { field, text }));
      }} />;
  }

  return <div className="plugin-detail">
    <header className="plugin-detail-header">
      <button type="button" onClick={onBack} disabled={saving}>Back to Plugins</button>
      <h2>Configure {name}</h2>
    </header>
    <fieldset className="settings-card plugin-fields" disabled={saving}>
      {editingJSON ? <label className="plugin-field">
        <span>Configuration JSON</span>
        <textarea aria-label="Configuration JSON" className="plugin-input plugin-json" value={json}
          onChange={(event) => setJSON(event.currentTarget.value)} spellCheck={false} />
      </label> : <>
        {settings.groups.length > 1 && <label className="plugin-field">
          <span>Plugin Service</span>
          <select aria-label="Plugin Service" value={groupIndex} onChange={(event) => setGroupIndex(Number(event.currentTarget.value))}>
            {settings.groups.map(({ title }, index) => <option key={index} value={index}>{title}</option>)}
          </select>
        </label>}
        {group?.description && <p className="option-note">{group.description}</p>}
        {group?.fields.map((field) => <label key={field.name}
          className={`plugin-field${["boolean", "hexColor"].includes(field.type) && !field.options?.length ? " plugin-field-inline" : ""}`}>
          <span className="option-label">
            {field.title}{field.required && <span className="plugin-required">Required</span>}
            {field.description && <small>{field.description}</small>}
          </span>
          {control(field)}
        </label>)}
      </>}
    </fieldset>
    {error && <p role="alert">{error}</p>}
    <footer className="plugin-actions">
      {settings.groups.length > 0 && <button type="button" onClick={switchMode} disabled={saving}>
        {editingJSON ? "Show Fields" : "Edit JSON…"}
      </button>}
      <button type="button" className="plugin-primary" onClick={() => void save()} disabled={saving}>
        {saving ? "Saving…" : "Save"}
      </button>
    </footer>
  </div>;
}
