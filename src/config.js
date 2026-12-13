import { createRequire } from 'node:module';

const pkg = createRequire(import.meta.url)('../package.json');
const LOG_LEVELS = ['fatal', 'error', 'warn', 'info', 'debug', 'trace', 'silent'];

// All configuration comes from environment variables. Bad values stop the app at startup.
export function loadConfig(env = process.env) {
  const port = Number(env.PORT || 8080);
  if (!Number.isInteger(port) || port < 1 || port > 65535) {
    throw new Error(`Invalid PORT: ${env.PORT}`);
  }

  const logLevel = env.LOG_LEVEL || 'info';
  if (!LOG_LEVELS.includes(logLevel)) {
    throw new Error(`Invalid LOG_LEVEL: ${logLevel}`);
  }

  return {
    port,
    logLevel,
    environment: env.APP_ENV || 'development',
    version: env.APP_VERSION || pkg.version,
    enableDebugRoutes: env.ENABLE_DEBUG_ROUTES === 'true',
  };
}
