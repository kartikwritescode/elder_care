// ============================================================================
// Shared Google OAuth2 + FCM HTTP v1 helper
// Cached in memory across warm Deno isolate invocations.
// ============================================================================

interface CachedOAuthToken {
  token: string;
  projectId: string;
  expiresAt: number; // epoch ms
}

let cachedOAuthToken: CachedOAuthToken | null = null;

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

export interface GoogleOAuthResult {
  accessToken: string;
  projectId: string;
}

export async function getGoogleOAuthToken(
  getEnv: (key: string) => string | undefined = (key) => Deno.env.get(key),
): Promise<GoogleOAuthResult> {
  // Reuse warm cache with 60-second safety margin
  if (cachedOAuthToken && Date.now() < cachedOAuthToken.expiresAt - 60_000) {
    return {
      accessToken: cachedOAuthToken.token,
      projectId: cachedOAuthToken.projectId,
    };
  }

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

  const tokenResponse = await fetch("https://oauth2.googleapis.com/token", {
    method: "POST",
    headers: { "Content-Type": "application/x-www-form-urlencoded" },
    signal: AbortSignal.timeout(10_000),
    body: new URLSearchParams({
      grant_type: "urn:ietf:params:oauth:grant-type:jwt-bearer",
      assertion: jwt,
    }),
  });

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

export async function sendFcmMessage(params: FcmSendParams): Promise<void> {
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
  const res = await fetch(url, {
    method: "POST",
    headers: {
      Authorization: `Bearer ${accessToken}`,
      "Content-Type": "application/json",
    },
    signal: AbortSignal.timeout(10_000),
    body: JSON.stringify({ message }),
  });

  if (!res.ok) {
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
    throw new Error(`FCM delivery failed (${res.status}:${fcmErrorCode})`);
  }
}
