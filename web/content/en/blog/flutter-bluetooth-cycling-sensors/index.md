---
title: Heart rate, cadence and power from BLE sensors in Flutter
description: cycling_sensors reads BLE heart rate straps, speed and cadence sensors and power meters in Flutter and Dart, with any Bluetooth plugin.
date: 2026-12-16
author: steffen
category: engineering
image: cover.png
imageAlt: 'Three Bluetooth sensors with the bytes each sends and the figure cycling_sensors makes of them: a heart-rate strap sending 00 8C, which is 140 bpm; a cadence sensor on the crank arm, whose two packets give 90 rpm; and a power meter on the chainring spider sending 00 00 F0 00, which is 240 W.'
discussion:
  - https://www.reddit.com/r/FlutterDev/comments/1yodzdp/heart_rate_cadence_and_power_from_ble_sensors_in/
  - https://github.com/orkitec/cycling_sensors/issues
discussionAsk: Have a speed, cadence or power sensor? Tell me how it reads, in the thread or as a GitHub issue.
---

Velorki records rides, and since version 1.0.1 it can read Bluetooth sensors while it does: heart rate straps, speed and cadence sensors and power meters. The code that turns their packets into figures is now a Dart package of its own, [cycling_sensors](https://pub.dev/packages/cycling_sensors), which works in any Flutter app with any Bluetooth plugin. This post is about what that code has to get right, and why it doesn't touch the Bluetooth radio at all.

## The packet is the easy part

Every Flutter Bluetooth plugin I looked at hands you a notification as a list of bytes. What the bytes mean is written down in the Bluetooth specifications, one profile per kind of sensor. A heart rate strap, for example, sends a flags byte and then the heart rate, followed by optional fields the flags announce:

```dart
final heart = parseHeartRateMeasurement([0x16, 72, 0x00, 0x04])!;
heart.bpm;          // 72
heart.contact;      // SensorContact.detected
heart.rrDurations;  // [0:00:01.000000], the time between two beats
```

That part is a careful read of a table. Heart rate and battery level are done there, because the strap sends the figure itself.

These are the four Bluetooth LE services the package reads, with the codes the specifications give them:

| Service | Characteristic | What you get |
|---|---|---|
| Heart Rate `0x180D` | Heart Rate Measurement `0x2A37` | heart rate, skin contact, energy, RR intervals |
| Cycling Speed and Cadence `0x1816` | CSC Measurement `0x2A5B` | speed and cadence |
| Cycling Power `0x1818` | Cycling Power Measurement `0x2A63` | power, and cadence from the crank |
| Battery `0x180F` | Battery Level `0x2A19` | percent |

## How cadence is calculated from a speed and cadence sensor

A speed and cadence sensor doesn't send a speed or a cadence. It sends two running totals, how often the wheel and the crank have turned, and the time of the last turn on a clock that ticks 1024 times a second. The figure comes from the difference between two packets: one more crank revolution in 667 milliseconds is 90 rpm.

The clock and the crank counter are 16 bits wide and the wheel counter 32, so the clock wraps every 64 seconds and the counters wrap too. Taking the difference in each counter's own width handles that, and most code I have seen does.

## Why cadence drops out when you stop pedalling

The harder cases come from what the rider does:

- **Coasting.** When the crank stops, the sensor keeps sending its last count and its last event time. Nothing changes, so there is no new figure to compute. Until version 1.3.0, Velorki's cadence simply disappeared during a descent, and for a few seconds the last pedalling figure was still written into the ride. The fix, in a contributor's pull request, reports zero after five seconds without a new revolution and repeats it every four seconds while the sensor keeps sending. A coast now counts in the average cadence, as it should.
- **The first stroke after a coast.** Its event time is measured from the last stroke before the coast. After a long descent that difference spans the whole coast, and after 60 seconds the clock may have wrapped, so the figure means nothing. That stroke only sets a new starting point.
- **A wheel that stops.** At a traffic light the speed should go to zero, once, after three seconds without a new wheel revolution.

The package keeps that state in a tracker, one per connected sensor:

```dart
final csc = CscTracker();
final update = csc.add(bytes, at: DateTime.now(), wheelCircumferenceM: 2.105);
update?.speedMps;
update?.cadenceRpm;
```

A power meter sends the power itself, and many also send crank counters, so `CyclingPowerTracker` gives a cadence from those the same way.

## Using it with flutter_blue_plus or universal_ble

cycling_sensors parses and nothing else. It has no Flutter dependency and no platform code, and it doesn't scan, connect or subscribe. An app keeps whichever Bluetooth plugin it already uses and passes each notification's bytes on. With `flutter_blue_plus`, once the strap is connected:

```dart
final services = await device.discoverServices();
final measurement = services
    .expand((service) => service.characteristics)
    .firstWhere((c) => c.uuid == Guid(heartRateMeasurementUuid));
await measurement.setNotifyValue(true);
measurement.onValueReceived.listen((bytes) {
  final heart = parseHeartRateMeasurement(bytes);
  if (heart != null) print('${heart.bpm} bpm');
});
```

Velorki uses `universal_ble`, and the package's README shows the same with that plugin.

I chose that split because Bluetooth plugins come and go, while the sensor packets don't change, so the parsing shouldn't depend on any one of them. It also means the parsing runs anywhere Dart runs, in a test, on a server or in a command-line tool that decodes a recorded log.

The package exports the UUIDs of the four services and their measurements in the 16-bit form, which `flutter_blue_plus`'s `Guid` accepts as it is. For plugins that want the 128-bit form, `fullBleUuid` converts one, and `shortBleUuid` converts back.

## How it is tested without a sensor

The tests feed the trackers packets in the layout the specifications give, packet by packet with their times: steady pedalling, a coast, a coast that ends exactly where the clock wraps, the counters wrapping, a wheel that stops. There are 45 of them, and they need no sensor and no phone.

Real hardware is the weak spot, and I want to be open about it. I ride with a heart rate strap, so heart rate and battery level are checked against a real device. Speed, cadence and power are only checked against the specifications so far. If you have a speed or cadence sensor or a power meter and a few minutes, I would be glad to hear whether the figures look right. If a sensor sends something the package gets wrong, the bytes it sent are the most useful thing to put in an issue.

## Other Dart packages for Bluetooth sensors

[ble_gatt_parser](https://pub.dev/packages/ble_gatt_parser) parses many more GATT profiles, including blood pressure, glucose and running sensors, and it can compute speed and cadence between two packets you pass in. If you need a broad parser, look at that one. cycling_sensors is narrower. It covers the four profiles a bike computer needs and keeps the state between packets, which is where the coasting cases above are handled.

## Use it

cycling_sensors is BSD-licensed and on [pub.dev](https://pub.dev/packages/cycling_sensors), and the source is on [GitHub](https://github.com/orkitec/cycling_sensors). It doesn't cover smart trainers (FTMS), radars, lights or ANT+, and from a power meter it reads the power and the crank, not pedal balance or torque. If you need one of those, please open an issue and say what you are building.
