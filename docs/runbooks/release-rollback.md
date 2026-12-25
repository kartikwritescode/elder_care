# Runbook: Release, Rollback, Backups & Secret Rotation (`REL-14`, `REL-15`, `REL-16`)

## 1. Pre-Release Gate
1. Confirm `flutter analyze --no-fatal-infos`, `flutter test`, Deno tests, and `:app:testDebugUnitTest` all pass in CI.
2. Bump `version: X.Y.Z+BUILD` in `pubspec.yaml` (always increment `BUILD`).
3. Build release bundle with Dart obfuscation & symbols:
   ```bash
   flutter build appbundle --release \
     --dart-define-from-file=env/prod.json \
     --obfuscate --split-debug-info=build/symbols/<version>
   ```
4. Verify before uploading:
   - Signed with **upload key** (`keytool -printcert -jarfile app-release.aab`), never debug key.
   - Merged release manifest contains **no** `USE_EXACT_ALARM`, **no** `ACTIVITY_RECOGNITION`, **no** undeclared `foregroundServiceType="location"`, and **does** contain `android.permission.health.READ_STEPS`.
   - Archive `build/app/outputs/mapping/release/mapping.txt` + `build/symbols/<version>` + native symbols with the Git release tag.
   - Confirm 16 KB ELF alignment on all 64-bit `.so` files.

## 2. Staged Rollout Strategy
- Production updates use Google Play **Staged Rollout**: `5% (48h) → 25% (48h) → 50% (24h) → 100%`.
- Monitor Firebase Crashlytics, Play Console Android Vitals (crash rate < 1.09%, ANR < 0.47%), and `ALERT_WEBHOOK_URL`.

## 3. Rollback Procedure
Google Play does **not** allow downgrading users to an older `versionCode`.
1. **Immediate Halt:** Play Console → Release → **Halt rollout**.
2. **Block Broken Clients (if critical security/data bug):** Raise `public.app_config.min_supported_build` so older clients show the non-dismissible **Update Required** dialog.
3. **Database Migrations:** Always forward-only (`expand → migrate → contract`). Never drop columns/tables while older app versions remain active.
4. **Edge Functions:** Redeploy the previous known-good Git tag via `supabase functions deploy <fn>`.
5. **Ship Hotfix:** Fix forward, increment `versionCode`, release at 100% (if critical) after smoke testing on staging.

## 4. Database Backups & Restore Drill (`REL-14`)
- Confirm Supabase plan is **Pro+** (daily automated backups, 7d retention; consider PITR for 7–28d recovery).
- Schedule nightly off-site encrypted `pg_dump` (GitHub Actions runner with TCP 5432 access) to S3/R2/GCS.
- **Quarterly Restore Drill:**
  1. Restore latest dump into a clean staging project.
  2. Verify row counts across `users`, `care_links`, `tasks`, `events`, `sos_alerts`, `user_consents`.
  3. Run `supabase/tests/rls_audit.sql` and confirm zero unauthorized cross-user access.
  4. Record date, RPO, and RTO in `qa/`.

## 5. Secret Rotation Schedule (`REL-15`)
- Rotate every **90–180 days** (or immediately on suspected leak):
  - `CLOUDINARY_API_KEY` & `CLOUDINARY_API_SECRET` (disable unsigned preset `dashsocial`).
  - Meta / Facebook App Secret (Supabase Auth dashboard only).
  - `CRON_SECRET` (update Vault secret + Edge Function secret in lockstep; monitor `cron_heartbeats` for next minute tick).
  - `ALERT_WEBHOOK_URL`.
  - Remove legacy `FIREBASE_SERVER_KEY` once confirmed unused.
