# Installing Well Ping on your iPhone

No App Store, no developer program fee. Xcode signs the app with your ordinary
Apple ID and installs it over a cable.

---

## One-time setup

### 1. Sign in to Xcode

Xcode → Settings → Accounts → **+** → Apple ID. Sign in with your normal Apple
ID. Xcode calls this a **Personal Team**.

### 2. Set the signing team

Open `WellPing.xcodeproj`, select the **WellPing** target → **Signing &
Capabilities**:

- **Automatically manage signing**: on
- **Team**: your personal team
- **Bundle Identifier**: change `com.wellping.WellPing` to something unique to
  you, e.g. `com.aditi.WellPing`. Bundle IDs are globally unique; if someone
  else has registered the default, signing fails with a confusing error.

### 3. Plug in your phone and run

Select your iPhone from the device menu, press **⌘R**.

The first run fails with *"Untrusted Developer."* On the phone: **Settings →
General → VPN & Device Management → [your Apple ID] → Trust**. Run again.

---

## The 7-day thing

A free Personal Team's signing certificate **expires after 7 days**. When it
does, the icon stays on your home screen but tapping it does nothing.

**The fix:** plug in, press ⌘R. Takes about 30 seconds.

**Your data survives** — reinstalling over the top with the same bundle ID keeps
the database. Data is only lost if you *delete* the app.

Other free-tier limits: 3 sideloaded apps per device, 10 App IDs per 7 days.

A paid Apple Developer Program membership ($99/yr) extends the cycle to 12
months. Nothing in Well Ping requires it — see `DESIGN.md` §2.3.

---

## After first launch

### Notifications

The app asks on first launch. If you decline, re-enable at **Settings →
Well Ping → Notifications**.

**Sleep Focus:** your Focus starts at midnight and the evening ping is at 11pm,
so they don't collide. If you ever move Focus earlier — or the ping later — the
ping will be silently suppressed. The fix is **Settings → Focus → Sleep →
Allowed Apps → add Well Ping**, or change the ping time in Well Ping's settings.

### Apple Health (and Fitbit)

Well Ping reads steps, workouts, and sleep so you don't log them by hand.

1. In Well Ping: **Settings → Health → Connect Apple Health**, then allow the
   categories in the system sheet.
2. **For Fitbit data, you must turn on the Health sync inside the Fitbit app** —
   it is **off by default**. Fitbit app → Account → Fitbit devices → *Apple
   Health* → enable Steps, Sleep, and Exercise.

Without step 2, Health has nothing from Fitbit and every pre-fill silently comes
back empty. This is the single most likely reason for "Health isn't working."

Well Ping requests **read-only** access and never writes to Health.

If connecting fails with a message about entitlements, the HealthKit capability
is missing from the signed build: Xcode → target → Signing & Capabilities →
**+ Capability → HealthKit**. (HealthKit *is* available on the free tier, but it
needs an explicit — non-wildcard — App ID, so signing has to be set up as above.)

### Verify your backup is covered

**Settings (iOS) → [your name] → iCloud → Manage Storage → Backups → this
iPhone** — check Well Ping appears and is enabled.

---

## Backups

There is no cloud copy. The app has no networking code at all, so nothing can
sync even in principle.

- **Well Ping → Settings → Export a backup** writes a JSON file. Put it wherever
  you like — Files, iCloud Drive, email it to yourself.
- **Import a backup** merges it back. Re-importing the same file changes
  nothing, so it is safe to run twice.

Worth doing **before** any schema change, and roughly monthly otherwise. The
realistic loss scenario is not a bug — it is a revoked signing certificate
forcing an app delete.

---

## Everyday use

- **11:00pm** — evening check-in. Under a minute. Everything is skippable, and
  each card has a one-tap "nothing to report" that is different from skipping.
- **8:00am** — sleep. Mostly pre-filled from Health.
- Missed a day? **History** tab, tap the day, or use the backfill prompt on the
  Today tab.

Both times are configurable in Well Ping → Settings.

---

## Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| App won't launch, icon present | 7-day certificate expired | Plug in, ⌘R |
| "Untrusted Developer" | First install | Settings → General → VPN & Device Management → Trust |
| Signing fails on build | Bundle ID taken | Change it to something unique |
| No 11pm notification | Focus, or permission denied | Allow Well Ping in Sleep Focus; check Settings → Well Ping → Notifications |
| Health shows nothing | Fitbit → Health sync off | Enable it in the Fitbit app (off by default) |
| "Health access was refused" | HealthKit capability missing | Add the HealthKit capability in Xcode |
| Data gone after reinstall | App was deleted, not overwritten | Restore from a JSON export |

---

## Developing

```bash
xcodebuild -project WellPing.xcodeproj -target WellPing \
  -sdk iphonesimulator -configuration Debug build
```

```bash
xcodebuild test -project WellPing.xcodeproj -scheme WellPing \
  -destination 'platform=iOS Simulator,name=iPhone 16 Pro'
```

Debug builds accept launch arguments for getting into a given state without
tapping: `-seedOnLaunch` (45 days of structured fake history), `-wipeOnLaunch`,
`-startTab N`, `-openCheckIn`, `-openSleep`. The same tools are in
**Settings → Dev tools**, including "fire a test notification in 10s" — an 11pm
reminder cannot be tested by waiting until 11pm.

New Swift files are picked up automatically: the project uses an Xcode 16
synchronized folder, so there is no file list to maintain.
