import { mkdir, readFile, readdir, writeFile } from "node:fs/promises";
import { join, relative, resolve, sep } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

const root = new URL("../", import.meta.url);
const sources = new URL("src/locales/", root);
const [mode, destination] = process.argv.slice(2);
if (mode && mode !== "--check" && !["--output", "--verify-app"].includes(mode)) {
  throw new Error(`Unknown localization command ${mode}`);
}
if (["--output", "--verify-app"].includes(mode) && !destination) {
  throw new Error(`A path is required for ${mode}`);
}
const output = mode === "--output" ? pathToFileURL(resolve(destination) + sep)
  : mode === "--verify-app" ? pathToFileURL(resolve(destination, "Contents", "Resources") + sep)
  : new URL("src-tauri/resources/localizations/", root);
const infoKeys = {
  NSCameraUsageDescription: "permissions.purpose.camera",
  NSMicrophoneUsageDescription: "permissions.purpose.microphone",
  NSScreenCaptureUsageDescription: "permissions.purpose.screen",
};

const read = async (file) => JSON.parse(await readFile(file, "utf8"));
const placeholders = (value) => (value.match(/\{[A-Za-z][A-Za-z0-9_]*\}/g) ?? []).sort().join(" ");
const strings = (entries) => entries.map(([key, value]) =>
  `${JSON.stringify(key)} = ${JSON.stringify(value)};\n`).join("");

const english = await read(new URL("en.json", sources));
const files = (await readdir(sources)).filter((file) => file.endsWith(".json")).sort();
const catalogs = new Map();

for (const file of files) {
  const language = file.slice(0, -5);
  if (!/^[a-z]{2,3}(?:-[A-Za-z0-9]+)*$/.test(language)) throw new Error(`Invalid language tag ${language}`);
  const messages = await read(new URL(file, sources));
  for (const [key, fallback] of Object.entries(english)) {
    const value = messages[key];
    if (typeof value !== "string" || !value.trim()) throw new Error(`${language}: missing ${key}`);
    if (placeholders(fallback) !== placeholders(value)) throw new Error(`${language}: placeholders differ for ${key}`);
  }
  for (const key of Object.keys(messages)) {
    if (!Object.hasOwn(english, key)) throw new Error(`${language}: unknown ${key}`);
  }
  catalogs.set(language, messages);
}

for (const key of Object.values(infoKeys)) {
  if (!Object.hasOwn(english, key)) throw new Error(`Missing usage description ${key}`);
}

function requireMessage(key, source) {
  if (!Object.hasOwn(english, key)) throw new Error(`${source}: unknown message ${key}`);
}
const native = fileURLToPath(new URL("src-tauri/native/", root));
const swiftFiles = (await readdir(native, { recursive: true, withFileTypes: true }))
  .filter((entry) => entry.isFile() && entry.name.endsWith(".swift"))
  .map((entry) => join(entry.parentPath, entry.name))
  .sort();
for (const file of swiftFiles) {
  const source = await readFile(file, "utf8");
  for (const match of source.matchAll(/\bL10n\.(?:text|englishText|Message)\("([^"]+)"/g)) {
    requireMessage(match[1], relative(native, file));
  }
}
const host = await readFile(new URL("src-tauri/resources/kap-plugin-host.cjs", root), "utf8");
for (const match of host.matchAll(/\bhostError\('([^']+)'/g)) requireMessage(`plugins.host.${match[1]}`, "Kap plugin host");

if (mode !== "--check") {
  for (const [language, messages] of catalogs) {
    const folder = new URL(`${language}.lproj/`, output);
    const files = [
      ["Localizable.strings", strings(Object.entries(messages))],
      ["InfoPlist.strings", strings(Object.entries(infoKeys).map(([key, message]) => [key, messages[message]]))],
    ];
    if (mode !== "--verify-app") await mkdir(folder, { recursive: true });
    for (const [name, text] of files) {
      const path = new URL(name, folder);
      if (mode === "--verify-app") {
        if (await readFile(path, "utf8") !== text) throw new Error(`Outdated resource ${language}.lproj/${name}`);
      } else {
        const existing = await readFile(path, "utf8").catch(() => null);
        if (existing !== text) await writeFile(path, text);
      }
    }
  }
}

console.log(`Validated ${Object.keys(english).length} messages in ${[...catalogs.keys()].join(", ")}${mode === "--verify-app" ? " in the app bundle" : ""}.`);
