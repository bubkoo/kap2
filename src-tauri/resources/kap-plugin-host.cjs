'use strict';

const fs = require('node:fs');
const path = require('node:path');
const Module = require('node:module');
const readline = require('node:readline');
const {spawn, spawnSync} = require('node:child_process');
const {pathToFileURL} = require('node:url');
const {randomUUID} = require('node:crypto');

const send = process.stdout.write.bind(process.stdout);
// The protocol owns stdout. Package diagnostics go to stderr.
process.stdout.write = process.stderr.write.bind(process.stderr);
const emit = message => send(JSON.stringify(message) + '\n');
const running = new Map();
const links = new Map();
const recordings = new Map();
const formats = new Set(['mp4', 'hevc', 'av1', 'webm', 'gif', 'apng']);
const appDirectory = process.argv[2];
const hostMessages = JSON.parse(process.env.KAP2_PLUGIN_MESSAGES ?? '{}');

function hostError(key, args = {}) {
  const template = hostMessages[key] ?? key;
  return new Error(template.replace(/\{([A-Za-z][A-Za-z0-9_]*)\}/g,
    (token, name) => Object.hasOwn(args, name) ? String(args[name]) : token));
}

const shell = {
  async openExternal(url) { await run('/usr/bin/open', ['--', String(url)]); },
  async openPath(file) {
    try { await run('/usr/bin/open', ['--', file]); return ''; }
    catch (error) { return error.message; }
  },
  showItemInFolder(file) { void run('/usr/bin/open', ['-R', file]).catch(console.error); }
};
const clipboard = {
  writeText(text) { spawnSync('/usr/bin/pbcopy', [], {input: String(text)}); },
  readText() { return spawnSync('/usr/bin/pbpaste', [], {encoding: 'utf8'}).stdout ?? ''; }
};
const electron = {
  shell, clipboard,
  app: {
    name: 'Kap2',
    getName: () => 'Kap2',
    getVersion: () => process.argv[3] ?? '0.1.0',
    getPath(key) {
      const os = require('node:os');
      return {userData: appDirectory, home: os.homedir(), temp: os.tmpdir(),
        downloads: path.join(os.homedir(), 'Downloads'), desktop: path.join(os.homedir(), 'Desktop'),
        documents: path.join(os.homedir(), 'Documents'), videos: path.join(os.homedir(), 'Movies')}[key];
    }
  }
};
const load = Module._load;
Module._load = function (name, ...args) {
  return name === 'electron' ? electron : load.call(this, name, ...args);
};

function run(command, args, signal, onLine) {
  return new Promise((resolve, reject) => {
    const child = spawn(command, args, {signal, stdio: ['ignore', 'pipe', 'pipe']});
    let errors = '';
    child.stdout.on('data', chunk => onLine?.(chunk.toString()));
    child.stderr.on('data', chunk => { errors = (errors + chunk.toString()).slice(-4096); });
    child.on('error', reject);
    child.on('close', status => {
      if (status === 0) resolve();
      else reject(errors.trim() ? new Error(errors.trim()) : hostError('commandFailed', {command}));
    });
  });
}

async function loadPackage(root) {
  const metadata = JSON.parse(fs.readFileSync(path.join(root, 'package.json'), 'utf8'));
  if (!/^kap-[a-z0-9][a-z0-9._-]*$/.test(metadata.name ?? '')) {
    throw hostError('packageName');
  }
  let entry;
  try { entry = require.resolve(root); }
  catch (error) {
    const rootExport = metadata.exports?.['.'] ?? metadata.exports;
    const target = typeof rootExport === 'string' ? rootExport : rootExport?.import ?? rootExport?.default;
    if (typeof target !== 'string' || !target.startsWith('./')) throw error;
    entry = path.resolve(root, target);
  }
  let content = await import(pathToFileURL(entry).href);
  if (content.default && typeof content.default === 'object') content = {...content, ...content.default};
  const services = [];
  const schema = {};
  const groups = [];
  for (const kind of ['edit', 'share', 'record']) {
    const candidates = content[kind + 'Services'] ?? [];
    if (!Array.isArray(candidates)) throw hostError('expectedServices', {kind});
    for (const service of candidates) {
      if (!service || typeof service.title !== 'string' || !service.title.trim()) continue;
      if (kind !== 'record' && typeof service.action !== 'function') continue;
      const index = candidates.indexOf(service);
      const supported = Array.isArray(service.formats) ? service.formats.filter(value => formats.has(value)) : [];
      services.push({kind, index, title: service.title, formats: supported});
      Object.assign(schema, service.config);
      const fields = Object.entries(service.config ?? {}).filter(([, field]) => field && typeof field === 'object')
        .map(([name, field]) => ({
          name, title: field.title, description: field.description, required: field.required === true,
          type: field.customType ?? (Array.isArray(field.type) ? field.type.find(type => type !== 'null') : field.type),
          options: field.enum
        }));
      if (fields.length) groups.push({title: service.title, description: service.configDescription, fields});
    }
  }
  if (!services.length) throw hostError('noServices');
  return {metadata, content, schema, services, groups};
}

function readConfig(file, schema) {
  const defaults = Object.fromEntries(Object.entries(schema)
    .filter(([, rule]) => Object.hasOwn(rule, 'default')).map(([key, rule]) => [key, rule.default]));
  if (!fs.existsSync(file)) return defaults;
  return {...defaults, ...JSON.parse(fs.readFileSync(file, 'utf8'))};
}

function configStore(file, schema) {
  const split = key => String(key).split('.');
  const save = value => {
    const temporary = file + '.' + randomUUID();
    try {
      fs.writeFileSync(temporary, JSON.stringify(value, null, 2) + '\n', {mode: 0o600, flag: 'wx'});
      fs.renameSync(temporary, file);
    } finally { fs.rmSync(temporary, {force: true}); }
  };
  function modify(key, operation) {
    const parts = split(key);
    if (parts.some(part => ['__proto__', 'constructor', 'prototype'].includes(part))) throw hostError('configKey');
    const value = readConfig(file, schema);
    const leaf = parts.pop();
    let branch = value;
    for (const part of parts) {
      if (typeof branch[part] !== 'object' || branch[part] === null) branch[part] = {};
      branch = branch[part];
    }
    operation(branch, leaf);
    save(value);
  }
  return {
    path: file,
    get store() { return readConfig(file, schema); },
    set store(value) { save(value); },
    get size() { return Object.keys(this.store).length; },
    get(key, fallback) {
      return split(key).reduce((value, part) => value && Object.hasOwn(value, part) ? value[part] : undefined, this.store) ?? fallback;
    },
    has(key) { return this.get(key) !== undefined; },
    set(key, value) {
      if (key && typeof key === 'object') save({...this.store, ...key});
      else modify(key, (branch, leaf) => { branch[leaf] = value; });
    },
    delete(key) { modify(key, (branch, leaf) => { delete branch[leaf]; }); },
    clear() { save({}); },
    reset(...keys) { for (const key of keys) this.delete(key); },
    openInEditor() { if (!fs.existsSync(file)) save(this.store); return shell.openPath(file); },
    *[Symbol.iterator]() { yield* Object.entries(this.store); }
  };
}

function validateConfig(value, schema, requireFields = true) {
  if (!value || Array.isArray(value) || typeof value !== 'object') throw hostError('jsonObject');
  for (const [key, rule] of Object.entries(schema)) {
    const label = rule.title ?? key;
    const setting = value[key];
    if (setting === undefined || (rule.required && setting === '')) {
      if (requireFields && rule.required) throw hostError('required', {label});
      continue;
    }
    const type = setting === null ? 'null' : Array.isArray(setting) ? 'array' : typeof setting;
    if (rule.type && ![rule.type].flat().some(expected => expected === type || (expected === 'integer' && Number.isInteger(setting)))) {
      throw hostError('typeMismatch', {label, type: rule.type});
    }
    if ((rule.enum && !rule.enum.some(item => JSON.stringify(item) === JSON.stringify(setting))) ||
        (typeof setting === 'string' && (setting.length < rule.minLength || setting.length > rule.maxLength ||
          (rule.pattern && !new RegExp(rule.pattern).test(setting)))) ||
        (type === 'number' && (setting < rule.minimum || setting > rule.maximum))) {
      throw hostError('allowedValues', {label});
    }
  }
}

function request(job, input, options = {}) {
  if (typeof input === 'object' && !(input instanceof URL)) {
    options = {...input, ...options};
    input = options.url;
  }
  const url = new URL(input, options.prefixUrl);
  for (const [name, value] of new URLSearchParams(options.searchParams ?? options.query)) {
    url.searchParams.set(name, value);
  }
  const controller = new AbortController();
  const signals = [job.signal, controller.signal];
  const timeout = typeof options.timeout === 'number' ? options.timeout : options.timeout?.request;
  if (timeout > 0) signals.push(AbortSignal.timeout(timeout));
  const headers = new Headers(options.headers);
  let body = options.body;
  if (options.json !== undefined && options.json !== true) {
    body = JSON.stringify(options.json);
    if (!headers.has('content-type')) headers.set('content-type', 'application/json');
  } else if (options.form !== undefined) {
    body = new URLSearchParams(options.form);
  } else if (typeof body?.getHeaders === 'function') {
    for (const [key, value] of Object.entries(body.getHeaders())) if (!headers.has(key)) headers.set(key, value);
    // Legacy form-data is a Node stream, but does not implement AsyncIterator.
    if (!body[Symbol.asyncIterator]) {
      const {PassThrough} = require('node:stream');
      body = body.pipe(new PassThrough());
    }
  }
  const response = fetch(url, {method: options.method ?? (body ? 'POST' : 'GET'), headers, body,
    redirect: options.followRedirect === false ? 'manual' : 'follow', signal: AbortSignal.any(signals), duplex: 'half'})
    .then(async response => {
      const buffer = Buffer.from(await response.arrayBuffer());
      const text = buffer.toString();
      const result = {url: response.url, statusCode: response.status, headers: Object.fromEntries(response.headers), rawBody: buffer};
      result.body = options.responseType === 'buffer' || options.encoding === null ? buffer
        : options.responseType === 'json' || options.json === true ? JSON.parse(text) : text;
      if (!response.ok && options.throwHttpErrors !== false) {
        throw Object.assign(new Error('HTTP ' + response.status), {response: result});
      }
      return result;
    });
  const promise = response.then(result => options.resolveBodyOnly ? result.body : result);
  promise.json = () => promise.then(value => {
    const body = options.resolveBodyOnly ? value : value.body;
    return typeof body === 'string' || Buffer.isBuffer(body) ? JSON.parse(body.toString()) : body;
  });
  promise.text = () => promise.then(value => String(options.resolveBodyOnly ? value : value.body));
  promise.buffer = () => promise.then(value => options.resolveBodyOnly ? Buffer.from(value) : value.rawBody);
  promise.cancel = () => controller.abort();
  return promise;
}

function fileQuery(job, type) {
  const token = randomUUID();
  return new Promise((resolve, reject) => {
    job.files.set(token, {resolve, reject});
    emit({id: job.id, fileQuery: token, fileType: type});
  });
}

function serviceContext(message, job, config, metadata) {
  const onProgress = (text, fraction) => {
    const progress = {text: String(text)};
    if (Number.isFinite(fraction)) progress.fraction = Math.max(0, Math.min(1, fraction));
    emit({id: job.id, progress});
  };
  const network = (input, options) => request(job, input, options);
  for (const method of ['get', 'post', 'put', 'patch', 'delete', 'head']) {
    network[method] = (input, options) => request(job, input, {...options, method: method.toUpperCase()});
  }
  return {
    config, request: network, copyToClipboard: clipboard.writeText,
    notify: text => onProgress(text),
    openConfigFile: () => config.openInEditor(),
    waitForDeepLink: () => new Promise((resolve, reject) => {
      if (links.has(metadata.name)) return reject(hostError('pendingCallback'));
      links.set(metadata.name, {resolve, job});
      job.signal.addEventListener('abort', () => reject(job.signal.reason), {once: true});
    }),
    setProgress: onProgress,
    get isCanceled() { return job.signal.aborted; },
    cancel: () => job.abort(),
    format: message.format, prettyFormat: message.prettyFormat, defaultFileName: message.defaultFileName,
    filePath: (options = {}) => {
      const type = options.fileType ?? message.format;
      if (!formats.has(type)) throw hostError('unsupportedFormat', {type});
      return type === message.format ? Promise.resolve(message.file) : fileQuery(job, type);
    },
    inputPath: message.inputPath, outputPath: message.outputPath, exportOptions: message.exportOptions,
    convert: (args, text = 'Converting') => {
      if (!Array.isArray(args) || args.some(value => typeof value !== 'string')) throw hostError('ffmpegArguments');
      if (!message.ffmpeg) throw hostError('requiresFFmpeg');
      // This published version passes the video reverse filter to FFmpeg's audio graph.
      if (metadata.name === 'kap-reverse' && metadata.version === '1.0.2') {
        args = args.map((value, index) => value === 'reverse' && args[index - 1] === '-af' ? 'areverse' : value);
      }
      const controller = new AbortController();
      let pending = '';
      const convert = run(message.ffmpeg, ['-nostdin', '-hide_banner', '-loglevel', 'error', '-progress', 'pipe:1', ...args],
        AbortSignal.any([job.signal, controller.signal]), chunk => {
          const lines = (pending + chunk).split('\n');
          pending = lines.pop();
          for (const line of lines) if (line.startsWith('out_time_us=')) {
            onProgress(text, Number(line.slice(12)) / 1_000_000 / message.exportOptions.duration);
          }
        });
      convert.cancel = () => controller.abort();
      onProgress(text, 0);
      return convert;
    }
  };
}

async function dispatch(message, job) {
  if (message.op === 'forgetRecording') {
    for (const key of recordings.keys()) if (key.startsWith(message.session + ':')) recordings.delete(key);
    return {};
  }
  const plugin = await loadPackage(message.root);
  const config = configStore(message.config, plugin.schema);
  switch (message.op) {
    case 'install':
      await plugin.content.didInstall?.(config);
      return {name: plugin.metadata.name, version: plugin.metadata.version ?? '',
        services: plugin.services, hasConfig: Object.keys(plugin.schema).length > 0};
    case 'uninstall':
      await plugin.content.willUninstall?.(config);
      return {};
    case 'getConfig': return {value: config.store, groups: plugin.groups};
    case 'setConfig': {
      validateConfig(message.value, plugin.schema, false);
      const previous = config.store;
      config.store = message.value;
      try { await plugin.content.didConfigChange?.(config.store, previous, config); }
      catch (error) { config.store = previous; throw error; }
      return {};
    }
  }
  const service = plugin.content[message.kind + 'Services']?.[message.index];
  if (!service || service.title !== message.title) throw hostError('serviceChanged');
  const context = serviceContext(message, job, config, plugin.metadata);
  if (message.op === 'record') {
    if (message.hook === 'willEnable') {
      validateConfig(config.store, service.config ?? {});
      return {enabled: await service.willEnable?.() !== false};
    }
    const key = message.session + ':' + plugin.metadata.name + ':' + message.index;
    if (message.hook === 'cleanUp') {
      try { await service.cleanUp?.(message.persistedState ?? {}); }
      finally { recordings.delete(key); }
      return {};
    }
    const state = recordings.get(key) ?? {persistedState: message.persistedState ?? {}};
    recordings.set(key, state);
    let name;
    context.state = state;
    context.apertureOptions = message.apertureOptions;
    context.setRecordingName = value => { if (typeof value === 'string') name = value; };
    if (message.hook === 'willStartRecording') validateConfig(config.store, service.config ?? {});
    await service[message.hook]?.(context);
    return {name, apertureOptions: context.apertureOptions, persistedState: state.persistedState};
  }
  validateConfig(config.store, service.config ?? {});
  const result = service.action(context);
  if (typeof result?.cancel === 'function') {
    job.signal.addEventListener('abort', () => result.cancel(), {once: true});
  }
  await result;
  job.signal.throwIfAborted();
  return {};
}

const input = readline.createInterface({input: process.stdin});
input.on('close', () => {
  for (const job of running.values()) job.abort();
  process.exit(0);
});
input.on('line', line => {
  let message;
  try { message = JSON.parse(line); }
  catch { return; }
  const current = running.get(message.id);
  if (message.op === 'cancel') { current?.abort(); return; }
  if (message.op === 'link') {
    const link = links.get(message.name);
    if (link) { links.delete(message.name); link.resolve(message.value); }
    return;
  }
  if (message.op === 'fileReply') {
    const file = current?.files.get(message.token);
    current?.files.delete(message.token);
    if (message.error) file?.reject(new Error(message.error));
    else file?.resolve(message.path);
    return;
  }
  const controller = new AbortController();
  const job = {id: message.id, signal: controller.signal, files: new Map(), abort: () => controller.abort()};
  running.set(job.id, job);
  const aborted = new Promise((_, reject) => {
    job.signal.addEventListener('abort', () => reject(job.signal.reason), {once: true});
  });
  Promise.race([dispatch(message, job), aborted])
    .then(result => emit({id: job.id, ok: true, result}))
    .catch(error => emit({id: job.id, ok: false, error: error?.message ?? String(error)}))
    .finally(() => {
      running.delete(job.id);
      for (const [name, link] of links) if (link.job === job) links.delete(name);
      for (const file of job.files.values()) file.reject(hostError('actionEnded'));
    });
});
