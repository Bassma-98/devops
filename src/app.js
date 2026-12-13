import express from 'express';
import { createMetrics } from './metrics.js';

export function createApp({ config, logger, isShuttingDown = () => false }) {
  const app = express();
  const metrics = createMetrics();
  app.disable('x-powered-by');

  // Record metrics and one log line for every request.
  app.use((req, res, next) => {
    const start = process.hrtime.bigint();
    res.on('finish', () => {
      const seconds = Number(process.hrtime.bigint() - start) / 1e9;
      // Use the route pattern, never the raw URL, so random URLs cannot create new series.
      const route = req.route?.path ?? 'unmatched';
      const labels = { method: req.method, route, status: res.statusCode };

      metrics.requests.inc(labels);
      metrics.duration.observe(labels, seconds);
      if (res.statusCode >= 500) metrics.errors.inc(labels);

      const level = res.statusCode >= 500 ? 'error' : res.statusCode >= 400 ? 'warn' : 'info';
      logger[level]({
        method: req.method,
        path: req.path,
        status: res.statusCode,
        duration_ms: Math.round(seconds * 1000),
      }, 'request completed');
    });
    next();
  });

  app.get('/', (req, res) => {
    res.json({ message: 'Hello from DevOps Task!', status: 'running', version: config.version });
  });

  app.get('/health', (req, res) => {
    if (isShuttingDown()) return res.status(503).json({ status: 'shutting_down' });
    res.json({ status: 'ok' });
  });

  app.get('/metrics', async (req, res) => {
    res.type(metrics.registry.contentType).send(await metrics.registry.metrics());
  });

  // Off by default. Used later to create an error spike for the dashboards and alerts.
  if (config.enableDebugRoutes) {
    app.get('/debug/error', () => {
      throw new Error('Simulated failure');
    });
  }

  app.use((req, res) => res.status(404).json({ error: 'Not found' }));

  // Express recognises an error handler by its four arguments.
  // eslint-disable-next-line no-unused-vars
  app.use((err, req, res, _next) => {
    logger.error({ err, path: req.path }, 'unhandled error');
    res.status(500).json({ error: 'Internal server error' });
  });

  return app;
}
