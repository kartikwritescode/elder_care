import { assertEquals } from "jsr:@std/assert";
import { createTriggerAlarmsHandler } from "./index.ts";

const VALID_SECRET = "super-strong-cron-secret-value-123456";

function makeHandler(overrides: Partial<Parameters<typeof createTriggerAlarmsHandler>[0]> = {}) {
  return createTriggerAlarmsHandler({
    getCronSecret: () => VALID_SECRET,
    claimDueAlarms: async () => [],
    claimMissedAlarms: async () => [],
    getOAuthToken: async () => ({ accessToken: "oauth-token", projectId: "proj" }),
    sendFcm: async () => {},
    ...overrides,
  });
}

Deno.test("trigger-alarms: fails closed (500) when CRON_SECRET is unset", async () => {
  const handler = makeHandler({ getCronSecret: () => undefined });
  const res = await handler(
    new Request("http://localhost/trigger-alarms", {
      method: "POST",
      headers: { Authorization: `Bearer ${VALID_SECRET}` },
    }),
  );
  assertEquals(res.status, 500);
  const body = await res.json();
  assertEquals(body.error, "Server misconfigured");
});

Deno.test("trigger-alarms: returns 401 when Authorization header is missing", async () => {
  const handler = makeHandler();
  const res = await handler(
    new Request("http://localhost/trigger-alarms", { method: "POST" }),
  );
  assertEquals(res.status, 401);
});

Deno.test("trigger-alarms: returns 401 when CRON_SECRET does not match", async () => {
  const handler = makeHandler();
  const res = await handler(
    new Request("http://localhost/trigger-alarms", {
      method: "POST",
      headers: { Authorization: "Bearer wrong-secret" },
    }),
  );
  assertEquals(res.status, 401);
});

Deno.test("trigger-alarms: returns 405 on GET requests", async () => {
  const handler = makeHandler();
  const res = await handler(
    new Request("http://localhost/trigger-alarms", {
      method: "GET",
      headers: { Authorization: `Bearer ${VALID_SECRET}` },
    }),
  );
  assertEquals(res.status, 405);
});

Deno.test("trigger-alarms: returns idle 200 without fetching OAuth when no alarms claimed", async () => {
  let oauthCalled = false;
  const handler = makeHandler({
    getOAuthToken: async () => {
      oauthCalled = true;
      return { accessToken: "tok", projectId: "proj" };
    },
  });
  const res = await handler(
    new Request("http://localhost/trigger-alarms", {
      method: "POST",
      headers: { Authorization: `Bearer ${VALID_SECRET}` },
    }),
  );
  assertEquals(res.status, 200);
  const body = await res.json();
  assertEquals(body.idle, true);
  assertEquals(oauthCalled, false);
});

Deno.test("trigger-alarms: dispatches data-only alarm_trigger and notification alarm_missed", async () => {
  const sent: Array<{ token: string; type: string; hasNotif: boolean; dosage?: string }> = [];
  const handler = makeHandler({
    claimDueAlarms: async () => [
      {
        id: "10",
        title: "Morning Pill",
        dosage: "500mg",
        instructions: "After breakfast",
        scheduled_for: "2026-12-21T08:00:00Z",
        receiver_id: "r1",
        caregiver_id: "c1",
        receiver_fcm_token: "recv-token",
      },
    ],
    claimMissedAlarms: async () => [
      {
        id: "20",
        title: "Evening Pill",
        receiver_id: "r2",
        caregiver_id: "c2",
        caregiver_fcm_token: "cg-token",
      },
    ],
    sendFcm: async (params) => {
      sent.push({
        token: params.fcmToken,
        type: params.data.type,
        hasNotif: Boolean(params.notification),
        dosage: params.data.dosage,
      });
    },
  });
  const res = await handler(
    new Request("http://localhost/trigger-alarms", {
      method: "POST",
      headers: { Authorization: `Bearer ${VALID_SECRET}` },
    }),
  );
  assertEquals(res.status, 200);
  const body = await res.json();
  assertEquals(body.processedScheduled, 1);
  assertEquals(body.processedMissed, 1);
  assertEquals(body.notificationsSent, 2);
  assertEquals(body.notificationsFailed, 0);
  const due = sent.find((s) => s.type === "alarm_trigger");
  const missed = sent.find((s) => s.type === "alarm_missed");
  assertEquals(due?.hasNotif, false);
  assertEquals(due?.dosage, "500mg");
  assertEquals(missed?.hasNotif, true);
});

Deno.test("trigger-alarms: does not release alarm on permanent UNREGISTERED token error", async () => {
  const released: string[] = [];
  const handler = makeHandler({
    claimDueAlarms: async () => [
      {
        id: "30",
        title: "Noon Pill",
        receiver_id: "r3",
        caregiver_id: "c3",
        receiver_fcm_token: "dead-token",
      },
      {
        id: "31",
        title: "Transient Pill",
        receiver_id: "r4",
        caregiver_id: "c4",
        receiver_fcm_token: "ok-token",
      },
    ],
    sendFcm: async (params) => {
      if (params.fcmToken === "dead-token") {
        throw new Error("FCM delivery failed (404:UNREGISTERED)");
      }
      throw new Error("FCM delivery failed (503:UNAVAILABLE)");
    },
    releaseFailedAlarm: async (id) => {
      released.push(id);
    },
  });
  const res = await handler(
    new Request("http://localhost/trigger-alarms", {
      method: "POST",
      headers: { Authorization: `Bearer ${VALID_SECRET}` },
    }),
  );
  assertEquals(res.status, 200);
  assertEquals(released, ["31"]);
});
