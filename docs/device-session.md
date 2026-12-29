# Device session 0 (about 15 minutes)

Covers A2 to A8, plus B1, B2 and B4. Labels in **bold** are what the screens say (WatchBridge v0.1.10).

## Before the session, any time

The iPhone needs iOS 27 and the Watch needs watchOS 27 (Series 9, Ultra 2, SE 3 or later).

1. Install **Apple Devices** from the Microsoft Store and open it once. WatchBridge needs its service, and one
   user reported that the service runs only while the app is open.
2. Download `watchbridge-windows.zip` from <https://github.com/AdminZachary/WatchBridge/releases/latest>, extract
   it to a folder that will stay put, and run `WatchBridge.exe`. It is unsigned, so SmartScreen warns once.
   Use v0.1.10 or later: many people could not sign in with 0.1.9.
3. Download `LiftLog-ipa` from the latest green run at
   <https://github.com/nickweseman/lift_log_native/actions> (bottom of the run page) and unzip it to get
   `LiftLog.ipa`.

**If SideStore or another sideloading tool uses the same Apple ID:** a free account has few signing
certificates. If WatchBridge says **Maximum certificates reached**, continuing revokes the ones you choose, and
apps signed with them stop opening until they are signed again. Stop there and report it if that matters.
SideStore also takes one of the three app slots on the phone.

## Set up (once)

1. Plug in the iPhone, unlock it, tap **Trust**. In WatchBridge, select it.
2. Watch on the wrist, unlocked, near the phone. Click **Pair Watch** and confirm on the Watch.
3. Click **Show developer mode switch**. On the Watch: Settings → Privacy & Security → Developer Mode → on,
   restart, confirm. In WatchBridge, click **Check again**.
4. On the iPhone: Settings → Privacy & Security → Developer Mode → on, restart, confirm. If the switch is missing,
   do the install below first; it appears after that.
5. In WatchBridge: **Add Account +**, sign in with the Apple ID, enter the 2FA code. If sign-in fails, choose
   another anisette server in **Settings and logs** and try again once or twice, not more.

## Install

1. **Choose IPA** → `LiftLog.ipa`, then **Sign and install**. Keep phone and Watch unlocked and close together until both are done.
2. If the iPhone says the developer is not trusted: Settings → General → VPN & Device Management → the Apple ID →
   Trust.

## Tests

| # | Do this | Expect | Criterion |
| --- | --- | --- | --- |
| 1 | Open Lift Log on the phone and on the Watch | Both open | A2 |
| 2 | Phone: Settings → enter the Lift Log address, **Save address**; enter the sync code, **Save code** | "Synced", and the usual workouts on Today | |
| 3 | Phone: Settings → Rest timer → **10s**, then go straight to the Home Screen and open another app | Countdown in the Dynamic Island | A3 |
| 4 | Keep watching the island as it reaches zero | Turns red and counts up within 2 seconds | A5 |
| 5 | Lock the phone, look at the Lock Screen and at the Watch | Same time on all three, within 2 seconds | A3, A4, A7 |
| 6 | Keep using other apps until overtime passes 3:00, comparing with a clock | Still right | A6 |
| 7 | Watch: tap **Log Set (test)**. Phone: Settings, bottom | Watch: "Phone got it ✓". Phone: "Watch test received" | A7 |
| 8 | Hold the island to expand it: **Pause**, **Resume**, **+30s** | Freezes, continues, then counts down from 30 again | B4 |
| 9 | At the next real workout: check off a warm-up, then a set | Timer starts each time; the set shows in the web app | B1, B2 |
| 10 | WatchBridge: **App IDs** | Screenshot of the list and the "available" count | A8 |

## Report back

For each number: pass, or one line on what happened instead (a screenshot helps). Also the iOS and watchOS versions,
the number of sideloaded apps on the phone, and the text of any WatchBridge error.

## Every week after that

The signature lasts 7 days. Before it runs out, open WatchBridge and install the same IPA again over the old app
(do not delete the app first: its settings and per-exercise rest times live on the phone). After **Set up Wi-Fi**
has been done once over USB, this can be done without the cable
(**Choose IPA and renew now**). WatchBridge's automatic renewal does not cover
apps with a Watch app.

## If free signing does not work out

| | $99/year Apple Developer Program | PWA with push reminders |
| --- | --- | --- |
| Weekly reinstall | Gone. TestFlight builds last 90 days | Nothing to install |
| Dynamic Island timer, Watch app | Yes | No: one notification at zero |
| Work left | Signing keys in GitHub secrets, upload step in CI | Push service added to the Lift Log backend |
| First step for the owner | Enroll at <https://developer.apple.com/programs/enroll/> | Approve a backend change |
