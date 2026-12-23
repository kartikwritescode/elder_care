import { assertEquals } from "jsr:@std/assert";
import { createDeleteAccountHandler } from "./index.ts";

const USER_ID = "11111111-1111-4111-8111-111111111111";

Deno.test("delete-account: returns 401 when missing Authorization", async () => {
  const handler = createDeleteAccountHandler({
    verifyUser: async () => ({ id: USER_ID }),
    deleteUserData: async () => {},
    deleteAuthUser: async () => {},
  });
  const res = await handler(
    new Request("http://localhost/delete-account", { method: "POST" }),
  );
  assertEquals(res.status, 401);
});

Deno.test("delete-account: aborts auth deletion when data cleanup fails", async () => {
  let authDeleted = false;
  const handler = createDeleteAccountHandler({
    verifyUser: async () => ({ id: USER_ID }),
    deleteUserData: async () => {
      throw new Error("DB error");
    },
    deleteAuthUser: async () => {
      authDeleted = true;
    },
  });
  const res = await handler(
    new Request("http://localhost/delete-account", {
      method: "POST",
      headers: { Authorization: "Bearer valid-jwt" },
    }),
  );
  assertEquals(res.status, 500);
  assertEquals(authDeleted, false);
});

Deno.test("delete-account: deletes data, external assets, then auth user", async () => {
  const order: string[] = [];
  const handler = createDeleteAccountHandler({
    verifyUser: async () => ({ id: USER_ID }),
    deleteUserData: async () => {
      order.push("data");
    },
    deleteExternalAssets: async () => {
      order.push("assets");
    },
    deleteAuthUser: async () => {
      order.push("auth");
    },
  });
  const res = await handler(
    new Request("http://localhost/delete-account", {
      method: "DELETE",
      headers: { Authorization: "Bearer valid-jwt" },
    }),
  );
  assertEquals(res.status, 200);
  assertEquals(order, ["data", "assets", "auth"]);
});

Deno.test("delete-account: passes legacy URL and emits alert on asset cleanup warning", async () => {
  let receivedLegacyUrl: string | null | undefined;
  let alertedCode = "";
  const handler = createDeleteAccountHandler({
    verifyUser: async () => ({ id: USER_ID }),
    getProfileImageUrl: async () => "https://res.cloudinary.com/demo/image/upload/v1/old_avatar.jpg",
    deleteUserData: async () => {},
    deleteExternalAssets: async (_uid, legacyUrl) => {
      receivedLegacyUrl = legacyUrl;
      throw new Error("Cloudinary error");
    },
    deleteAuthUser: async () => {},
    alert: async (_summary, errorCode) => {
      alertedCode = errorCode;
    },
  });
  const res = await handler(
    new Request("http://localhost/delete-account", {
      method: "POST",
      headers: { Authorization: "Bearer valid-jwt" },
    }),
  );
  assertEquals(res.status, 200);
  assertEquals(
    receivedLegacyUrl,
    "https://res.cloudinary.com/demo/image/upload/v1/old_avatar.jpg",
  );
  assertEquals(alertedCode, "cloudinary_cleanup_failed");
});
