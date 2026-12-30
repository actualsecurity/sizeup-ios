# sizeup for iPhone

Gives a responder the critical information about a call before they get on scene.

**Private repo.** It will hold the hub's address, the app's IDs and its push setup. The API it reads, and that API's design, are in the public [sizeup](https://github.com/actualsecurity/sizeup) repo (`docs/mobile-api.md`). Nothing real goes in tests or fixtures here either: invented addresses only.

<img src="Docs/call-tabs-size-up-not-answered.png" width="200" alt="A call not yet answered: address, hazards, the answer buttons, the map and hydrants, four tabs"> <img src="Docs/call-tabs-size-up-answered.png" width="200" alt="The same, answered in one line"> <img src="Docs/call-tabs-building.png" width="200" alt="The Building tab"> <img src="Docs/call-tabs-radio.png" width="200" alt="The Radio tab">

*Invented call, address and units.*

![Hydrants with the least hose drawn along the street, the building, and earlier calls](Docs/hydrants.png)

## What's here

| Path | What |
|---|---|
| `App` | The app: the open calls, one call's size-up in tabs (`SizeUpScreen.content`), and the units |
| `Widget` | The call on the lock screen and in the Dynamic Island, and the Home Screen widget |
| `SizeUpKit/Sources/SizeUpAPI` | The hub's API client, generated from the spec when the package builds |
| `SizeUpKit/Sources/SizeUpLock` | What the app and the widget share |
| `SizeUpKit/Sources/SizeUpKit` | `HubClient` (reads the hub) and `SizeUp` (a call, in the order a responder needs it) |
| `Tools/vendor-spec.py` | Brings in the spec, its examples and the code names from one sizeup commit |
| `Tools/run.sh` | Builds the app and opens it in a simulated iPhone |
| `ScreenTests` | The screens against made-up answers, each through Apple's accessibility audit |
| `Tools/test-screens.sh` | Runs them in a simulated iPhone (2 to 3 minutes); `--large-text` for the largest text sizes, before a build goes to real phones. On a pull request GitHub runs the ones named in `Tools/screens.txt` and keeps their pictures |
| `Tools/test.sh` | Runs the tests, with or without Xcode |
| `Tools/testflight.sh` | Sends what is on main to TestFlight, for our own testers; `--check` only builds it for a phone |

## Rules the code keeps

- **Nothing the hub sends is left out.** A kind of note this version doesn't know is shown under Other, and a code it has no word for is shown as the code.
- **Nothing about a call is written to disk**, but for the Home Screen widget's small copy of the open calls,
  removed at sign-out, and the site documents a person opens: a copy is kept while that call is
  open, out of backups, and deleted when the call closes or leaves the phone, when the document is no longer listed, on
  sign-out and at the next launch. Nothing wakes the app to do this: a call that closes while the app is away keeps its copy
  until the app is next on screen. The app offers no save, share or "open in". (The map keeps its tiles.)
- **How long an alert took to arrive is told only when nothing else waits** (`AlertTimes`): after the calls are read, best effort, and only where the hub asks for it. Until then the phone keeps the alert's own number and three times, for a day at most, out of backups; signing out removes them.
- **A mayday is over every screen until the all clear.** Acknowledging it only says someone has seen it.
- **A hydrant known to give no water is never offered as one to use.** An assumed class never looks tested, and a straight line is never shown as hose.
- **A lost connection never empties the screen.** What was last known stays, under a banner saying when it is from.
- **What a person adds about a place is kept on the phone until the hub has it** (`SiteAdditions`), in files that stay out of backups. Each has one key, so it is never added twice; only the place the person set is sent, and a picture goes with nothing of the camera's own. Signing out removes what wasn't sent, after asking.
- **Live updates only say that something changed** (`HubClient.news`). The app then reads it again as always, so when they fail it is just slower: every 3 seconds.
- **The hub's map layers** (pole numbers, mileposts) are read after sign-in and kept on the phone until sign-out (`HubLayers`); none of them is in this repo.
- **A recording is only ever in memory.** It plays when tapped (with the ringer off too), goes on to the later ones, and stops for an alert, a mayday, a phone call, leaving the call or the app, and sign-out. Lines offer one only when the hub says it hands them out (`RadioPlayer`, `App/ClipSpeaker.swift`).
- **Live radio is heard from Listen until Stop, locked phone included** (`Listener`, `App/LivePlayer.swift`), and offered only when the hub says so (`listen`). While a page goes out on a channel listened to, the bar says who is being paged in place of the talker, ours first, and the channel's row has the whole list; it sounds nothing. Silence never passes for a quiet radio: a lost connection, a full hub, a station that is away or a channel that isn't streaming is said on screen and on the lock screen, with two tones. A stop nobody asked for is said too, with a notification, and nothing out loud where the headphones have gone; after 20 minutes unheard, or 4 hours, it ends. Whatever falls more than 10 s behind is skipped. An alert turns it down for a few seconds; an emergency transmission is never turned down and stops a recording; a recording and the live radio never sound together. Nothing of it is kept.
- **A notice is not a call** (an event of a type nobody responds to, by the hub's `notice`; never an emergency). Until the person has acknowledged it (one button on its row, its page or its alert; kept and sent as answers are, never an answer) it is a row of its own under every call; then it stands apart in a quiet line under the calls, outside the number on Calls, the newest call of the icon's menu and the lock screen card.
- **Phones turned away together don't come back together** (`Retries`). After a busy or dropped answer a screen's read waits the hub's `Retry-After` (10 s at most) or 0.5 s growing to 4 s, plus up to a second. A live alarm or a new call ends the wait within a second; under an open alarm on the call on screen it is 3 s at most. What a person asks for is read at once.
- **What the person says of themselves, and a warning that a call is coming, are all the app writes** (`Outbox`, `Crew`). It waits in the keychain until the hub has it, shows as not sent until then, and is never shown to have arrived when it hasn't.

## Run it

A debug build reads a hub on this Mac, filled with invented calls, as a made-up device. With `SIZEUP_SIGN_IN` set in the scheme it goes through the real sign-in there. In a sizeup checkout, in two shells:

```sh
.venv/bin/python tools/mobile_hub.py
.venv/bin/python tools/dev_seed.py --building
```

Then here:

```sh
Tools/run.sh
```

It needs Xcode 26 or later with its iOS platform. In Xcode itself, open `Sizeup.xcodeproj`; the first build asks you to trust the OpenAPIGenerator plug-in. To open straight on one call, set `SIZEUP_CALL` to its id in the scheme.

The tests, with that same hub or without one:

```sh
SIZEUP_HUB=http://127.0.0.1:8090 Tools/test.sh
Tools/test.sh
```

## Sign-in

`SignIn` (SizeUpKit) keeps this phone's tokens in its keychain and renews them; `App/Account.swift` opens the sign-in page. The app never sees a password. Only the hub's plain word ends a sign-in, never a lost connection, and then everything known of a call is forgotten.

A build for a real phone needs `Config/Local.xcconfig`, which git ignores: the hub's host, the bundle ID, the signing team and the app's door pass (`Config/App.xcconfig` shows the names).

**The door pass** is a Cloudflare Access service token that every copy of the app sends along. Cloudflare turns away whatever comes without it, so nothing reaches the hub straight from the internet. It isn't a sign-in: someone who took it out of the app would only get as far as the hub asking who they are. To replace it, make a second token, send a build with it, and delete the first once everyone has updated.

**TestFlight, once:** register the bundle ID at developer.apple.com, create the app in App Store Connect, and make a team key there (Users and Access, Integrations). Its file goes in `~/.appstoreconnect/private_keys`, never in this repo; its two IDs go in `Config/Local.xcconfig`. **Each time after:** `Tools/testflight.sh`. It refuses anything that isn't committed and on main, so that what testers have can always be found again. The hub must have the app's sign-in on (sizeup's `docs/mobile-api.md`, "Device sign-in"), with this team and bundle ID.

**TestFlight, by itself:** a merge to main that changes the app runs the data tests and then `Tools/testflight.sh` on GitHub's Mac (`.github/workflows/testflight.yml`; "Run workflow" on the Actions page sends main at any time). App Store Connect numbers the builds, so sending one from a Mac too does no harm. It needs two repository secrets, set once from a Mac that can already send a build, and again when either file changes:

```sh
gh secret set SIZEUP_LOCAL_XCCONFIG < Config/Local.xcconfig
gh secret set SIZEUP_KEY < ~/.appstoreconnect/private_keys/AuthKey_$(sed -nE 's/^SIZEUP_KEY_ID *= *([^ ]+) *$/\1/p' Config/Local.xcconfig).p8
```

The key needs the Admin role in App Store Connect: GitHub's Mac has no signing certificate, and Apple signs for it only with such a key.

## Looking up an address

"Look up an address" in the "…" menu on Calls, shown only when the hub's `meta` says `lookup` (`App/Screens/LookUpScreen.swift`).

- Search as you type: asked after a pause, from 3 characters, and only the answer to what is typed now is shown (`PlaceFinder`). `PlaceSearch` is the search alone, for any screen that needs a place picked.
- What is known there is laid out as a call's page, in its Size-up and Building tabs (`PlaceScreen`), and marked as no call: nothing to answer, no time running, no crew or radio.
- The hub limits how many places one person opens; past it the screen says when to try again. Calls are not affected.
- A call that comes in meanwhile is one tap away, and a mayday is over these screens as over every other.

![A looked-up address: no call](Docs/look-up.png)

## The menu on the icon

Press and hold the app's icon: **Newest call**, and **On duty** or **Off duty**, whichever would change something (`QuickActions` in SizeUpKit, `App/Actions/`).

- Each reads the hub at that moment and says what it did, or that it couldn't.
- On duty from here has no firehouse, and ends by itself as the hub ends a duty with no end (24 hours). A duty that is on already keeps its end.
- Without a connection the duty waits on the phone, as one set on the Duty tab does.

## Shortcuts and Siri

**Newest call**, **Is there an open call?**, **Go on duty** and **Go off duty** (`App/Actions/Shortcuts.swift`), with the same rules as the menu. **Go off duty** is always sent, so that duty set by itself on arriving somewhere doesn't undo it; **Go on duty** leaves alone an end you set, and makes automatic duty yours. What can't be done or told stops the shortcut with a plain sentence.

![Sizeup's actions found by the iPhone's search](Docs/shortcuts.png)

Only Newest call opens the app, and only once the phone is unlocked. **Is there an open call?** says yes or no and nothing about the call, as it answers on a locked phone. The others work from Siri, the Shortcuts app, the Action button or a Home Screen shortcut with the app closed, and on a locked phone once it has been unlocked since its restart.

With no signal a duty is kept on the phone and said to be not sent. It goes later as below.

**Tell them I'm coming** (to station or to scene) and **Tell them I've arrived** can go in a person's own automation, where the hub has `auto_answers` on (sizeup 10.3); off, they say so and do nothing. The rules (`AutoAnswer`, `QuickActions.answer`), which the hub holds to as well:

- Only for one of our open calls that came in within 30 minutes, never a notice; with two it asks which. "Arrived" after a shortcut's own "coming" may be later.
- Never over an answer given by hand, and the hub's "no" is final.
- A notification says what was sent for which call, with **Undo**; so does the call's page. Undo takes the answer back, which is not "Not coming".
- With no signal at the sending it waits like any answer, and is dropped, and said, if the rules no longer allow it when it can go. With no signal when asked, the calls can't be read: nothing is kept and it says so.

There is none for the incoming call, on purpose.

## Which rig

A driver or an officer who taps To station is then asked which station and which rig (`RigChoiceScreen`), and everyone sees who has what under Members.

- Only when the hub's list has a `rig_choice`: it decides who is asked. Everyone else keeps the one tap.
- To station is sent at the first tap, and again with each thing picked. Closing the question leaves the answer.
- A rig someone has can still be picked: a driver and an officer ride together. Their names are on it.

## Site information

Adding points, photos and plans to a building, call or no call ("…" on Calls, or on a call). The app shows it only where the hub has `site_info` on (`HubSite`). To try the screens with invented things, set `SIZEUP_SITE` in the scheme to `on`, `nosignal`, `read` (someone who may not add) or `near` (a spot in no building).

Before `site_info` is switched on at the hub:

- sizeup#1367 (which building) is in.
- `documents` is switched on with it: what is added as a photo or plan is read back there.

## Alerts

The app shows the hub's alerts and opens their call (`PushAlert`, `App/Alerts.swift`). **The hub doesn't send any yet** (sizeup#1243). The app is ready for it: at each start, and when anything changed, it tells the hub the phone's address and what iOS lets it do (`AlertLine`, `App/AlertAddress.swift`). `SIZEUP_ALERT_ADDRESS` in the scheme stands in for Apple's address. To see an alert in a debug build, put the `sizeup` part of a push in `SIZEUP_ALERT` in the scheme:

```json
{"id": "dispatch:1", "kind": "dispatch", "phase": "new", "incident": "1", "at": 1767225600, "expires_at": 1767226200}
```

**What couldn't be sent** (`App/SignalWatch.swift`, `Crew.sendWaiting`) goes once there is a signal again, with no screen up. When something said fails to send, the app asks iOS, once for that, for a transfer in the background that waits for a connection: one request for `/api/v1/meta` that carries no key and no sign-in, so that being turned away at the door is all it gets. When it is over iOS wakes the app, which sends the outbox the usual way, with the sign-in and how long ago it was said. A background refresh is the second chance, asked for again while something waits, after as long as it has waited already (5 minutes to an hour); the lock screen's card leaves it be then. Nothing pops up when it has gone; a closed call, or a day gone by, is said as before. iOS picks the moment, and after a force-quit nothing goes until the app is opened.

**Answering from the alert** (`aps.category` `"call"`, sizeup#1268). Press and hold the alert, on the lock screen or an Apple Watch: To station, To scene, Not coming. The phone doesn't have to be unlocked, and the app doesn't come up for it (`Crew.answerFromAlert`); the sign-in and what waits to be sent are in the keychain as "after first unlock", so right after a restart, before the first unlock, nothing can be sent and the phone says so. A notification of its own says when an answer isn't at the hub: "Not sent yet" while it waits (it goes later, as below), "Call is closed", or "Not recorded"; signing out leaves it. On the lock screen, the card that is up stays until the answered call's has started, which iOS allows only with the app on screen (`CardChoice`). To station already said is not sent again, so a rig picked in the app stays. To see it in a debug build, add `"category": "call"` to `SIZEUP_ALERT`.

**Critical alerts** (sound on a muted phone) need Apple's approval for this app. Once it's given: add `com.apple.developer.usernotifications.critical-alerts` to `Config/Sizeup.entitlements`, set `SizeupCriticalAlerts` to true in `Config/Info.plist`, and ship a new version. Until then alerts are time-sensitive: through a Focus, silent on a muted phone.

## The lock screen

A call that a person opens or answers is on the lock screen and in the Dynamic Island as a Live Activity (`App/LockScreen.swift`, drawn by `Widget/`, iOS keeps it at most 8 hours): the type and address, as an alert shows them, the running time, the person's answer, how many are coming, and a mayday above it all. No names, notes or radio words: anyone can read a lock screen.

It follows the call while the app is on screen, and says how old it is. Off screen, the app reads the call again when:

- **an alert wakes it.** The hub has to send alerts (actualsecurity/sizeup#1243) with `"content-available": 1` in `aps`, beside the `alert`. This is how a mayday, a new address or the close gets there.
- **iOS grants a background refresh**, asked for after 5 minutes. It may be minutes, hours or never.

Neither works after a force-quit, or with Background App Refresh off (Alerts says so). Between them the card says its age: nothing is pushed to the card itself yet (actualsecurity/sizeup#1270). Signing out takes it off at once.

## The Home Screen widget

Small and medium: the open call (type, address as the alert shows it, how long ago), else who is on duty, your own duty and the firehouse you are on at; a mayday is first. A notice never shows as a call. It can be behind and never stands in for the alert. It always says from when it is; after 10 minutes it says Open to update and never that there are no calls, and after 2 hours it shows nothing else. `Glance.showsAddress` turns the address off.

It has no sign-in and uses no network. The app leaves it a copy (`Glance`, `App/HomeWidget.swift`) in a folder the two share, while it runs and when an alert wakes it, only while the widget is placed, and removes it at sign-out. An alert that wakes the app marks the copy old until something newer is read. **By default the hazard, units and names on duty show in Today View and StandBy on a locked phone.** They are marked `privacySensitive`, which hides them only for someone who has switched off that access while locked (Settings, Face ID & Passcode); `Glance.hidesWithLockedAccessOff` is the one switch.

**Once, with Apple:** the shared folder is the app group `group.<bundle ID>`. Register it at developer.apple.com (Identifiers, App Groups) and turn App Groups on, with that group, for the app's ID and the widget's. Running on a phone from Xcode does the same. `Tools/testflight.sh` says on its last line whether a build went with the shared folder or without; without it the widget only says Open to update.

## The incoming-page button

For people with "can send incoming page", under the list of calls; nobody else sees anything, and nothing shows where the feature is off (`IncomingButton`, `App/Screens/IncomingScreen.swift`).

- Sent only when held for a second. One press has one key however often it is sent, kept in the keychain until the answer.
- No answer in 30 s: it says it may not have been sent. It asks again only once the press is over 60 s old, when nothing new can be raised.
- Nothing is called sent until the hub says so, and nothing ever says a phone got it.
- The sender can say what it may be, before the press or after it: a type in one tap, and a few words. Never needed to send, and only where the hub's list has `types`. The type is in the alert. The words are only in the app, on the alert's own screen and in the list of calls, because anyone can read a lock screen.

## Update the API

After a spec change is merged in sizeup:

```sh
<sizeup>/.venv/bin/python Tools/vendor-spec.py <sizeup> <merged commit>
```
