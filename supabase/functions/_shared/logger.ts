// ============================================================================
// Structured PII-free Logger & Alert Webhook Helper (REL-12, REL-13)
//
// Emits single-line JSON logs without emails, phone numbers, tokens, GPS
// coordinates, or raw error stacks. Optionally posts high-severity failure
// alerts to ALERT_WEBHOOK_URL (Slack / Discord / PagerDuty / custom HTTP).
// ============================================================================

export type LogLevel = "info" | "warn" | "error";

export interface LogEvent {
  fn: string;
  event: string;
  level?: LogLevel;
  status?: number;
  count?: number;
  errorCode?: string;
  durationMs?: number;
  meta?: Record<string, string | number | boolean>;
}

const SENSITIVE_KEY_PATTERN =
  /(email|phone|token|password|secret|authorization|lat|lng|latitude|longitude|body|message|user_id|receiver_id|caregiver_id|care_id)/i;

function sanitizeMeta(
  meta?: Record<string, string | number | boolean>,
): Record<string, string | number | boolean> | undefined {
  if (!meta) return undefined;
  const clean: Record<string, string | number | boolean> = {};
  for (const [k, v] of Object.entries(meta)) {
    if (SENSITIVE_KEY_PATTERN.test(k)) continue;
    clean[k] = typeof v === "string" ? v.slice(0, 120) : v;
  }
  return Object.keys(clean).length > 0 ? clean : undefined;
}

export function logStructured(ev: LogEvent): void {
  const payload = {
    ts: new Date().toISOString(),
    level: ev.level ?? "info",
    fn: ev.fn,
    event: ev.event,
    ...(ev.status !== undefined ? { status: ev.status } : {}),
    ...(ev.count !== undefined ? { count: ev.count } : {}),
    ...(ev.errorCode ? { errorCode: ev.errorCode.slice(0, 80) } : {}),
    ...(ev.durationMs !== undefined ? { durationMs: ev.durationMs } : {}),
    ...(sanitizeMeta(ev.meta) ? { meta: sanitizeMeta(ev.meta) } : {}),
  };
  const line = JSON.stringify(payload);
  if (ev.level === "error") {
    console.error(line);
  } else if (ev.level === "warn") {
    console.warn(line);
  } else {
    console.log(line);
  }
}

export async function sendOpsAlert(params: {
  fn: string;
  severity: "warning" | "critical";
  event: string;
  summary: string;
  meta?: Record<string, string | number | boolean>;
  getEnv?: (key: string) => string | undefined;
  fetchFn?: typeof fetch;
}): Promise<void> {
  const getEnv = params.getEnv ?? ((k: string) => Deno.env.get(k));
  const webhookUrl = getEnv("ALERT_WEBHOOK_URL")?.trim();
  if (!webhookUrl) return;

  const fetchFn = params.fetchFn ?? fetch;
  const safeMeta = sanitizeMeta(params.meta) ?? {};
  const payload = {
    text: `[ElderCare ${params.severity.toUpperCase()}] ${params.fn}: ${params.summary}`,
    fn: params.fn,
    severity: params.severity,
    event: params.event,
    ts: new Date().toISOString(),
    meta: safeMeta,
  };

  try {
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), 3000);
    await fetchFn(webhookUrl, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify(payload),
      signal: controller.signal,
    }).finally(() => clearTimeout(timer));
  } catch {
    // Alert dispatch must never break the primary user/cron request path.
    logStructured({
      fn: params.fn,
      event: "alert_webhook_failed",
      level: "warn",
    });
  }
}
