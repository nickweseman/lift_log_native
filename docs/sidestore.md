# Phone-only app with SideStore

The fallback: the same iPhone app without its Watch app, kept signed by SideStore on the phone itself. The Watch
then shows what iOS mirrors from the phone. None of this has been tried on the real devices yet.

## Which way to run it

| | Native bundle (`LiftLog.ipa`, WatchBridge) | Phone-only (`LiftLog-phone-only.ipa`, SideStore) | Apple Developer Program |
| --- | --- | --- | --- |
| Cost | Free | Free | $99/year |
| Keeping it signed | By hand every 7 days, from the PC | On the phone, by a daily automation | TestFlight: a new build within 90 days |
| If a renewal is missed | Phone and Watch apps stop opening | Phone app stops opening | Same, after 90 days |
| Log on the Watch | Own app: picker, reps by button or crown, undo | Smart Stack and notification buttons, if watchOS allows them; no picker, no undo | Own app |
| Tap on the wrist at zero | From the Watch app; also a notification | Notification only | From the Watch app; also a notification |
| Watch face | Own complication with the timer | A Shortcuts complication that logs or starts a rest; shows no time | Own complication |
| App slots (3) and weekly App IDs (10) | 1 slot, 4 App IDs | 2 slots with SideStore; App IDs for the app and its extension, plus SideStore's | No such limits |
| Main risk | Young tool; weekly chore | The automation can fail without notice; needs its VPN | None known |

Both builds have the same bundle ID and are the same app: use one at a time. Installing the phone-only one over the
other should keep the settings if the same Apple ID signs both (not tested).

**One signer per Apple ID.** SideStore and WatchBridge each need a signing certificate, and a free account has few.
If either asks to revoke one, apps signed by the other stop opening until signed again.

## Set up (once, needs the USB data connection)

1. PC: install iTunes or Apple Devices, then [iloader](https://iloader.app). Connect the iPhone, tap **Trust**.
2. iloader: sign in, select the iPhone, **Install SideStore (Stable)**. It also places the pairing file.
3. iPhone: Settings → General → VPN & Device Management → trust the Apple ID; Settings → Privacy & Security →
   Developer Mode → on.
4. iPhone: install [LocalDevVPN](https://apps.apple.com/app/localdevvpn/id6755608044) and connect it. SideStore's
   website still describes WireGuard in places; its current source code asks for LocalDevVPN.
5. SideStore: sign in and tap the **7 DAYS** counter once, on Wi-Fi.
6. Get `LiftLog-phone-only.ipa` onto the phone: download the `LiftLog-phone-only` artifact of the latest green run and
   put the IPA in iCloud Drive.
7. SideStore → My Apps → **+** → the IPA. If it asks about app extensions, choose **Keep All**. The extension *is*
   the Live Activity: with **Remove All** there is no Dynamic Island timer and nothing in the Smart Stack.

After an iOS update, the pairing file may have to be placed again from the PC.

## Daily refresh

iOS runs one VPN at a time, so LocalDevVPN takes Tailscale's place for a minute. In Shortcuts, make a shortcut
"Refresh apps":

1. LocalDevVPN's **connect** action (listed under the LocalDevVPN app; its exact name may differ by version)
2. **Wait** 10 seconds
3. SideStore's **Refresh All Apps**
4. **Wait** 60 seconds: SideStore moves to the foreground if it needs more than about 27 seconds
5. LocalDevVPN's **disconnect** action
6. Tailscale's **connect** action

Then Automation → **+** → Time of Day → a time when the phone is on home Wi-Fi and charging → Daily → **Run
Immediately** → "Refresh apps".

- Run it by hand first and check that SideStore's counter is back at 7 days. Do that again after a few days: people
  report this shortcut failing without a message on some versions
  ([issue 1236](https://github.com/SideStore/SideStore/issues/1236)). If it does, add **Open App: SideStore** before
  step 3.
- If the last step fails, Tailscale stays off until it is connected by hand.
- Not confirmed anywhere official: this sequence together with Tailscale, and SideStore on iOS 27.

Sources: SideStore's [install guide](https://docs.sidestore.io/docs/installation/install) and
[FAQ](https://docs.sidestore.io/docs/faq), its source code as of 2026-12-26 (action name, extension choices,
27 seconds, LocalDevVPN), and [a community guide](https://ifixzone.net/fix-sidestore-auto-refresh-shortcut-sidestore-url/).

## Buttons on a Watch face

In Shortcuts, make one shortcut with Lift Log's **Log set** and one with **Start rest timer**, and turn on **Show on
Apple Watch** for each. On the Watch, add the Shortcuts complication and choose the shortcut. Both act on the exercise
last opened on the phone. Whether watchOS runs them on the phone from there is on the device checklist.
