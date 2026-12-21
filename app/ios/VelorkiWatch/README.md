# VelorkiWatch

The Apple Watch companion: the ride's figures on the wrist, the heart rate
from the watch's own sensor, and four buttons that drive the phone.

The target `VelorkiWatch` is a watchOS app in `Runner.xcodeproj`, embedded in
Runner by the "Embed Watch Content" phase (into `$(CONTENTS_FOLDER_PATH)/Watch`,
placed before Flutter's "Thin Binary" phase, or Xcode reports a build cycle).
A modern single-target watch app — no separate WatchKit extension —
deployment target watchOS 10.0, bundle id `com.orkitec.velorki.watchkitapp`,
built from the three Swift files here and two String Catalogs. It never runs on its own
(`WKRunsIndependentlyOfCompanionApp` is false): without the phone it has
nothing to show and nowhere to send what it measures.

The watch is a display and a sensor, never a second recorder. The phone's
recorder does the work, writes the track and saves the ride; this app sends
readings and commands and draws what the phone reports back.

Nothing here reaches the phone's recorder while "Apple Watch" is off in the
phone's Settings → Sensors. The switch is on by itself for a rider who has
this app on the watch and has never moved it; a phone whose switch is off
answers a command or a heart rate with `switchedOff`, and this app then ends
its workout and says where the switch is. The one prompt the watch itself
raises is HealthKit's, the first time a workout is started from this app.

## Battery

A watch app can save very little on its own, so there is one thing it offers:
**Stop heart rate** ends the workout session — and with it the sensor — while
the ride goes on on the phone. Anything more belongs to watchOS Low Power
Mode, which the page below the ride mentions in a footnote and does not try
to duplicate.

## The screen

One page holds the whole ride without scrolling, from the 40 mm case to the
Ultra: heart rate and speed, distance and time in a two-by-two grid with the
units set small, the next turn, and Pause/Finish on the bottom edge. The
title beside the clock says Riding, Paused, or Velorki with no ride. The
buttons never shrink; a long turn name or a problem wraps and shrinks
instead. A second page, a turn of the crown below, holds Stop heart rate and
the footnotes. Text styles scale with the watch, so there is one type scale
and no per-size layout.

## Language

The watch follows the system language. Its own words are in
`Localizable.xcstrings`, the Health prompts in `InfoPlist.xcstrings`, each in
English and German. The figures and the turn arrive formatted and translated
by the phone; the screen sets the unit after a figure's last space small.
Crowdin does not see these catalogs: a new language is added in Xcode, or
by hand in the JSON, and `knownRegions` in the project lists it.

The workout session is what keeps the heart rate sensor measuring with the
wrist down; `UIBackgroundModes` is `workout-processing` for the same reason.
The workout itself is **discarded** when it ends: the phone writes the ride to
Health with the distance and the track it recorded, and a second workout from
here would be the same ride twice in the rider's day.

## The messages

The other half of this is Dart, in
`lib/features/sensors/data/watch_protocol.dart`, which spells out the same
keys. Change one and change the other, and `android/wear` (the Wear OS app,
which speaks the same messages) with them; `test/fixtures/watch/messages.json`
holds the Dart and the Kotlin to them, the Swift is checked by hand.

Watch → phone, `WCSession.sendMessage`:

```
{"type": "heartRate", "bpm": 142, "at": <ms since epoch>}   about once a second
{"type": "command", "command": "start"|"pause"|"resume"|"stop"}
{"type": "heartRateStopped"}                                 measuring is over
```

`stop` does not save the ride: it is named on a sheet on the phone. The phone
stops recording and opens that sheet the next time the rider looks at it.

Phone → watch, `sendMessage`:

```
{"type": "workout", "action": "start"|"stop"}
{"type": "switchedOff"}
```

The phone asks for the workout when a ride starts and the watch app is
reachable, so the rider need not touch the wrist at all; tapping Start here
does the same thing from this end.

Phone → watch, `updateApplicationContext` — one dictionary, latest wins, sent
on every change and at most every 5 s while a ride runs:

```
{"status": "idle"|"active"|"paused",
 "distance": "3.2 km", "elapsed": "00:42", "speed": "18.0 km/h",
 "turnIcon": "arrow.turn.up.left", "turnLabel": "Turn left",
 "turnDistance": "150 m", "offRoute": false,
 "cue": <ms since epoch, 0 for none>, "accent": "#C8F542", "rest": false}
```

A phone whose app is closed is launched in the background only; nothing can
bring it to the front, and iOS gives a background-launched app no location
until it has been in front once. So a `start` from the wrist also posts a
notification on the phone (`notifyRideStarted` on the `velorki/watch`
channel; Settings asks for the notification permission when the watch is
switched on), and a tap on it opens the app, which then goes to the Record
tab. Android needs none of this: the foreground service's notification is up.

A command is resent every 2 s, up to 8 times, until the phone's context
shows the status it should lead to (`start` → `active` or `paused`): a phone
whose app is closed is launched by the first message but only listens a
moment later, and that first message is lost. The phone ignores a command
its recorder is already in the state of, so a repeat is harmless.

`accent` is the app's accent colour (its dark-theme shade); the watch tints
its heart and buttons with it. `rest` is the phone's "Rest the sensor while
paused" switch, see below.

Every string is formatted and translated by the phone, which knows the rider's
units and language. `cue` is a timestamp that changes when the rider should *feel*
something — the cue for the corner they are at, or the news that they have
left the route. The watch plays one haptic per change, `.failure` while
`offRoute` is true and `.notification` otherwise, so a watch that slept
through three turns buzzes once rather than three times.

## Testing it

- Xcode → Window → Devices and Simulators → Simulators: an iPhone simulator
  and a watch simulator paired to it. `flutter run -d <iphone simulator>`
  builds and installs both; the watch app has to be opened by hand on the
  watch simulator.
- Building the scheme needs the watchOS *simulator runtime* matching the
  installed watchOS SDK. Without it Xcode fails with "This scheme builds an
  embedded Apple Watch app. watchOS N must be installed in order to run the
  scheme"; `xcodebuild -downloadPlatform watchOS` installs it.
- Switch Settings → Sensors → Apple Watch on in the app on the phone
  simulator. The switch only appears when a watch is paired.
- A simulated watch has no heart rate sensor: the workout session starts and
  reports nothing. The figures, the buttons, the turn row and the haptics can
  all be driven from the simulator; the heart rate needs a real watch.
- `integration_test/live_watch_test.dart` drives the whole loop on the iOS
  simulator with a fake watch behind `watchGatewayProvider`, which is what CI
  runs — no watch simulator involved.

The icon is `Assets.xcassets/AppIcon.appiconset/icon.png`, the app's own 1024 px
icon; watchOS masks it to a circle.

## Not done

- **Complications** and any Always-On display treatment.
- **Languages** beyond English and German.

## How a ride started on the phone reaches the watch

A watch app that is not running cannot be sent a message, so the phone calls
HealthKit's `startWatchApp(with:)` (the `velorki/watch` channel in
`ios/Runner/AppDelegate.swift`) with a cycling configuration; watchOS launches
this app and hands the configuration to `WatchDelegate.handle(_:)`, which starts
the session. When the app is already up, the `workout` message is used instead.
The phone's application context saying `status: idle` also ends the session, so
a ride ended while the watch was out of reach still stops the measuring.

The measuring pauses with the ride: a context `status` of `paused` (the
rider's pause or the phone's auto-pause at a standstill) pauses the
`HKWorkoutSession` and `active` resumes it. It is never ended for a pause,
because a watch app without a running session is suspended by watchOS within
a minute and then hears no context update — which once lost a whole ride's
heart rate at its first auto-pause. The phone's reading goes stale meanwhile
and the hub drops it; the watch keeps the last figure on screen, dimmed.
With `rest: true` (the phone's "Rest the sensor while paused" switch) the
session *is* ended at a pause so the sensor rests, and the phone wakes this
app when the ride goes on: the `workout` message while the app is reachable,
`startWatchApp` otherwise, and again after 45 s without a reading. A silent
watch mid-ride is relaunched the same way with the switch off. A command the phone
never confirms (an app the rider force-quit, which iOS does not relaunch for
a watch message; a phone out of range) is said on the wrist. Note `Int64` for the
timestamp in the heart-rate message: Series 4 to 8 and the SE are arm64_32,
where `Int` is 32 bits and milliseconds since 1970 overflow it.
