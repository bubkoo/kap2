import { execFileSync } from "node:child_process";
import { readFileSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const root = join(dirname(fileURLToPath(import.meta.url)), "..");
const SEMVER = /^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)$/;
const RELEASE_TAG = /^v(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)$/;
const RELEASABLE_TYPES = new Set(["fix", "perf", "refactor", "revert"]);

const files = {
  config: "src-tauri/tauri.conf.json",
  package: "package.json",
  packageLock: "package-lock.json",
  cargo: "src-tauri/Cargo.toml",
  cargoLock: "src-tauri/Cargo.lock",
  mcp: "src-tauri/control/Kap2MCP.swift",
  pluginHost: "src-tauri/resources/kap-plugin-host.cjs",
  plugins: "src-tauri/native/Plugins/KapPlugins.swift",
};

function fail(message) {
  throw new Error(message);
}

function read(path) {
  return readFileSync(join(root, path), "utf8");
}

function write(path, content) {
  writeFileSync(join(root, path), content);
}

function git(args) {
  return execFileSync("git", args, { cwd: root, encoding: "utf8", stdio: ["ignore", "pipe", "pipe"] });
}

function tagCommit(tag) {
  return git(["rev-parse", `${tag}^{commit}`]).trim();
}

function tagExists(tag) {
  try {
    git(["rev-parse", "-q", "--verify", `refs/tags/${tag}`]);
    return true;
  } catch {
    return false;
  }
}

function releaseState(tag) {
  // Local dry runs cannot query GitHub, so treat an existing tag as published.
  if (process.env.GITHUB_ACTIONS !== "true") return "published";
  try {
    const state = execFileSync(
      "gh",
      ["release", "view", tag, "--repo", process.env.GITHUB_REPOSITORY, "--json", "isDraft", "--jq", 'if .isDraft then "draft" else "published" end'],
      { cwd: root, encoding: "utf8", env: process.env, stdio: ["ignore", "pipe", "pipe"] },
    ).trim();
    return state === "draft" ? "draft" : "published";
  } catch (error) {
    const detail = `${error.stderr ?? ""}${error.stdout ?? ""}${error.message ?? ""}`;
    if (/not found|404/i.test(detail)) return "missing";
    throw new Error(`Could not read the GitHub release for ${tag}: ${detail.trim()}`);
  }
}

function isReleaseOfHead(tag, head) {
  if (tagCommit(tag) === head) return true;
  try {
    return git(["rev-parse", `${tag}^{commit}^`]).trim() === head;
  } catch {
    return false;
  }
}

function isAncestor(ancestor, descendant) {
  try {
    execFileSync("git", ["merge-base", "--is-ancestor", ancestor, descendant], {
      cwd: root,
      stdio: ["ignore", "ignore", "ignore"],
    });
    return true;
  } catch {
    return false;
  }
}

function currentVersion() {
  return JSON.parse(read(files.config)).version;
}

function parseJsonVersion(path) {
  const content = read(path);
  return { content, data: JSON.parse(content) };
}

function updateJsonVersion(path, update) {
  const { content, data } = parseJsonVersion(path);
  update(data);
  const next = `${JSON.stringify(data, null, 2)}${content.endsWith("\n") ? "\n" : ""}`;
  if (next !== content) write(path, next);
  return next !== content;
}

function updateCargoPackageVersion(content, version) {
  let section = "";
  let replaced = 0;
  const lines = content.split("\n").map((line) => {
    const header = line.match(/^\[([^\]]+)\]\s*$/);
    if (header) section = header[1];
    if (section === "package" && /^version\s*=\s*"[^"]+"\s*$/.test(line)) {
      replaced += 1;
      return `version = "${version}"`;
    }
    return line;
  });
  if (replaced !== 1) fail(`Expected one [package] version in ${files.cargo}, found ${replaced}.`);
  return lines.join("\n");
}

function updateCargoLockVersion(content, version) {
  let replaced = 0;
  const blocks = content.split(/(?=\[\[package\]\]\n)/).map((block) => {
    if (!/^\[\[package\]\]\nname = "kap2"\n/.test(block)) return block;
    replaced += 1;
    return block.replace(/^version = "[^"]+"$/m, `version = "${version}"`);
  });
  if (replaced !== 1) fail(`Expected one kap2 package in ${files.cargoLock}, found ${replaced}.`);
  return blocks.join("");
}

function updateMcpVersion(content, version) {
  const pattern = /Server\(name: "Kap2", version: "[^"]+"/;
  if (!pattern.test(content)) fail(`Could not find the Kap2 MCP server version in ${files.mcp}.`);
  return content.replace(pattern, `Server(name: "Kap2", version: "${version}"`);
}

function updatePluginHostVersion(content, version) {
  const pattern = /getVersion: \(\) => process\.argv\[3\] \?\? '[^']+'/;
  if (!pattern.test(content)) fail(`Could not find the plugin host version fallback in ${files.pluginHost}.`);
  return content.replace(pattern, `getVersion: () => process.argv[3] ?? '${version}'`);
}

function updatePluginsVersion(content, version) {
  const pattern = /CFBundleShortVersionString"\) as\? String \?\? "[^"]+"/;
  if (!pattern.test(content)) fail(`Could not find the plugin version fallback in ${files.plugins}.`);
  return content.replace(pattern, `CFBundleShortVersionString") as? String ?? "${version}"`);
}

function setVersion(version) {
  if (!SEMVER.test(version)) fail(`Version ${version} must use X.Y.Z.`);
  const changed = [];
  if (updateJsonVersion(files.config, (data) => { data.version = version; })) changed.push(files.config);
  if (updateJsonVersion(files.package, (data) => { data.version = version; })) changed.push(files.package);
  if (updateJsonVersion(files.packageLock, (data) => {
    data.version = version;
    if (!data.packages?.[""]) fail(`${files.packageLock} is missing the root package entry.`);
    data.packages[""].version = version;
  })) changed.push(files.packageLock);

  const cargo = read(files.cargo);
  const nextCargo = updateCargoPackageVersion(cargo, version);
  if (nextCargo !== cargo) {
    write(files.cargo, nextCargo);
    changed.push(files.cargo);
  }

  const cargoLock = read(files.cargoLock);
  const nextCargoLock = updateCargoLockVersion(cargoLock, version);
  if (nextCargoLock !== cargoLock) {
    write(files.cargoLock, nextCargoLock);
    changed.push(files.cargoLock);
  }

  const mcp = read(files.mcp);
  const nextMcp = updateMcpVersion(mcp, version);
  if (nextMcp !== mcp) {
    write(files.mcp, nextMcp);
    changed.push(files.mcp);
  }

  const pluginHost = read(files.pluginHost);
  const nextPluginHost = updatePluginHostVersion(pluginHost, version);
  if (nextPluginHost !== pluginHost) {
    write(files.pluginHost, nextPluginHost);
    changed.push(files.pluginHost);
  }

  const plugins = read(files.plugins);
  const nextPlugins = updatePluginsVersion(plugins, version);
  if (nextPlugins !== plugins) {
    write(files.plugins, nextPlugins);
    changed.push(files.plugins);
  }
  return changed;
}

function versions() {
  const packageJson = parseJsonVersion(files.package).data;
  const packageLock = parseJsonVersion(files.packageLock).data;
  const cargo = read(files.cargo).match(/^\[package\][\s\S]*?^version\s*=\s*"([^"]+)"/m)?.[1];
  const cargoLock = read(files.cargoLock).match(/^\[\[package\]\]\nname = "kap2"\nversion = "([^"]+)"/m)?.[1];
  const mcp = read(files.mcp).match(/Server\(name: "Kap2", version: "([^"]+)"/)?.[1];
  const pluginHost = read(files.pluginHost).match(/getVersion: \(\) => process\.argv\[3\] \?\? '([^']+)'/)?.[1];
  const plugins = read(files.plugins).match(/CFBundleShortVersionString"\) as\? String \?\? "([^"]+)"/)?.[1];
  return [
    [files.config, currentVersion()],
    [files.package, packageJson.version],
    [`${files.packageLock} version`, packageLock.version],
    [`${files.packageLock} packages[""].version`, packageLock.packages?.[""]?.version],
    [files.cargo, cargo],
    [files.cargoLock, cargoLock],
    [files.mcp, mcp],
    [files.pluginHost, pluginHost],
    [files.plugins, plugins],
  ];
}

function checkVersions(quiet = false) {
  const canonical = currentVersion();
  if (!SEMVER.test(canonical)) fail(`App version ${canonical} in ${files.config} must use X.Y.Z.`);
  const mismatches = versions().filter(([, value]) => value !== canonical);
  if (mismatches.length > 0) {
    const details = mismatches.map(([path, value]) => `  ${path}: ${value ?? "missing"}`).join("\n");
    fail(`Version files must match ${files.config} (${canonical}):\n${details}`);
  }
  if (!quiet) console.log(`Validated version ${canonical} in ${versions().length} locations.`);
}

function parseCommits(range) {
  const raw = git(["log", "--no-merges", "--format=%H%x1f%s%x1f%b%x1e", range]);
  return raw
    .split("\x1e")
    .map((entry) => entry.trim())
    .filter(Boolean)
    .map((entry) => {
      const [hash, subject, body = ""] = entry.split("\x1f");
      const match = subject.match(/^([a-zA-Z][a-zA-Z0-9-]*)(?:\(([^)]*)\))?(!)?:\s*(.+)$/);
      if (!match) return { hash, subject, type: null, scope: null, description: subject, breaking: false };
      return {
        hash,
        subject,
        type: match[1].toLowerCase(),
        scope: match[2] ?? null,
        description: match[4].trim(),
        breaking: Boolean(match[3]) || /^BREAKING[ -]CHANGE:/m.test(body),
      };
    });
}

function latestReleaseTag() {
  const tags = git(["tag", "--merged", "HEAD", "--list", "v*", "--sort=-v:refname"])
    .split("\n")
    .map((tag) => tag.trim())
    .filter((tag) => RELEASE_TAG.test(tag));
  return tags[0] ?? null;
}

function highestStableTag() {
  const tags = git(["tag", "--list", "v*", "--sort=-v:refname"])
    .split("\n")
    .map((tag) => tag.trim())
    .filter((tag) => RELEASE_TAG.test(tag));
  return tags[0] ?? null;
}

function previousReleaseTag(tag) {
  const tags = git(["tag", "--merged", `${tag}^{commit}`, "--list", "v*", "--sort=-v:refname"])
    .split("\n")
    .map((entry) => entry.trim())
    .filter((entry) => RELEASE_TAG.test(entry));
  const index = tags.indexOf(tag);
  return index >= 0 ? tags[index + 1] ?? null : tags[0] ?? null;
}

function compareVersions(left, right) {
  const a = left.split(".").map(Number);
  const b = right.split(".").map(Number);
  for (let index = 0; index < 3; index += 1) {
    if (a[index] !== b[index]) return a[index] - b[index];
  }
  return 0;
}

function releaseKind(commits, version) {
  let breaking = 0;
  let features = 0;
  let patches = 0;
  for (const commit of commits) {
    if (!commit.type) continue;
    if (commit.breaking) breaking += 1;
    else if (commit.type === "feat") features += 1;
    else if (RELEASABLE_TYPES.has(commit.type)) patches += 1;
  }
  if (breaking > 0) return version.startsWith("0.") ? "minor" : "major";
  if (features > 0) return "minor";
  if (patches > 0) return "patch";
  return "none";
}

function bumpVersion(version, kind) {
  const [major, minor, patch] = version.split(".").map(Number);
  if (kind === "major") return `${major + 1}.0.0`;
  if (kind === "minor") return `${major}.${minor + 1}.0`;
  if (kind === "patch") return `${major}.${minor}.${patch + 1}`;
  fail(`Unknown bump kind ${kind}.`);
}

function plan(releaseAs) {
  const event = process.env.GITHUB_EVENT_NAME ?? "";
  const ref = process.env.GITHUB_REF ?? "";
  const inActions = process.env.GITHUB_ACTIONS === "true";
  const eligible = !inActions
    || ((event === "push" || event === "workflow_dispatch") && ref === "refs/heads/main");
  checkVersions(true);
  const current = currentVersion();
  if (!SEMVER.test(current)) fail(`App version ${current} in ${files.config} must use X.Y.Z.`);
  if (inActions && event === "pull_request") {
    return {
      current,
      lastTag: null,
      next: current,
      kind: "pull_request",
      shouldRelease: false,
      tag: `v${current}`,
      commits: [],
      ignored: [],
      resume: false,
      notesFrom: null,
    };
  }
  const head = git(["rev-parse", "HEAD"]).trim();
  const reachableTag = latestReleaseTag();
  const highestTag = highestStableTag();
  const highestVersion = highestTag ? highestTag.slice(1) : null;
  const lastTag = reachableTag;

  // A rerun of an older workflow run checks out a commit before the latest
  // release tag. Never build or publish from that stale commit; resume the
  // latest tag only when it was created from this exact commit.
  if (highestTag && reachableTag !== highestTag) {
    if (isReleaseOfHead(highestTag, head)) {
      const state = releaseState(highestTag);
      return {
        current,
        lastTag: reachableTag,
        next: highestVersion,
        kind: state === "published" ? "superseded" : "resume",
        shouldRelease: eligible && state !== "published",
        tag: highestTag,
        commits: [],
        ignored: [],
        resume: state !== "published",
        notesFrom: previousReleaseTag(highestTag),
      };
    }
    if (isAncestor(head, highestTag)) {
      return {
        current,
        lastTag: reachableTag,
        next: highestVersion,
        kind: "superseded",
        shouldRelease: false,
        tag: highestTag,
        commits: [],
        ignored: [],
        resume: false,
        notesFrom: null,
      };
    }
    fail(`Release tags are inconsistent: ${highestTag} is not related to main's latest release ${reachableTag}.`);
  }

  const commits = parseCommits(lastTag ? `${lastTag}..HEAD` : "HEAD");
  const ignored = commits.filter((commit) => !commit.type);
  const base = { current, lastTag, commits, ignored, resume: false, notesFrom: lastTag };

  if (reachableTag) {
    if (current !== highestVersion) {
      fail(`App version ${current} in ${files.config} does not match the latest release tag ${reachableTag}. Do not edit version files by hand.`);
    }
    const state = releaseState(reachableTag);
    if (state !== "published") {
      if (tagCommit(reachableTag) !== head) {
        fail(`Release ${reachableTag} is still unpublished, and main has newer commits. Rerun the workflow for ${reachableTag} first, then rerun this run.`);
      }
      return { ...base, next: highestVersion, kind: "resume", shouldRelease: eligible, tag: reachableTag, resume: true, notesFrom: previousReleaseTag(reachableTag) };
    }
  }

  if (releaseAs) {
    if (!SEMVER.test(releaseAs)) fail(`release_as ${releaseAs} must use X.Y.Z.`);
    if (compareVersions(releaseAs, current) < 0) {
      fail(`release_as ${releaseAs} must not be lower than the current version ${current}.`);
    }
    if (highestVersion && compareVersions(releaseAs, highestVersion) < 0) {
      fail(`release_as ${releaseAs} must not be lower than the highest release tag v${highestVersion}.`);
    }
    const tag = `v${releaseAs}`;
    if (tagExists(tag)) {
      if (releaseState(tag) === "published") fail(`Release ${tag} is already published.`);
      if (!isReleaseOfHead(tag, head)) fail(`Tag ${tag} already exists on another commit.`);
      return { ...base, next: releaseAs, kind: "resume", shouldRelease: eligible, tag, resume: true, notesFrom: previousReleaseTag(tag) };
    }
    const kind = reachableTag ? "manual" : "initial";
    return { ...base, next: releaseAs, kind, shouldRelease: eligible, tag };
  }

  if (!reachableTag) {
    const kind = releaseKind(commits, current);
    if (kind === "none") {
      return { ...base, next: current, kind, shouldRelease: false, tag: `v${current}` };
    }
    const tag = `v${current}`;
    if (tagExists(tag)) fail(`Tag ${tag} already exists on another commit.`);
    return { ...base, next: current, kind: "initial", shouldRelease: eligible, tag };
  }

  const kind = releaseKind(commits, current);
  if (kind === "none") {
    return { ...base, next: current, kind, shouldRelease: false, tag: `v${current}` };
  }
  const next = bumpVersion(current, kind);
  const tag = `v${next}`;
  if (tagExists(tag)) fail(`Tag ${tag} already exists on another commit.`);
  return { ...base, next, kind, shouldRelease: eligible, tag };
}

function releaseNotes(version, lastTag) {
  const commits = parseCommits(lastTag ? `${lastTag}..HEAD` : "HEAD").filter((commit) => commit.type);
  const breaking = commits.filter((commit) => commit.breaking);
  const sections = [
    ["Breaking Changes", breaking],
    ["Features", commits.filter((commit) => commit.type === "feat" && !commit.breaking)],
    ["Bug Fixes", commits.filter((commit) => commit.type === "fix" && !commit.breaking)],
    ["Performance", commits.filter((commit) => commit.type === "perf" && !commit.breaking)],
    ["Refactoring", commits.filter((commit) => ["refactor", "revert"].includes(commit.type) && !commit.breaking)],
  ];
  const lines = [`# Kap2 v${version}`, ""];
  let hasEntries = false;
  for (const [title, entries] of sections) {
    if (entries.length === 0) continue;
    hasEntries = true;
    lines.push(`### ${title}`, "");
    for (const commit of entries) {
      const scope = commit.scope ? `**${commit.scope}:** ` : "";
      lines.push(`- ${scope}${commit.description} (${commit.hash.slice(0, 7)})`);
    }
    lines.push("");
  }
  if (!hasEntries) lines.push(lastTag ? "Maintenance release." : "Initial versioned release.", "");
  const repository = process.env.GITHUB_REPOSITORY ?? "bubkoo/kap2";
  const server = process.env.GITHUB_SERVER_URL ?? "https://github.com";
  lines.push(
    "## Install",
    "",
    "Download the Apple Silicon DMG below and drag Kap2 into Applications.",
    "This build uses an ad hoc signature and is not notarized. On first launch, allow it in System Settings → Privacy & Security.",
    "Because the signature changes between builds, macOS asks for Screen Recording access again after an update.",
    "",
  );
  if (lastTag) {
    lines.push(`**Full Changelog**: ${server}/${repository}/compare/${lastTag}...v${version}`, "");
  }
  return `${lines.join("\n").trimEnd()}\n`;
}

function writeGithubOutputs(result) {
  const output = process.env.GITHUB_OUTPUT;
  if (!output) return;
  const entries = {
    should_release: String(result.shouldRelease),
    next_version: result.next,
    tag: result.tag,
    last_tag: result.lastTag ?? "",
    notes_from: result.notesFrom ?? "",
    current_version: result.current,
    bump: result.kind,
    resume: String(result.resume),
  };
  const content = Object.entries(entries).map(([key, value]) => `${key}=${value}`).join("\n");
  writeFileSync(output, `${content}\n`, { flag: "a" });
}

const [command, ...args] = process.argv.slice(2);

try {
  if (command === "plan") {
    const releaseAsIndex = args.indexOf("--release-as");
    const releaseAs = releaseAsIndex >= 0 ? args[releaseAsIndex + 1] : process.env.RELEASE_AS;
    const result = plan(releaseAs || undefined);
    if (args.includes("--github-output")) writeGithubOutputs(result);
    console.log(JSON.stringify({
      current: result.current,
      last_tag: result.lastTag,
      next: result.next,
      bump: result.kind,
      should_release: result.shouldRelease,
      resume: result.resume,
      tag: result.tag,
      notes_from: result.notesFrom,
      commits: result.commits.filter((commit) => commit.type).map((commit) => commit.subject),
      ignored_commits: result.ignored.length,
    }, null, 2));
    if (process.env.GITHUB_STEP_SUMMARY) {
      const summary = result.shouldRelease
        ? `Release ${result.tag} (${result.kind})`
        : `No release (${result.kind})`;
      const lines = [`### ${summary}`, ""];
      if (result.lastTag && result.ignored.length > 0) {
        lines.push(
          `${result.ignored.length} commit(s) were skipped because their messages are not Conventional Commits.`,
          "",
          "Use `feat:`, `fix:`, `perf:`, `refactor:`, `revert:`, or a `!` / `BREAKING CHANGE:` marker to trigger a release.",
          "",
        );
      }
      writeFileSync(process.env.GITHUB_STEP_SUMMARY, `${lines.join("\n")}\n`, { flag: "a" });
    }
  } else if (command === "set") {
    if (!args[0]) fail("Pass the version to set, for example: node scripts/version.mjs set 0.2.0");
    const changed = setVersion(args[0]);
    if (args.includes("--print-changed")) {
      process.stdout.write(`${changed.join("\n")}${changed.length > 0 ? "\n" : ""}`);
    } else {
      console.log(changed.length > 0 ? `Updated ${changed.join(", ")}` : `Version ${args[0]} is already set.`);
    }
  } else if (command === "check") {
    checkVersions();
  } else if (command === "notes") {
    if (!args[0]) fail("Pass the version for the release notes, for example: node scripts/version.mjs notes 0.2.0 v0.1.0");
    process.stdout.write(releaseNotes(args[0], args[1] || null));
  } else {
    fail("Usage: node scripts/version.mjs <plan|set|check|notes> ...");
  }
} catch (error) {
  console.error(error.message);
  process.exit(1);
}
