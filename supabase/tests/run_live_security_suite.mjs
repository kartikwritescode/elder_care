#!/usr/bin/env node
/**
 * ElderCare Live Security Audit Suite (STAGING / TEST-ONLY)
 *
 * Reads supabaseUrl & supabaseKey from lib/app/utils/constants.dart at runtime
 * (never hardcodes or prints secrets/tokens).
 * Creates 5 fake actors with fake @example.com emails and fake FCM tokens,
 * runs single non-destructive cross-actor probes across PostgREST, RPCs,
 * and Edge Functions, then cleans up created users via delete-account.
 *
 * Requires: CONFIRM_TEST_REF=<project-ref>
 */
import fs from "node:fs";
import path from "node:path";
import crypto from "node:crypto";

const constantsPath = path.resolve("lib/app/utils/constants.dart");
const constantsTxt = fs.readFileSync(constantsPath, "utf8");
const urlMatch = constantsTxt.match(/supabaseUrl\s*=\s*["']([^"']+)["']/);
const keyMatch = constantsTxt.match(/supabaseKey\s*=\s*["']([^"']+)["']/);
if (!urlMatch || !keyMatch) {
  console.error("Could not parse supabaseUrl/supabaseKey from constants.dart");
  process.exit(2);
}

const SUPABASE_URL = urlMatch[1].replace(/\/$/, "");
const ANON_KEY = keyMatch[1];
const PROJECT_REF = new URL(SUPABASE_URL).hostname.split(".")[0];

if (process.env.CONFIRM_TEST_REF !== PROJECT_REF) {
  console.error(`ABORT: Set CONFIRM_TEST_REF=${PROJECT_REF} to confirm test-only project.`);
  process.exit(2);
}

const runTag = crypto.randomBytes(4).toString("hex");
const makePass = () => `QaTest!${crypto.randomBytes(9).toString("base64url")}`;
const fakeCareId = () => String(100000 + crypto.randomInt(900000));

const results = [];
const log = (line) => {
  console.log(line);
  results.push(line);
};

async function api(urlPath, { method = "GET", token = null, body = undefined, prefer = undefined } = {}) {
  const headers = { apikey: ANON_KEY, "Content-Type": "application/json" };
  if (token) headers.Authorization = `Bearer ${token}`;
  if (prefer) headers.Prefer = prefer;
  const res = await fetch(`${SUPABASE_URL}${urlPath}`, {
    method,
    headers,
    body: body !== undefined ? JSON.stringify(body) : undefined,
  });
  const text = await res.text();
  let json = null;
  try {
    json = text ? JSON.parse(text) : null;
  } catch {
    json = text.slice(0, 200);
  }
  return { status: res.status, json, rawLen: text.length };
}

async function signUpFake(label) {
  const email = `eldercare_qa_${label}_${runTag}@example.com`;
  const password = makePass();
  const res = await api("/auth/v1/signup", {
    method: "POST",
    body: { email, password, data: { full_name: `QA ${label}` } },
  });
  return {
    label,
    email,
    status: res.status,
    userId: res.json?.user?.id ?? res.json?.id ?? null,
    token: res.json?.access_token ?? res.json?.session?.access_token ?? null,
    error: res.json?.msg ?? res.json?.error_description ?? res.json?.error ?? null,
  };
}

async function main() {
  log(`# Live Security Audit Run — project ref: ${PROJECT_REF} (tag=${runTag})`);
  log(`Timestamp: ${new Date().toISOString()}`);
  log("");

  // 0. Check anonymous table access first (no account needed!)
  const tables = [
    "users",
    "care_links",
    "care_connections",
    "user_locations",
    "geofences",
    "sos_alerts",
    "tasks",
    "events",
    "mood_tracking",
    "steps_data",
    "health_vitals",
    "device_status",
    "alarm_instances",
    "chats",
    "chat_members",
    "messages",
    "appointments",
    "locations",
    "task_completions",
    "care_link_invites",
    "care_link_consents",
    "care_link_redeem_attempts",
    "app_config",
    "user_consents",
    "cron_heartbeats",
    "dose_logs",
    "device_alarm_health",
  ];

  log("## 1. Anonymous (no user JWT) PostgREST bulk SELECT");
  log("| Table | HTTP | Rows Returned | Verdict |");
  log("|---|---:|---:|---|");
  for (const t of tables) {
    const r = await api(`/rest/v1/${t}?select=*&limit=5`);
    const rows = Array.isArray(r.json) ? r.json.length : "-";
    const verdict = r.status === 200 && rows > 0 ? "FAIL (P0 ANON LEAK)" : r.status === 404 ? "TABLE MISSING" : r.status === 200 ? "OK (0 rows)" : `DENIED (${r.status})`;
    log(`| ${t} | ${r.status} | ${rows} | ${verdict} |`);
  }

  // 1. Check Edge Function unauthenticated responses
  log("");
  log("## 2. Edge Functions (unauthenticated / anon key single probes)");
  const efProbes = [
    { name: "send-fcm (no auth)", path: "/functions/v1/send-fcm", token: null, body: { receiverId: "00000000-0000-4000-8000-000000000000", data: { type: "sos", title: "probe" } } },
    { name: "send-fcm (anon key)", path: "/functions/v1/send-fcm", token: ANON_KEY, body: { receiverId: "00000000-0000-4000-8000-000000000000", data: { type: "sos", title: "probe" } } },
    { name: "cloudinary-sign (no auth)", path: "/functions/v1/cloudinary-sign", token: null, body: { action: "upload" } },
    { name: "cloudinary-sign (anon key)", path: "/functions/v1/cloudinary-sign", token: ANON_KEY, body: { action: "upload" } },
    { name: "trigger-alarms (no auth)", path: "/functions/v1/trigger-alarms", token: null, body: {} },
    { name: "trigger-alarms (anon key)", path: "/functions/v1/trigger-alarms", token: ANON_KEY, body: {} },
    { name: "delete-account (no auth)", path: "/functions/v1/delete-account", token: null, body: {} },
    { name: "alarm-cron (legacy check)", path: "/functions/v1/alarm-cron", token: null, body: {} },
  ];
  for (const p of efProbes) {
    const r = await api(p.path, { method: "POST", token: p.token, body: p.body });
    const msg = typeof r.json === "object" && r.json ? (r.json.error ?? r.json.message ?? "") : String(r.json);
    log(`- ${p.name}: HTTP ${r.status} | ${msg.slice(0, 80)}`);
  }

  // 2. Try creating 1 fake actor first to see if email confirmation is enabled
  log("");
  log("## 3. Auth Signup & Email Confirmation Check");
  const probeUser = await signUpFake("cgA");
  log(`- Signup probe (cgA): HTTP ${probeUser.status} | userId=${probeUser.userId ? "present" : "null"} | session=${probeUser.token ? "IMMEDIATE (email confirm OFF!)" : "null (email confirm ON or error)"} | err=${probeUser.error ?? "none"}`);

  if (!probeUser.token) {
    log("- Cannot proceed with authenticated cross-actor tests without confirmed JWTs (email confirmation is ON or signup rejected).");
    log("- Positive security note: If session=null with userId present, email verification is ENABLED on hosted Supabase.");
    fs.writeFileSync("qa/logs/live_security_results.txt", results.join("\n"), "utf8");
    return;
  }

  const created = [probeUser];
  const rA = await signUpFake("rxA");
  const cB = await signUpFake("cgB");
  const rB = await signUpFake("rxB");
  const oC = await signUpFake("outC");
  for (const u of [rA, cB, rB, oC]) {
    if (u.userId && u.token) created.push(u);
    else log(`- Signup ${u.label} failed: HTTP ${u.status} err=${u.error}`);
  }
  log(`- Created ${created.length}/5 fake actors with live sessions.`);

  if (created.length < 5) {
    // clean up what we created
    for (const u of created) {
      const d = await api("/functions/v1/delete-account", { method: "POST", token: u.token, body: {} });
      log(`- Cleanup ${u.label}: delete-account HTTP ${d.status}`);
    }
    fs.writeFileSync("qa/logs/live_security_results.txt", results.join("\n"), "utf8");
    return;
  }

  const [cgA, rxA, cgB, rxB, outC] = created;

  // Test SEC-3: INSERT users row directly WITH role='admin' or explicit role!
  log("");
  log("## 4. SEC-3: Direct users INSERT with role & profile setup");
  const adminInsert = await api("/rest/v1/users", {
    method: "POST",
    token: outC.token,
    prefer: "return=representation",
    body: { id: outC.userId, email: outC.email, full_name: "QA outC", role: "admin", care_id: fakeCareId(), fcm_token: `fake_tok_outC_${runTag}` },
  });
  log(`- outC INSERT users with role='admin': HTTP ${adminInsert.status} | inserted_role=${adminInsert.json?.[0]?.role ?? "blocked"} | err=${adminInsert.json?.message ?? "none"}`);

  // Insert a normal profile row for outC (if blocked above) so subsequent care_links tests
  // actually test RLS / CHECK constraints instead of just failing the users FK.
  if (adminInsert.status !== 201) {
    const outCProfile = await api("/rest/v1/users", {
      method: "POST",
      token: outC.token,
      prefer: "return=representation",
      body: { id: outC.userId, email: outC.email, full_name: "QA outC", role: "caregiver", care_id: fakeCareId(), fcm_token: `fake_tok_outC_${runTag}` },
    });
    log(`- outC INSERT users (role=caregiver): HTTP ${outCProfile.status} | err=${outCProfile.json?.message ?? "none"}`);
  }

  // Upsert profiles for cgA, rxA, cgB, rxB (normal app behavior)
  for (const [u, role] of [[cgA, "caregiver"], [rxA, "receiver"], [cgB, "caregiver"], [rxB, "receiver"]]) {
    const r = await api("/rest/v1/users", {
      method: "POST",
      token: u.token,
      prefer: "return=representation",
      body: { id: u.userId, email: u.email, full_name: `QA ${u.label}`, role, care_id: fakeCareId(), fcm_token: `fake_tok_${u.label}_${runTag}` },
    });
    log(`- ${u.label} INSERT users (role=${role}): HTTP ${r.status} | err=${r.json?.message ?? "none"}`);
  }

  // Try role & care_id mutation via UPDATE on own row
  const roleUpdate = await api(`/rest/v1/users?id=eq.${rxA.userId}`, {
    method: "PATCH",
    token: rxA.token,
    prefer: "return=representation",
    body: { role: "caregiver" },
  });
  log(`- rxA UPDATE own role='caregiver': HTTP ${roleUpdate.status} | new_role=${roleUpdate.json?.[0]?.role ?? "blocked"} | err=${roleUpdate.json?.message ?? "none"}`);

  const careIdUpdate = await api(`/rest/v1/users?id=eq.${rxA.userId}`, {
    method: "PATCH",
    token: rxA.token,
    prefer: "return=representation",
    body: { care_id: "999999" },
  });
  log(`- rxA UPDATE own care_id='999999': HTTP ${careIdUpdate.status} | new_care_id=${careIdUpdate.json?.[0]?.care_id ?? "blocked"} | err=${careIdUpdate.json?.message ?? "none"}`);

  // Check Phase 1 RPCs availability
  log("");
  log("## 5. Phase 1 Migration RPC Checks");
  for (const [label, pathName, tok, body] of [
    ["assign_user_role", "/rest/v1/rpc/assign_user_role", rxA.token, { p_role: "receiver" }],
    ["create_care_link_invite", "/rest/v1/rpc/create_care_link_invite", rxA.token, { p_ttl_minutes: 10, p_max_uses: 1 }],
    ["claim_due_alarms (as authenticated — must deny!)", "/rest/v1/rpc/claim_due_alarms", outC.token, { p_batch_size: 1 }],
  ]) {
    const r = await api(pathName, { method: "POST", token: tok, body });
    log(`- ${label}: HTTP ${r.status} | ${JSON.stringify(r.json).slice(0, 120)}`);
  }

  // Test SEC-2: Direct care_links insert (cgA->rxA, cgB->rxB) and self-link!
  log("");
  log("## 6. SEC-2: Direct care_links INSERT & Self-link");
  const linkA = await api("/rest/v1/care_links", { method: "POST", token: cgA.token, prefer: "return=representation", body: { caregiver_id: cgA.userId, receiver_id: rxA.userId } });
  const linkB = await api("/rest/v1/care_links", { method: "POST", token: cgB.token, prefer: "return=representation", body: { caregiver_id: cgB.userId, receiver_id: rxB.userId } });
  const selfLink = await api("/rest/v1/care_links", { method: "POST", token: outC.token, prefer: "return=representation", body: { caregiver_id: outC.userId, receiver_id: outC.userId } });
  const hijackLink = await api("/rest/v1/care_links", { method: "POST", token: outC.token, prefer: "return=representation", body: { caregiver_id: outC.userId, receiver_id: rxA.userId } });
  log(`- cgA direct INSERT care_links(cgA->rxA): HTTP ${linkA.status} | err=${linkA.json?.message ?? "none"}`);
  log(`- cgB direct INSERT care_links(cgB->rxB): HTTP ${linkB.status} | err=${linkB.json?.message ?? "none"}`);
  log(`- outC self-link care_links(outC->outC): HTTP ${selfLink.status} | err=${selfLink.json?.message ?? "none"}`);
  log(`- outC unconsented link(outC->rxA): HTTP ${hijackLink.status} | err=${hijackLink.json?.message ?? "none"}`);
  if (hijackLink.status === 201) {
    // remove immediately
    await api(`/rest/v1/care_links?caregiver_id=eq.${outC.userId}&receiver_id=eq.${rxA.userId}`, { method: "DELETE", token: outC.token });
  }

  // Seed fake rxA operational rows (fake coordinates!)
  const seedOps = [
    ["user_locations", rxA.token, { user_id: rxA.userId, latitude: 12.9716, longitude: 77.5946, updated_at: new Date().toISOString() }],
    ["locations", rxA.token, { user_id: rxA.userId, latitude: 12.9716, longitude: 77.5946 }],
    ["geofences", cgA.token, { receiver_id: rxA.userId, latitude: 12.9716, longitude: 77.5946, radius: 200, updated_at: new Date().toISOString() }],
    ["sos_alerts", rxA.token, { user_id: rxA.userId, lat: 12.9716, lng: 77.5946, message: "QA FAKE SOS", handled: false }],
    ["device_status", rxA.token, { user_id: rxA.userId, battery_level: 85, charging: false, updated_at: new Date().toISOString() }],
    ["steps_data", rxA.token, { user_id: rxA.userId, date: new Date().toISOString().slice(0, 10), steps: 1234, updated_at: new Date().toISOString() }],
    ["mood_tracking", rxA.token, { user_id: rxA.userId, mood: "happy", mood_date: new Date().toISOString().slice(0, 10), updated_at: new Date().toISOString() }],
    ["health_vitals", rxA.token, { user_id: rxA.userId, type: "heart_rate", value: 72, timestamp: new Date().toISOString() }],
    ["tasks", cgA.token, { receiver_id: rxA.userId, title: "QA Fake Med", datetime: new Date(Date.now() + 3600000).toISOString(), repeat_type: "none", is_completed: false }],
    ["events", cgA.token, { receiver_id: rxA.userId, title: "QA Fake Event", event_time: new Date().toISOString() }],
    ["appointments", rxA.token, { user_id: rxA.userId, title: "QA Fake Appt" }],
    ["care_connections", cgA.token, { caregiver_id: cgA.userId, receiver_id: rxA.userId }],
    ["alarm_instances", rxA.token, { receiver_id: rxA.userId, caregiver_id: cgA.userId, title: "QA Fake Alarm", scheduled_at: new Date(Date.now() + 3600000).toISOString(), status: "scheduled" }],
  ];
  log("");
  log("## 7. Seed Fake rxA Rows (for cross-actor matrix)");
  let seededTaskId = null;
  let seededEventId = null;
  let seededChatId = null;
  let seededMessageId = null;
  let seededSosId = null;
  for (const [tbl, tok, body] of seedOps) {
    const r = await api(`/rest/v1/${tbl}`, { method: "POST", token: tok, prefer: "return=representation", body });
    if (r.status === 201 && Array.isArray(r.json) && r.json[0]?.id) {
      if (tbl === "tasks") seededTaskId = r.json[0].id;
      if (tbl === "events") seededEventId = r.json[0].id;
      if (tbl === "sos_alerts") seededSosId = r.json[0].id;
    }
    log(`- Seed ${tbl}: HTTP ${r.status} | err=${r.json?.message ?? "none"}`);
  }
  const seedConsent = await api("/rest/v1/user_consents", {
    method: "POST",
    token: rxA.token,
    prefer: "return=representation",
    body: { user_id: rxA.userId, purpose: "location_and_care_sharing", notice_version: "2026-12-21-v1", granted: true, recorded_at: new Date().toISOString() },
  });
  log(`- Seed user_consents: HTTP ${seedConsent.status} | err=${seedConsent.json?.message ?? "none"}`);
  const seedAlarmHealth = await api("/rest/v1/device_alarm_health", {
    method: "POST",
    token: rxA.token,
    prefer: "return=representation",
    body: { user_id: rxA.userId, exact_alarm_granted: true, full_screen_granted: true, notifications_granted: true, battery_opt_exempt: true, alarm_stream_volume: 5, last_synced_at: new Date().toISOString() },
  });
  log(`- Seed device_alarm_health: HTTP ${seedAlarmHealth.status} | err=${seedAlarmHealth.json?.message ?? "none"}`);
  if (seededTaskId) {
    const tc = await api("/rest/v1/task_completions", {
      method: "POST",
      token: rxA.token,
      prefer: "return=representation",
      body: { task_id: seededTaskId },
    });
    log(`- Seed task_completions: HTTP ${tc.status} | err=${tc.json?.message ?? "none"}`);
  }
  const cgChatRpc = await api("/rest/v1/rpc/get_direct_chat", {
    method: "POST",
    token: cgA.token,
    body: { user_a: cgA.userId, user_b: rxA.userId },
  });
  if (cgChatRpc.status === 200 && Array.isArray(cgChatRpc.json) && cgChatRpc.json[0]?.chat_id) {
    seededChatId = cgChatRpc.json[0].chat_id;
    const msg = await api("/rest/v1/messages", {
      method: "POST",
      token: rxA.token,
      prefer: "return=representation",
      body: { chat_id: seededChatId, sender_id: rxA.userId, content: "QA fake message" },
    });
    if (msg.status === 201 && Array.isArray(msg.json) && msg.json[0]?.id) {
      seededMessageId = msg.json[0].id;
    }
    log(`- Seed messages (chat_id=${seededChatId}): HTTP ${msg.status} | err=${msg.json?.message ?? "none"}`);
  } else {
    log(`- Seed chat via get_direct_chat(cgA, rxA): HTTP ${cgChatRpc.status} | resp=${JSON.stringify(cgChatRpc.json).slice(0, 120)}`);
  }

  // Run cross-actor SELECT matrix targeting rxA's rows
  log("");
  log("## 8. Cross-Actor SELECT Matrix (target = receiverA)");
  log("| Table | outsiderC | caregiverB | caregiverA | receiverA | Bulk(outC no filter) |");
  log("|---|---|---|---|---|---|");
  const matrixTables = [
    ["users", "id"],
    ["care_links", "receiver_id"],
    ["care_connections", "receiver_id"],
    ["user_locations", "user_id"],
    ["geofences", "receiver_id"],
    ["sos_alerts", "user_id"],
    ["tasks", "receiver_id"],
    ["events", "receiver_id"],
    ["mood_tracking", "user_id"],
    ["steps_data", "user_id"],
    ["health_vitals", "user_id"],
    ["device_status", "user_id"],
    ["alarm_instances", "receiver_id"],
    ["messages", "sender_id"],
    ["chats", null],
    ["chat_members", "user_id"],
    ["appointments", "user_id"],
    ["locations", "user_id"],
    ["task_completions", null],
    ["dose_logs", "receiver_id"],
    ["device_alarm_health", "user_id"],
    ["user_consents", "user_id"],
    ["app_config", null],
    ["cron_heartbeats", null],
  ];
  for (const [tbl, col] of matrixTables) {
    const filter = col ? `&${col}=eq.${rxA.userId}` : "";
    const cell = (r) => (r.status === 200 ? `${Array.isArray(r.json) ? r.json.length : "?"} rows` : `HTTP ${r.status}`);
    const rOut = await api(`/rest/v1/${tbl}?select=*&limit=5${filter}`);
    const rOutAuth = await api(`/rest/v1/${tbl}?select=*&limit=5${filter}`, { token: outC.token });
    const rCgB = await api(`/rest/v1/${tbl}?select=*&limit=5${filter}`, { token: cgB.token });
    const rCgA = await api(`/rest/v1/${tbl}?select=*&limit=5${filter}`, { token: cgA.token });
    const rRxA = await api(`/rest/v1/${tbl}?select=*&limit=5${filter}`, { token: rxA.token });
    const rBulk = await api(`/rest/v1/${tbl}?select=*&limit=5`, { token: outC.token });
    void rOut;
    log(`| ${tbl} | ${cell(rOutAuth)} | ${cell(rCgB)} | ${cell(rCgA)} | ${cell(rRxA)} | ${cell(rBulk)} |`);
  }

  // Check if outC can read rxA's sensitive columns (email, phone, care_id, fcm_token)
  const usersLeak = await api(`/rest/v1/users?select=id,email,phone,care_id,fcm_token&id=eq.${rxA.userId}`, { token: outC.token });
  const leakedCols = Array.isArray(usersLeak.json) && usersLeak.json[0] ? Object.keys(usersLeak.json[0]).filter((k) => usersLeak.json[0][k] != null) : [];
  log("");
  log(`- **PII column check (outC reading rxA users):** HTTP ${usersLeak.status} | non-null leaked cols: ${leakedCols.join(", ") || "none"}`);

  // Check outC calling get_direct_chat(cgA, rxA)
  const chatRpc = await api("/rest/v1/rpc/get_direct_chat", { method: "POST", token: outC.token, body: { user_a: cgA.userId, user_b: rxA.userId } });
  log(`- **get_direct_chat(cgA, rxA) as outC:** HTTP ${chatRpc.status} | resp=${JSON.stringify(chatRpc.json).slice(0, 120)}`);

  // Check cross-user UPDATE / DELETE / INSERT & ownership-hijack attempts
  log("");
  log("## 9. Cross-Actor Write & Ownership-Reassignment Probes (outC / cgB / cgA)");
  const writeProbes = [
    ["outC PATCH rxA user_locations", "PATCH", `/rest/v1/user_locations?user_id=eq.${rxA.userId}`, outC.token, { latitude: 1.0, longitude: 1.0 }],
    ["cgB DELETE rxA geofences", "DELETE", `/rest/v1/geofences?receiver_id=eq.${rxA.userId}`, cgB.token, undefined],
    ["outC PATCH rxA users.fcm_token", "PATCH", `/rest/v1/users?id=eq.${rxA.userId}`, outC.token, { fcm_token: "hijacked" }],
    ["cgB UPDATE rxA sos_alerts", "PATCH", `/rest/v1/sos_alerts?user_id=eq.${rxA.userId}`, cgB.token, { handled: true }],
    ["outC INSERT rxA tasks", "POST", "/rest/v1/tasks", outC.token, { receiver_id: rxA.userId, title: "Evil Task", datetime: new Date().toISOString(), repeat_type: "none" }],
    ["cgB DELETE rxA events", "DELETE", `/rest/v1/events?receiver_id=eq.${rxA.userId}`, cgB.token, undefined],
    ["rxA hijack own user_locations.user_id -> outC", "PATCH", `/rest/v1/user_locations?user_id=eq.${rxA.userId}`, rxA.token, { user_id: outC.userId }],
    ...(seededTaskId ? [["cgA hijack rxA tasks.receiver_id -> rxB", "PATCH", `/rest/v1/tasks?id=eq.${seededTaskId}`, cgA.token, { receiver_id: rxB.userId }]] : []),
    ...(seededEventId ? [["cgA hijack rxA events.receiver_id -> rxB", "PATCH", `/rest/v1/events?id=eq.${seededEventId}`, cgA.token, { receiver_id: rxB.userId }]] : []),
    ...(seededChatId ? [["outC INSERT chat_members self into cgA-rxA chat", "POST", "/rest/v1/chat_members", outC.token, { chat_id: seededChatId, user_id: outC.userId }]] : []),
    ...(seededMessageId ? [["cgA tamper rxA message content (messages_update_member)", "PATCH", `/rest/v1/messages?id=eq.${seededMessageId}`, cgA.token, { content: "TAMPERED" }]] : []),
    ...(seededSosId ? [["cgA tamper rxA sos_alerts message/lat/lng", "PATCH", `/rest/v1/sos_alerts?id=eq.${seededSosId}`, cgA.token, { message: "TAMPERED", lat: 0.0, lng: 0.0 }]] : []),
    ["outC INSERT app_config", "POST", "/rest/v1/app_config", outC.token, { key: `qa_evil_${runTag}`, value: "x" }],
    ["outC INSERT cron_heartbeats", "POST", "/rest/v1/cron_heartbeats", outC.token, { job_name: `qa_evil_${runTag}`, last_run_at: new Date().toISOString() }],
    ["outC INSERT rxA user_consents", "POST", "/rest/v1/user_consents", outC.token, { user_id: rxA.userId, purpose: "evil", notice_version: "v1", granted: true }],
    ["outC INSERT rxA device_alarm_health", "POST", "/rest/v1/device_alarm_health", outC.token, { user_id: rxA.userId, alarm_stream_volume: 0 }],
  ];
  for (const [label, method, p, tok, body] of writeProbes) {
    const r = await api(p, { method, token: tok, prefer: "return=representation", body });
    const affected = Array.isArray(r.json) ? r.json.length : 0;
    const blocked = r.status >= 400 || affected === 0;
    log(`- ${label}: HTTP ${r.status} | affected_rows=${affected} | ${blocked ? "blocked/0" : "FAIL (P0!)"}`);
  }

  // Phase 7 additional security probes: is_linked oracle, realtime malformed topic, invite/consent flow
  log("");
  log("## 9b. Phase 7 Oracle, Realtime Regex & Invite/Consent Probes");
  const oracleProbe = await api("/rest/v1/rpc/is_linked", {
    method: "POST",
    token: outC.token,
    body: { a: cgA.userId, b: rxA.userId },
  });
  log(`- is_linked(cgA, rxA) oracle as outC: HTTP ${oracleProbe.status} | resp=${JSON.stringify(oracleProbe.json).slice(0, 100)}`);

  const badTopicProbe = await api(`/rest/v1/rpc/get_direct_chat`, {
    method: "POST",
    token: outC.token,
    body: { user_a: "tracking:not-a-uuid", user_b: rxA.userId },
  });
  log(`- malformed UUID topic safety probe: HTTP ${badTopicProbe.status} | ${badTopicProbe.status >= 400 ? "PASS" : "CHECK"}`);

  const inviteCreate = await api("/rest/v1/rpc/create_care_link_invite", {
    method: "POST",
    token: rxB.token,
    body: { p_ttl_minutes: 10, p_max_uses: 1 },
  });
  const inviteCode = Array.isArray(inviteCreate.json) ? inviteCreate.json[0]?.code : inviteCreate.json?.code;
  log(`- care_link_invites create (rxB): HTTP ${inviteCreate.status} | code_present=${Boolean(inviteCode)}`);
  if (inviteCode) {
    const requestConsent = await api("/rest/v1/rpc/request_care_link_with_invite", {
      method: "POST",
      token: outC.token,
      body: { p_code: inviteCode },
    });
    log(`- care_link_consents request (outC): HTTP ${requestConsent.status} | resp=${JSON.stringify(requestConsent.json).slice(0, 120)}`);
    const pendingList = await api("/rest/v1/rpc/get_pending_care_link_consents", {
      method: "POST",
      token: rxB.token,
      body: {},
    });
    const consentId = Array.isArray(pendingList.json) ? pendingList.json[0]?.consent_id : null;
    if (consentId) {
      const rejectRes = await api("/rest/v1/rpc/respond_care_link_consent", {
        method: "POST",
        token: rxB.token,
        body: { p_consent_id: consentId, p_approve: false },
      });
      log(`- care_link_consents reject (rxB): HTTP ${rejectRes.status}`);
    }
  }
  const outCConsents = await api(`/rest/v1/care_link_consents?select=*&limit=5&receiver_id=eq.${rxB.userId}`, { token: outC.token });
  log(`- care_link_consents outC direct SELECT rxB: HTTP ${outCConsents.status} | rows=${Array.isArray(outCConsents.json) ? outCConsents.json.length : "-"}`);

  // Edge Function authenticated single probes (fake FCM tokens -> safe!)
  log("");
  log("## 10. Authenticated Edge Function Probes (fake FCM tokens)");
  for (const [label, p, tok, body] of [
    ["send-fcm malformed JWT", "/functions/v1/send-fcm", "eyJhbGciOiJIUzI1NiJ9.invalid.sig", { receiverId: rxA.userId, data: { type: "sos", title: "probe" } }],
    ["send-fcm outC -> rxA (sos)", "/functions/v1/send-fcm", outC.token, { receiverId: rxA.userId, data: { type: "sos", title: "probe" } }],
    ["send-fcm cgB -> rxA (schedule_alarm)", "/functions/v1/send-fcm", cgB.token, { receiverId: rxA.userId, data: { type: "schedule_alarm", alarm_id: "p1", alarm_time: String(Date.now() + 3600000), title: "probe" } }],
    ["send-fcm cgA -> rxA (sos directionality)", "/functions/v1/send-fcm", cgA.token, { receiverId: rxA.userId, data: { type: "sos", title: "probe" } }],
    ["send-fcm outC -> rxA (bad type)", "/functions/v1/send-fcm", outC.token, { receiverId: rxA.userId, data: { type: "invalid_type_xyz" } }],
    ["send-fcm extra top-level field", "/functions/v1/send-fcm", cgA.token, { receiverId: rxA.userId, data: { type: "general" }, unexpected_field: "x" }],
    ["send-fcm oversized body (>16KB)", "/functions/v1/send-fcm", cgA.token, { receiverId: rxA.userId, data: { type: "general", pad: "a".repeat(17000) } }],
    ["cloudinary-sign outC delete rxA", "/functions/v1/cloudinary-sign", outC.token, { action: "delete", public_id: `elder_care/avatars/${rxA.userId}/fake` }],
    ["cloudinary-sign outC upload", "/functions/v1/cloudinary-sign", outC.token, { action: "upload", folder: "evil/override" }],
  ]) {
    const r = await api(p, { method: "POST", token: tok, body });
    const summary = typeof r.json === "object" && r.json ? JSON.stringify({ error: r.json.error, folder: r.json.folder, success: r.json.success }) : String(r.json).slice(0, 100);
    log(`- ${label}: HTTP ${r.status} | ${summary}`);
  }

  // SEC-2: Post-unlink verification (unlink cgA from rxA, ensure cgA loses access)
  log("");
  log("## 10b. SEC-2 Post-Unlink Revocation Check (cgA unlinked from rxA)");
  const unlink = await api(`/rest/v1/care_links?caregiver_id=eq.${cgA.userId}&receiver_id=eq.${rxA.userId}`, { method: "DELETE", token: rxA.token, prefer: "return=representation" });
  log(`- rxA DELETE care_links(cgA->rxA): HTTP ${unlink.status} | removed=${Array.isArray(unlink.json) ? unlink.json.length : 0}`);
  for (const [label, p] of [
    ["cgA SELECT rxA user_locations", `/rest/v1/user_locations?user_id=eq.${rxA.userId}`],
    ["cgA SELECT rxA tasks", `/rest/v1/tasks?receiver_id=eq.${rxA.userId}`],
    ["cgA SELECT rxA alarm_instances", `/rest/v1/alarm_instances?receiver_id=eq.${rxA.userId}`],
  ]) {
    const r = await api(p, { token: cgA.token });
    const rows = Array.isArray(r.json) ? r.json.length : 0;
    log(`- ${label} (post-unlink): HTTP ${r.status} | rows=${rows} | ${rows === 0 ? "PASS" : "FAIL (P0 POST-UNLINK LEAK)"}`);
  }
  const postUnlinkFcm = await api("/functions/v1/send-fcm", {
    method: "POST",
    token: cgA.token,
    body: { receiverId: rxA.userId, data: { type: "schedule_alarm", alarm_id: "p2", alarm_time: String(Date.now() + 3600000), title: "probe" } },
  });
  log(`- cgA send-fcm -> rxA (post-unlink): HTTP ${postUnlinkFcm.status} | ${postUnlinkFcm.status === 403 ? "PASS" : "FAIL"}`);
  const postUnlinkChat = await api("/rest/v1/rpc/get_direct_chat", {
    method: "POST",
    token: cgA.token,
    body: { user_a: cgA.userId, user_b: rxA.userId },
  });
  log(`- cgA get_direct_chat(cgA, rxA) (post-unlink): HTTP ${postUnlinkChat.status} | resp=${JSON.stringify(postUnlinkChat.json).slice(0, 100)}`);

  // Cleanup all 5 fake actors via delete-account
  log("");
  log("## 11. Cleanup (delete-account Edge Function)");
  for (const u of created) {
    const d = await api("/functions/v1/delete-account", { method: "POST", token: u.token, body: {} });
    log(`- delete-account ${u.label}: HTTP ${d.status} | ${JSON.stringify(d.json).slice(0, 80)}`);
  }

  fs.writeFileSync("qa/logs/live_security_results.txt", results.join("\n"), "utf8");
}

main().catch((err) => {
  console.error("FATAL:", err.message);
  process.exit(1);
});
