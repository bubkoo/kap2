import { useCallback, useEffect, useRef, useState, type Ref } from "react";
import { invoke } from "@tauri-apps/api/core";
import { listen } from "@tauri-apps/api/event";
import PluginConfiguration, { type PluginSettings } from "./PluginConfiguration";
import "./PluginPreferences.css";

type Plugin = { name: string; version: string; url?: string; description?: string };
type RecordService = { id: string; title: string; enabled: boolean };
type InstalledPlugin = Plugin & { hasConfig: boolean; services: RecordService[] };
type Snapshot = { installed: InstalledPlugin[]; issue?: string };
type Request =
  | { action: "snapshot" | "cachedCatalog" | "discover" | "importFolder" }
  | { action: "configure" | "install" | "remove"; name: string }
  | { action: "save"; name: string; json: string }
  | { action: "recordService"; id: string; enabled: boolean }
  | { action: "openLink"; url: string };

type Page =
  | { kind: "install" | "remove"; name: string }
  | { kind: "services"; name: string }
  | { kind: "configure"; name: string; settings: PluginSettings }
  | { kind: "npm" };

export type PluginNavigation = { message: string | null };

function requestPlugin<T>(request: Request) {
  return invoke<T>("plugin_preference", { request });
}

const displayName = (name: string) => name.replace(/^kap-/, "");

export default function PluginPreferences({ active, navigation, listRef }: {
  active: boolean;
  navigation?: PluginNavigation;
  listRef: Ref<HTMLUListElement>;
}) {
  const [view, setView] = useState<"discover" | "installed">("discover");
  const [snapshot, setSnapshot] = useState<Snapshot>();
  const [registry, setRegistry] = useState<Plugin[]>();
  const [catalogError, setCatalogError] = useState("");
  const [loadingCatalog, setLoadingCatalog] = useState(false);
  const [status, setStatus] = useState<{ text: string; error?: boolean }>();
  const [busy, setBusy] = useState("");
  const [page, setPage] = useState<Page>();
  const [packageName, setPackageName] = useState("");
  const catalogRequestInFlight = useRef(false);
  const snapshotRequest = useRef(0);

  const reloadInstalled = useCallback(async () => {
    const id = ++snapshotRequest.current;
    try {
      const next = await requestPlugin<Snapshot>({ action: "snapshot" });
      if (id === snapshotRequest.current) setSnapshot(next);
    } catch (error) {
      if (id === snapshotRequest.current) setStatus({ text: String(error), error: true });
    }
  }, []);

  useEffect(() => {
    if (!active) return;
    let mounted = true;
    const subscription = listen("plugins-changed", () => { if (mounted) void reloadInstalled(); });
    subscription.then(() => { if (mounted) void reloadInstalled(); })
      .catch(() => { if (mounted) void reloadInstalled(); });
    return () => {
      mounted = false;
      void subscription.then((unlisten) => unlisten()).catch(() => {});
    };
  }, [active, reloadInstalled]);

  const refreshCatalog = useCallback(async () => {
    if (catalogRequestInFlight.current) return;
    catalogRequestInFlight.current = true;
    setLoadingCatalog(true);
    setCatalogError("");
    const cached = await requestPlugin<Plugin[] | null>({ action: "cachedCatalog" }).catch(() => null);
    if (cached !== null) setRegistry(cached);
    try { setRegistry(await requestPlugin<Plugin[]>({ action: "discover" })); }
    catch (error) { setCatalogError(String(error)); }
    finally {
      catalogRequestInFlight.current = false;
      setLoadingCatalog(false);
    }
  }, []);

  const browsingCatalog = active && view === "discover" && !page;
  useEffect(() => {
    if (browsingCatalog) void refreshCatalog();
  }, [browsingCatalog, navigation, refreshCatalog]);

  useEffect(() => {
    if (!browsingCatalog) return;
    let mounted = true;
    const subscription = listen("preferences-shown", () => { if (mounted) void refreshCatalog(); });
    return () => {
      mounted = false;
      void subscription.then((unlisten) => unlisten()).catch(() => {});
    };
  }, [browsingCatalog, refreshCatalog]);

  useEffect(() => {
    if (navigation?.message) setStatus({ text: navigation.message, error: true });
  }, [navigation]);

  async function run<T>(request: Request, message: string): Promise<T | undefined> {
    setStatus(undefined);
    setBusy(message);
    try { return await requestPlugin<T>(request); }
    catch (error) { setStatus({ text: String(error), error: true }); }
    finally { setBusy(""); }
  }

  function openPage(next: Page) {
    setStatus(undefined);
    setPage(next);
  }

  async function confirmChange(action: "install" | "remove", name: string) {
    const result = await run<null>({ action, name }, `${action === "install" ? "Installing" : "Removing"} ${name}…`);
    if (result !== null) return;
    setPage(undefined);
    setStatus({ text: `${action === "install" ? "Installed" : "Removed"} ${name}` });
    void reloadInstalled();
  }

  async function configure(name: string) {
    const settings = await run<PluginSettings>({ action: "configure", name }, "Loading configuration…");
    if (settings) openPage({ kind: "configure", name, settings });
  }

  async function importFolder() {
    if (await run<boolean>({ action: "importFolder" }, "Importing plugin…")) {
      setView("installed");
      setStatus({ text: "Plugin installed." });
      void reloadInstalled();
    }
  }

  async function toggleService(service: RecordService, enabled: boolean) {
    if (await run<null>({ action: "recordService", id: service.id, enabled }, `Updating ${service.title}…`) === null) {
      setStatus({ text: `${enabled ? "Enabled" : "Disabled"} · ${service.title}` });
      void reloadInstalled();
    }
  }

  const installed = snapshot?.installed ?? [];
  const installedByName = new Map(installed.map((plugin) => [plugin.name, plugin]));
  const available = registry ?? [];
  const registryByName = new Map(available.map((plugin) => [plugin.name, plugin]));
  const rows = (view === "installed" ? installed : [...installed, ...available.filter((plugin) => !installedByName.has(plugin.name))])
    .slice().sort((a, b) => a.name.localeCompare(b.name, "en", { numeric: true }));
  const allowChanges = Boolean(snapshot && !snapshot.issue && !busy);
  const error = snapshot?.issue ?? (status?.error ? status.text : "");
  const showStatus = busy || (status?.error ? "" : status?.text);

  return <section className="settings-section plugins-panel" id="preferences-panel-plugins" role="tabpanel"
    aria-labelledby="preferences-tab-plugins" hidden={!active}>
    {!page && <>
      <div className="plugin-navigation">
        <div className="segments plugin-views" role="group" aria-label="Plugin lists">
          <button className="segment" aria-pressed={view === "discover"} onClick={() => setView("discover")}>Discover</button>
          <button className="segment" aria-pressed={view === "installed"} onClick={() => setView("installed")}>Installed</button>
        </div>
        {view === "discover" && <button disabled={loadingCatalog} onClick={() => void refreshCatalog()}>
          {loadingCatalog ? "Refreshing…" : "Refresh"}
        </button>}
      </div>
      {view === "discover" && catalogError && (registry !== undefined
        ? <p className="option-note" role="status">Could not refresh. Showing the saved plugin list.</p>
        : <p role="alert">{catalogError}</p>)}
      <div className="plugin-list settings-card">
      <ul ref={listRef} aria-label={view === "discover" ? "Discover plugins" : "Installed plugins"}>
        {rows.map((row) => {
          const local = installedByName.get(row.name);
          const remote = registryByName.get(row.name);
          const url = row.url ?? remote?.url;
          const title = displayName(row.name);
          const description = row.description || remote?.description;
          return <li className="plugin-row" key={row.name}>
            <div className="plugin-summary">
              <div className="plugin-title">
                {url ? <a href={url} title={row.name} onClick={(event) => {
                  event.preventDefault();
                  void requestPlugin({ action: "openLink", url }).catch((error) => setStatus({ text: String(error), error: true }));
                }}>{title}</a> : <strong title={row.name}>{title}</strong>}
                {row.version && <span className="plugin-version">{row.version}</span>}
              </div>
              {description && <p title={description}>{description}</p>}
            </div>
            <div className="plugin-row-actions">
              {local?.services.length ? <button disabled={!allowChanges} aria-label={`Recording Services for ${title}`}
                onClick={() => openPage({ kind: "services", name: row.name })}>Services</button> : null}
              {local?.hasConfig && <button disabled={!allowChanges} aria-label={`Configure ${title}`}
                onClick={() => void configure(row.name)}>Configure</button>}
              <input type="checkbox" role="switch" checked={Boolean(local)} disabled={!allowChanges}
                aria-label={`${local ? "Remove" : "Install"} ${title}`}
                onChange={() => openPage({ kind: local ? "remove" : "install", name: row.name })} />
            </div>
          </li>;
        })}
        {rows.length === 0 && <li className="plugin-empty">
          {view === "installed" && snapshot ? <>
            <strong>No Plugins Installed</strong><button onClick={() => setView("discover")}>Browse Plugins</button>
          </> : <strong>{registry === undefined && catalogError ? "Could Not Load Plugins" :
            !snapshot || registry === undefined ? "Loading Plugins…" : "No Plugins Found"}</strong>}
        </li>}
      </ul>
      </div>
      <div className="plugin-actions plugin-list-actions">
        <button disabled={!allowChanges} onClick={() => void importFolder()}>Import Folder…</button>
        <button disabled={!allowChanges} onClick={() => { setPackageName(""); openPage({ kind: "npm" }); }}>Install from npm…</button>
      </div>
    </>}
    {(page?.kind === "install" || page?.kind === "remove") && <div className="plugin-detail">
      <div className="settings-card plugin-prompt">
        <h2>{page.kind === "install" ? "Install" : "Remove"} {page.name}?</h2>
        <p>{page.kind === "install" ? "Plugins run code on this Mac. Install packages you trust."
          : "This removes the installed copy and its configuration."}</p>
      </div>
      <div className="plugin-actions">
        <button disabled={Boolean(busy)} onClick={() => setPage(undefined)}>Cancel</button>
        <button className={page.kind === "remove" ? "plugin-destructive" : "plugin-primary"} disabled={!allowChanges}
          onClick={() => void confirmChange(page.kind, page.name)}>{page.kind === "install" ? "Install" : "Remove"}</button>
      </div>
    </div>}
    {page?.kind === "npm" && <form className="plugin-detail" onSubmit={(event) => {
      event.preventDefault();
      const name = packageName.trim();
      if (!/^kap-[a-z0-9][a-z0-9._-]*$/.test(name)) {
        setStatus({ text: "Enter an npm package name starting with kap-.", error: true });
        return;
      }
      openPage({ kind: "install", name });
    }}>
      <div className="settings-card plugin-prompt">
        <h2>Install from npm</h2>
        <label className="plugin-field">Package Name
          <input className="plugin-input" type="text" value={packageName} placeholder="kap-…"
            onChange={(event) => setPackageName(event.currentTarget.value)} spellCheck={false} />
        </label>
      </div>
      <div className="plugin-actions">
        <button type="button" onClick={() => setPage(undefined)}>Cancel</button>
        <button className="plugin-primary" type="submit">Continue</button>
      </div>
    </form>}
    {page?.kind === "configure" && <PluginConfiguration name={displayName(page.name)} settings={page.settings}
      onBack={() => setPage(undefined)} onSave={async (json) => {
        await requestPlugin({ action: "save", name: page.name, json });
        setPage(undefined);
        setStatus({ text: "Plugin configuration saved." });
      }} />}
    {page?.kind === "services" && <div className="plugin-detail">
      <header className="plugin-detail-header">
        <button disabled={Boolean(busy)} onClick={() => setPage(undefined)}>Back to Plugins</button>
        <h2>Recording Services · {displayName(page.name)}</h2>
      </header>
      <div className="settings-card">
        {installedByName.get(page.name)?.services.map((service) => <label className="option-row" key={service.id}>
          <span>{service.title}</span>
          <input type="checkbox" role="switch" aria-label={service.title} checked={service.enabled} disabled={!allowChanges}
            onChange={(event) => void toggleService(service, event.currentTarget.checked)} />
        </label>)}
      </div>
    </div>}
    {error && <p role="alert">{error}</p>}
    {showStatus && <p className="option-note" role="status">{showStatus}</p>}
  </section>;
}
