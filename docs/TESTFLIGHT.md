# Getting Well Ping to testers via TestFlight

Build and upload from Xcode on this Mac; testers install from the TestFlight
app on their own phones. You never need their device.

```
Xcode: Archive → Upload ──▶ App Store Connect ──▶ TestFlight ──▶ tester's phone
```

## What you need
- A paid Apple Developer account (team `T3SQY48WZ7`).
- Xcode 26 on an Apple Silicon Mac, signed in with that account
  (Xcode → Settings → Accounts).

---

## Once: create the app in App Store Connect
1. <https://appstoreconnect.apple.com> → **Apps** → **＋** → **New App**.
2. Platform **iOS**, name "Well Ping", bundle ID **`com.ololiti.skWellPing`**.
   If it isn't listed, register it at
   <https://developer.apple.com/account/resources/identifiers/list> with the
   **HealthKit** capability on.

## Every build: archive and upload
1. Bump the build number: target **WellPing** → General → **Build** (any number
   higher than the last upload). App Store Connect rejects reused numbers.
2. Select **Any iOS Device (arm64)** as the run destination.
3. **Product → Archive.**
4. In the Organizer that opens: **Distribute App → TestFlight & App Store →
   Distribute**. Automatic signing creates the certificate and profile.
5. Wait for processing (about 10–30 min; you get an email). The build appears
   under your app → **TestFlight**.

The encryption question is answered in the build settings
(`ITSAppUsesNonExemptEncryption = NO`), so builds don't stop at
"Missing Compliance".

## Once per tester: invite them

| | Internal tester | External tester |
|---|---|---|
| How | Add to your App Store Connect team (Users and Access), then to an internal group | TestFlight → **External Testing** → new group → add their email, or enable a public link |
| Review | None; available immediately | First build goes through Beta App Review (usually about a day) |
| Trade-off | They get a role in your developer account | You fill in Test Information (what to test, feedback email) |

The tester installs **TestFlight** from the App Store, opens the invite, and
taps **Install**. Later builds appear in TestFlight automatically. Each build
expires after **90 days**.

---

## Screen Time (Family Controls)

TestFlight and App Store builds need Apple's Family Controls **distribution**
entitlement, which Apple grants on request:
<https://developer.apple.com/contact/request/family-controls-distribution>.
Request it for both `com.ololiti.skWellPing` and
`com.ololiti.skWellPing.ScreenTimeReport`.

**Current state: shipping without it.** The app target doesn't embed or depend
on `ScreenTimeReport`, the WellPing scheme doesn't archive it, and
`Config/WellPing.entitlements` has no `family-controls` key. The app detects
the missing extension (`ScreenTimeAuth.isAvailable`) and the check-in card shows
an "Open Screen Time" link instead of the in-app report; entry is manual either
way. The extension's code and target are still in the project.

**To turn it back on once Apple approves:**
1. Add `com.apple.developer.family-controls` = `YES` back to
   `Config/WellPing.entitlements` (the extension's own entitlements file still
   has it).
2. Target **WellPing** → General → **Frameworks, Libraries, and Embedded
   Content** → **＋** → `ScreenTimeReport.appex`. This restores the embed and
   the dependency.
3. Product → Scheme → Edit Scheme → Build → tick **Archive** for
   ScreenTimeReport.

No code changes needed; the report UI reappears on its own.

## If the upload fails
- **Signing / "no profiles" errors**: the App ID isn't registered, or a
  capability (HealthKit, Family Controls) isn't enabled or approved for it.
- **"bundle version must be higher"**: bump the build number and archive again.
