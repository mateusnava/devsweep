import http from 'node:http';
import crypto from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';
import { spawn } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { tasks, taskMeta, diskInfo, runTasks, cleanup } from './tasks.mjs';

const DIR = path.dirname(fileURLToPath(import.meta.url));
const TOKEN = crypto.randomBytes(16).toString('hex');
const CHROME = '/Applications/Google Chrome.app';

function openWindow(url) {
  const args = fs.existsSync(CHROME)
    ? ['-na', 'Google Chrome', '--args', `--app=${url}`, '--window-size=1000,860']
    : [url];
  spawn('open', args, { detached: true, stdio: 'ignore' }).unref();
}

const json = (res, code, body) => {
  res.writeHead(code, { 'content-type': 'application/json' });
  res.end(JSON.stringify(body));
};

const readBody = (req) => new Promise((resolve) => {
  let data = '';
  req.on('data', (c) => { data += c; });
  req.on('end', () => { try { resolve(JSON.parse(data || '{}')); } catch { resolve({}); } });
});

export function start({ open = true } = {}) {
  let running = false;
  let port;

  const server = http.createServer(async (req, res) => {
    // Blocks DNS rebinding and other sites calling the local API
    const host = req.headers.host;
    if (host !== `127.0.0.1:${port}` && host !== `localhost:${port}`) return json(res, 403, {});

    const url = new URL(req.url, `http://${host}`);

    if (req.method === 'GET' && url.pathname === '/') {
      const html = fs.readFileSync(path.join(DIR, 'ui', 'index.html'), 'utf8').replace('__TOKEN__', TOKEN);
      res.writeHead(200, { 'content-type': 'text/html; charset=utf-8' });
      return res.end(html);
    }

    if (req.headers['x-token'] !== TOKEN) return json(res, 403, {});

    if (url.pathname === '/api/tasks') {
      return json(res, 200, { tasks: tasks.map(taskMeta), disk: await diskInfo() });
    }

    if (url.pathname === '/api/disk') return json(res, 200, await diskInfo());

    const scan = url.pathname.match(/^\/api\/scan\/([\w-]+)$/);
    if (scan) {
      const task = tasks.find((t) => t.id === scan[1]);
      if (!task) return json(res, 404, {});
      try {
        return json(res, 200, await task.scan({ start: url.searchParams.get('start') === '1' }));
      } catch (e) {
        return json(res, 200, { size: null, error: e.message });
      }
    }

    if (req.method === 'POST' && url.pathname === '/api/run') {
      if (running) return json(res, 409, { error: 'A cleanup is already running' });
      const { ids = [], items = {} } = await readBody(req);
      running = true;
      res.writeHead(200, { 'content-type': 'application/x-ndjson' });
      await runTasks(ids, { items, onEvent: (ev) => res.write(JSON.stringify(ev) + '\n') });
      running = false;
      return res.end();
    }

    json(res, 404, {});
  });

  const stop = async () => { await cleanup(); process.exit(0); };
  process.on('SIGINT', stop);
  process.on('SIGTERM', stop);

  server.listen(0, '127.0.0.1', () => {
    port = server.address().port;
    const url = `http://127.0.0.1:${port}/`;
    console.log(`Devsweep UI: ${url}\nPress Ctrl+C to quit.`);
    if (open) openWindow(url);
  });
}
