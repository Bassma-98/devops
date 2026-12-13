import pino from 'pino';

// One JSON object per line on stdout. Level is written as text ("info"), not a number,
// so Loki can use it directly.
export function createLogger({ logLevel, environment }) {
  return pino({
    level: logLevel,
    base: { service: 'devops-task-app', environment },
    timestamp: pino.stdTimeFunctions.isoTime,
    formatters: { level: (label) => ({ level: label }) },
  });
}
