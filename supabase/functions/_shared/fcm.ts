// ============================================================================
// Shared Google OAuth2 + FCM HTTP v1 helper
// Cached in memory across warm Deno isolate invocations with:
//   - Single-flight OAuth token refresh coalescing (no cold-start stampede)
//   - AbortController timeouts (5s OAuth, 5s FCM)
//   - 1 retry with short jittered backoff ONLY on transient 429/5xx/timeout
//   - Structured FcmDeliveryError preserving errorCode, httpStatus, isUnregistered
// ============================================================================

interface CachedOAuthToken {
  token: string;
  projectId: string;
  expiresAt: number; // epoch ms
}

export interface GoogleOAuthResult {
  accessToken: string;
  projectId: string;
}

export class FcmDeliveryError extends Error {
  readonly httpStatus: number;
  readonly errorCode: string;
  readonly isUnregistered: boolean;
  readonly isTransient: boolean;

  constructor(params: {
    message: string;
    httpStatus: number;
    errorCode: string;
    isUnregistered: boolean;
    isTransient: boolean;
  }) {
    super(params.message);
    this.name = "FcmDeliveryError";
    this.httpStatus = params.httpStatus;
    this.errorCode = params.errorCode;
    this.isUnregistered = params.isUnregistered;
    this.isTransient = params.isTransient;
  }
}

export function extractFcmErrorInfo(err: unknown): {
  errorCode: string;
  httpStatus: number;
  isUnregistered: boolean;
  isTransient: boolean;
} {
  if (err instanceof FcmDeliveryError) {
    return {
      errorCode: err.errorCode,
      httpStatus: err.httpStatus,
      isUnregistered: err.isUnregistered,
      isTransient: err.isTransient,
    };
  }
  const msg = err instanceof Error ? err.message : String(err ?? "unknown_error");
  const isUnreg = /\bUNREGISTERED\b/i.test(msg);
  const isTimeout = /timeout|abort/i.test(msg);
  return {
    errorCode: isUnreg ? "UNREGISTERED" : (isTimeout ? "TIMEOUT" : msg.slice(0, 80)),
    httpStatus: isTimeout ? 504 : 500,
    isUnregistered: isUnreg,
    isTransient: !isUnreg,
  };
}

let cachedOAuthToken: CachedOAuthToken | null = null;
let inFlightOAuthPromise: Promise<GoogleOAuthResult> | null = null;

const OAUTH_TIMEOUT_MS = 5_000;
const FCM_TIMEOUT_MS = 5_000;

async function fetchWithTimeout(
  url: string,
  init: RequestInit,
  timeoutMs: number,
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

function isAbortError(err: unknown): boolean {
  return err instanceof Error && (err.name === "AbortError" || /abort/i.test(err.message));
}

function sleep(ms: number): Promise<void> {
  return new Promise((resolve) => setTimeout(resolve, ms));
}

function base64UrlEncode(input: string | Uint8Array): string {
  const bytes = typeof input === "string"
    ? new TextEncoder().encode(input)
    : input;
  let binary = "";
  for (let i = 0; i < bytes.byteLength; i++) {
    binary += String.fromCharCode(bytes[i]);
  }
  return btoa(binary)
    .replace(/\+/g, "-")
    .replace(/\//g, "_")
    .replace(/=+$/, "");
}

function pemToArrayBuffer(pem: string): ArrayBuffer {
  const b64 = pem
    .replace(/-----[^\n]+-----/g, "")
    .replace(/\s+/g, "");
  const raw = atob(b64);
  const buf = new Uint8Array(raw.length);
  for (let i = 0; i < raw.length; i++) {
    buf[i] = raw.charCodeAt(i);
  }
  return buf.buffer;
}

export function resetOAuthCacheForTesting(): void {
  cachedOAuthToken = null;
  inFlightOAuthPromise = null;
}

export async function getGoogleOAuthToken(
  getEnv: (key: string) => string | undefined = (key) => Deno.env.get(key),
  fetchFn: typeof fetch = fetch,
): Promise<GoogleOAuthResult> {
  // Reuse warm cache with 60-second safety margin
  if (cachedOAuthToken && Date.now() < cachedOAuthToken.expiresAt - 60_000) {
    return {
      accessToken: cachedOAuthToken.token,
      projectId: cachedOAuthToken.projectId,
    };
  }

  // Coalesce concurrent cold-start OAuth refreshes into one exchange.
  if (inFlightOAuthPromise) {
    return await inFlightOAuthPromise;
  }

  const refreshPromise = (async (): Promise<GoogleOAuthResult> => {
    const serviceAccountRaw = getEnv("FIREBASE_SERVICE_ACCOUNT");
    let serviceAccount: Record<string, unknown> | null = null;
    if (serviceAccountRaw) {
      try {
        serviceAccount = JSON.parse(serviceAccountRaw);
      } catch {
        serviceAccount = null;
      }
    }

    const clientEmail =
      (typeof serviceAccount?.client_email === "string"
        ? serviceAccount.client_email
        : undefined) || getEnv("FIREBASE_CLIENT_EMAIL");
    let privateKey =
      (typeof serviceAccount?.private_key === "string"
        ? serviceAccount.private_key
        : undefined) || getEnv("FIREBASE_PRIVATE_KEY");
    const projectId =
      (typeof serviceAccount?.project_id === "string"
        ? serviceAccount.project_id
        : undefined) || getEnv("FIREBASE_PROJECT_ID");

    if (!clientEmail || !privateKey || !projectId) {
      throw new Error("FCM service credentials are not configured");
    }

    privateKey = privateKey.replace(/\\n/g, "\n");

    const now = Math.floor(Date.now() / 1000);
    const header = { alg: "RS256", typ: "JWT" };
    const claimSet = {
      iss: clientEmail,
      scope: "https://www.googleapis.com/auth/firebase.messaging",
      aud: "https://oauth2.googleapis.com/token",
      exp: now + 3600,
      iat: now,
    };

    const encodedHeader = base64UrlEncode(JSON.stringify(header));
    const encodedClaimSet = base64UrlEncode(JSON.stringify(claimSet));
    const signatureInput = `${encodedHeader}.${encodedClaimSet}`;

    const cryptoKey = await crypto.subtle.importKey(
      "pkcs8",
      pemToArrayBuffer(privateKey),
      { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" },
      false,
      ["sign"],
    );

    const signatureBuffer = await crypto.subtle.sign(
      "RSASSA-PKCS1-v1_5",
      cryptoKey,
      new TextEncoder().encode(signatureInput),
    );

    const jwt = `${signatureInput}.${base64UrlEncode(new Uint8Array(signatureBuffer))}`;

    let tokenResponse: Response;
    try {
      tokenResponse = await fetchWithTimeout(
        "https://oauth2.googleapis.com/token",
        {
          method: "POST",
          headers: { "Content-Type": "application/x-www-form-urlencoded" },
          body: new URLSearchParams({
            grant_type: "urn:ietf:params:oauth:grant-type:jwt-bearer",
            assertion: jwt,
          }),
        },
        OAUTH_TIMEOUT_MS,
        fetchFn,
      );
    } catch (err) {
      if (isAbortError(err)) {
        throw new Error("Google OAuth token exchange timed out");
      }
      throw err;
    }

    if (!tokenResponse.ok) {
      // Do not expose raw OAuth error body to callers.
      throw new Error(`Google OAuth token exchange failed (${tokenResponse.status})`);
    }

    const tokenData = await tokenResponse.json();
    const accessToken = tokenData?.access_token;
    const expiresIn = typeof tokenData?.expires_in === "number"
      ? tokenData.expires_in
      : 3600;

    if (typeof accessToken !== "string" || accessToken.length === 0) {
      throw new Error("Google OAuth returned an empty access token");
    }

    cachedOAuthToken = {
      token: accessToken,
      projectId,
      expiresAt: Date.now() + expiresIn * 1000,
    };

    return { accessToken, projectId };
  })();

  inFlightOAuthPromise = refreshPromise;
  try {
    return await refreshPromise;
  } finally {
    inFlightOAuthPromise = null;
  }
}

export interface FcmSendParams {
  accessToken: string;
  projectId: string;
  fcmToken: string;
  data: Record<string, string>;
  notification?: { title?: string; body?: string };
  channelId?: string;
  ttl?: string;
  collapseKey?: string;
}

export async function sendFcmMessage(
  params: FcmSendParams,
  options?: {
    fetchFn?: typeof fetch;
    timeoutMs?: number;
    maxRetries?: number;
    retryDelayMs?: number;
  },
): Promise<void> {
  const {
    accessToken,
    projectId,
    fcmToken,
    data,
    notification,
    channelId = "default_channel",
    ttl,
    collapseKey,
  } = params;

  const fetchFn = options?.fetchFn ?? fetch;
  const timeoutMs = options?.timeoutMs ?? FCM_TIMEOUT_MS;
  const maxRetries = options?.maxRetries ?? 1;
  const baseRetryDelayMs = options?.retryDelayMs ?? 200;

  const isAlarmChannel =
    channelId === "alarm_channel_v2" ||
    channelId === "missed_alarm_channel_v2" ||
    channelId === "alarm_channel" ||
    channelId === "missed_alarm_channel";

  const message: Record<string, unknown> = {
    token: fcmToken,
    data,
    android: {
      priority: "high",
      ...(ttl ? { ttl } : {}),
      ...(collapseKey ? { collapse_key: collapseKey } : {}),
      ...(notification
        ? {
          notification: {
            channel_id: channelId,
            ...(isAlarmChannel ? {} : { sound: "default" }),
          },
        }
        : {}),
    },
  };

  if (notification && (notification.title || notification.body)) {
    message.notification = {
      ...(notification.title ? { title: notification.title } : {}),
      ...(notification.body ? { body: notification.body } : {}),
    };
  }

  const url = `https://fcm.googleapis.com/v1/projects/${encodeURIComponent(projectId)}/messages:send`;

  for (let attempt = 0; attempt <= maxRetries; attempt++) {
    let res: Response;
    try {
      res = await fetchWithTimeout(
        url,
        {
          method: "POST",
          headers: {
            Authorization: `Bearer ${accessToken}`,
            "Content-Type": "application/json",
          },
          body: JSON.stringify({ message }),
        },
        timeoutMs,
        fetchFn,
      );
    } catch (err) {
      const timedOut = isAbortError(err);
      if (attempt < maxRetries) {
        const jitter = Math.floor(Math.random() * 150);
        await sleep(baseRetryDelayMs + jitter);
        continue;
      }
      throw new FcmDeliveryError({
        message: timedOut ? "FCM request timed out" : "FCM network error",
        httpStatus: timedOut ? 504 : 503,
        errorCode: timedOut ? "TIMEOUT" : "NETWORK_ERROR",
        isUnregistered: false,
        isTransient: true,
      });
    }

    if (res.ok) return;

    let fcmErrorCode = `http_${res.status}`;
    try {
      const errJson = await res.json();
      const details = Array.isArray(errJson?.error?.details)
        ? errJson.error.details
        : [];
      const fcmDetail = details.find((d: Record<string, unknown>) =>
        typeof d?.errorCode === "string"
      );
      if (typeof fcmDetail?.errorCode === "string") {
        fcmErrorCode = fcmDetail.errorCode;
      } else if (typeof errJson?.error?.status === "string") {
        fcmErrorCode = errJson.error.status;
      }
    } catch {
      // Ignore unparseable error body; keep http_<status>
    }

    const isUnregistered = fcmErrorCode === "UNREGISTERED";
    const isTransient = !isUnregistered && (res.status === 429 || res.status >= 500);

    if (isTransient && attempt < maxRetries) {
      const jitter = Math.floor(Math.random() * 150);
      await sleep(baseRetryDelayMs + jitter);
      continue;
    }

    throw new FcmDeliveryError({
      message: `FCM delivery failed (${res.status}:${fcmErrorCode})`,
      httpStatus: res.status,
      errorCode: fcmErrorCode,
      isUnregistered,
      isTransient,
    });
  }
}
