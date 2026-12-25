# Google Play Store Listing & Console Declarations Pack

> Use this checklist verbatim when completing Play Console **Store listing** and **Policy → App content**.

---

## 1. Mandatory Store Listing Description (Include Disclaimer!)

> ElderCare helps families coordinate daily caregiving — reminders, check-ins, Safe Zone location alerts (with consent), and caregiver messaging.
>
> **Important Disclaimer:** ElderCare is **not a medical device** and does not diagnose, treat, cure, or prevent any medical condition. Always consult a qualified healthcare professional for medical advice, diagnosis, or treatment. Location, Safe Zone, reminder, and SOS alerts rely on internet connectivity, GPS accuracy, device battery, and third-party push notifications and are **not guaranteed** to be delivered immediately. For life-threatening emergencies, call **112** (or your local emergency services) directly.

---

## 2. Sensitive Permission Declarations & Video Checklist (`REL-05`)

1. **Background Location (`ACCESS_BACKGROUND_LOCATION`)**
   - **Core functionality justification:** Safe Zone exit/entry notifications for a linked caregiver require background geofence monitoring even when the care receiver's screen is locked or the app is closed.
   - **Demo video must show:** (a) In-app Background Location Disclosure dialog (`"even when the app is closed or not in use"`), (b) granting `"Allow all the time"` in Android Settings, (c) exiting a configured Safe Zone with app closed, (d) caregiver receiving the alert.
2. **Health Connect (`android.permission.health.READ_STEPS`)**
   - **Data type:** Steps (Read only).
   - **Use case justification:** Displays daily activity step progress to the care receiver and their explicitly consented linked caregiver(s). Never used for ads, marketing, credit, insurance, or employment.
   - **Demo video must show:** Health Connect prominent disclosure dialog → OS permission screen → steps appearing on dashboard.
3. **Foreground Service — `specialUse` (`AlarmService`)**
   - **Subtype justification:** Persistent looping medication reminder and SOS alert ringing with dismiss/snooze controls until the user responds, including from the lock screen.
   - **Demo video must show:** Scheduled alarm firing from killed/locked state → foreground notification + `AlarmActivity` ringing → Dismiss stopping service.
4. **Full-Screen Intent (`USE_FULL_SCREEN_INTENT`)**
   - **Justification:** Time-sensitive medication alarms and emergency SOS notifications requiring immediate lock-screen visibility.
   - Verify fallback high-priority notification when revoked on Android 14+.

---

## 3. Data Safety Form Mapping (`REL-06` / `REL-07`)

- **Account creation supported?** Yes → Provide hosted `data-deletion.html` URL.
- **Data encrypted in transit?** Yes (TLS/HTTPS).
- **Data categories collected:**
  - Personal info: Name, Email, User ID, Phone number
  - Location: Precise location (app functionality, caregiver sharing with consent)
  - Health & fitness: Fitness info (`READ_STEPS` from Health Connect), Health info (mood check-ins)
  - Messages: In-app 1:1 messages
  - Photos & videos: Profile photo (optional, Cloudinary)
  - App activity & device IDs: Crash logs (Crashlytics, 90d), FCM device token
- **Advertising / Data selling?** No.

---

## 4. Health Apps Declaration & Content Rating (`REL-06`)

- **Health Apps categories:** Activity and fitness; Medication and treatment management.
- **Regulated medical device?** No.
- **IARC questionnaire:** Answer **Yes** to users interacting/communicating with each other (1:1 chat) and sharing physical location (with consent).

---

## 5. Testing Gate (Check Developer Account Type!)

- Personal accounts created after **November 13, 2023** require a **Closed Test** with **≥ 12 opted-in testers continuously for 14 days** before applying for Production access.
