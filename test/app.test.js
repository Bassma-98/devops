import { test, before, after } from 'node:test';
import assert from 'node:assert/strict';
import { createApp } from '../src/app.js';
import { loadConfig } from '../src/config.js';
import { createLogger } from '../src/logger.js';

const config = loadConfig({ APP_VERSION: '9.9.9', LOG_LEVEL: 'silent', ENABLE_DEBUG_ROUTES: 'true' });
let shuttingDown = false;
let server;
let base;

before(async () => {
  const app = createApp({ config, logger: createLogger(config), isShuttingDown: () => shuttingDown });
  server = app.listen(0);
  await new Promise((resolve) => server.once('listening', resolve));
  base = `http://127.0.0.1:${server.address().port}`;
});

after(() => server.close());

test('GET / returns message, status and version', async () => {
  const res = await fetch(`${base}/`);
  assert.equal(res.status, 200);
  assert.deepEqual(await res.json(), {
    message: 'Hello from DevOps Task!',
    status: 'running',
    version: '9.9.9',
  });
});

test('GET /health is ok, then 503 while shutting down', async () => {
  assert.equal((await fetch(`${base}/health`)).status, 200);
  shuttingDown = true;
  assert.equal((await fetch(`${base}/health`)).status, 503);
  shuttingDown = false;
});

test('GET /metrics exposes request, error and latency metrics', async () => {
  assert.equal((await fetch(`${base}/debug/error`)).status, 500);
  assert.equal((await fetch(`${base}/no-such-page`)).status, 404);

  const body = await (await fetch(`${base}/metrics`)).text();
  assert.match(body, /http_requests_total\{method="GET",route="unmatched",status="404"\} 1/);
  assert.match(body, /http_request_errors_total\{method="GET",route="\/debug\/error",status="500"\} 1/);
  assert.match(body, /http_request_duration_seconds_bucket/);
});

test('invalid configuration is rejected', () => {
  assert.throws(() => loadConfig({ PORT: 'abc' }), /Invalid PORT/);
  assert.throws(() => loadConfig({ LOG_LEVEL: 'loud' }), /Invalid LOG_LEVEL/);
});
