# ElderCare — Phase 9: Release Candidate Status

> **Date:** 2026-12-25  
> **Git Branch:** `release/production-readiness`  
> **Base Commit:** `e1e966a97909bc071d42434e37b4dd87f8b9c33c` (with consolidated uncommitted working-tree changes)  
> **Release Candidate Status:** **`BLOCKED — NOT GENERATED (Verdict: NO-GO)`**

---

## 1. Why a New Release Candidate AAB Was Not Built in Phase 9

Per Phase 9 gating rules, a release candidate AAB should only be generated after a **`GO`** or appropriately resolved **`CONDITIONAL GO`** verdict. Currently:

- Phase 8 verdict is **`NO-GO`**.
- `android/key.properties` does **not** exist (`False`).
- `env/prod.json` does **not** exist (`False`).
- A local build without `android/key.properties` would silently fall back to **`CN=Android Debug`**, which Google Play rejects.

**Nothing was uploaded to Google Play Console or published.**

---

## 2. Pre-Existing Stale Artifact Inspection (Do NOT Upload!)

An older release AAB built by a prior agent **before** Phase 05 and Phase 07 edits remains on disk:

| Field | Verified Value |
|---|---|
| Path | `build\app\outputs\bundle\release\app-release.aab` |
| Size | `168,503,881 bytes` (`160.70 MB`) |
| Modified | `2026-12-25 12:59:05` *(stale — predates Phase 05, Phase 03 edits, & Phase 07 fixes)* |
| SHA-256 | `72FCE8DA7A3A89779C38BC45492FA2BBF7D6CCC230CAF6F1EBA0FA3792833250` |
| Signing Owner / Issuer | `C=US, O=Android, CN=Android Debug` (**INVALID for Google Play!**) |
| Signature Algorithm | `SHA256withRSA` |
| Version (`pubspec.yaml`) | `1.0.0+1` (`versionName=1.0.0`, `versionCode=1`) |

---

## 3. Exact Build Commands Once Blockers Are Resolved

After completing the manual signing/config/backend steps and committing cleanly:

```powershell
# 1. Verify tests & lint on clean committed state
flutter pub get
flutter analyze --no-pub --no-fatal-infos
flutter test
Push-Location android; .\gradlew.bat :app:testDebugUnitTest :app:lintDebug --no-daemon; Pop-Location

# 2. Build signed production App Bundle (.aab)
flutter build appbundle --release `
  --dart-define-from-file=env/prod.json `
  --obfuscate `
  --split-debug-info=build/symbols/1.0.0+1

# 3. Verify signing cert is your upload key (NOT CN=Android Debug)
keytool -printcert -jarfile build\app\outputs\bundle\release\app-release.aab

# 4. Record size & SHA-256 checksum
Get-Item build\app\outputs\bundle\release\app-release.aab | Select-Object Length, LastWriteTime
Get-FileHash build\app\outputs\bundle\release\app-release.aab -Algorithm SHA256
```
