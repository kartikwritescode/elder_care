import { assertEquals } from "jsr:@std/assert";
import { FcmDeliveryError } from "../_shared/fcm.ts";
import { createSendFcmHandler, resetRateLimitsForTesting } from "./index.ts";

const CALLER_ID = "11111111-1111-4111-8111-111111111111";
const TARGET_ID = "22222222-2222-4222-8222-222222222222";
const TARGET_ID_2 = "33333333-3333-4333-8333-333333333333";
const TARGET_ID_3 = "44444444-4444-4444-8444-444444444444";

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
  resetRateLimitsForTesting();
  let capturedChannel: string | undefined;
  let capturedTargetUserId: string | undefined;
  const okHandler = makeHandler({
    getCareLinkRelation: async () => ({
      isCaregiverToReceiver: false,
      isReceiverToCaregiver: true,
    }),
    sendFcm: async (params) => {
      capturedChannel = params.channelId;
      capturedTargetUserId = params.data.target_user_id;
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
        data: {
          type: "alarm_missed",
          alarm_id: "123",
          target_user_id: "spoofed-target",
        },
        notification: { title: "Missed", body: "Dose missed" },
      }),
    }),
  );
  assertEquals(okRes.status, 200);
  assertEquals(capturedChannel, "alarm_channel_v2");
  assertEquals(capturedTargetUserId, TARGET_ID);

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

Deno.test("send-fcm: batch receiverIds sends with dedup, binds sender_id, target_user_id & channel_id, prunes UNREGISTERED", async () => {
  resetRateLimitsForTesting();
  const sentTargets: Array<{
    token: string;
    senderId?: string;
    targetUserId?: string;
    channelId?: string;
  }> = [];
  const pruned: Array<{ userId: string; token: string }> = [];
  const handler = makeHandler({
    getCareLinkRelations: async (_caller, targets) => ({
      [targets[0]]: { isCaregiverToReceiver: false, isReceiverToCaregiver: true },
      [targets[1]]: { isCaregiverToReceiver: false, isReceiverToCaregiver: true },
      [targets[2]]: { isCaregiverToReceiver: false, isReceiverToCaregiver: false },
    }),
    getRecipientFcmTokens: async () => ({
      [TARGET_ID]: "tok-1",
      [TARGET_ID_2]: "tok-dead",
    }),
    pruneDeadToken: async (userId, token) => {
      pruned.push({ userId, token });
    },
    sendFcm: async (params) => {
      if (params.fcmToken === "tok-dead") {
        throw new FcmDeliveryError({
          message: "UNREGISTERED",
          httpStatus: 404,
          errorCode: "UNREGISTERED",
          isUnregistered: true,
          isTransient: false,
        });
      }
      sentTargets.push({
        token: params.fcmToken,
        senderId: params.data.sender_id,
        targetUserId: params.data.target_user_id,
        channelId: params.data.channel_id,
      });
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
        receiverIds: [TARGET_ID, TARGET_ID, TARGET_ID_2, TARGET_ID_3],
        data: {
          type: "location_alert",
          sender_id: "spoofed-sender",
          target_user_id: "spoofed-target",
          title: "Left Safe Zone",
        },
      }),
    }),
  );

  assertEquals(res.status, 200);
  const body = await res.json();
  assertEquals(body.success, false);
  assertEquals(body.sentCount, 1);
  assertEquals(body.failedCount, 1);
  assertEquals(sentTargets.length, 1);
  assertEquals(sentTargets[0].senderId, CALLER_ID);
  assertEquals(sentTargets[0].targetUserId, TARGET_ID);
  assertEquals(sentTargets[0].channelId, "update_channel");
  assertEquals(pruned, [{ userId: TARGET_ID_2, token: "tok-dead" }]);
});

Deno.test("send-fcm: rejects caregiver sending receiver-only mood_update/location_alert/app_opened/task_completed", async () => {
  resetRateLimitsForTesting();
  const handler = makeHandler({
    getCareLinkRelation: async () => ({
      isCaregiverToReceiver: true,
      isReceiverToCaregiver: false,
    }),
  });
  for (const type of ["location_alert", "app_opened", "mood_update", "task_completed"]) {
    const res = await handler(
      new Request("http://localhost/send-fcm", {
        method: "POST",
        headers: {
          Authorization: "Bearer valid-jwt",
          "Content-Type": "application/json",
        },
        body: JSON.stringify({ receiverId: TARGET_ID, data: { type } }),
      }),
    );
    assertEquals(res.status, 403);
  }
});

Deno.test("send-fcm: allows both caregiver and receiver to send task_added and event_added", async () => {
  resetRateLimitsForTesting();
  const receiverHandler = makeHandler({
    getCareLinkRelation: async () => ({
      isCaregiverToReceiver: false,
      isReceiverToCaregiver: true,
    }),
  });
  const res1 = await receiverHandler(
    new Request("http://localhost/send-fcm", {
      method: "POST",
      headers: { Authorization: "Bearer valid-jwt", "Content-Type": "application/json" },
      body: JSON.stringify({ receiverId: TARGET_ID, data: { type: "task_added" } }),
    }),
  );
  const res2 = await receiverHandler(
    new Request("http://localhost/send-fcm", {
      method: "POST",
      headers: { Authorization: "Bearer valid-jwt", "Content-Type": "application/json" },
      body: JSON.stringify({ receiverId: TARGET_ID, data: { type: "event_added" } }),
    }),
  );
  assertEquals(res1.status, 200);
  assertEquals(res2.status, 200);
});

Deno.test("send-fcm: single mode prunes UNREGISTERED token and returns 410", async () => {
  resetRateLimitsForTesting();
  const pruned: Array<{ userId: string; token: string }> = [];
  const handler = makeHandler({
    getCareLinkRelation: async () => ({
      isCaregiverToReceiver: false,
      isReceiverToCaregiver: true,
    }),
    pruneDeadToken: async (userId, token) => {
      pruned.push({ userId, token });
    },
    sendFcm: async () => {
      throw new FcmDeliveryError({
        message: "UNREGISTERED",
        httpStatus: 404,
        errorCode: "UNREGISTERED",
        isUnregistered: true,
        isTransient: false,
      });
    },
  });
  const res = await handler(
    new Request("http://localhost/send-fcm", {
      method: "POST",
      headers: { Authorization: "Bearer valid-jwt", "Content-Type": "application/json" },
      body: JSON.stringify({ receiverId: TARGET_ID, data: { type: "sos" } }),
    }),
  );
  assertEquals(res.status, 410);
  assertEquals(pruned, [{ userId: TARGET_ID, token: "fcm-device-token" }]);
});

Deno.test("send-fcm: enforces 15/min SOS limit (15 allowed, 16th returns 429)", async () => {
  resetRateLimitsForTesting();
  const handler = makeHandler({
    getCareLinkRelation: async () => ({
      isCaregiverToReceiver: false,
      isReceiverToCaregiver: true,
    }),
  });
  for (let i = 0; i < 15; i++) {
    const res = await handler(
      new Request("http://localhost/send-fcm", {
        method: "POST",
        headers: { Authorization: "Bearer valid-jwt", "Content-Type": "application/json" },
        body: JSON.stringify({ receiverId: TARGET_ID, data: { type: "sos" } }),
      }),
    );
    assertEquals(res.status, 200);
  }
  const res16 = await handler(
    new Request("http://localhost/send-fcm", {
      method: "POST",
      headers: { Authorization: "Bearer valid-jwt", "Content-Type": "application/json" },
      body: JSON.stringify({ receiverId: TARGET_ID, data: { type: "sos" } }),
    }),
  );
  assertEquals(res16.status, 429);
});

Deno.test("send-fcm: single mode returns 500 on FCM timeout error", async () => {
  resetRateLimitsForTesting();
  const handler = makeHandler({
    getCareLinkRelation: async () => ({
      isCaregiverToReceiver: false,
      isReceiverToCaregiver: true,
    }),
    sendFcm: async () => {
      throw new FcmDeliveryError({
        message: "FCM request timed out",
        httpStatus: 504,
        errorCode: "TIMEOUT",
        isUnregistered: false,
        isTransient: true,
      });
    },
  });
  const res = await handler(
    new Request("http://localhost/send-fcm", {
      method: "POST",
      headers: { Authorization: "Bearer valid-jwt", "Content-Type": "application/json" },
      body: JSON.stringify({ receiverId: TARGET_ID, data: { type: "chat" } }),
    }),
  );
  assertEquals(res.status, 500);
});
