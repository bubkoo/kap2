import { createContext, useContext } from "react";
import english from "./locales/en.json";

export type MessageKey = keyof typeof english;
type Messages = Partial<Record<MessageKey, string>>;
type Arguments = Readonly<Record<string, string | number>>;

const dictionaries = import.meta.glob<Messages>("./locales/*.json", { eager: true, import: "default" });

export const AppLanguage = createContext("en");

export function resolveLanguage(preferred = "en") {
  return dictionaries[`./locales/${preferred}.json`] ? preferred : "en";
}

export function translator(language: string) {
  const messages = dictionaries[`./locales/${language}.json`] ?? english;
  return (key: MessageKey, args: Arguments = {}) =>
    (messages[key] ?? english[key]).replace(/\{([A-Za-z][A-Za-z0-9_]*)\}/g,
      (token: string, name: string) => Object.prototype.hasOwnProperty.call(args, name) ? String(args[name]) : token);
}

export const useText = () => translator(useContext(AppLanguage));
