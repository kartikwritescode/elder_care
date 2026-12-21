import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "npm:@supabase/supabase-js@2";
import { extractBearerToken, isValidUuid } from "../_shared/auth.ts";
import { handleCorsPreflight, jsonResponse } from "../_shared/cors.ts";
import {
  type FcmSendParams,
  getGoogleOAuthToken,
  sendFcmMessage,
} from "../_shared/fcm.ts";

// ============================================================================
// Hardened send-fcm Edge Function (EL-002)
//
// Matches the exact request contract of:
//   - lib/core/services/fcm_service.dart
//   - android/.../GeofenceBroadcastReceiver.kt
//
// Request JSON:
//   {
//     receiverId: string (UUID),
//     data: Record<string, string> (must include allowlisted `type`),
//     notification?: { title?: string, body?: string }
//   }
// ============================================================================

export const ALLOWED_FCM_TYPES = new Set<string>([
  "sos",
  "schedule_alarm",
  "cancel_alarm",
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
  "sync_geofence",
  "remove_geofence",
]);

/** Alert types that only a linked care receiver may send to their caregiver. */
export const RECEIVER_ONLY_TYPES = new Set<string>([
  "sos",
]);

const ALLOWED_TOP_LEVEL_KEYS = new Set<string>([
  "receiverId",
  "data",
  "notification",
]);

const MAX_RAW_BODY_BYTES = 16_384;
const RATE_LIMIT_WINDOW_MS = 60_000;
const RATE_LIMIT_MAX_REQUESTS = 30;
const RATE_LIMIT_MAX_SOS = 6;
const rateBuckets = new Map<string, number[]>();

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
  getRecipientFcmToken: (targetId: string) => Promise<string | null>;
  getOAuthToken: () => Promise<{ accessToken: string; projectId: string }>;
  sendFcm: (params: FcmSendParams) => Promise<void>;
}

function selectChannelId(type: string): string {
  switch (type) {
    case "sos":
      return "alarm_channel";
    case "chat":
      return "chat_channel";
    case "location_alert":
    case "mood_update":
    case "event_update":
      return "update_channel";
    default:
      return "default_channel";
  }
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
    } catch (err) {
      console.error("send-fcm: token verification error:", err);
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

    const receiverId = body.receiverId;
    if (!isValidUuid(receiverId)) {
      return jsonResponse({ error: "Invalid receiverId" }, 400);
    }

    if (receiverId === caller.id) {
      return jsonResponse({ error: "Forbidden" }, 403);
    }

    const validatedData = validateDataPayload(body.data);
    if (!validatedData.ok) {
      return jsonResponse({ error: validatedData.error }, 400);
    }

    const validatedNotification = validateNotificationPayload(body.notification);
    if (!validatedNotification.ok) {
      return jsonResponse({ error: validatedNotification.error }, 400);
    }

    try {
      // Enforce caller-to-receiver relationship via care_links.
      const relation = await deps.getCareLinkRelation(caller.id, receiverId);
      const isLinked =
        relation.isCaregiverToReceiver || relation.isReceiverToCaregiver;

      if (!isLinked) {
        return jsonResponse({ error: "Forbidden" }, 403);
      }

      if (
        CAREGIVER_ONLY_TYPES.has(validatedData.type) &&
        !relation.isCaregiverToReceiver
      ) {
        return jsonResponse({ error: "Forbidden" }, 403);
      }

      if (
        RECEIVER_ONLY_TYPES.has(validatedData.type) &&
        !relation.isReceiverToCaregiver
      ) {
        return jsonResponse({ error: "Forbidden" }, 403);
      }

      if (!checkRateLimit(`all:${caller.id}`, RATE_LIMIT_MAX_REQUESTS)) {
        return jsonResponse({ error: "Too many requests" }, 429);
      }
      if (
        validatedData.type === "sos" &&
        !checkRateLimit(`sos:${caller.id}`, RATE_LIMIT_MAX_SOS)
      ) {
        return jsonResponse({ error: "Too many SOS notifications" }, 429);
      }

      // Bind command identity fields to the verified caller and target.
      const outboundData: Record<string, string> = { ...validatedData.data };
      if (
        validatedData.type === "sync_geofence" ||
        validatedData.type === "remove_geofence" ||
        validatedData.type === "schedule_alarm" ||
        validatedData.type === "cancel_alarm"
      ) {
        outboundData.receiver_id = receiverId;
        outboundData.caregiver_id = caller.id;
      }

      const fcmToken = await deps.getRecipientFcmToken(receiverId);
      if (!fcmToken) {
        return jsonResponse(
          { error: "Recipient has no registered device token" },
          404,
        );
      }

      const { accessToken, projectId } = await deps.getOAuthToken();
      await deps.sendFcm({
        accessToken,
        projectId,
        fcmToken,
        data: outboundData,
        notification: validatedNotification.notification,
        channelId: selectChannelId(validatedData.type),
      });

      return jsonResponse({ success: true }, 200);
    } catch (err) {
      console.error("send-fcm: internal error:", err);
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
    getOAuthToken: () => getGoogleOAuthToken(),
    sendFcm: (params) => sendFcmMessage(params),
  });
}

if (import.meta.main) {
  Deno.serve(createDefaultHandler());
}
