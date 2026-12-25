import { assertEquals, assertExists } from "jsr:@std/assert";
import {
  createCloudinarySignHandler,
  signCloudinaryParams,
  signRateBuckets,
  sweepExpiredSignBuckets,
} from "./index.ts";

const USER_ID = "11111111-1111-4111-8111-111111111111";
const OTHER_USER_ID = "22222222-2222-4222-8222-222222222222";
const TEST_CONFIG = {
  cloudName: "testcloud",
  apiKey: "test-key",
  apiSecret: "test-secret-value",
};

function makeHandler(overrides: Partial<Parameters<typeof createCloudinarySignHandler>[0]> = {}) {
  return createCloudinarySignHandler({
    getConfig: () => TEST_CONFIG,
    verifyUser: async (jwt) => (jwt === "valid-jwt" ? { id: USER_ID } : null),
    getUserProfileImage: async () => null,
    nowSeconds: () => 1700000000,
    ...overrides,
  });
}

Deno.test("cloudinary-sign: returns 401 when Authorization header is missing", async () => {
  const handler = makeHandler();
  const res = await handler(
    new Request("http://localhost/cloudinary-sign", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ action: "upload" }),
    }),
  );
  assertEquals(res.status, 401);
});

Deno.test("cloudinary-sign: returns 401 when Bearer token is invalid", async () => {
  const handler = makeHandler();
  const res = await handler(
    new Request("http://localhost/cloudinary-sign", {
      method: "POST",
      headers: {
        Authorization: "Bearer bad-jwt",
        "Content-Type": "application/json",
      },
      body: JSON.stringify({ action: "upload" }),
    }),
  );
  assertEquals(res.status, 401);
});

Deno.test("cloudinary-sign: returns 401 when verifyUser throws", async () => {
  const handler = makeHandler({
    verifyUser: async () => {
      throw new Error("upstream auth failure");
    },
  });
  const res = await handler(
    new Request("http://localhost/cloudinary-sign", {
      method: "POST",
      headers: {
        Authorization: "Bearer valid-jwt",
        "Content-Type": "application/json",
      },
      body: JSON.stringify({ action: "upload" }),
    }),
  );
  assertEquals(res.status, 401);
  const body = await res.json();
  assertEquals(body.error, "Unauthorized");
});

Deno.test("cloudinary-sign: returns 403 when deleting another user's avatar", async () => {
  const handler = makeHandler({
    getUserProfileImage: async () =>
      `https://res.cloudinary.com/testcloud/image/upload/v1/elder_care/avatars/${USER_ID}/mine.jpg`,
  });
  const res = await handler(
    new Request("http://localhost/cloudinary-sign", {
      method: "POST",
      headers: {
        Authorization: "Bearer valid-jwt",
        "Content-Type": "application/json",
      },
      body: JSON.stringify({
        action: "delete",
        public_id: `elder_care/avatars/${OTHER_USER_ID}/victim`,
      }),
    }),
  );
  assertEquals(res.status, 403);
});

Deno.test("cloudinary-sign: returns 403 when deleting an unowned legacy asset", async () => {
  const handler = makeHandler({
    getUserProfileImage: async () =>
      "https://res.cloudinary.com/testcloud/image/upload/v123/my_old_avatar.png",
  });
  const res = await handler(
    new Request("http://localhost/cloudinary-sign", {
      method: "POST",
      headers: {
        Authorization: "Bearer valid-jwt",
        "Content-Type": "application/json",
      },
      body: JSON.stringify({
        action: "delete",
        public_id: "someone_elses_legacy_avatar",
      }),
    }),
  );
  assertEquals(res.status, 403);
});

Deno.test("cloudinary-sign: returns 400 on path traversal public_id", async () => {
  const handler = makeHandler();
  const res = await handler(
    new Request("http://localhost/cloudinary-sign", {
      method: "POST",
      headers: {
        Authorization: "Bearer valid-jwt",
        "Content-Type": "application/json",
      },
      body: JSON.stringify({
        action: "delete",
        public_id: `elder_care/avatars/${USER_ID}/../${OTHER_USER_ID}/x`,
      }),
    }),
  );
  assertEquals(res.status, 400);
});

Deno.test("cloudinary-sign: returns 500 when server secrets are missing", async () => {
  const handler = makeHandler({ getConfig: () => null });
  const res = await handler(
    new Request("http://localhost/cloudinary-sign", {
      method: "POST",
      headers: {
        Authorization: "Bearer valid-jwt",
        "Content-Type": "application/json",
      },
      body: JSON.stringify({ action: "upload" }),
    }),
  );
  assertEquals(res.status, 500);
});

Deno.test("cloudinary-sign: returns 200 with user-scoped folder signature on valid upload", async () => {
  const handler = makeHandler();
  const res = await handler(
    new Request("http://localhost/cloudinary-sign", {
      method: "POST",
      headers: {
        Authorization: "Bearer valid-jwt",
        "Content-Type": "application/json",
      },
      body: JSON.stringify({ action: "upload", folder: "evil/override" }),
    }),
  );
  assertEquals(res.status, 200);
  const body = await res.json();
  assertEquals(body.folder, `elder_care/avatars/${USER_ID}`);
  assertEquals(body.allowed_formats, "jpg,jpeg,png,webp");
  assertEquals(body.cloud_name, TEST_CONFIG.cloudName);
  assertEquals(body.api_key, TEST_CONFIG.apiKey);
  assertEquals(body.timestamp, 1700000000);
  const expectedSig = await signCloudinaryParams(
    {
      allowed_formats: "jpg,jpeg,png,webp",
      folder: `elder_care/avatars/${USER_ID}`,
      timestamp: 1700000000,
    },
    TEST_CONFIG.apiSecret,
  );
  assertEquals(body.signature, expectedSig);
  assertExists(body.signature);
});

Deno.test("cloudinary-sign: returns 200 when deleting own folder asset or current legacy avatar", async () => {
  const handler = makeHandler({
    getUserProfileImage: async () =>
      "https://res.cloudinary.com/testcloud/image/upload/v123/legacy_pic.jpg",
  });

  const ownFolderRes = await handler(
    new Request("http://localhost/cloudinary-sign", {
      method: "POST",
      headers: {
        Authorization: "Bearer valid-jwt",
        "Content-Type": "application/json",
      },
      body: JSON.stringify({
        action: "delete",
        public_id: `elder_care/avatars/${USER_ID}/avatar1`,
      }),
    }),
  );
  assertEquals(ownFolderRes.status, 200);

  const legacyRes = await handler(
    new Request("http://localhost/cloudinary-sign", {
      method: "POST",
      headers: {
        Authorization: "Bearer valid-jwt",
        "Content-Type": "application/json",
      },
      body: JSON.stringify({
        action: "delete",
        public_id: "legacy_pic",
      }),
    }),
  );
  assertEquals(legacyRes.status, 200);
});

Deno.test("cloudinary-sign: blocks cross-user avatar delete even if spoofed in profile_image", async () => {
  const handler = makeHandler({
    getUserProfileImage: async () =>
      `https://res.cloudinary.com/testcloud/image/upload/v1/elder_care/avatars/${OTHER_USER_ID}/victim.jpg`,
  });
  const res = await handler(
    new Request("http://localhost/cloudinary-sign", {
      method: "POST",
      headers: {
        Authorization: "Bearer valid-jwt",
        "Content-Type": "application/json",
      },
      body: JSON.stringify({
        action: "delete",
        public_id: `elder_care/avatars/${OTHER_USER_ID}/victim`,
      }),
    }),
  );
  assertEquals(res.status, 403);
});

Deno.test("cloudinary-sign: sweepExpiredSignBuckets evicts expired entries and keeps active ones", () => {
  signRateBuckets.clear();
  const now = 1_700_000_000_000;
  signRateBuckets.set("expired-1", [now - 120_000]);
  signRateBuckets.set("mixed-1", [now - 120_000, now - 5_000]);
  signRateBuckets.set("fresh-1", [now - 1_000]);

  const removed = sweepExpiredSignBuckets(now);
  assertEquals(removed, 1);
  assertEquals(signRateBuckets.has("expired-1"), false);
  assertEquals(signRateBuckets.get("mixed-1"), [now - 5_000]);
  assertEquals(signRateBuckets.get("fresh-1"), [now - 1_000]);
  signRateBuckets.clear();
});
