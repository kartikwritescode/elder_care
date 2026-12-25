import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "npm:@supabase/supabase-js@2";
import { extractBearerToken } from "../_shared/auth.ts";
import { handleCorsPreflight, jsonResponse } from "../_shared/cors.ts";
import { logStructured, sendOpsAlert } from "../_shared/logger.ts";
import { extractPublicIdForCloud, signCloudinaryParams } from "../cloudinary-sign/index.ts";

// ============================================================================
// Delete Account Edge Function (REL-08 Play Store / DPDP Compliance)
//
// Phase 2 Hardening:
//   - Per-user rate limit (3/min) preventing repeated delete abuse
//   - Explicit cleanup of dose_logs, device_alarm_health, alarm_instances.caregiver_id,
//     care_link_invites.redeemed_by, and task_completions by task_id (even when
//     task_completions has no user_id column!)
//   - Removes explicit hard-delete of user_consents (DPDP >= 1yr retention note;
//     NOTE: FK user_consents.user_id currently has ON DELETE CASCADE so deleting
//     public.users / auth.users still cascades until a future schema change
//     anonymizes user_consents.user_id to nullable/hashed!)
//   - AbortController 5s timeouts + next_cursor pagination (up to 5 pages) for
//     Cloudinary Admin DELETE
// ============================================================================

const RATE_LIMIT_WINDOW_MS = 60_000;
const RATE_LIMIT_MAX_DELETES = 3;
const CLOUDINARY_TIMEOUT_MS = 5_000;
const CLOUDINARY_MAX_DELETE_PAGES = 5;
const deleteRateBuckets = new Map<string, number[]>();

export function resetDeleteRateLimitsForTesting(): void {
  deleteRateBuckets.clear();
}

function checkDeleteRateLimit(userId: string, nowMs = Date.now()): boolean {
  const cutoff = nowMs - RATE_LIMIT_WINDOW_MS;
  const recent = (deleteRateBuckets.get(userId) ?? []).filter((t) => t > cutoff);
  if (recent.length >= RATE_LIMIT_MAX_DELETES) {
    deleteRateBuckets.set(userId, recent);
    return false;
  }
  recent.push(nowMs);
  deleteRateBuckets.set(userId, recent);
  if (deleteRateBuckets.size > 1000) {
    for (const [k, list] of deleteRateBuckets) {
      const kept = list.filter((t) => t > cutoff);
      if (kept.length === 0) deleteRateBuckets.delete(k);
      else deleteRateBuckets.set(k, kept);
    }
  }
  return true;
}

async function fetchWithTimeout(
  url: string,
  init: RequestInit,
  timeoutMs = CLOUDINARY_TIMEOUT_MS,
  fetchFn: typeof fetch = fetch,
): Promise<Response> {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), timeoutMs);
  try {
    return await fetchFn(url, { ...init, signal: controller.signal });
  } finally {
    clearTimeout(timer);
  }
}

export async function deleteCloudinaryAssetsForUser(params: {
  userId: string;
  legacyProfileImageUrl?: string | null;
  cloudName: string;
  apiKey: string;
  apiSecret: string;
  fetchFn?: typeof fetch;
  maxPages?: number;
}): Promise<{ pagesDeleted: number; legacyDeleted: boolean }> {
  const {
    userId,
    legacyProfileImageUrl,
    cloudName,
    apiKey,
    apiSecret,
    fetchFn = fetch,
    maxPages = CLOUDINARY_MAX_DELETE_PAGES,
  } = params;

  const prefix = encodeURIComponent(`elder_care/avatars/${userId}/`);
  const auth = btoa(`${apiKey}:${apiSecret}`);
  let nextCursor: string | undefined;
  let pagesDeleted = 0;

  for (let page = 0; page < maxPages; page++) {
    const cursorParam = nextCursor ? `&next_cursor=${encodeURIComponent(nextCursor)}` : "";
    const res = await fetchWithTimeout(
      `https://api.cloudinary.com/v1_1/${encodeURIComponent(cloudName)}/resources/image/upload?prefix=${prefix}${cursorParam}`,
      {
        method: "DELETE",
        headers: { Authorization: `Basic ${auth}` },
      },
      CLOUDINARY_TIMEOUT_MS,
      fetchFn,
    );
    if (!res.ok) {
      throw new Error(`Cloudinary prefix cleanup failed (${res.status})`);
    }
    pagesDeleted++;
    const body = await res.json().catch(() => ({})) as {
      next_cursor?: string;
      partial?: boolean;
    };
    if (typeof body?.next_cursor === "string" && body.next_cursor.length > 0) {
      nextCursor = body.next_cursor;
    } else {
      break;
    }
  }

  let legacyDeleted = false;
  const legacyPublicId = extractPublicIdForCloud(legacyProfileImageUrl, cloudName);
  if (legacyPublicId && !legacyPublicId.startsWith(`elder_care/avatars/${userId}/`)) {
    const timestamp = Math.floor(Date.now() / 1000);
    const signature = await signCloudinaryParams(
      { public_id: legacyPublicId, timestamp },
      apiSecret,
    );
    const form = new URLSearchParams({
      public_id: legacyPublicId,
      api_key: apiKey,
      timestamp: String(timestamp),
      signature,
    });
    const destroyRes = await fetchWithTimeout(
      `https://api.cloudinary.com/v1_1/${encodeURIComponent(cloudName)}/image/destroy`,
      { method: "POST", body: form },
      CLOUDINARY_TIMEOUT_MS,
      fetchFn,
    );
    if (!destroyRes.ok) {
      throw new Error(`Cloudinary legacy cleanup failed (${destroyRes.status})`);
    }
    legacyDeleted = true;
  }

  return { pagesDeleted, legacyDeleted };
}

/**
 * Deletes rows in `task_completions` belonging to a user's tasks without
 * relying on a potentially nonexistent `task_completions.user_id` column.
 */
export async function deleteTaskCompletionsForTasks(
  taskIds: Array<string | number>,
  deleteByTaskIds: (ids: Array<string | number>) => Promise<{ error: { code?: string } | null }>,
): Promise<void> {
  if (taskIds.length === 0) return;
  const { error } = await deleteByTaskIds(taskIds);
  if (error && !isMissingTableOrColError(error)) {
    throw new Error(`task_completions cleanup failed (${error.code ?? "db_error"})`);
  }
}

export interface DeleteAccountDeps {
  verifyUser: (jwt: string) => Promise<{ id: string } | null>;
  getProfileImageUrl?: (userId: string) => Promise<string | null>;
  deleteUserData: (userId: string) => Promise<void>;
  deleteExternalAssets?: (
    userId: string,
    legacyProfileImageUrl?: string | null,
  ) => Promise<void>;
  deleteAuthUser: (userId: string) => Promise<void>;
  alert?: (summary: string, errorCode: string) => Promise<void>;
}

export function createDeleteAccountHandler(deps: DeleteAccountDeps) {
  return async (req: Request): Promise<Response> => {
    const preflight = handleCorsPreflight(req);
    if (preflight) return preflight;

    if (req.method !== "POST" && req.method !== "DELETE") {
      return jsonResponse({ error: "Method not allowed" }, 405);
    }

    const token = extractBearerToken(req);
    if (!token) {
      return jsonResponse({ error: "Unauthorized" }, 401);
    }

    let user: { id: string } | null = null;
    try {
      user = await deps.verifyUser(token);
    } catch {
      logStructured({
        fn: "delete-account",
        event: "token_verification_failed",
        level: "warn",
        status: 401,
      });
      return jsonResponse({ error: "Unauthorized" }, 401);
    }

    if (!user?.id) {
      return jsonResponse({ error: "Unauthorized" }, 401);
    }

    if (!checkDeleteRateLimit(user.id)) {
      return jsonResponse({ error: "Too many requests" }, 429);
    }

    try {
      const legacyAvatarUrl = deps.getProfileImageUrl
        ? await deps.getProfileImageUrl(user.id).catch(() => null)
        : null;

      await deps.deleteUserData(user.id);

      let assetCleanupWarning = false;
      if (deps.deleteExternalAssets) {
        await deps.deleteExternalAssets(user.id, legacyAvatarUrl).catch(() => {
          assetCleanupWarning = true;
          logStructured({
            fn: "delete-account",
            event: "external_asset_cleanup_failed",
            level: "warn",
          });
        });
      }

      await deps.deleteAuthUser(user.id);

      logStructured({
        fn: "delete-account",
        event: "account_deleted",
        status: 200,
        meta: { assetCleanupWarning },
      });

      if (assetCleanupWarning) {
        await (deps.alert
          ? deps.alert("Account deleted but Cloudinary asset cleanup failed", "cloudinary_cleanup_failed")
          : sendOpsAlert({
              fn: "delete-account",
              severity: "warning",
              event: "cloudinary_cleanup_failed",
              summary: "Account deleted but Cloudinary asset cleanup failed",
            }));
      }

      return jsonResponse({ success: true, assetCleanupWarning }, 200);
    } catch {
      logStructured({
        fn: "delete-account",
        event: "deletion_failed",
        level: "error",
        status: 500,
      });
      await (deps.alert
        ? deps.alert("Account deletion failed", "delete_account_500")
        : sendOpsAlert({
            fn: "delete-account",
            severity: "critical",
            event: "deletion_failed",
            summary: "Account deletion request returned HTTP 500",
          }));
      return jsonResponse({ error: "Failed to delete account" }, 500);
    }
  };
}

function isMissingTableOrColError(err: { code?: string } | null): boolean {
  if (!err?.code) return false;
  // 42P01 = undefined_table, PGRST205 = table not in schema cache, 42703 = undefined_column
  return err.code === "42P01" || err.code === "PGRST205" || err.code === "42703";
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

  return createDeleteAccountHandler({
    verifyUser: async (jwt: string) => {
      const supabase = getSupabaseAdmin();
      const { data, error } = await supabase.auth.getUser(jwt);
      if (error || !data?.user) return null;
      return { id: data.user.id };
    },
    getProfileImageUrl: async (userId: string) => {
      const supabase = getSupabaseAdmin();
      const { data } = await supabase
        .from("users")
        .select("profile_image")
        .eq("id", userId)
        .maybeSingle();
      return typeof data?.profile_image === "string" ? data.profile_image : null;
    },
    deleteUserData: async (userId: string) => {
      const supabase = getSupabaseAdmin();

      // Lookup chats and tasks BEFORE deleting so orphaned chats and
      // task_completions (which may lack a user_id column) are purged cleanly.
      let userChatIds: string[] = [];
      let userTaskIds: Array<string | number> = [];
      const [memberLookup, taskLookup] = await Promise.all([
        supabase.from("chat_members").select("chat_id").eq("user_id", userId),
        supabase.from("tasks").select("id").eq("receiver_id", userId),
      ]);
      if (!memberLookup.error && Array.isArray(memberLookup.data)) {
        userChatIds = memberLookup.data
          .map((row) => String(row.chat_id ?? ""))
          .filter(Boolean);
      }
      if (!taskLookup.error && Array.isArray(taskLookup.data)) {
        userTaskIds = taskLookup.data
          .map((row) => row.id)
          .filter((id): id is string | number => id !== null && id !== undefined);
      }

      // Delete task_completions by task_id BEFORE deleting tasks.
      await deleteTaskCompletionsForTasks(userTaskIds, async (ids) =>
        await supabase.from("task_completions").delete().in("task_id", ids)
      );

      const cleanups = [
        supabase
          .from("care_links")
          .delete()
          .or(`caregiver_id.eq.${userId},receiver_id.eq.${userId}`),
        supabase
          .from("care_connections")
          .delete()
          .or(`caregiver_id.eq.${userId},receiver_id.eq.${userId}`),
        supabase
          .from("care_link_consents")
          .delete()
          .or(`caregiver_id.eq.${userId},receiver_id.eq.${userId}`),
        supabase.from("care_link_invites").update({ redeemed_by: null }).eq("redeemed_by", userId),
        supabase.from("care_link_invites").delete().eq("receiver_id", userId),
        supabase.from("care_link_redeem_attempts").delete().eq("caller_id", userId),
        // DPDP retention note: we do NOT explicitly delete public.user_consents
        // here (20261221030000 specifies >= 1 year legal retention). Note that the
        // existing FK `user_consents.user_id REFERENCES users(id) ON DELETE CASCADE`
        // will still cascade when public.users is deleted below until a future
        // schema migration switches it to a nullable/anonymized user hash.
        supabase.from("messages").delete().eq("sender_id", userId),
        supabase.from("chat_members").delete().eq("user_id", userId),
        supabase.from("task_completions").delete().eq("user_id", userId),
        supabase.from("dose_logs").update({ caregiver_id: null }).eq("caregiver_id", userId),
        supabase.from("dose_logs").delete().eq("receiver_id", userId),
        supabase.from("device_alarm_health").delete().eq("user_id", userId),
        supabase.from("user_locations").delete().eq("user_id", userId),
        supabase.from("locations").delete().eq("user_id", userId),
        supabase.from("device_status").delete().eq("user_id", userId),
        supabase.from("steps_data").delete().eq("user_id", userId),
        supabase.from("mood_tracking").delete().eq("user_id", userId),
        supabase.from("health_vitals").delete().eq("user_id", userId),
        supabase.from("sos_alerts").delete().eq("user_id", userId),
        supabase.from("geofences").delete().eq("receiver_id", userId),
        supabase.from("geofences").update({ caregiver_id: null }).eq("caregiver_id", userId),
        supabase.from("alarm_instances").delete().eq("receiver_id", userId),
        supabase.from("alarm_instances").update({ caregiver_id: null }).eq("caregiver_id", userId),
        supabase.from("events").delete().eq("receiver_id", userId),
        supabase.from("tasks").delete().eq("receiver_id", userId),
        supabase.from("appointments").delete().eq("user_id", userId),
      ];
      const results = await Promise.all(cleanups);
      for (const r of results) {
        if (r.error && !isMissingTableOrColError(r.error)) {
          throw new Error(`User data cleanup failed (${r.error.code ?? "db_error"})`);
        }
      }

      if (userChatIds.length > 0) {
        for (const chatId of userChatIds) {
          const { count } = await supabase
            .from("chat_members")
            .select("chat_id", { count: "exact", head: true })
            .eq("chat_id", chatId);
          if ((count ?? 0) === 0) {
            await supabase.from("messages").delete().eq("chat_id", chatId);
            await supabase.from("chats").delete().eq("id", chatId);
          }
        }
      }

      const { error: userErr } = await supabase
        .from("users")
        .delete()
        .eq("id", userId);
      if (userErr) {
        throw new Error(`Profile deletion failed (${userErr.code ?? "db_error"})`);
      }
    },
    deleteExternalAssets: async (userId: string, legacyProfileImageUrl?: string | null) => {
      const cloudName = Deno.env.get("CLOUDINARY_CLOUD_NAME");
      const apiKey = Deno.env.get("CLOUDINARY_API_KEY");
      const apiSecret = Deno.env.get("CLOUDINARY_API_SECRET");
      if (!cloudName || !apiKey || !apiSecret) {
        throw new Error("Cloudinary secrets not configured");
      }
      await deleteCloudinaryAssetsForUser({
        userId,
        legacyProfileImageUrl,
        cloudName,
        apiKey,
        apiSecret,
      });
    },
    deleteAuthUser: async (userId: string) => {
      const supabase = getSupabaseAdmin();
      const { error } = await supabase.auth.admin.deleteUser(userId);
      if (error) {
        throw new Error("Auth user deletion failed");
      }
    },
  });
}

if (import.meta.main) {
  Deno.serve(createDefaultHandler());
}
