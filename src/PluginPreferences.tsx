import { useCallback, useEffect, useRef, useState } from "react";
import { invoke } from "@tauri-apps/api/core";
import { listen } from "@tauri-apps/api/event";
import PluginConfiguration, { type PluginSettings } from "./PluginConfiguration";
import { useText } from "./localization";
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

export default function PluginPreferences({ active, navigation, accessibility }: {
  active: boolean;
  navigation?: PluginNavigation;
  accessibility: Pick<React.AriaAttributes, "aria-label" | "aria-labelledby"> & { role?: string };
}) {
  const t = useText();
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
    const result = await run<null>({ action, name }, t(action === "install" ? "plugins.installingNamed" : "plugins.removingNamed", { name }));
    if (result !== null) return;
    setPage(undefined);
    setStatus({ text: t(action === "install" ? "plugins.installedNamed" : "plugins.removedNamed", { name }) });
    void reloadInstalled();
  }

  async function configure(name: string) {
    const settings = await run<PluginSettings>({ action: "configure", name }, t("plugins.configure.loading"));
    if (settings) openPage({ kind: "configure", name, settings });
  }

  async function importFolder() {
    if (await run<boolean>({ action: "importFolder" }, t("plugins.importing"))) {
      setView("installed");
      setStatus({ text: t("plugins.imported") });
      void reloadInstalled();
    }
  }

  async function toggleService(service: RecordService, enabled: boolean) {
    if (await run<null>({ action: "recordService", id: service.id, enabled }, t("plugins.updatingService", { name: service.title })) === null) {
      setStatus({ text: t(enabled ? "plugins.enabledService" : "plugins.disabledService", { name: service.title }) });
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

  return <section className="settings-section plugins-panel" id="preferences-panel-plugins"
    {...accessibility} hidden={!active}>
    {!page && <>
      <div className="plugin-navigation">
        <div className="segments plugin-views" role="group" aria-label={t("plugins.lists")}>
          <button className="segment" aria-pressed={view === "discover"} onClick={() => setView("discover")}>{t("plugins.discover")}</button>
          <button className="segment" aria-pressed={view === "installed"} onClick={() => setView("installed")}>{t("plugins.installed")}</button>
        </div>
        {view === "discover" && <button disabled={loadingCatalog} onClick={() => void refreshCatalog()}>
          {loadingCatalog ? t("common.refreshing") : t("common.refresh")}
        </button>}
      </div>
      {view === "discover" && catalogError && (registry !== undefined
        ? <p className="option-note" role="status">{t("plugins.cached")}</p>
        : <p role="alert">{catalogError}</p>)}
      <div className="plugin-list settings-card">
      <ul aria-label={view === "discover" ? t("plugins.discoverList") : t("plugins.installedList")}>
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
              {local?.services.length ? <button disabled={!allowChanges} aria-label={t("plugins.recordServicesFor", { name: title })}
                onClick={() => openPage({ kind: "services", name: row.name })}>{t("plugins.services")}</button> : null}
              {local?.hasConfig && <button disabled={!allowChanges} aria-label={t("plugins.configureNamed", { name: title })}
                onClick={() => void configure(row.name)}>{t("plugins.configure")}</button>}
              <input type="checkbox" role="switch" checked={Boolean(local)} disabled={!allowChanges}
                aria-label={t(local ? "plugins.removeNamed" : "plugins.installNamed", { name: title })}
                onChange={() => openPage({ kind: local ? "remove" : "install", name: row.name })} />
            </div>
          </li>;
        })}
        {rows.length === 0 && <li className="plugin-empty">
          {view === "installed" && snapshot ? <>
            <strong>{t("plugins.emptyInstalled")}</strong><button onClick={() => setView("discover")}>{t("plugins.browse")}</button>
          </> : <strong>{registry === undefined && catalogError ? t("plugins.error.load") :
            !snapshot || registry === undefined ? t("plugins.loading") : t("plugins.empty")}</strong>}
        </li>}
      </ul>
      </div>
      <div className="plugin-actions plugin-list-actions">
        <button disabled={!allowChanges} onClick={() => void importFolder()}>{t("plugins.import")}</button>
        <button disabled={!allowChanges} onClick={() => { setPackageName(""); openPage({ kind: "npm" }); }}>{t("plugins.installNpmMenu")}</button>
      </div>
    </>}
    {(page?.kind === "install" || page?.kind === "remove") && <div className="plugin-detail">
      <div className="settings-card plugin-prompt">
        <h2>{t(page.kind === "install" ? "plugins.installConfirm" : "plugins.removeConfirm", { name: page.name })}</h2>
        <p>{page.kind === "install" ? t("plugins.trust")
          : t("plugins.removeDetail")}</p>
      </div>
      <div className="plugin-actions">
        <button disabled={Boolean(busy)} onClick={() => setPage(undefined)}>{t("common.cancel")}</button>
        <button className={page.kind === "remove" ? "plugin-destructive" : "plugin-primary"} disabled={!allowChanges}
          onClick={() => void confirmChange(page.kind, page.name)}>{page.kind === "install" ? t("plugins.install") : t("plugins.remove")}</button>
      </div>
    </div>}
    {page?.kind === "npm" && <form className="plugin-detail" onSubmit={(event) => {
      event.preventDefault();
      const name = packageName.trim();
      if (!/^kap-[a-z0-9][a-z0-9._-]*$/.test(name)) {
        setStatus({ text: t("plugins.packageName.invalid"), error: true });
        return;
      }
      openPage({ kind: "install", name });
    }}>
      <div className="settings-card plugin-prompt">
        <h2>{t("plugins.installNpm")}</h2>
        <label className="plugin-field">{t("plugins.packageName")}
          <input className="plugin-input" type="text" value={packageName} placeholder="kap-…"
            onChange={(event) => setPackageName(event.currentTarget.value)} spellCheck={false} />
        </label>
      </div>
      <div className="plugin-actions">
        <button type="button" onClick={() => setPage(undefined)}>{t("common.cancel")}</button>
        <button className="plugin-primary" type="submit">{t("common.continue")}</button>
      </div>
    </form>}
    {page?.kind === "configure" && <PluginConfiguration name={displayName(page.name)} settings={page.settings}
      onBack={() => setPage(undefined)} onSave={async (json) => {
        await requestPlugin({ action: "save", name: page.name, json });
        setPage(undefined);
        setStatus({ text: t("plugins.configSaved") });
      }} />}
    {page?.kind === "services" && <div className="plugin-detail">
      <header className="plugin-detail-header">
        <button disabled={Boolean(busy)} onClick={() => setPage(undefined)}>{t("plugins.back")}</button>
        <h2>{t("plugins.recordServicesNamed", { name: displayName(page.name) })}</h2>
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
