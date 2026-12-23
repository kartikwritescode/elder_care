#!/usr/bin/env node
/**
 * ElderCare Cross-Actor RLS & Edge Function Verification Script (STAGING ONLY)
 *
 * Refuses to execute unless:
 *   1. SUPABASE_URL, SUPABASE_ANON_KEY are set
 *   2. CONFIRM_STAGING_REF explicitly equals the Supabase project ref in SUPABASE_URL
 *   3. Test actor JWTs are provided via env vars:
 *      TOKEN_CAREGIVER_A, TOKEN_RECEIVER_A, TOKEN_CAREGIVER_B,
 *      TOKEN_RECEIVER_B, TOKEN_OUTSIDER_C
 *      ID_CAREGIVER_A, ID_RECEIVER_A, ID_CAREGIVER_B, ID_RECEIVER_B, ID_OUTSIDER_C
 *
 * Performs single, non-destructive cross-actor authorization checks (no floods,
 * no brute-force loops). Run with: node supabase/tests/rls_matrix.mjs
 */

const url = process.env.SUPABASE_URL?.replace(/\/$/, "");
const anonKey = process.env.SUPABASE_ANON_KEY;
const confirmRef = process.env.CONFIRM_STAGING_REF;

if (!url || !anonKey) {
  console.error("ABORT: Set SUPABASE_URL and SUPABASE_ANON_KEY.");
  process.exit(2);
}

const hostRef = new URL(url).hostname.split(".")[0];
if (!confirmRef || confirmRef !== hostRef) {
  console.error(
    `ABORT: Hard Rule 2 guard — set CONFIRM_STAGING_REF=${hostRef} to confirm this is a STAGING project.`,
  );
  process.exit(2);
}

const actors = [
  { name: "anon", token: null, id: null },
  { name: "caregiverA", token: process.env.TOKEN_CAREGIVER_A, id: process.env.ID_CAREGIVER_A },
  { name: "receiverA", token: process.env.TOKEN_RECEIVER_A, id: process.env.ID_RECEIVER_A },
  { name: "caregiverB", token: process.env.TOKEN_CAREGIVER_B, id: process.env.ID_CAREGIVER_B },
  { name: "receiverB", token: process.env.TOKEN_RECEIVER_B, id: process.env.ID_RECEIVER_B },
  { name: "outsiderC", token: process.env.TOKEN_OUTSIDER_C, id: process.env.ID_OUTSIDER_C },
];

const tables = [
  { name: "users", ownerCol: "id" },
  { name: "care_links", ownerCol: "receiver_id" },
  { name: "care_connections", ownerCol: "receiver_id" },
  { name: "user_locations", ownerCol: "user_id" },
  { name: "geofences", ownerCol: "receiver_id" },
  { name: "sos_alerts", ownerCol: "user_id" },
  { name: "tasks", ownerCol: "receiver_id" },
  { name: "events", ownerCol: "receiver_id" },
  { name: "mood_tracking", ownerCol: "user_id" },
  { name: "steps_data", ownerCol: "user_id" },
  { name: "health_vitals", ownerCol: "user_id" },
  { name: "device_status", ownerCol: "user_id" },
  { name: "alarm_instances", ownerCol: "receiver_id" },
  { name: "chats", ownerCol: null },
  { name: "chat_members", ownerCol: "user_id" },
  { name: "messages", ownerCol: "sender_id" },
  { name: "appointments", ownerCol: "user_id" },
  { name: "locations", ownerCol: "user_id" },
  { name: "task_completions", ownerCol: null },
];

async function restSelect(table, filter, token) {
  const headers = { apikey: anonKey };
  if (token) headers.Authorization = `Bearer ${token}`;
  const res = await fetch(`${url}/rest/v1/${table}?select=*&limit=5${filter ? `&${filter}` : ""}`, {
    headers,
  });
  let count = null;
  let body = null;
  try {
    body = await res.json();
    if (Array.isArray(body)) count = body.length;
  } catch {
    // ignore non-JSON
  }
  return { status: res.status, count, error: body?.message ?? null };
}

async function main() {
  const receiverAId = process.env.ID_RECEIVER_A;
  if (!receiverAId) {
    console.error("ABORT: Provide actor ID_* and TOKEN_* environment variables for staging.");
    process.exit(2);
  }

  console.log(`Running read-only cross-actor RLS matrix against STAGING ref: ${hostRef}`);
  console.log("| Table | Actor | Target | HTTP | Rows | Expected | Verdict |");
  console.log("|---|---|---|---:|---:|---|---|");

  for (const t of tables) {
    for (const actor of actors) {
      if (actor.name !== "anon" && !actor.token) {
        console.log(`| ${t.name} | ${actor.name} | receiverA | SKIP | - | missing token | UNVERIFIED |`);
        continue;
      }
      const filter = t.ownerCol ? `${t.ownerCol}=eq.${receiverAId}` : "";
      const expectedAllow = actor.name === "receiverA" || actor.name === "caregiverA";
      const result = await restSelect(t.name, filter, actor.token);
      const leaked = !expectedAllow && result.status === 200 && (result.count ?? 0) > 0;
      const verdict = leaked ? "FAIL (P0 LEAK)" : result.status === 200 ? "OK/CHECK" : `HTTP ${result.status}`;
      console.log(
        `| ${t.name} | ${actor.name} | receiverA | ${result.status} | ${result.count ?? "-"} | ${expectedAllow ? "allow" : "deny/0"} | ${verdict} |`,
      );
    }
  }

  console.log("\nEdge Function single-probe authorization checks:");
  const probes = [
    { label: "send-fcm no token", fn: "send-fcm", token: null, body: { receiverId: receiverAId, data: { type: "sos", title: "probe" } }, expect: [401] },
    { label: "send-fcm anon key", fn: "send-fcm", token: anonKey, body: { receiverId: receiverAId, data: { type: "sos", title: "probe" } }, expect: [401] },
    { label: "send-fcm outsiderC -> receiverA", fn: "send-fcm", token: process.env.TOKEN_OUTSIDER_C, body: { receiverId: receiverAId, data: { type: "sos", title: "probe" } }, expect: [403] },
    { label: "send-fcm caregiverB -> receiverA", fn: "send-fcm", token: process.env.TOKEN_CAREGIVER_B, body: { receiverId: receiverAId, data: { type: "schedule_alarm", alarm_id: "probe", alarm_time: String(Date.now() + 3600000), title: "probe" } }, expect: [403] },
    { label: "trigger-alarms no secret", fn: "trigger-alarms", token: null, body: {}, expect: [401, 500] },
    { label: "cloudinary-sign no token", fn: "cloudinary-sign", token: null, body: { action: "upload" }, expect: [401] },
  ];

  for (const p of probes) {
    if (p.label.includes("outsiderC") && !p.token) {
      console.log(`- ${p.label}: SKIP (missing TOKEN_OUTSIDER_C)`);
      continue;
    }
    if (p.label.includes("caregiverB") && !p.token) {
      console.log(`- ${p.label}: SKIP (missing TOKEN_CAREGIVER_B)`);
      continue;
    }
    const headers = { "Content-Type": "application/json", apikey: anonKey };
    if (p.token) headers.Authorization = `Bearer ${p.token}`;
    const res = await fetch(`${url}/functions/v1/${p.fn}`, {
      method: "POST",
      headers,
      body: JSON.stringify(p.body),
    });
    const expected = Array.isArray(p.expect) ? p.expect : [p.expect];
    const ok = expected.includes(res.status);
    console.log(`- ${p.label}: HTTP ${res.status} (expected ${expected.join("/")}) -> ${ok ? "PASS" : "FAIL"}`);
  }
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
