import { useState, type ClipboardEvent, type KeyboardEvent } from "react";
import { useText, type MessageKey } from "./localization";

export type RecordingShortcut = {
  code: string;
  control: boolean;
  option: boolean;
  shift: boolean;
  command: boolean;
};

const modifierSymbols = { control: "⌃", option: "⌥", shift: "⇧", command: "⌘" };
const modifierAliases = {
  ctrl: "control", control: "control",
  alt: "option", option: "option",
  shift: "shift",
  command: "command", cmd: "command", commandorcontrol: "command",
  cmdorctrl: "command", super: "command", meta: "command",
} as const;

const namedKeys: Record<string, string> = {
  Space: "Space", Tab: "Tab", Enter: "Return", Escape: "Esc", Backspace: "Delete",
  Delete: "Forward Delete", ArrowLeft: "←", ArrowRight: "→", ArrowUp: "↑", ArrowDown: "↓",
  Home: "Home", End: "End", PageUp: "Page Up", PageDown: "Page Down",
  Minus: "-", Equal: "=", BracketLeft: "[", BracketRight: "]", Semicolon: ";",
  Quote: "'", Comma: ",", Period: ".", Slash: "/", Backslash: "\\", Backquote: String.fromCharCode(96),
};

const keyMessages: Partial<Record<string, MessageKey>> = {
  Space: "shortcut.space", Enter: "shortcut.enter", Backspace: "shortcut.backspace",
  Delete: "shortcut.deleteForward", PageUp: "shortcut.pageUp", PageDown: "shortcut.pageDown",
};

function shortcutLabel(shortcut: RecordingShortcut, t: ReturnType<typeof useText>): string {
  const modifiers = (Object.keys(modifierSymbols) as Array<keyof typeof modifierSymbols>)
    .filter((key) => shortcut[key])
    .map((key) => modifierSymbols[key]);
  const message = keyMessages[shortcut.code];
  const key = message ? t(message) : namedKeys[shortcut.code] ?? shortcut.code.replace(/^(Key|Digit)/, "");
  return [...modifiers, key].join("");
}

function validCode(code: string): boolean {
  return /^(Key[A-Z]|Digit[0-9]|F([1-9]|1[0-9]|20))$/.test(code) || Object.prototype.hasOwnProperty.call(namedKeys, code);
}

export function parseAccelerator(text: string): RecordingShortcut | undefined {
  const parts = text.trim().split("+").map((part) => part.trim());
  const key = parts.pop();
  if (!key) return;
  const result = { code: "", control: false, option: false, shift: false, command: false };
  for (const part of parts) {
    const modifier = modifierAliases[part.toLowerCase() as keyof typeof modifierAliases];
    if (!modifier) return;
    result[modifier] = true;
  }
  const upper = key.toUpperCase();
  const normalized = key.toLowerCase().replace(/\s/g, "");
  const aliases: Record<string, string> = {
    return: "Enter", esc: "Escape", left: "ArrowLeft", right: "ArrowRight",
    up: "ArrowUp", down: "ArrowDown", del: "Delete",
  };
  result.code = /^[A-Z]$/.test(upper) ? "Key" + upper
    : /^[0-9]$/.test(upper) ? "Digit" + upper
    : /^F[0-9]+$/.test(upper) ? upper
    : aliases[normalized]
      ?? Object.keys(namedKeys).find((code) => code.toLowerCase() === normalized || namedKeys[code] === key)
      ?? "";
  return validCode(result.code) ? result : undefined;
}

export default function ShortcutInput({ shortcut, label, describedBy, onChange }: {
  shortcut?: RecordingShortcut;
  label?: string;
  describedBy: string;
  onChange: (shortcut: RecordingShortcut) => void;
}) {
  const t = useText();
  const [capturing, setCapturing] = useState(false);

  function capture(event: KeyboardEvent<HTMLInputElement>) {
    if (event.code === "Tab" && !event.metaKey && !event.altKey && !event.ctrlKey) return;
    if (event.metaKey && event.code === "KeyV" && !event.altKey && !event.shiftKey && !event.ctrlKey) return;
    event.preventDefault();
    if (event.code === "Escape" && !event.metaKey && !event.altKey && !event.ctrlKey && !event.shiftKey) {
      event.currentTarget.blur();
      return;
    }
    if (!validCode(event.code)) return;
    onChange({ code: event.code, control: event.ctrlKey, option: event.altKey, shift: event.shiftKey, command: event.metaKey });
    event.currentTarget.blur();
  }

  function paste(event: ClipboardEvent<HTMLInputElement>) {
    event.preventDefault();
    const value = parseAccelerator(event.clipboardData.getData("text"));
    if (value) {
      onChange(value);
      event.currentTarget.blur();
    }
  }

  return <input className="shortcut-input" type="text" readOnly value={capturing ? "" : shortcut ? shortcutLabel(shortcut, t) : ""}
    aria-label={label ?? t("preferences.shortcut.label")} aria-describedby={describedBy}
    placeholder={t(capturing ? "preferences.shortcut.pressKeys" : "preferences.shortcut.unassigned")} onFocus={() => setCapturing(true)}
    onBlur={() => setCapturing(false)} onKeyDown={capture} onPaste={paste} />;
}
