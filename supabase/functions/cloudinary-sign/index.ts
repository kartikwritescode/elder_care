import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "npm:@supabase/supabase-js@2";
import { extractBearerToken } from "../_shared/auth.ts";
import { handleCorsPreflight, jsonResponse } from "../_shared/cors.ts";
import { logStructured, sendOpsAlert } from "../_shared/logger.ts";

// ============================================================================
// Cloudinary Signed Request Edge Function (EL-001)
//
// Signs user-scoped avatar uploads and verified asset deletions using
// server-side Cloudinary credentials. The client never holds API secrets.
// ============================================================================

const AVATAR_FOLDER_PREFIX = "elder_care/avatars";
const ALLOWED_IMAGE_FORMATS = "jpg,jpeg,png,webp";
const MAX_RAW_BODY_BYTES = 4_096;
const RATE_LIMIT_WINDOW_MS = 60_000;
const RATE_LIMIT_MAX_REQUESTS = 20;
const RATE_LIMIT_SWEEP_THRESHOLD = 500;
export const signRateBuckets = new Map<string, number[]>();

export function sweepExpiredSignBuckets(nowMs = Date.now()): number {
  const cutoff = nowMs - RATE_LIMIT_WINDOW_MS;
  let removed = 0;
  for (const [key, list] of signRateBuckets) {
    const kept = list.filter((t) => t > cutoff);
    if (kept.length === 0) {
      signRateBuckets.delete(key);
      removed++;
    } else if (kept.length !== list.length) {
      signRateBuckets.set(key, kept);
    }
  }
  return removed;
}

function checkSignRateLimit(userId: string, nowMs = Date.now()): boolean {
  const cutoff = nowMs - RATE_LIMIT_WINDOW_MS;
  const recent = (signRateBuckets.get(userId) ?? []).filter((t) => t > cutoff);
  if (recent.length >= RATE_LIMIT_MAX_REQUESTS) {
    signRateBuckets.set(userId, recent);
    return false;
  }
  recent.push(nowMs);
  signRateBuckets.set(userId, recent);
  if (signRateBuckets.size > RATE_LIMIT_SWEEP_THRESHOLD) {
    sweepExpiredSignBuckets(nowMs);
  }
  return true;
}
const SAFE_PUBLIC_ID_SEGMENT = /^[a-zA-Z0-9_-]{1,80}$/;
const SAFE_PUBLIC_ID_PATH = /^[a-zA-Z0-9_-]+(\/[a-zA-Z0-9_-]+)*$/;

export interface CloudinaryConfig {
  cloudName: string;
  apiKey: string;
  apiSecret: string;
}

export interface CloudinarySignDeps {
  getConfig: () => CloudinaryConfig | null;
  verifyUser: (jwt: string) => Promise<{ id: string } | null>;
  getUserProfileImage: (userId: string) => Promise<string | null>;
  nowSeconds?: () => number;
}

/**
 * Extracts a Cloudinary public_id ONLY if the URL belongs to res.cloudinary.com
 * and the specified cloud name.
 */
export function extractPublicIdForCloud(
  url: string | null | undefined,
  cloudName: string,
): string | null {
  if (!url) return null;
  try {
    const parsed = new URL(url);
    if (parsed.protocol !== "https:" || parsed.host !== "res.cloudinary.com") {
      return null;
    }
    const segments = parsed.pathname.split("/").filter(Boolean);
    if (segments.length < 3 || segments[0] !== cloudName) return null;

    const uploadIdx = segments.indexOf("upload");
    if (uploadIdx === -1 || uploadIdx + 1 >= segments.length) return null;

    const afterUpload = segments.slice(uploadIdx + 1);
    const startIdx = /^v\d+$/.test(afterUpload[0]) ? 1 : 0;
    if (startIdx >= afterUpload.length) return null;

    const path = afterUpload.slice(startIdx).join("/");
    const dotIdx = path.lastIndexOf(".");
    const publicId = dotIdx > 0 ? path.substring(0, dotIdx) : path;
    return isSafePublicId(publicId) ? publicId : null;
  } catch {
    return null;
  }
}

export function isSafePublicId(publicId: string): boolean {
  if (publicId.length === 0 || publicId.length > 200) return false;
  if (publicId.includes("..") || publicId.startsWith("/")) return false;
  return SAFE_PUBLIC_ID_PATH.test(publicId);
}

/**
 * Computes Cloudinary's SHA-1 signature over sorted key=value pairs
 * concatenated with the API secret.
 */
export async function signCloudinaryParams(
  params: Record<string, string | number>,
  apiSecret: string,
): Promise<string> {
  const canonical = Object.keys(params)
    .sort()
    .filter((k) => params[k] !== "" && params[k] !== undefined)
    .map((k) => `${k}=${params[k]}`)
    .join("&");

  const payload = new TextEncoder().encode(`${canonical}${apiSecret}`);
  const digest = await crypto.subtle.digest("SHA-1", payload);
  return Array.from(new Uint8Array(digest))
    .map((b) => b.toString(16).padStart(2, "0"))
    .join("");
}

function isOwnedAsset(
  publicId: string,
  userId: string,
  profileImageUrl: string | null,
  cloudName: string,
): boolean {
  // Primary rule: asset lives under the caller's deterministic folder prefix.
  if (publicId.startsWith(`${AVATAR_FOLDER_PREFIX}/${userId}/`)) {
    return true;
  }

  // Never allow the legacy URL fallback to delete assets inside another user's
  // scoped avatar folder (closes cross-user delete IDOR via editable profile_image).
  if (publicId.startsWith(`${AVATAR_FOLDER_PREFIX}/`)) {
    return false;
  }

  // Legacy migration rule: allow deleting the exact asset currently stored
  // on the caller's own profile_image column.
  const currentPublicId = extractPublicIdForCloud(profileImageUrl, cloudName);
  return currentPublicId !== null && currentPublicId === publicId;
}

export function createCloudinarySignHandler(deps: CloudinarySignDeps) {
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

    let user: { id: string } | null = null;
    try {
      user = await deps.verifyUser(token);
    } catch {
      logStructured({
        fn: "cloudinary-sign",
        event: "token_verification_error",
        level: "warn",
        status: 401,
      });
      return jsonResponse({ error: "Unauthorized" }, 401);
    }

    if (!user?.id) {
      return jsonResponse({ error: "Unauthorized" }, 401);
    }

    const config = deps.getConfig();
    if (!config) {
      logStructured({
        fn: "cloudinary-sign",
        event: "missing_server_config",
        level: "error",
        status: 500,
      });
      await sendOpsAlert({
        fn: "cloudinary-sign",
        severity: "critical",
        event: "missing_server_config",
        summary: "Cloudinary signing secrets are missing",
      });
      return jsonResponse({ error: "Service unavailable" }, 500);
    }

    if (!checkSignRateLimit(user.id)) {
      return jsonResponse({ error: "Too many requests" }, 429);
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
    } catch {
      return jsonResponse({ error: "Invalid JSON body" }, 400);
    }

    const action = body.action;
    const timestamp = (deps.nowSeconds ?? (() => Math.floor(Date.now() / 1000)))();

    try {
      if (action === "upload") {
        // Folder is always server-derived from the verified JWT user ID.
        const folder = `${AVATAR_FOLDER_PREFIX}/${user.id}`;
        const rawPublicId = body.public_id;
        let publicId: string | undefined;

        if (rawPublicId !== undefined && rawPublicId !== null && rawPublicId !== "") {
          if (
            typeof rawPublicId !== "string" ||
            !SAFE_PUBLIC_ID_SEGMENT.test(rawPublicId)
          ) {
            return jsonResponse({ error: "Invalid public_id" }, 400);
          }
          publicId = rawPublicId;
        }

        // Keep params backward-compatible with CloudinaryService.uploadImage();
        // enforce max file size (5 MB) via signed Cloudinary upload preset in console.
        const paramsToSign: Record<string, string | number> = {
          allowed_formats: ALLOWED_IMAGE_FORMATS,
          folder,
          timestamp,
          ...(publicId ? { public_id: publicId } : {}),
        };

        const signature = await signCloudinaryParams(
          paramsToSign,
          config.apiSecret,
        );

        return jsonResponse(
          {
            cloud_name: config.cloudName,
            api_key: config.apiKey,
            timestamp,
            folder,
            allowed_formats: ALLOWED_IMAGE_FORMATS,
            ...(publicId ? { public_id: publicId } : {}),
            signature,
          },
          200,
        );
      }

      if (action === "delete") {
        const publicId = body.public_id;
        if (typeof publicId !== "string" || !isSafePublicId(publicId)) {
          return jsonResponse({ error: "Invalid public_id" }, 400);
        }

        const profileImageUrl = await deps.getUserProfileImage(user.id);
        if (!isOwnedAsset(publicId, user.id, profileImageUrl, config.cloudName)) {
          return jsonResponse({ error: "Forbidden" }, 403);
        }

        const paramsToSign: Record<string, string | number> = {
          public_id: publicId,
          timestamp,
        };
        const signature = await signCloudinaryParams(
          paramsToSign,
          config.apiSecret,
        );

        return jsonResponse(
          {
            cloud_name: config.cloudName,
            api_key: config.apiKey,
            timestamp,
            public_id: publicId,
            signature,
          },
          200,
        );
      }

      return jsonResponse({ error: "Unsupported action" }, 400);
    } catch {
      logStructured({
        fn: "cloudinary-sign",
        event: "internal_error",
        level: "error",
        status: 500,
      });
      return jsonResponse({ error: "Internal server error" }, 500);
    }
  };
}

function createDefaultHandler() {
  const getConfig = (): CloudinaryConfig | null => {
    const cloudName = Deno.env.get("CLOUDINARY_CLOUD_NAME");
    const apiKey = Deno.env.get("CLOUDINARY_API_KEY");
    const apiSecret = Deno.env.get("CLOUDINARY_API_SECRET");
    if (!cloudName || !apiKey || !apiSecret) return null;
    return { cloudName, apiKey, apiSecret };
  };

  const getSupabaseAdmin = () => {
    const supabaseUrl = Deno.env.get("SUPABASE_URL");
    const serviceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
    if (!supabaseUrl || !serviceRoleKey) {
      throw new Error("Missing Supabase environment variables");
    }
    return createClient(supabaseUrl, serviceRoleKey);
  };

  return createCloudinarySignHandler({
    getConfig,
    verifyUser: async (jwt: string) => {
      const supabase = getSupabaseAdmin();
      const { data, error } = await supabase.auth.getUser(jwt);
      if (error || !data?.user) return null;
      return { id: data.user.id };
    },
    getUserProfileImage: async (userId: string) => {
      const supabase = getSupabaseAdmin();
      const { data, error } = await supabase
        .from("users")
        .select("profile_image")
        .eq("id", userId)
        .maybeSingle();
      if (error) {
        throw new Error("Failed to check asset ownership");
      }
      return typeof data?.profile_image === "string" ? data.profile_image : null;
    },
  });
}

if (import.meta.main) {
  Deno.serve(createDefaultHandler());
}
