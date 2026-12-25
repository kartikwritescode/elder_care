import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "npm:@supabase/supabase-js@2";
import { extractBearerToken, timingSafeEqual } from "../_shared/auth.ts";
import { jsonResponse } from "../_shared/cors.ts";
import { logStructured, sendOpsAlert } from "../_shared/logger.ts";
import {
  type FcmSendParams,
  getGoogleOAuthToken,
  sendFcmMessage,
} from "../_shared/fcm.ts";

// ============================================================================
// Hardened trigger-alarms Edge Function (EL-003, EL-004)
//
// Duplicate `alarm-cron` function has been removed. This function is the sole
// cron target and enforces:
//   1. Mandatory CRON_SECRET (fail-closed if unset) with constant-time compare
//   2. Atomic row claiming via claim_due_alarms / claim_missed_alarms RPCs
//      backed by FOR UPDATE SKIP LOCKED
//   3. Sanitized error responses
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
  releaseFailedAlarm?: (alarmId: string, kind: "due" | "missed") => Promise<void>;
  recordHeartbeat?: (
    status: "ok" | "partial" | "error",
    sentCount: number,
    failedCount: number,
  ) => Promise<void>;
}

const DEFAULT_BATCH_SIZE = 100;
const ESCALATION_GRACE_INTERVAL = "3 minutes";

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
      // Atomically claim due and missed alarms via FOR UPDATE SKIP LOCKED RPCs.
      const [scheduledAlarms, missedAlarms] = await Promise.all([
        deps.claimDueAlarms(DEFAULT_BATCH_SIZE),
        deps.claimMissedAlarms(DEFAULT_BATCH_SIZE, ESCALATION_GRACE_INTERVAL),
      ]);

      const scheduledCount = scheduledAlarms.length;
      const missedCount = missedAlarms.length;

      // Early exit avoids requesting a Google OAuth token during idle ticks.
      if (scheduledCount === 0 && missedCount === 0) {
        const elapsed = Number((performance.now() - startTime).toFixed(2));
        if (deps.recordHeartbeat) {
          await deps.recordHeartbeat("ok", 0, 0).catch(() => {});
        }
        return jsonResponse(
          {
            success: true,
            idle: true,
            message: "No due or missed alarms to process",
            processedScheduled: 0,
            processedMissed: 0,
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

      const { accessToken, projectId } = await deps.getOAuthToken();
      const dispatchTasks: Array<{
        id: string;
        kind: "due" | "missed";
        promise: Promise<void>;
      }> = [];

      for (const alarm of scheduledAlarms) {
        const alarmId = String(alarm.id);
        if (!alarm.receiver_fcm_token) {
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
        // Send DATA-ONLY payload so Android always invokes MyFirebaseMessagingService.onMessageReceived
        // (and launches AlarmService) even when the app is killed/backgrounded!
        dispatchTasks.push({
          id: alarmId,
          kind: "due",
          promise: deps.sendFcm({
            accessToken,
            projectId,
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
          }),
        });
      }

      for (const alarm of missedAlarms) {
        const alarmId = String(alarm.id);
        if (!alarm.caregiver_fcm_token) {
          logStructured({
            fn: "trigger-alarms",
            event: "missed_alarm_missing_token",
            level: "warn",
            meta: { alarmId },
          });
          continue;
        }
        const alarmTitle = alarm.title || "Alarm";
        dispatchTasks.push({
          id: alarmId,
          kind: "missed",
          promise: deps.sendFcm({
            accessToken,
            projectId,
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
            },
            channelId: "alarm_channel_v2",
          }),
        });
      }

      const results = await Promise.allSettled(dispatchTasks.map((t) => t.promise));
      const sentCount = results.filter((r) => r.status === "fulfilled").length;
      const failedCount = results.filter((r) => r.status === "rejected").length;

      // Release failed alarms for transient FCM outages only; skip permanent token
      // errors (404:UNREGISTERED / 400:INVALID_ARGUMENT) so we never loop infinitely.
      if (deps.releaseFailedAlarm && failedCount > 0) {
        const retryOps: Promise<void>[] = [];
        results.forEach((r, idx) => {
          if (r.status === "rejected") {
            const reasonMsg = r.reason instanceof Error ? r.reason.message : String(r.reason ?? "");
            const isPermanentTokenErr =
              reasonMsg.includes("404:UNREGISTERED") ||
              reasonMsg.includes("400:INVALID_ARGUMENT");
            if (isPermanentTokenErr) {
              logStructured({
                fn: "trigger-alarms",
                event: "permanent_token_error_skip_retry",
                level: "warn",
                meta: { alarmId: dispatchTasks[idx].id, kind: dispatchTasks[idx].kind },
              });
              return;
            }
            const task = dispatchTasks[idx];
            retryOps.push(
              deps.releaseFailedAlarm!(task.id, task.kind).catch((e) => {
                console.error(`releaseFailedAlarm error (${task.id}):`, e);
              }),
            );
          }
        });
        await Promise.allSettled(retryOps);
      }

      const elapsed = Number((performance.now() - startTime).toFixed(2));
      logStructured({
        fn: "trigger-alarms",
        event: "batch_processed",
        level: failedCount > 0 ? "warn" : "info",
        status: 200,
        durationMs: elapsed,
        meta: { scheduledCount, missedCount, sentCount, failedCount },
      });

      if (deps.recordHeartbeat) {
        await deps.recordHeartbeat(
          failedCount > 0 ? "partial" : "ok",
          sentCount,
          failedCount,
        ).catch(() => {});
      }

      if (failedCount > 0) {
        await sendOpsAlert({
          fn: "trigger-alarms",
          severity: failedCount === dispatchTasks.length ? "critical" : "warning",
          event: "fcm_delivery_failed",
          summary: `${failedCount}/${dispatchTasks.length} alarm push notifications failed`,
          meta: { scheduledCount, missedCount, sentCount, failedCount },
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
    releaseFailedAlarm: async (alarmId: string, kind: "due" | "missed") => {
      const supabase = getSupabaseAdmin();
      const { error } = await supabase.rpc("release_failed_alarm", {
        p_alarm_id: alarmId,
        p_kind: kind,
      });
      if (error) {
        logStructured({
          fn: "trigger-alarms",
          event: "release_failed_alarm_error",
          level: "warn",
          errorCode: error.code ?? "rpc_error",
        });
      }
    },
    recordHeartbeat: async (status, sentCount, failedCount) => {
      const supabase = getSupabaseAdmin();
      await supabase.from("cron_heartbeats").upsert(
        {
          job_name: "trigger-alarms",
          last_run_at: new Date().toISOString(),
          last_status: status,
          last_sent_count: sentCount,
          last_failed_count: failedCount,
        },
        { onConflict: "job_name" },
      );
    },
  });
}

if (import.meta.main) {
  Deno.serve(createDefaultHandler());
}
