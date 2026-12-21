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
      // Remove explicit user-scoped rows first in case any FK lacks ON DELETE CASCADE.
      await supabase
        .from("care_links")
        .delete()
        .or(`caregiver_id.eq.${userId},receiver_id.eq.${userId}`);
      await supabase.from("users").delete().eq("id", userId);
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
