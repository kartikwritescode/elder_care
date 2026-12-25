import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "npm:@supabase/supabase-js@2";
import { extractBearerToken, isValidUuid } from "../_shared/auth.ts";
import { handleCorsPreflight, jsonResponse } from "../_shared/cors.ts";
import { logStructured, sendOpsAlert } from "../_shared/logger.ts";
import {
  extractFcmErrorInfo,
  type FcmSendParams,
  getGoogleOAuthToken,
  sendFcmMessage,
} from "../_shared/fcm.ts";

// ============================================================================
// Hardened send-fcm Edge Function (EL-002 + Phase 2 Batch Fan-Out)
//
// Backward-compatible request JSON:
//   Single mode (legacy):
//     {
//       receiverId: string (UUID),
//       data: Record<string, string>,
//       notification?: { title?: string, body?: string }
//     }
//     -> returns { success: true } on 200
//
//   Batch mode (multi-caregiver fan-out, max 20 unique UUIDs):
//     {
//       receiverIds: string[] (UUIDs),
//       data: Record<string, string>,
//       notification?: { title?: string, body?: string }
//     }
//     -> returns { success, sentCount, failedCount, skippedNoTokenCount, results }
// ============================================================================

export const ALLOWED_FCM_TYPES = new Set<string>([
  "sos",
  "schedule_alarm",
  "cancel_alarm",
  "sync_schedules",
  "alarm_snoozed",
  "alarm_dismissed",
  "alarm_missed",
  "sync_geofence",
  "remove_geofence",
  "chat",
  "task",
  "task_added",
  "task_deleted",
  "task_completed",
  "event",
  "event_added",
  "event_deleted",
  "event_update",
  "location_alert",
  "app_opened",
  "mood_update",
  "general",
]);

/** Remote device-control commands that only a linked caregiver may send. */
export const CAREGIVER_ONLY_TYPES = new Set<string>([
  "schedule_alarm",
  "cancel_alarm",
  "sync_schedules",
  "sync_geofence",
  "remove_geofence",
]);

/**
 * Alert types that only a linked care receiver may send to their caregiver.
 * Note: task_added, task_deleted, event_added, and event_deleted remain
 * bidirectional because BOTH receivers and caregivers create/delete them.
 */
export const RECEIVER_ONLY_TYPES = new Set<string>([
  "sos",
  "alarm_snoozed",
  "alarm_dismissed",
  "alarm_missed",
  "location_alert",
  "mood_update",
  "app_opened",
  "task_completed",
]);

const ALLOWED_TOP_LEVEL_KEYS = new Set<string>([
  "receiverId",
  "receiverIds",
  "data",
  "notification",
]);

const MAX_RAW_BODY_BYTES = 16_384;
const MAX_BATCH_RECIPIENTS = 20;
const BATCH_CONCURRENCY = 5;
const RATE_LIMIT_WINDOW_MS = 60_000;
const RATE_LIMIT_MAX_REQUESTS = 30;
const RATE_LIMIT_MAX_SOS = 15;
const rateBuckets = new Map<string, number[]>();

export function resetRateLimitsForTesting(): void {
  rateBuckets.clear();
}

function checkRateLimit(key: string, maxRequests: number, nowMs = Date.now()): boolean {
  const cutoff = nowMs - RATE_LIMIT_WINDOW_MS;
  const recent = (rateBuckets.get(key) ?? []).filter((t) => t > cutoff);
  if (recent.length >= maxRequests) {
    rateBuckets.set(key, recent);
    return false;
  }
  recent.push(nowMs);
  rateBuckets.set(key, recent);
  if (rateBuckets.size > 2000) {
    for (const [k, list] of rateBuckets) {
      const kept = list.filter((t) => t > cutoff);
      if (kept.length === 0) rateBuckets.delete(k);
      else rateBuckets.set(k, kept);
    }
  }
  return true;
}

const MAX_DATA_KEYS = 32;
const MAX_DATA_VALUE_LEN = 1024;
const MAX_TOTAL_DATA_BYTES = 3800; // safely below FCM 4KB data limit
const MAX_TITLE_LEN = 200;
const MAX_BODY_LEN = 1000;

export interface CareLinkRelation {
  isCaregiverToReceiver: boolean;
  isReceiverToCaregiver: boolean;
}

export interface SendFcmDeps {
  verifyUser: (jwt: string) => Promise<{ id: string } | null>;
  getCareLinkRelation: (
    callerId: string,
    targetId: string,
  ) => Promise<CareLinkRelation>;
  getCareLinkRelations?: (
    callerId: string,
    targetIds: string[],
  ) => Promise<Record<string, CareLinkRelation>>;
  getRecipientFcmToken: (targetId: string) => Promise<string | null>;
  getRecipientFcmTokens?: (targetIds: string[]) => Promise<Record<string, string | null>>;
  pruneDeadToken?: (userId: string, token: string) => Promise<void>;
  getOAuthToken: () => Promise<{ accessToken: string; projectId: string }>;
  sendFcm: (params: FcmSendParams) => Promise<void>;
}

function selectChannelId(type: string): string {
  switch (type) {
    case "sos":
    case "alarm_missed":
      return "alarm_channel_v2";
    case "chat":
      return "chat_channel";
    case "location_alert":
    case "mood_update":
    case "event_update":
    case "alarm_snoozed":
    case "alarm_dismissed":
    case "task_completed":
      return "update_channel";
    default:
      return "default_channel";
  }
}

function isAuthorizedForType(type: string, rel: CareLinkRelation | undefined): boolean {
  if (!rel) return false;
  const isLinked = rel.isCaregiverToReceiver || rel.isReceiverToCaregiver;
  if (!isLinked) return false;
  if (CAREGIVER_ONLY_TYPES.has(type) && !rel.isCaregiverToReceiver) return false;
  if (RECEIVER_ONLY_TYPES.has(type) && !rel.isReceiverToCaregiver) return false;
  return true;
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

function validateDataPayload(
  rawData: unknown,
): { ok: true; data: Record<string, string>; type: string } | { ok: false; error: string } {
  if (!rawData || typeof rawData !== "object" || Array.isArray(rawData)) {
    return { ok: false, error: "Invalid data payload" };
  }

  const entries = Object.entries(rawData as Record<string, unknown>);
  if (entries.length === 0 || entries.length > MAX_DATA_KEYS) {
    return { ok: false, error: "Invalid data payload size" };
  }

  const data: Record<string, string> = {};
  let totalBytes = 0;
  const encoder = new TextEncoder();

  for (const [key, value] of entries) {
    if (!key || key.length > 64 || !/^[a-zA-Z0-9_]+$/.test(key)) {
      return { ok: false, error: "Invalid data key" };
    }
    if (typeof value !== "string") {
      return { ok: false, error: "Data values must be strings" };
    }
    if (value.length > MAX_DATA_VALUE_LEN) {
      return { ok: false, error: "Data value exceeds maximum length" };
    }
    totalBytes += encoder.encode(key).byteLength + encoder.encode(value).byteLength;
    if (totalBytes > MAX_TOTAL_DATA_BYTES) {
      return { ok: false, error: "Data payload exceeds maximum size" };
    }
    data[key] = value;
  }

  const type = data.type;
  if (!type || !ALLOWED_FCM_TYPES.has(type)) {
    return { ok: false, error: "Unsupported notification type" };
  }

  return { ok: true, data, type };
}

function validateNotificationPayload(
  rawNotification: unknown,
): { ok: true; notification?: { title?: string; body?: string } } | { ok: false; error: string } {
  if (rawNotification === undefined || rawNotification === null) {
    return { ok: true };
  }
  if (typeof rawNotification !== "object" || Array.isArray(rawNotification)) {
    return { ok: false, error: "Invalid notification payload" };
  }
  const obj = rawNotification as Record<string, unknown>;
  const title = obj.title;
  const body = obj.body;

  if (title !== undefined && (typeof title !== "string" || title.length > MAX_TITLE_LEN)) {
    return { ok: false, error: "Invalid notification title" };
  }
  if (body !== undefined && (typeof body !== "string" || body.length > MAX_BODY_LEN)) {
    return { ok: false, error: "Invalid notification body" };
  }

  if (title === undefined && body === undefined) {
    return { ok: true };
  }
  return {
    ok: true,
    notification: {
      ...(typeof title === "string" ? { title } : {}),
      ...(typeof body === "string" ? { body } : {}),
    },
  };
}

export function createSendFcmHandler(deps: SendFcmDeps) {
  return async (req: Request): Promise<Response> => {
    const preflight = handleCorsPreflight(req);
    if (preflight) return preflight;

    if (req.method !== "POST") {
      return jsonResponse({ error: "Method not allowed" }, 405);
    }

    const token = extractBearerToken(req);
    if (!token) {
      return jsonResponse({ error: "Unauthorized" }, 401);
    }

    let caller: { id: string } | null = null;
    try {
      caller = await deps.verifyUser(token);
    } catch {
      logStructured({
        fn: "send-fcm",
        event: "token_verification_error",
        level: "warn",
        status: 401,
      });
      return jsonResponse({ error: "Unauthorized" }, 401);
    }

    if (!caller?.id) {
      return jsonResponse({ error: "Unauthorized" }, 401);
    }

    let body: Record<string, unknown>;
    try {
      const contentLength = Number(req.headers.get("content-length") ?? "0");
      if (Number.isFinite(contentLength) && contentLength > MAX_RAW_BODY_BYTES) {
        return jsonResponse({ error: "Payload too large" }, 413);
      }
      const rawText = await req.text();
      if (new TextEncoder().encode(rawText).byteLength > MAX_RAW_BODY_BYTES) {
        return jsonResponse({ error: "Payload too large" }, 413);
      }
      const parsed = JSON.parse(rawText);
      if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) {
        return jsonResponse({ error: "Invalid request body" }, 400);
      }
      body = parsed as Record<string, unknown>;
      for (const k of Object.keys(body)) {
        if (!ALLOWED_TOP_LEVEL_KEYS.has(k)) {
          return jsonResponse({ error: "Unexpected request field" }, 400);
        }
      }
    } catch {
      return jsonResponse({ error: "Invalid JSON body" }, 400);
    }

    const hasSingle = body.receiverId !== undefined;
    const hasBatch = body.receiverIds !== undefined;
    if (hasSingle === hasBatch) {
      return jsonResponse({ error: "Provide either receiverId or receiverIds" }, 400);
    }

    let isBatchMode = false;
    let targetIds: string[] = [];
    if (hasSingle) {
      if (!isValidUuid(body.receiverId)) {
        return jsonResponse({ error: "Invalid receiverId" }, 400);
      }
      if (body.receiverId === caller.id) {
        return jsonResponse({ error: "Forbidden" }, 403);
      }
      targetIds = [body.receiverId];
    } else {
      isBatchMode = true;
      if (!Array.isArray(body.receiverIds) || body.receiverIds.length === 0) {
        return jsonResponse({ error: "Invalid receiverIds" }, 400);
      }
      const deduped = new Set<string>();
      for (const rawId of body.receiverIds) {
        if (!isValidUuid(rawId)) {
          return jsonResponse({ error: "Invalid receiverIds entry" }, 400);
        }
        if (rawId === caller.id) {
          return jsonResponse({ error: "Forbidden" }, 403);
        }
        deduped.add(rawId);
      }
      if (deduped.size > MAX_BATCH_RECIPIENTS) {
        return jsonResponse({ error: `Maximum ${MAX_BATCH_RECIPIENTS} recipients per batch` }, 400);
      }
      targetIds = Array.from(deduped);
    }

    const validatedData = validateDataPayload(body.data);
    if (!validatedData.ok) {
      return jsonResponse({ error: validatedData.error }, 400);
    }

    const validatedNotification = validateNotificationPayload(body.notification);
    if (!validatedNotification.ok) {
      return jsonResponse({ error: validatedNotification.error }, 400);
    }

    // Rate limit BEFORE database lookups (caller JWT already verified).
    if (!checkRateLimit(`all:${caller.id}`, RATE_LIMIT_MAX_REQUESTS)) {
      return jsonResponse({ error: "Too many requests" }, 429);
    }
    if (
      validatedData.type === "sos" &&
      !checkRateLimit(`sos:${caller.id}`, RATE_LIMIT_MAX_SOS)
    ) {
      return jsonResponse({ error: "Too many SOS notifications" }, 429);
    }

    const isSyncHint = validatedData.type === "sync_schedules";
    const isSos = validatedData.type === "sos";
    // Send SOS and sync_schedules as data-only so Android always invokes
    // MyFirebaseMessagingService.onMessageReceived() even when killed/locked.
    const isDataOnly = isSyncHint || isSos;
    const channelId = selectChannelId(validatedData.type);

    const buildOutboundData = (targetId: string): Record<string, string> => {
      const outbound: Record<string, string> = {
        ...validatedData.data,
        // Server-bind target_user_id so Android verifies the push matches the signed-in account.
        target_user_id: targetId,
      };
      // Server-bind sender_id whenever present (never trust client-supplied sender_id).
      if ("sender_id" in outbound) {
        outbound.sender_id = caller!.id;
      }
      // Bind command identity fields to the verified caller and target.
      if (CAREGIVER_ONLY_TYPES.has(validatedData.type)) {
        outbound.receiver_id = targetId;
        outbound.caregiver_id = caller!.id;
      }
      // Always bind explicit channel_id inside data so native fallbacks never
      // accidentally use default_notification_channel_id = "alarm_channel".
      if (!outbound.channel_id) {
        outbound.channel_id = channelId;
      }
      return outbound;
    };

    try {
      // ---------------------- Single Recipient Mode (Legacy) ----------------------
      if (!isBatchMode) {
        const receiverId = targetIds[0];
        const relation = await deps.getCareLinkRelation(caller.id, receiverId);
        if (!isAuthorizedForType(validatedData.type, relation)) {
          return jsonResponse({ error: "Forbidden" }, 403);
        }

        const fcmToken = await deps.getRecipientFcmToken(receiverId);
        if (!fcmToken) {
          logStructured({
            fn: "send-fcm",
            event: "recipient_token_missing",
            level: isSos ? "error" : "warn",
            status: 404,
            meta: { type: validatedData.type },
          });
          if (isSos) {
            await sendOpsAlert({
              fn: "send-fcm",
              severity: "critical",
              event: "sos_recipient_token_missing",
              summary: "SOS push could not be sent: caregiver has no registered FCM token",
            });
          }
          return jsonResponse(
            { error: "Recipient has no registered device token" },
            404,
          );
        }

        const { accessToken, projectId } = await deps.getOAuthToken();
        try {
          await deps.sendFcm({
            accessToken,
            projectId,
            fcmToken,
            data: buildOutboundData(receiverId),
            notification: isDataOnly ? undefined : validatedNotification.notification,
            channelId,
            ttl: isSyncHint ? "86400s" : (isSos ? "300s" : undefined),
            collapseKey: isSyncHint ? "schedule_sync" : undefined,
          });
        } catch (sendErr) {
          const info = extractFcmErrorInfo(sendErr);
          if (info.isUnregistered) {
            if (deps.pruneDeadToken) {
              await deps.pruneDeadToken(receiverId, fcmToken).catch(() => {});
            }
            logStructured({
              fn: "send-fcm",
              event: "dead_token_pruned",
              level: "warn",
              meta: { type: validatedData.type },
            });
            return jsonResponse({ error: "Recipient device token is no longer valid" }, 410);
          }
          throw sendErr;
        }

        logStructured({
          fn: "send-fcm",
          event: "fcm_dispatched",
          status: 200,
          meta: { type: validatedData.type },
        });

        return jsonResponse({ success: true }, 200);
      }

      // ----------------------- Batch Recipient Mode (N:M) -----------------------
      const relationsMap: Record<string, CareLinkRelation> = deps.getCareLinkRelations
        ? await deps.getCareLinkRelations(caller.id, targetIds)
        : Object.fromEntries(
          await Promise.all(
            targetIds.map(async (tid) => [
              tid,
              await deps.getCareLinkRelation(caller!.id, tid),
            ]),
          ),
        );

      const authorizedIds: string[] = [];
      const unauthorizedIds: string[] = [];
      for (const tid of targetIds) {
        if (isAuthorizedForType(validatedData.type, relationsMap[tid])) {
          authorizedIds.push(tid);
        } else {
          unauthorizedIds.push(tid);
        }
      }

      if (authorizedIds.length === 0) {
        return jsonResponse({ error: "Forbidden" }, 403);
      }

      const tokensMap: Record<string, string | null> = deps.getRecipientFcmTokens
        ? await deps.getRecipientFcmTokens(authorizedIds)
        : Object.fromEntries(
          await Promise.all(
            authorizedIds.map(async (tid) => [
              tid,
              await deps.getRecipientFcmToken(tid),
            ]),
          ),
        );

      const sendableIds = authorizedIds.filter((tid) => Boolean(tokensMap[tid]));
      const oauth = sendableIds.length > 0 ? await deps.getOAuthToken() : null;

      type RecipientResult = {
        receiverId: string;
        ok: boolean;
        status: "sent" | "forbidden" | "no_token" | "unregistered" | "failed";
        errorCode?: string;
      };

      const sendResults = await runWithConcurrency<string, RecipientResult>(
        authorizedIds,
        BATCH_CONCURRENCY,
        async (tid): Promise<RecipientResult> => {
          const fcmToken = tokensMap[tid];
          if (!fcmToken || !oauth) {
            return { receiverId: tid, ok: false, status: "no_token" };
          }
          try {
            await deps.sendFcm({
              accessToken: oauth.accessToken,
              projectId: oauth.projectId,
              fcmToken,
              data: buildOutboundData(tid),
              notification: isDataOnly ? undefined : validatedNotification.notification,
              channelId,
              ttl: isSyncHint ? "86400s" : (isSos ? "300s" : undefined),
              collapseKey: isSyncHint ? "schedule_sync" : undefined,
            });
            return { receiverId: tid, ok: true, status: "sent" };
          } catch (sendErr) {
            const info = extractFcmErrorInfo(sendErr);
            if (info.isUnregistered && deps.pruneDeadToken) {
              await deps.pruneDeadToken(tid, fcmToken).catch(() => {});
              return {
                receiverId: tid,
                ok: false,
                status: "unregistered",
                errorCode: "UNREGISTERED",
              };
            }
            return {
              receiverId: tid,
              ok: false,
              status: "failed",
              errorCode: info.errorCode,
            };
          }
        },
      );

      const allResults: RecipientResult[] = [
        ...sendResults,
        ...unauthorizedIds.map((tid): RecipientResult => ({
          receiverId: tid,
          ok: false,
          status: "forbidden",
        })),
      ];

      const sentCount = allResults.filter((r) => r.status === "sent").length;
      const failedCount = allResults.filter((r) => r.status === "failed" || r.status === "unregistered").length;
      const skippedNoTokenCount = allResults.filter((r) => r.status === "no_token").length;
      const allOk = sentCount === targetIds.length;

      logStructured({
        fn: "send-fcm",
        event: "batch_dispatched",
        level: failedCount > 0 || skippedNoTokenCount > 0 ? "warn" : "info",
        status: 200,
        meta: {
          type: validatedData.type,
          requestedCount: targetIds.length,
          sentCount,
          failedCount,
          missingDeviceCount: skippedNoTokenCount,
          forbiddenCount: unauthorizedIds.length,
        },
      });

      if (isSos && sentCount === 0) {
        await sendOpsAlert({
          fn: "send-fcm",
          severity: "critical",
          event: "sos_batch_zero_delivered",
          summary: `SOS batch delivered 0/${targetIds.length} pushes`,
          meta: { sentCount, failedCount, missingDeviceCount: skippedNoTokenCount },
        });
      }

      return jsonResponse(
        {
          success: allOk,
          sentCount,
          failedCount,
          skippedNoTokenCount,
          results: allResults,
        },
        200,
      );
    } catch (err) {
      const info = extractFcmErrorInfo(err);
      logStructured({
        fn: "send-fcm",
        event: "dispatch_failed",
        level: "error",
        status: 500,
        errorCode: info.errorCode,
        meta: { type: validatedData.type },
      });
      await sendOpsAlert({
        fn: "send-fcm",
        severity: isSos ? "critical" : "warning",
        event: isSos ? "sos_dispatch_failed" : "fcm_dispatch_failed",
        summary: `FCM dispatch failed (HTTP 500, ${info.errorCode}) for type=${validatedData.type}`,
        meta: { type: validatedData.type, errorCode: info.errorCode },
      });
      return jsonResponse({ error: "Failed to dispatch notification" }, 500);
    }
  };
}

function createDefaultHandler() {
  const getSupabaseAdmin = () => {
    const supabaseUrl = Deno.env.get("SUPABASE_URL");
    const serviceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
    if (!supabaseUrl || !serviceRoleKey) {
      throw new Error("Missing Supabase environment variables");
    }
    return createClient(supabaseUrl, serviceRoleKey);
  };

  return createSendFcmHandler({
    verifyUser: async (jwt: string) => {
      const supabase = getSupabaseAdmin();
      const { data, error } = await supabase.auth.getUser(jwt);
      if (error || !data?.user) return null;
      return { id: data.user.id };
    },
    getCareLinkRelation: async (callerId: string, targetId: string) => {
      const supabase = getSupabaseAdmin();
      const { data, error } = await supabase
        .from("care_links")
        .select("caregiver_id, receiver_id")
        .or(
          `and(caregiver_id.eq.${callerId},receiver_id.eq.${targetId}),and(caregiver_id.eq.${targetId},receiver_id.eq.${callerId})`,
        );

      if (error) {
        throw new Error("Failed to verify care link");
      }

      const rows = data ?? [];
      return {
        isCaregiverToReceiver: rows.some(
          (r) => r.caregiver_id === callerId && r.receiver_id === targetId,
        ),
        isReceiverToCaregiver: rows.some(
          (r) => r.caregiver_id === targetId && r.receiver_id === callerId,
        ),
      };
    },
    getCareLinkRelations: async (callerId: string, targetIds: string[]) => {
      const supabase = getSupabaseAdmin();
      const { data, error } = await supabase
        .from("care_links")
        .select("caregiver_id, receiver_id")
        .or(`caregiver_id.eq.${callerId},receiver_id.eq.${callerId}`);

      if (error) {
        throw new Error("Failed to verify care links");
      }

      const rows = data ?? [];
      const map: Record<string, CareLinkRelation> = {};
      for (const tid of targetIds) {
        map[tid] = {
          isCaregiverToReceiver: rows.some(
            (r) => r.caregiver_id === callerId && r.receiver_id === tid,
          ),
          isReceiverToCaregiver: rows.some(
            (r) => r.caregiver_id === tid && r.receiver_id === callerId,
          ),
        };
      }
      return map;
    },
    getRecipientFcmToken: async (targetId: string) => {
      const supabase = getSupabaseAdmin();
      const { data, error } = await supabase
        .from("users")
        .select("fcm_token")
        .eq("id", targetId)
        .maybeSingle();

      if (error) {
        throw new Error("Failed to resolve recipient");
      }
      const token = data?.fcm_token;
      return typeof token === "string" && token.length > 0 ? token : null;
    },
    getRecipientFcmTokens: async (targetIds: string[]) => {
      const supabase = getSupabaseAdmin();
      const { data, error } = await supabase
        .from("users")
        .select("id, fcm_token")
        .in("id", targetIds);

      if (error) {
        throw new Error("Failed to resolve recipients");
      }
      const map: Record<string, string | null> = {};
      for (const tid of targetIds) map[tid] = null;
      for (const row of data ?? []) {
        const id = typeof row.id === "string" ? row.id : "";
        const tok = typeof row.fcm_token === "string" && row.fcm_token.length > 0
          ? row.fcm_token
          : null;
        if (id) map[id] = tok;
      }
      return map;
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
          fn: "send-fcm",
          event: "prune_dead_token_rpc_error",
          level: "warn",
          errorCode: error.code ?? "rpc_error",
        });
      }
    },
    getOAuthToken: () => getGoogleOAuthToken(),
    sendFcm: (params) => sendFcmMessage(params),
  });
}

if (import.meta.main) {
  Deno.serve(createDefaultHandler());
}
