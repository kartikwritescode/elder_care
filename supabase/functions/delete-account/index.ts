import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "npm:@supabase/supabase-js@2";
import { extractBearerToken } from "../_shared/auth.ts";
import { handleCorsPreflight, jsonResponse } from "../_shared/cors.ts";

// ============================================================================
// Delete Account Edge Function (EL-024 App Store / Play Store Compliance)
//
// Verifies the caller's Supabase JWT, removes their profile row and associated
// links (cascading per schema FKs), and permanently deletes their Supabase Auth
// user account. Only the authenticated owner may delete their own account.
// ============================================================================

export interface DeleteAccountDeps {
  verifyUser: (jwt: string) => Promise<{ id: string } | null>;
  deleteUserData: (userId: string) => Promise<void>;
  deleteExternalAssets?: (userId: string) => Promise<void>;
  deleteAuthUser: (userId: string) => Promise<void>;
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
    } catch (err) {
      console.error("delete-account: token verification failed:", err);
      return jsonResponse({ error: "Unauthorized" }, 401);
    }

    if (!user?.id) {
      return jsonResponse({ error: "Unauthorized" }, 401);
    }

    try {
      await deps.deleteUserData(user.id);
      if (deps.deleteExternalAssets) {
        await deps.deleteExternalAssets(user.id).catch((err) => {
          console.warn("delete-account: external asset cleanup warning:", err);
        });
      }
      await deps.deleteAuthUser(user.id);
      return jsonResponse({ success: true }, 200);
    } catch (err) {
      console.error("delete-account: deletion error:", err);
      return jsonResponse({ error: "Failed to delete account" }, 500);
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

  return createDeleteAccountHandler({
    verifyUser: async (jwt: string) => {
      const supabase = getSupabaseAdmin();
      const { data, error } = await supabase.auth.getUser(jwt);
      if (error || !data?.user) return null;
      return { id: data.user.id };
    },
    deleteUserData: async (userId: string) => {
      const supabase = getSupabaseAdmin();
      // Explicitly clean linked/user-scoped rows in case any FK lacks ON DELETE CASCADE,
      // and check every error instead of silently swallowing failures.
      const cleanups = [
        supabase
          .from("care_links")
          .delete()
          .or(`caregiver_id.eq.${userId},receiver_id.eq.${userId}`),
        supabase
          .from("care_connections")
          .delete()
          .or(`caregiver_id.eq.${userId},receiver_id.eq.${userId}`),
        supabase.from("user_locations").delete().eq("user_id", userId),
        supabase.from("locations").delete().eq("user_id", userId),
        supabase.from("device_status").delete().eq("user_id", userId),
        supabase.from("steps_data").delete().eq("user_id", userId),
        supabase.from("mood_tracking").delete().eq("user_id", userId),
        supabase.from("health_vitals").delete().eq("user_id", userId),
        supabase.from("sos_alerts").delete().eq("user_id", userId),
        supabase.from("geofences").delete().eq("receiver_id", userId),
        supabase.from("alarm_instances").delete().eq("receiver_id", userId),
        supabase.from("events").delete().eq("receiver_id", userId),
        supabase.from("tasks").delete().eq("receiver_id", userId),
        supabase.from("appointments").delete().eq("user_id", userId),
      ];
      const results = await Promise.all(cleanups);
      for (const r of results) {
        // Skip missing-table errors from both Postgres (42P01) and PostgREST (PGRST205).
        if (r.error && r.error.code !== "42P01" && r.error.code !== "PGRST205") {
          throw new Error(`User data cleanup failed: ${r.error.message}`);
        }
      }
      const { error: userErr } = await supabase
        .from("users")
        .delete()
        .eq("id", userId);
      if (userErr) {
        throw new Error(`Profile deletion failed: ${userErr.message}`);
      }
    },
    deleteExternalAssets: async (userId: string) => {
      const cloudName = Deno.env.get("CLOUDINARY_CLOUD_NAME");
      const apiKey = Deno.env.get("CLOUDINARY_API_KEY");
      const apiSecret = Deno.env.get("CLOUDINARY_API_SECRET");
      if (!cloudName || !apiKey || !apiSecret) return;
      const prefix = encodeURIComponent(`elder_care/avatars/${userId}/`);
      const auth = btoa(`${apiKey}:${apiSecret}`);
      const res = await fetch(
        `https://api.cloudinary.com/v1_1/${encodeURIComponent(cloudName)}/resources/image/upload?prefix=${prefix}`,
        {
          method: "DELETE",
          headers: { Authorization: `Basic ${auth}` },
        },
      );
      if (!res.ok) {
        throw new Error(`Cloudinary cleanup failed (${res.status})`);
      }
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
