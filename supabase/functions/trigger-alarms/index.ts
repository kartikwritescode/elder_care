import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "npm:@supabase/supabase-js@2";
import { extractBearerToken, timingSafeEqual } from "../_shared/auth.ts";
import { jsonResponse } from "../_shared/cors.ts";
import { logStructured, sendOpsAlert } from "../_shared/logger.ts";
import {
  extractFcmErrorInfo,
  type FcmSendParams,
  getGoogleOAuthToken,
  sendFcmMessage,
} from "../_shared/fcm.ts";

// ============================================================================
// Hardened trigger-alarms Edge Function (EL-003, EL-004 + Phase 2 SRE Fixes)
//
// Enforces:
//   1. Mandatory CRON_SECRET (fail-closed if unset) with constant-time compare
//   2. Atomic row claiming via claim_due_alarms / claim_missed_alarms RPCs
//   3. Bounded FCM concurrency (max 15 parallel sends, never 200 unbounded)
//   4. Dead-token pruning on UNREGISTERED WITHOUT retrying (no infinite loop!)
//   5. Error-code-aware releaseFailedAlarm (backward-compatible 2-arg fallback)
//   6. Explicit missing-token accounting & backlog saturation warnings
// ============================================================================

export interface ClaimedDueAlarm {
  id: string | number;
  title: string | null;
  dosage?: string | null;
  instructions?: string | null;
  scheduled_for?: string | null;
  receiver_id: string | null;
  caregiver_id: string | null;
  receiver_fcm_token: string | null;
}

export interface ClaimedMissedAlarm {
  id: string | number;
  title: string | null;
  receiver_id: string | null;
  caregiver_id: string | null;
  caregiver_fcm_token: string | null;
}

export interface TriggerAlarmsDeps {
  getCronSecret: () => string | undefined;
  claimDueAlarms: (batchSize: number) => Promise<ClaimedDueAlarm[]>;
  claimMissedAlarms: (
    batchSize: number,
    graceInterval: string,
  ) => Promise<ClaimedMissedAlarm[]>;
  getOAuthToken: () => Promise<{ accessToken: string; projectId: string }>;
  sendFcm: (params: FcmSendParams) => Promise<void>;
  releaseFailedAlarm?: (
    alarmId: string,
    kind: "due" | "missed",
    errorCode?: string,
  ) => Promise<void>;
  pruneDeadToken?: (userId: string, token: string) => Promise<void>;
  recordHeartbeat?: (
    status: "ok" | "partial" | "error",
    sentCount: number,
    failedCount: number,
  ) => Promise<void>;
}

const DEFAULT_BATCH_SIZE = 100;
const ESCALATION_GRACE_INTERVAL = "3 minutes";
const MAX_CONCURRENT_SENDS = 15;

interface DispatchItem {
  id: string;
  kind: "due" | "missed";
  targetUserId: string | null;
  fcmToken: string;
  sendParams: Omit<FcmSendParams, "accessToken" | "projectId">;
}

async function runWithConcurrency<T, R>(
  items: T[],
  limit: number,
  worker: (item: T) => Promise<R>,
): Promise<R[]> {
  const results = new Array<R>(items.length);
  let nextIndex = 0;
  const runnerCount = Math.min(Math.max(limit, 1), items.length);
  const runners = Array.from({ length: runnerCount }, async () => {
    while (true) {
      const idx = nextIndex++;
      if (idx >= items.length) break;
      results[idx] = await worker(items[idx]);
    }
  });
  await Promise.all(runners);
  return results;
}

export function createTriggerAlarmsHandler(deps: TriggerAlarmsDeps) {
  return async (req: Request): Promise<Response> => {
    const startTime = performance.now();

    if (req.method !== "POST") {
      return jsonResponse({ error: "Method not allowed" }, 405);
    }

    // Fail closed when CRON_SECRET is missing or empty.
    const cronSecret = deps.getCronSecret();
    if (!cronSecret || cronSecret.trim().length === 0) {
      logStructured({
        fn: "trigger-alarms",
        event: "missing_cron_secret",
        level: "error",
        status: 500,
      });
      await sendOpsAlert({
        fn: "trigger-alarms",
        severity: "critical",
        event: "missing_cron_secret",
        summary: "CRON_SECRET is not configured — alarm cron is failing closed",
      });
      return jsonResponse({ error: "Server misconfigured" }, 500);
    }

    const providedToken = extractBearerToken(req);
    if (!providedToken || !timingSafeEqual(providedToken, cronSecret)) {
      return jsonResponse({ error: "Unauthorized" }, 401);
    }

    try {
      const [scheduledAlarms, missedAlarms] = await Promise.all([
        deps.claimDueAlarms(DEFAULT_BATCH_SIZE),
        deps.claimMissedAlarms(DEFAULT_BATCH_SIZE, ESCALATION_GRACE_INTERVAL),
      ]);

      const scheduledCount = scheduledAlarms.length;
      const missedCount = missedAlarms.length;

      if (scheduledCount === DEFAULT_BATCH_SIZE || missedCount === DEFAULT_BATCH_SIZE) {
        logStructured({
          fn: "trigger-alarms",
          event: "backlog_saturated",
          level: "warn",
          meta: { scheduledCount, missedCount, batchSize: DEFAULT_BATCH_SIZE },
        });
      }

      if (scheduledCount === 0 && missedCount === 0) {
        const elapsed = Number((performance.now() - startTime).toFixed(2));
        if (deps.recordHeartbeat) {
          await deps.recordHeartbeat("ok", 0, 0).catch(() => {
            logStructured({
              fn: "trigger-alarms",
              event: "heartbeat_write_failed",
              level: "warn",
            });
          });
        }
        return jsonResponse(
          {
            success: true,
            idle: true,
            message: "No due or missed alarms to process",
            processedScheduled: 0,
            processedMissed: 0,
            skippedNoTokenCount: 0,
            durationMs: elapsed,
          },
          200,
        );
      }

      logStructured({
        fn: "trigger-alarms",
        event: "alarms_claimed",
        meta: { scheduledCount, missedCount },
      });

      const dispatchItems: DispatchItem[] = [];
      let skippedNoTokenCount = 0;

      for (const alarm of scheduledAlarms) {
        const alarmId = String(alarm.id);
        if (!alarm.receiver_fcm_token) {
          skippedNoTokenCount++;
          logStructured({
            fn: "trigger-alarms",
            event: "due_alarm_missing_token",
            level: "warn",
            meta: { alarmId },
          });
          continue;
        }
        const alarmTitle = alarm.title || "Alarm";
        const scheduledMs = alarm.scheduled_for
          ? Date.parse(alarm.scheduled_for)
          : Date.now();
        // DATA-ONLY payload so Android always invokes MyFirebaseMessagingService.onMessageReceived
        dispatchItems.push({
          id: alarmId,
          kind: "due",
          targetUserId: alarm.receiver_id,
          fcmToken: alarm.receiver_fcm_token,
          sendParams: {
            fcmToken: alarm.receiver_fcm_token,
            data: {
              type: "alarm_trigger",
              alarm_id: alarmId,
              root_task_id: alarmId,
              receiver_id: alarm.receiver_id ?? "",
              title: alarmTitle,
              ...(alarm.dosage ? { dosage: alarm.dosage } : {}),
              ...(alarm.instructions ? { instructions: alarm.instructions } : {}),
              scheduled_for_ms: String(Number.isFinite(scheduledMs) ? scheduledMs : Date.now()),
            },
            ttl: "300s",
          },
        });
      }

      for (const alarm of missedAlarms) {
        const alarmId = String(alarm.id);
        if (!alarm.caregiver_fcm_token) {
          skippedNoTokenCount++;
          logStructured({
            fn: "trigger-alarms",
            event: "missed_alarm_missing_token",
            level: "warn",
            meta: { alarmId },
          });
          continue;
        }
        const alarmTitle = alarm.title || "Alarm";
        dispatchItems.push({
          id: alarmId,
          kind: "missed",
          targetUserId: alarm.caregiver_id,
          fcmToken: alarm.caregiver_fcm_token,
          sendParams: {
            fcmToken: alarm.caregiver_fcm_token,
            notification: {
              title: "Missed Alarm Alert!",
              body: `The care receiver did not acknowledge alarm: ${alarm.title || "Scheduled Alarm"}`,
            },
            data: {
              type: "alarm_missed",
              alarm_id: alarmId,
              receiver_id: alarm.caregiver_id ?? "",
              title: alarmTitle,
              channel_id: "alarm_channel_v2",
            },
            channelId: "alarm_channel_v2",
          },
        });
      }

      const oauth = dispatchItems.length > 0 ? await deps.getOAuthToken() : null;

      let sentCount = 0;
      let failedCount = 0;
      let prunedCount = 0;

      if (dispatchItems.length > 0 && oauth) {
        await runWithConcurrency(dispatchItems, MAX_CONCURRENT_SENDS, async (item) => {
          try {
            await deps.sendFcm({
              accessToken: oauth.accessToken,
              projectId: oauth.projectId,
              ...item.sendParams,
            });
            sentCount++;
          } catch (err) {
            failedCount++;
            const info = extractFcmErrorInfo(err);

            if (info.isUnregistered) {
              if (item.targetUserId && deps.pruneDeadToken) {
                await deps.pruneDeadToken(item.targetUserId, item.fcmToken).catch(() => {
                  logStructured({
                    fn: "trigger-alarms",
                    event: "prune_dead_token_failed",
                    level: "warn",
                  });
                });
                prunedCount++;
              }
              logStructured({
                fn: "trigger-alarms",
                event: "unregistered_token_skipped_retry",
                level: "warn",
                errorCode: "UNREGISTERED",
                meta: { kind: item.kind },
              });
              // Do NOT call releaseFailedAlarm on UNREGISTERED -> breaks infinite 1-min retry loop!
              return;
            }

            if (deps.releaseFailedAlarm) {
              await deps.releaseFailedAlarm(item.id, item.kind, info.errorCode).catch(() => {
                logStructured({
                  fn: "trigger-alarms",
                  event: "release_failed_alarm_error",
                  level: "warn",
                  errorCode: info.errorCode,
                  meta: { kind: item.kind },
                });
              });
            }
          }
        });
      }

      const elapsed = Number((performance.now() - startTime).toFixed(2));
      const hasIssues = failedCount > 0 || skippedNoTokenCount > 0;
      logStructured({
        fn: "trigger-alarms",
        event: "batch_processed",
        level: hasIssues ? "warn" : "info",
        status: 200,
        durationMs: elapsed,
        meta: {
          scheduledCount,
          missedCount,
          sentCount,
          failedCount,
          missingDeviceCount: skippedNoTokenCount,
          prunedCount,
        },
      });

      if (deps.recordHeartbeat) {
        await deps.recordHeartbeat(
          hasIssues ? "partial" : "ok",
          sentCount,
          failedCount + skippedNoTokenCount,
        ).catch(() => {
          logStructured({
            fn: "trigger-alarms",
            event: "heartbeat_write_failed",
            level: "warn",
          });
        });
      }

      if (failedCount > 0) {
        await sendOpsAlert({
          fn: "trigger-alarms",
          severity: failedCount === dispatchItems.length ? "critical" : "warning",
          event: "fcm_delivery_failed",
          summary: `${failedCount}/${dispatchItems.length} alarm push notifications failed`,
          meta: { scheduledCount, missedCount, sentCount, failedCount, missingDeviceCount: skippedNoTokenCount, prunedCount },
        });
      }

      return jsonResponse(
        {
          success: true,
          idle: false,
          processedScheduled: scheduledCount,
          processedMissed: missedCount,
          notificationsSent: sentCount,
          notificationsFailed: failedCount,
          skippedNoTokenCount,
          prunedTokensCount: prunedCount,
          durationMs: elapsed,
        },
        200,
      );
    } catch {
      const elapsed = Number((performance.now() - startTime).toFixed(2));
      logStructured({
        fn: "trigger-alarms",
        event: "unhandled_exception",
        level: "error",
        status: 500,
        durationMs: elapsed,
      });
      await sendOpsAlert({
        fn: "trigger-alarms",
        severity: "critical",
        event: "unhandled_exception",
        summary: "trigger-alarms threw an unhandled exception (HTTP 500)",
        meta: { durationMs: elapsed },
      });
      return jsonResponse(
        {
          success: false,
          error: "Internal error processing alarms",
          durationMs: elapsed,
        },
        500,
      );
    }
  };
}

function createDefaultHandler() {
  const getSupabaseAdmin = () => {
    const supabaseUrl = Deno.env.get("SUPABASE_URL");
    const supabaseServiceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
    if (!supabaseUrl || !supabaseServiceKey) {
      throw new Error("Missing Supabase environment variables");
    }
    return createClient(supabaseUrl, supabaseServiceKey);
  };

  return createTriggerAlarmsHandler({
    getCronSecret: () => Deno.env.get("CRON_SECRET"),
    claimDueAlarms: async (batchSize: number) => {
      const supabase = getSupabaseAdmin();
      const { data, error } = await supabase.rpc("claim_due_alarms", {
        p_batch_size: batchSize,
      });
      if (error) {
        logStructured({
          fn: "trigger-alarms",
          event: "claim_due_alarms_error",
          level: "error",
          errorCode: error.code ?? "rpc_error",
        });
        throw new Error("Failed to claim due alarms");
      }
      return (data ?? []) as ClaimedDueAlarm[];
    },
    claimMissedAlarms: async (batchSize: number, graceInterval: string) => {
      const supabase = getSupabaseAdmin();
      const { data, error } = await supabase.rpc("claim_missed_alarms", {
        p_batch_size: batchSize,
        p_grace_interval: graceInterval,
      });
      if (error) {
        logStructured({
          fn: "trigger-alarms",
          event: "claim_missed_alarms_error",
          level: "error",
          errorCode: error.code ?? "rpc_error",
        });
        throw new Error("Failed to claim missed alarms");
      }
      return (data ?? []) as ClaimedMissedAlarm[];
    },
    getOAuthToken: () => getGoogleOAuthToken(),
    sendFcm: (params) => sendFcmMessage(params),
    releaseFailedAlarm: async (alarmId: string, kind: "due" | "missed", errorCode?: string) => {
      const supabase = getSupabaseAdmin();
      let { error } = await supabase.rpc("release_failed_alarm", {
        p_alarm_id: alarmId,
        p_kind: kind,
        p_error_code: errorCode ?? null,
      });
      // Backward-compatible fallback if old 2-arg RPC is still deployed live.
      if (error && (error.code === "PGRST202" || error.code === "42883")) {
        const retry = await supabase.rpc("release_failed_alarm", {
          p_alarm_id: alarmId,
          p_kind: kind,
        });
        error = retry.error;
      }
      if (error) {
        logStructured({
          fn: "trigger-alarms",
          event: "release_failed_alarm_error",
          level: "warn",
          errorCode: error.code ?? "rpc_error",
        });
      }
    },
    pruneDeadToken: async (userId: string, token: string) => {
      const supabase = getSupabaseAdmin();
      let { error } = await supabase.rpc("prune_dead_fcm_token", {
        p_user_id: userId,
        p_token: token,
      });
      // Backward-compatible conditional fallback if prune_dead_fcm_token RPC is not yet deployed.
      if (error && (error.code === "PGRST202" || error.code === "42883")) {
        const fallback = await supabase
          .from("users")
          .update({ fcm_token: null })
          .eq("id", userId)
          .eq("fcm_token", token);
        error = fallback.error;
      }
      if (error) {
        logStructured({
          fn: "trigger-alarms",
          event: "prune_dead_token_rpc_error",
          level: "warn",
          errorCode: error.code ?? "rpc_error",
        });
      }
    },
    recordHeartbeat: async (status, sentCount, failedCount) => {
      const supabase = getSupabaseAdmin();
      const { error } = await supabase.from("cron_heartbeats").upsert(
        {
          job_name: "trigger-alarms",
          last_run_at: new Date().toISOString(),
          last_status: status,
          last_sent_count: sentCount,
          last_failed_count: failedCount,
        },
        { onConflict: "job_name" },
      );
      if (error) {
        logStructured({
          fn: "trigger-alarms",
          event: "heartbeat_upsert_error",
          level: "warn",
          errorCode: error.code ?? "db_error",
        });
      }
    },
  });
}

if (import.meta.main) {
  Deno.serve(createDefaultHandler());
}
