# Device checklist

Every check that needs the real iPhone and Watch, in one list: about 15 minutes to install and try, then one real
workout. Nothing here holds up the build. Labels in **bold** are what the screens say (WatchBridge v0.1.10).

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

## Part 1: right after installing (10 minutes)

| # | Do this | Expect | Criterion |
| --- | --- | --- | --- |
| 1 | Open the **native** Lift Log app on the phone (look for the red-ringed stopwatch badge in the bottom-right of its icon) and open Lift Log on the Watch | Both open cleanly on first launch/reinstall without stale web UI; phone Settings shows **Server** at top, **Rest timer** at bottom, and `Lift Log Native · Build <sha>` | A2 |
| 2 | Phone: Settings → enter the Lift Log address, **Save address**; enter the sync code, **Save code** | "Synced", and the usual workouts on Today | |
| 3 | Look at the Watch | A list of exercises | |
| 4 | Phone: Settings → Rest timer → **10s**, confirm **−30s** and **+30s** in the bottom rest bar, then go straight to the Home Screen and open another app | Countdown in the Dynamic Island | A3 |
| 5 | Keep watching the island as it reaches zero | Turns red (`+0:01` / `OVERTIME`) at zero for the 10s test (note: for long >30s backgrounded rests without foregrounding, iOS evaluates `staleDate` lazily, so digits count up at zero and color updates when iOS refreshes or on wake); zero notification fires when allowed | A5 |
| 6 | Lock the phone. Compare the Lock Screen and the Watch | Same time, within 2 seconds | A3, A4, C3 |
| 7 | Keep using other apps until overtime passes 3:00, comparing with a clock | Still right | A6 |
| 8 | Hold the island to expand it: pause, play, **+30s** | Freezes, continues, then counts down from 30 again | B4 |
| 9 | Watch: hold the watch face → Edit → add the **Lift Log** complication | Shows the rest or the exercise, not only the name "Lift Log" | |
| 10 | WatchBridge: **App IDs** | Screenshot of the list and the "available" count | A8 |

## Part 2: during a real workout

Keep the web app closed on other devices during the workout: whichever saves last wins.

| # | Do this | Expect | Criterion |
| --- | --- | --- | --- |
| 11 | Phone: open the first exercise, check off a warm-up, then sets 1..final; try **-30s** on a running rest | Rest starts for warm-up (30s) and working sets (exercise target), **-30s** shortens countdown (clamps at 0, no-op in overtime), and checking the **final** set stops the timer with no rest between exercises | B2, B3 |
| 12 | Look at the Watch on an exercise with warm-ups remaining | Watch shows warm-up boxes (`1`, `2`, `3`) and `WU 1/3 · 30s`; ticking warm-ups starts each warm-up timer, syncs to phone with no working sets logged, then advances to Set 1 | C2 |
| 13 | Lock the phone and put it in a pocket. Watch: set the reps with − and +, tap **Log** | Watch moves to the next set and starts the rest; the Live Activity follows | C1, C3 |
| 14 | Lower the wrist until the rest ends | A tap on the wrist at zero | |
| 15 | Watch: tap the exercise name and pick another one; log a set | It logs there | |
| 16 | Watch: tap **undo** (the arrow) | Only that last set is gone | C4 |
| 17 | Watch: turn the Digital Crown | Reps change | |
| 18 | Do the rest of the workout from the Watch only | Every set on the Watch | C5 |
| 19 | Phone: open Lift Log, compare the sets, then **Save & finish this session** | All sets there; "Rest overtime in your latest workout" shows a total | C5, B5 |
| 20 | Open the web app | The same workout, with the same weights and reps | B1, C1 |

## Part 3: the mirrored surfaces (5 minutes, any time)

Works with either build. With the native Watch app installed, tapping the Smart Stack card itself may open that app.
Allow notifications when Lift Log asks, at the first rest.

| # | Do this | Expect | Criterion |
| --- | --- | --- | --- |
| 21 | Phone: open an exercise, check off a warm-up, lock the phone. Look at the Lock Screen | Time, −, +, **Log 8**, pause, **+30s** | F2 |
| 22 | Lock Screen: tap **+**, then **Log** | The number goes up; then the rest restarts. In the app, that set is logged with that number | F2 |
| 23 | Watch: turn the crown up to the Smart Stack | Lift Log card: big time, exercise, − ✓ + and pause | F1 |
| 24 | Watch: tap ✓ on the card | The set is logged and the rest restarts, or say what happens instead | F1, F2 |
| 25 | Let a rest reach zero with the phone locked | Notification on the Watch with **Log set** and **+30s**. Did it tap, and did it make a sound? | F3 |
| 26 | Tap **Log set** on the notification | Set logged, rest restarted | F3 |
| 27 | Shortcuts app: run Lift Log's **Log set**, then **Start rest timer** | "Logged …", then a running rest | F4 |
| 28 | Put one of them on a Watch face (`docs/sidestore.md`, last section) and tap it | The same | F4 |

## Part 4: heart rate and Apple Health (Watch app build only)

Do this at the start of a real workout. Do not start Apple's Workout app: the Watch runs one workout at a time.

| # | Do this | Expect |
| --- | --- | --- |
| 29 | Before logging anything, open Lift Log on the Watch, tap the exercise name, scroll to the end of the list | "Apple Health: asks at the first set" |
| 30 | Watch: tick the first warm-up | A Health permission screen for Lift Log. Turn everything on. **No screen, and the list now ends with "Apple Health: not available in this install"** means WatchBridge dropped the HealthKit entitlement: stop this part and report that text. The rest of the app still works |
| 31 | Look beside the set's weight | A small gray heart with `--`, then a number within about 30 seconds; compare it with your pulse |
| 32 | Pause the rest for a minute | The heart rate keeps updating |
| 33 | Lower the wrist, raise it again | Lift Log is still on screen; a rest that ends taps the wrist |
| 34 | Turn up to the Smart Stack during a rest | Where Lift Log's card is, and that no Apple Workout card is there |
| 35 | Phone: **Save & finish this session** | The heart disappears from the Watch within a few seconds, or when Lift Log is next opened there |
| 36 | iPhone: Fitness → Sessions, and Health → Browse → Activity → Workouts | Exactly **one** Traditional Strength Training from Lift Log, as long as the session, with a heart rate graph and active calories |
| 37 | iPhone: Fitness → the Activity rings, before and after | Move and Exercise went up |
| 38 | Another day: start by ticking a warm-up on the **phone**, Watch app closed | Lift Log opens on the Watch and the heart appears |

Changed your mind about access: iPhone → Health → profile picture → Apps → Lift Log (or Watch → Settings → Health).

## Report back

For each number: pass, or one line on what happened instead (a screenshot helps). Also the number of sideloaded apps
on the phone, and the text of any WatchBridge error.

**If the install fails on the Watch part:** try `LiftLog-no-complication.ipa` from the same download. It is the same
app without the watch face complication, which is the least tested piece with free signing. Say which one worked.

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
