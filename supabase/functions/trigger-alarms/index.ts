import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "npm:@supabase/supabase-js@2";
import { extractBearerToken, timingSafeEqual } from "../_shared/auth.ts";
import { jsonResponse } from "../_shared/cors.ts";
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
      console.error("trigger-alarms: CRON_SECRET is not configured");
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
        const elapsed = (performance.now() - startTime).toFixed(2);
        return jsonResponse(
          {
            success: true,
            idle: true,
            message: "No due or missed alarms to process",
            processedScheduled: 0,
            processedMissed: 0,
            durationMs: Number(elapsed),
          },
          200,
        );
      }

      console.log(
        `⏰ Claimed ${scheduledCount} due alarm(s) and ${missedCount} missed alarm(s).`,
      );

      const { accessToken, projectId } = await deps.getOAuthToken();
      const dispatchTasks: Array<{
        id: string;
        kind: "due" | "missed";
        promise: Promise<void>;
      }> = [];

      for (const alarm of scheduledAlarms) {
        if (!alarm.receiver_fcm_token) continue;
        const alarmTitle = alarm.title || "Alarm";
        const alarmId = String(alarm.id);
        dispatchTasks.push({
          id: alarmId,
          kind: "due",
          promise: deps.sendFcm({
            accessToken,
            projectId,
            fcmToken: alarm.receiver_fcm_token,
            notification: {
              title: "Alarm Triggered",
              body: alarm.title || "Your scheduled alarm is ringing!",
            },
            data: {
              type: "alarm_trigger",
              alarm_id: alarmId,
              receiver_id: alarm.receiver_id ?? "",
              title: alarmTitle,
            },
            channelId: "alarm_channel",
          }),
        });
      }

      for (const alarm of missedAlarms) {
        if (!alarm.caregiver_fcm_token) continue;
        const alarmTitle = alarm.title || "Alarm";
        const alarmId = String(alarm.id);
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
            channelId: "alarm_channel",
          }),
        });
      }

      const results = await Promise.allSettled(dispatchTasks.map((t) => t.promise));
      const sentCount = results.filter((r) => r.status === "fulfilled").length;
      const failedCount = results.filter((r) => r.status === "rejected").length;

      // Release failed alarms for retry so transient FCM outages don't drop meds.
      if (deps.releaseFailedAlarm && failedCount > 0) {
        const retryOps: Promise<void>[] = [];
        results.forEach((r, idx) => {
          if (r.status === "rejected") {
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

      const elapsed = (performance.now() - startTime).toFixed(2);
      console.log(
        `✅ Processed in ${elapsed}ms: ${sentCount} sent, ${failedCount} failed.`,
      );

      return jsonResponse(
        {
          success: true,
          idle: false,
          processedScheduled: scheduledCount,
          processedMissed: missedCount,
          notificationsSent: sentCount,
          notificationsFailed: failedCount,
          durationMs: Number(elapsed),
        },
        200,
      );
    } catch (err) {
      const elapsed = (performance.now() - startTime).toFixed(2);
      console.error("❌ Exception in trigger-alarms Edge Function:", err);
      return jsonResponse(
        {
          success: false,
          error: "Internal error processing alarms",
          durationMs: Number(elapsed),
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
        console.error("claim_due_alarms RPC error:", error);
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
        console.error("claim_missed_alarms RPC error:", error);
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
        console.warn("release_failed_alarm unavailable or failed:", error.message);
      }
    },
  });
}

if (import.meta.main) {
  Deno.serve(createDefaultHandler());
}
