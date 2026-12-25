import { assertEquals } from "jsr:@std/assert";
import { createSendFcmHandler } from "./index.ts";

const CALLER_ID = "11111111-1111-4111-8111-111111111111";
const TARGET_ID = "22222222-2222-4222-8222-222222222222";

function makeHandler(overrides: Partial<Parameters<typeof createSendFcmHandler>[0]> = {}) {
  return createSendFcmHandler({
    verifyUser: async (jwt) => (jwt === "valid-jwt" ? { id: CALLER_ID } : null),
    getCareLinkRelation: async () => ({
      isCaregiverToReceiver: false,
      isReceiverToCaregiver: false,
    }),
    getRecipientFcmToken: async () => "fcm-device-token",
    getOAuthToken: async () => ({ accessToken: "oauth-token", projectId: "proj" }),
    sendFcm: async () => {},
    ...overrides,
  });
}

Deno.test("send-fcm: returns 401 when Authorization header is missing", async () => {
  const handler = makeHandler();
  const res = await handler(
    new Request("http://localhost/send-fcm", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({
        receiverId: TARGET_ID,
        data: { type: "chat", message: "hi" },
      }),
    }),
  );
  assertEquals(res.status, 401);
});

Deno.test("send-fcm: returns 401 when JWT is invalid", async () => {
  const handler = makeHandler();
  const res = await handler(
    new Request("http://localhost/send-fcm", {
      method: "POST",
      headers: {
        Authorization: "Bearer invalid-jwt",
        "Content-Type": "application/json",
      },
      body: JSON.stringify({
        receiverId: TARGET_ID,
        data: { type: "chat", message: "hi" },
      }),
    }),
  );
  assertEquals(res.status, 401);
});

Deno.test("send-fcm: returns 403 when caller and receiver have no care_links row", async () => {
  const handler = makeHandler();
  const res = await handler(
    new Request("http://localhost/send-fcm", {
      method: "POST",
      headers: {
        Authorization: "Bearer valid-jwt",
        "Content-Type": "application/json",
      },
      body: JSON.stringify({
        receiverId: TARGET_ID,
        data: { type: "chat", message: "unlinked" },
      }),
    }),
  );
  assertEquals(res.status, 403);
});

Deno.test("send-fcm: returns 403 when caller targets self", async () => {
  const handler = makeHandler({
    getCareLinkRelation: async () => ({
      isCaregiverToReceiver: true,
      isReceiverToCaregiver: true,
    }),
  });
  const res = await handler(
    new Request("http://localhost/send-fcm", {
      method: "POST",
      headers: {
        Authorization: "Bearer valid-jwt",
        "Content-Type": "application/json",
      },
      body: JSON.stringify({
        receiverId: CALLER_ID,
        data: { type: "chat", message: "self" },
      }),
    }),
  );
  assertEquals(res.status, 403);
});

Deno.test("send-fcm: returns 403 when receiver attempts caregiver-only command", async () => {
  const handler = makeHandler({
    getCareLinkRelation: async () => ({
      isCaregiverToReceiver: false,
      isReceiverToCaregiver: true,
    }),
  });
  const res = await handler(
    new Request("http://localhost/send-fcm", {
      method: "POST",
      headers: {
        Authorization: "Bearer valid-jwt",
        "Content-Type": "application/json",
      },
      body: JSON.stringify({
        receiverId: TARGET_ID,
        data: {
          type: "schedule_alarm",
          alarm_id: "1",
          alarm_time: "1700000000000",
          title: "Spoofed alarm",
        },
      }),
    }),
  );
  assertEquals(res.status, 403);
});

Deno.test("send-fcm: returns 400 for non-allowlisted notification type", async () => {
  const handler = makeHandler({
    getCareLinkRelation: async () => ({
      isCaregiverToReceiver: true,
      isReceiverToCaregiver: false,
    }),
  });
  const res = await handler(
    new Request("http://localhost/send-fcm", {
      method: "POST",
      headers: {
        Authorization: "Bearer valid-jwt",
        "Content-Type": "application/json",
      },
      body: JSON.stringify({
        receiverId: TARGET_ID,
        data: { type: "arbitrary_evil_type" },
      }),
    }),
  );
  assertEquals(res.status, 400);
});

Deno.test("send-fcm: returns 200 and binds caregiver_id/receiver_id on sync_geofence", async () => {
  let capturedData: Record<string, string> | null = null;
  const handler = makeHandler({
    getCareLinkRelation: async () => ({
      isCaregiverToReceiver: true,
      isReceiverToCaregiver: false,
    }),
    sendFcm: async (params) => {
      capturedData = params.data;
    },
  });
  const res = await handler(
    new Request("http://localhost/send-fcm", {
      method: "POST",
      headers: {
        Authorization: "Bearer valid-jwt",
        "Content-Type": "application/json",
      },
      body: JSON.stringify({
        receiverId: TARGET_ID,
        data: {
          type: "sync_geofence",
          geofence_id: "geo-1",
          receiver_id: "33333333-3333-4333-8333-333333333333",
          caregiver_id: "44444444-4444-4444-8444-444444444444",
          latitude: "12.9716",
          longitude: "77.5946",
          radius: "200",
        },
      }),
    }),
  );
  assertEquals(res.status, 200);
  assertEquals(capturedData?.["receiver_id"], TARGET_ID);
  assertEquals(capturedData?.["caregiver_id"], CALLER_ID);
});

Deno.test("send-fcm: returns 403 when caregiver sends sos to receiver", async () => {
  const handler = makeHandler({
    getCareLinkRelation: async () => ({
      isCaregiverToReceiver: true,
      isReceiverToCaregiver: false,
    }),
  });
  const res = await handler(
    new Request("http://localhost/send-fcm", {
      method: "POST",
      headers: {
        Authorization: "Bearer valid-jwt",
        "Content-Type": "application/json",
      },
      body: JSON.stringify({
        receiverId: TARGET_ID,
        data: { type: "sos", title: "Fake SOS" },
      }),
    }),
  );
  assertEquals(res.status, 403);
});

Deno.test("send-fcm: returns 400 on unexpected top-level field", async () => {
  const handler = makeHandler();
  const res = await handler(
    new Request("http://localhost/send-fcm", {
      method: "POST",
      headers: {
        Authorization: "Bearer valid-jwt",
        "Content-Type": "application/json",
      },
      body: JSON.stringify({
        receiverId: TARGET_ID,
        data: { type: "chat", message: "hi" },
        evilField: "oops",
      }),
    }),
  );
  assertEquals(res.status, 400);
});

Deno.test("send-fcm: returns 413 on oversized raw body", async () => {
  const handler = makeHandler();
  const res = await handler(
    new Request("http://localhost/send-fcm", {
      method: "POST",
      headers: {
        Authorization: "Bearer valid-jwt",
        "Content-Type": "application/json",
      },
      body: "x".repeat(20_000),
    }),
  );
  assertEquals(res.status, 413);
});

Deno.test("send-fcm: sends sos as data-only with 300s TTL", async () => {
  let capturedNotification: unknown = "unset";
  let capturedTtl: string | undefined;
  const handler = makeHandler({
    getCareLinkRelation: async () => ({
      isCaregiverToReceiver: false,
      isReceiverToCaregiver: true,
    }),
    sendFcm: async (params) => {
      capturedNotification = params.notification;
      capturedTtl = params.ttl;
    },
  });
  const res = await handler(
    new Request("http://localhost/send-fcm", {
      method: "POST",
      headers: {
        Authorization: "Bearer valid-jwt",
        "Content-Type": "application/json",
      },
      body: JSON.stringify({
        receiverId: TARGET_ID,
        data: { type: "sos", title: "EMERGENCY SOS", body: "Help" },
        notification: { title: "EMERGENCY SOS", body: "Help" },
      }),
    }),
  );
  assertEquals(res.status, 200);
  assertEquals(capturedNotification, undefined);
  assertEquals(capturedTtl, "300s");
});

Deno.test("send-fcm: uses alarm_channel_v2 for alarm_missed and returns 410 for UNREGISTERED token", async () => {
  let capturedChannel: string | undefined;
  const okHandler = makeHandler({
    getCareLinkRelation: async () => ({
      isCaregiverToReceiver: false,
      isReceiverToCaregiver: true,
    }),
    sendFcm: async (params) => {
      capturedChannel = params.channelId;
    },
  });
  const okRes = await okHandler(
    new Request("http://localhost/send-fcm", {
      method: "POST",
      headers: {
        Authorization: "Bearer valid-jwt",
        "Content-Type": "application/json",
      },
      body: JSON.stringify({
        receiverId: TARGET_ID,
        data: { type: "alarm_missed", alarm_id: "123" },
        notification: { title: "Missed", body: "Dose missed" },
      }),
    }),
  );
  assertEquals(okRes.status, 200);
  assertEquals(capturedChannel, "alarm_channel_v2");

  const staleHandler = makeHandler({
    getCareLinkRelation: async () => ({
      isCaregiverToReceiver: false,
      isReceiverToCaregiver: true,
    }),
    sendFcm: async () => {
      throw new Error("FCM delivery failed (404:UNREGISTERED)");
    },
  });
  const staleRes = await staleHandler(
    new Request("http://localhost/send-fcm", {
      method: "POST",
      headers: {
        Authorization: "Bearer valid-jwt",
        "Content-Type": "application/json",
      },
      body: JSON.stringify({
        receiverId: TARGET_ID,
        data: { type: "alarm_missed", alarm_id: "123" },
      }),
    }),
  );
  assertEquals(staleRes.status, 410);
});

Deno.test("send-fcm: blocks caregiver from spoofing location_alert/mood_update and clears stale token on 410", async () => {
  const spoofHandler = makeHandler({
    getCareLinkRelation: async () => ({
      isCaregiverToReceiver: true,
      isReceiverToCaregiver: false,
    }),
  });
  for (const t of ["location_alert", "mood_update", "app_opened", "task_completed"]) {
    const res = await spoofHandler(
      new Request("http://localhost/send-fcm", {
        method: "POST",
        headers: {
          Authorization: "Bearer valid-jwt",
          "Content-Type": "application/json",
        },
        body: JSON.stringify({
          receiverId: TARGET_ID,
          data: { type: t, title: "Spoof" },
        }),
      }),
    );
    assertEquals(res.status, 403);
  }

  let clearedTarget = "";
  let clearedToken = "";
  const clearHandler = makeHandler({
    getCareLinkRelation: async () => ({
      isCaregiverToReceiver: false,
      isReceiverToCaregiver: true,
    }),
    getRecipientFcmToken: async () => "stale-tok-123",
    clearStaleFcmToken: async (targetId, token) => {
      clearedTarget = targetId;
      clearedToken = token;
    },
    sendFcm: async () => {
      throw new Error("FCM delivery failed (404:UNREGISTERED)");
    },
  });
  const res = await clearHandler(
    new Request("http://localhost/send-fcm", {
      method: "POST",
      headers: {
        Authorization: "Bearer valid-jwt",
        "Content-Type": "application/json",
      },
      body: JSON.stringify({
        receiverId: TARGET_ID,
        data: { type: "mood_update", title: "Mood" },
      }),
    }),
  );
  assertEquals(res.status, 410);
  assertEquals(clearedTarget, TARGET_ID);
  assertEquals(clearedToken, "stale-tok-123");
});
