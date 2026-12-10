import { execFile } from 'node:child_process';
import { promisify } from 'node:util';
import fs from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';

process.env.PATH = `/opt/homebrew/bin:/usr/local/bin:${process.env.PATH}`;

const exec = promisify(execFile);
const HOME = os.homedir();
const P = (...p) => path.join(HOME, ...p);

export const PROJECTS_DIR = process.env.PROJECTS_DIR || P('Projects');
export const STALE_DAYS = Number(process.env.STALE_DAYS || 60);

const sh = async (cmd, args) => (await exec(cmd, args, { maxBuffer: 64 * 1024 * 1024 })).stdout;
const has = async (cmd) => sh('/usr/bin/which', [cmd]).then(() => true, () => false);
const exists = (p) => fs.access(p).then(() => true, () => false);

export async function duKB(...paths) {
  let total = 0;
  for (const p of paths) {
    if (!(await exists(p))) continue;
    // du exits non-zero on unreadable files but still prints the total
    const out = await sh('du', ['-sk', p]).catch((e) => e.stdout || '');
    total += parseInt(out, 10) || 0;
  }
  return total;
}

export async function diskInfo() {
  const s = await fs.statfs('/System/Volumes/Data');
  const toKB = (blocks) => Math.round((blocks * s.bsize) / 1024);
  const total = toKB(s.blocks);
  const free = toKB(s.bavail);
  return { total, free, used: total - free };
}

async function rmContents(dir, log) {
  let entries;
  try { entries = await fs.readdir(dir); } catch { return; }
  for (const name of entries) {
    try { await fs.rm(path.join(dir, name), { recursive: true, force: true }); }
    catch (e) { log?.(`skipped ${name}: ${e.code}`); }
  }
}

async function pool(items, limit, fn) {
  const out = new Array(items.length);
  let i = 0;
  await Promise.all(Array.from({ length: Math.min(limit, items.length) }, async () => {
    while (i < items.length) { const n = i++; out[n] = await fn(items[n]); }
  }));
  return out;
}

// ---- stale project dependencies -------------------------------------------

const SRC_EXT = /\.(tsx?|jsx?|mjs|swift)$/;

async function hasRecentSource(dir, depth, cutoff) {
  let ents;
  try { ents = await fs.readdir(dir, { withFileTypes: true }); } catch { return false; }
  for (const e of ents) {
    const full = path.join(dir, e.name);
    if (e.isFile() && SRC_EXT.test(e.name)) {
      if ((await fs.stat(full).catch(() => null))?.mtimeMs > cutoff) return true;
    } else if (e.isDirectory() && depth > 0 && !e.name.startsWith('.') &&
               e.name !== 'node_modules' && e.name !== 'Pods') {
      if (await hasRecentSource(full, depth - 1, cutoff)) return true;
    }
  }
  return false;
}

async function projectIsStale(proj, cutoff) {
  const ents = await fs.readdir(proj, { withFileTypes: true }).catch(() => []);
  for (const e of ents) {
    if (e.isFile() && (e.name === 'package.json' || e.name === 'Podfile' || /lock/i.test(e.name))) {
      if ((await fs.stat(path.join(proj, e.name)).catch(() => null))?.mtimeMs > cutoff) return false;
    }
  }
  return !(await hasRecentSource(proj, 2, cutoff));
}

export async function findStale() {
  const cutoff = Date.now() - STALE_DAYS * 864e5;
  const found = [];
  async function walk(dir, depth) {
    if (depth > 5) return;
    const ents = await fs.readdir(dir, { withFileTypes: true }).catch(() => []);
    for (const e of ents) {
      if (!e.isDirectory()) continue;
      const full = path.join(dir, e.name);
      if (e.name === 'node_modules' || e.name === 'Pods') {
        if (await projectIsStale(dir, cutoff)) found.push(full);
      } else if (!e.name.startsWith('.')) {
        await walk(full, depth + 1);
      }
    }
  }
  await walk(PROJECTS_DIR, 1);
  return found;
}

// ---- git worktrees --------------------------------------------------------

const git = (dir, args) => sh('git', ['-C', dir, ...args]);

async function findRepos() {
  const repos = [];
  async function walk(dir, depth) {
    if (depth > 5) return;
    const ents = await fs.readdir(dir, { withFileTypes: true }).catch(() => []);
    if (ents.some((e) => e.name === '.git' && e.isDirectory())) repos.push(dir);
    for (const e of ents) {
      if (e.isDirectory() && !e.name.startsWith('.') && e.name !== 'node_modules' && e.name !== 'Pods') {
        await walk(path.join(dir, e.name), depth + 1);
      }
    }
  }
  await walk(PROJECTS_DIR, 1);
  return repos;
}

function parseWorktrees(out) {
  return out.trim().split('\n\n').map((block) => {
    const wt = {};
    for (const l of block.split('\n')) {
      const [key, ...rest] = l.split(' ');
      wt[key] = rest.join(' ') || true;
    }
    return wt;
  });
}

// A worktree is removable when it has no uncommitted work and its commit is on a branch
async function isRemovable(repo, wt) {
  if (wt.locked || wt.prunable || !(await exists(wt.worktree))) return false;
  const status = await git(wt.worktree, ['status', '--porcelain', '--ignored']).catch(() => '?? error');
  const lines = status.split('\n').filter(Boolean);
  if (lines.some((l) => !l.startsWith('!!'))) return false;
  // Ignored .env files hold local secrets that git cannot restore
  if (lines.some((l) => /(^|\/)\.env[^/]*\/?$/.test(l.slice(3)))) return false;
  if (wt.branch) return true;
  const refs = await git(repo, ['for-each-ref', '--contains', wt.HEAD, '--count=1', 'refs/heads', 'refs/remotes'])
    .catch(() => '');
  return refs.trim() !== '';
}

/** Lists extra worktrees of the repos in PROJECTS_DIR, split into removable and kept. */
export async function findWorktrees() {
  const repos = await findRepos();
  const removable = [];
  let kept = 0;
  let prunable = 0;
  await pool(repos, 4, async (repo) => {
    const list = parseWorktrees(await git(repo, ['worktree', 'list', '--porcelain']).catch(() => ''));
    for (const wt of list.slice(1)) {
      if (wt.prunable) prunable++;
      else if (await isRemovable(repo, wt)) removable.push({ repo, path: wt.worktree });
      else kept++;
    }
  });
  return { repos, removable, kept, prunable };
}

// ---- docker / OrbStack ----------------------------------------------------

let startedOrb = false;
const dockerRunning = () => sh('docker', ['info']).then(() => true, () => false);

async function dockerUp(log) {
  if (await dockerRunning()) return true;
  if (!(await has('orbctl'))) return false;
  log?.('Starting OrbStack…');
  await sh('orbctl', ['start']).catch(() => {});
  startedOrb = true;
  for (let i = 0; i < 30; i++) {
    if (await dockerRunning()) return true;
    await new Promise((r) => setTimeout(r, 1000));
  }
  return false;
}

/** Stops OrbStack only if Devsweep started it. */
export async function cleanup() {
  if (!startedOrb) return;
  startedOrb = false;
  await sh('orbctl', ['stop']).catch(() => {});
}

const UNITS = { B: 1, kB: 1e3, KB: 1e3, MB: 1e6, GB: 1e9, TB: 1e12 };
const parseDockerSize = (s) => {
  const m = /([\d.]+)\s*([kKMGT]?B)/.exec(s || '');
  return m ? Math.round((parseFloat(m[1]) * UNITS[m[2]]) / 1024) : 0;
};

async function dockerReclaimable(start) {
  if (!(await dockerRunning()) && !(start && (await dockerUp()))) return null;
  const out = await sh('docker', ['system', 'df', '--format', '{{json .}}']);
  const map = {};
  for (const line of out.trim().split('\n')) {
    const j = JSON.parse(line);
    map[j.Type] = parseDockerSize(j.Reclaimable);
  }
  return map;
}

function dockerTask({ id, name, description, risk, defaultOn, types, commands }) {
  return {
    id, name, description, risk, defaultOn,
    async scan({ start } = {}) {
      const map = await dockerReclaimable(start);
      if (!map) return { size: null, unavailable: true, note: 'OrbStack is stopped' };
      return { size: types.reduce((n, t) => n + (map[t] || 0), 0) };
    },
    async run({ log }) {
      if (!(await dockerUp(log))) throw new Error('Docker is not available');
      for (const args of commands) {
        log(`docker ${args.join(' ')}`);
        log((await sh('docker', args)).trim().split('\n').pop());
      }
    },
  };
}

// ---- tasks ----------------------------------------------------------------

// ---- pnpm store -------------------------------------------------------------

const PNPM_STORE = P('Library/pnpm/store');

async function pnpmStores() {
  const ents = await fs.readdir(PNPM_STORE, { withFileTypes: true }).catch(() => []);
  return ents.filter((e) => e.isDirectory() && /^v\d+$/.test(e.name))
    .map((e) => path.join(PNPM_STORE, e.name));
}

async function pnpmCurrentStore() {
  if (!(await has('pnpm'))) return null;
  return (await sh('pnpm', ['store', 'path']).catch(() => '')).trim() || null;
}

// Files with a single link are not hardlinked into any node_modules
async function orphanKB(store) {
  const dir = path.join(store, 'files');
  if (!(await exists(dir))) return 0;
  const out = await sh('find', [dir, '-type', 'f', '-links', '1', '-exec', 'stat', '-f', '%z', '{}', '+'])
    .catch((e) => e.stdout || '');
  let bytes = 0;
  for (const line of out.split('\n')) bytes += Number(line) || 0;
  return Math.round(bytes / 1024);
}

function dirTask(id, name, description, dirs) {
  return {
    id, name, description, risk: 'safe', defaultOn: true,
    scan: async () => ({ size: await duKB(...dirs) }),
    run: async ({ log }) => { for (const d of dirs) await rmContents(d, log); },
  };
}

export const tasks = [
  dirTask('yarn', 'Yarn cache', 'Downloaded packages. Re-downloaded on the next install.',
    [P('Library/Caches/Yarn'), P('.yarn/berry/cache')]),
  dirTask('npm', 'npm cache', 'Downloaded packages. Re-downloaded on the next install.',
    [P('.npm/_cacache')]),
  {
    id: 'pnpm', name: 'pnpm store', risk: 'safe', defaultOn: true,
    description: 'Removes packages no project references, in the current and old store versions.',
    scan: async () => {
      let total = 0;
      for (const v of await pnpmStores()) total += await orphanKB(v);
      return { size: total };
    },
    run: async ({ log }) => {
      const current = await pnpmCurrentStore();
      for (const v of await pnpmStores()) {
        if (v === current) {
          log((await sh('pnpm', ['store', 'prune'])).trim().split('\n').pop());
        } else {
          // pnpm only prunes its own store version, so old ones are cleaned by hand
          await exec('find', [path.join(v, 'files'), '-type', 'f', '-links', '1', '-delete']).catch(() => {});
          log(`cleaned old store ${path.basename(v)}`);
        }
      }
    },
  },
  dirTask('xcode', 'Xcode DerivedData', 'Build products. Rebuilt on the next build.',
    [P('Library/Developer/Xcode/DerivedData')]),
  {
    id: 'simulators', name: 'Unavailable iOS simulators', risk: 'safe', defaultOn: true,
    description: 'Simulators left behind by old Xcode versions.',
    scan: async () => {
      if (!(await has('xcrun'))) return { size: 0 };
      const out = await sh('xcrun', ['simctl', 'list', 'devices', 'unavailable']).catch(() => '');
      const n = out.split('\n').filter((l) => /\([0-9A-F-]{36}\)/.test(l)).length;
      return { size: null, note: n ? `${n} unavailable devices` : 'Nothing to clean' };
    },
    run: async () => { await sh('xcrun', ['simctl', 'delete', 'unavailable']); },
  },
  {
    id: 'brew', name: 'Homebrew downloads', risk: 'safe', defaultOn: true,
    description: 'Old formula downloads and outdated versions.',
    scan: async () => {
      if (!(await has('brew'))) return { size: 0 };
      return { size: await duKB((await sh('brew', ['--cache'])).trim()) };
    },
    run: async ({ log }) => {
      if (await has('brew')) log((await sh('brew', ['cleanup', '-s'])).trim().split('\n').pop());
    },
  },
  dirTask('apps', 'App caches', 'VSCode updater leftovers, Spotify and Google caches.',
    [P('Library/Caches/com.microsoft.VSCode.ShipIt'), P('Library/Caches/com.spotify.client'),
     P('Library/Caches/Google')]),
  dirTask('trash', 'Trash', 'Needs Full Disk Access for your terminal to read it.', [P('.Trash')]),
  {
    id: 'stale', name: 'Unused project dependencies', risk: 'caution', defaultOn: false,
    description: `node_modules and Pods of projects untouched for ${STALE_DAYS}+ days. Reinstall restores them.`,
    scan: async () => {
      const dirs = await findStale();
      const items = await pool(dirs, 4, async (p) => ({ path: p, size: await duKB(p) }));
      items.sort((a, b) => b.size - a.size);
      return { size: items.reduce((n, i) => n + i.size, 0), items };
    },
    run: async ({ log, items }) => {
      const valid = new Set(await findStale());
      const targets = (items ?? [...valid]).filter((p) => valid.has(p));
      for (const p of targets) {
        await fs.rm(p, { recursive: true, force: true });
        log(`removed ${p.replace(HOME, '~')}`);
      }
    },
  },
  {
    id: 'worktrees', name: 'Git worktrees', risk: 'caution', defaultOn: false,
    description: 'Extra worktrees with no uncommitted changes. Their branches and commits are kept.',
    scan: async () => {
      const { removable, kept, prunable } = await findWorktrees();
      const items = await pool(removable, 4, async (w) => ({ path: w.path, size: await duKB(w.path) }));
      items.sort((a, b) => b.size - a.size);
      const notes = [kept && `${kept} with changes kept`, prunable && `${prunable} stale entries`].filter(Boolean);
      return { size: items.reduce((n, i) => n + i.size, 0), items, note: notes.join(', ') || undefined };
    },
    run: async ({ log, items }) => {
      const { repos, removable } = await findWorktrees();
      const picked = items && new Set(items);
      for (const w of removable.filter((x) => !picked || picked.has(x.path))) {
        try {
          await git(w.repo, ['worktree', 'remove', w.path]);
          log(`removed ${w.path.replace(HOME, '~')}`);
        } catch (e) {
          log(`skipped ${w.path.replace(HOME, '~')}: ${e.stderr?.trim().split('\n').pop() || e.message}`);
        }
      }
      for (const repo of repos) await git(repo, ['worktree', 'prune']).catch(() => {});
    },
  },
  dockerTask({
    id: 'docker-cache', name: 'Docker build cache and stopped containers', risk: 'safe', defaultOn: true,
    description: 'Build cache and stopped containers. Starts OrbStack if needed.',
    types: ['Build Cache', 'Containers'],
    commands: [['container', 'prune', '-f'], ['builder', 'prune', '-af']],
  }),
  dockerTask({
    id: 'docker-images', name: 'Unused Docker images', risk: 'caution', defaultOn: false,
    description: 'Images no container uses. They are pulled again when needed.',
    types: ['Images'],
    commands: [['image', 'prune', '-af']],
  }),
  dockerTask({
    id: 'docker-volumes', name: 'Unused Docker volumes', risk: 'danger', defaultOn: false,
    description: 'Volumes no container uses. They can hold database data that cannot be recovered.',
    types: ['Local Volumes'],
    commands: [['volume', 'prune', '-af']],
  }),
];

export const taskMeta = ({ id, name, description, risk, defaultOn, estimate }) =>
  ({ id, name, description, risk, defaultOn, estimate: !!estimate });

/** Runs the tasks in order and reports progress through onEvent. */
export async function runTasks(ids, { items = {}, onEvent = () => {} } = {}) {
  try {
    for (const id of ids) {
      const task = tasks.find((t) => t.id === id);
      if (!task) continue;
      onEvent({ type: 'start', id });
      const before = (await diskInfo()).free;
      try {
        await task.run({ log: (line) => line && onEvent({ type: 'log', id, line }), items: items[id] });
        const freed = (await diskInfo()).free - before;
        onEvent({ type: 'done', id, freed });
      } catch (e) {
        onEvent({ type: 'error', id, message: e.message });
      }
    }
  } finally {
    await cleanup();
    onEvent({ type: 'finish' });
  }
}
