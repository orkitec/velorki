---
title: Automated App Store and Google Play releases with GitHub Actions
description: One git tag builds, signs and uploads a cycling app to TestFlight and Google Play. Nothing ships without approval, and a re-run is safe.
date: 2026-12-19
author: steffen
category: engineering
discussion:
  - https://www.reddit.com/r/AppBuilding/comments/1yoz86o/how_automated_is_your_release_process/
  - https://github.com/orkitec/velorki/issues
discussionAsk: How do you release your app, by hand, partly scripted or fully automated? Tell me in the thread or as a GitHub issue.
image: cover.png
imageAlt: 'A release in three steps: a git tag v1.3.0 pushed to the repository, a person approving the run before anything is signed, and the same build 24 arriving on an iPhone through TestFlight and on an Android phone through Google Play.'
---

Velorki is a bike route planner and ride recorder for iOS and Android, and I release it alone. A release goes to TestFlight, to Google Play, to a GitHub Release and to the web planner, and every one of those has its own way of going wrong. So a release is now one command:

```
git tag v1.3.0 && git push origin v1.3.0
```

Everything after that runs on GitHub Actions. The app is open source, so you can read the real workflow as you go: [release.yml](https://github.com/orkitec/velorki/blob/main/.github/workflows/release.yml).

Velorki is a Flutter app, and a few steps here are Flutter's own. Most of it is not: the approval gate, the build number check, the iOS signing and the lessons from Google Play work the same for a native app.

What this post covers:

- how one tag releases a Flutter app to TestFlight and Google Play;
- where the tests run, on Android emulators and an iPhone simulator, before a tag exists;
- how nothing is signed or uploaded until I approve the run;
- how a failed release is fixed by running it again, with no build number clashes;
- iOS code signing in CI with an App Store Connect API key and no distribution certificate;
- store screenshots in six languages, taken from the real app by a workflow;
- which jobs fastlane does and which it does not;
- four things that went wrong, including Google Play calling a release "completed" a day before it was public.

## What one git tag does

The tag starts four jobs:

- **version** checks who pushed the tag, that the tag matches the version in `pubspec.yaml`, and takes the build number from there.
- **android** builds a signed app bundle and an APK, makes the GitHub Release and uploads the bundle to Play's internal testing track.
- **ios** archives the app, signs it and uploads it to App Store Connect, where it shows up in TestFlight.
- **web** builds the web planner and deploys it to Cloudflare Pages.

All of them use the same version name and the same build number. F-Droid builds the same tag on its own servers and reads the same number from it.

Two steps stay with me on purpose. Promoting the Play build from internal testing to production, and submitting the App Store version for review, are buttons I press in the two consoles after I have installed the build on my own phone. The pipeline gets a build to testers; a person decides that riders get it.

## The tests run before the tag, on every platform

The release workflow does not run the tests. They have already run by then, on GitHub Actions too, for the commit the tag points at:

- **Every push:** formatting, static analysis and more than 5,200 unit and widget tests for the app, once in English and once in German, plus another 1,500 for its packages.
- **Android:** the integration tests drive the real app on emulators with API levels 31, 35 and 36, split three ways so they finish sooner.
- **iOS:** the same tests in one run on an iPhone simulator.
- **F-Droid:** the build with every Google library stripped out is built and tested on an emulator without Google Play Services.

The release does not refuse a commit whose checks are not green. Before it asks for my approval, it lists what every other workflow said about that commit, and it puts a warning on the run if one failed or is still running. Mostly I wait for green. For a change to texts only I sometimes do not, and then I approve knowing that.

## Approve a release before it is signed: GitHub environments

Most tutorials publish straight from a push. That is what makes automating a release feel dangerous: a tag pushed by mistake, or by someone else, is on its way to the stores.

Here there are two gates. The first is a list of GitHub logins in a repository variable. The version job fails if whoever started the run is not on it, and that includes whoever re-runs an old one:

```
if [ "$allowed" != true ]; then
  echo "::error::'$ACTOR' started this run but is not in RELEASE_ACTORS; only those logins may release."
  exit 1
fi
```

The second is a GitHub environment with a required reviewer. The platform jobs name it, and GitHub holds them until that reviewer, me, approves the run:

```yaml
android:
  needs: version
  runs-on: ubuntu-latest
  # Gated: waits for an approval before it can use the signing secrets.
  environment: release
```

The signing keys and store credentials are secrets of that environment and of nothing else, so a job cannot read them until I have approved the run in the Actions UI. Before the approval, the only thing that has happened is the version check.

That approval is also a good moment to stop. The run shows which tag, which version and which build number it is about to release, and if any of that looks wrong I reject it and nothing was signed.

## One build number for both stores, checked before the build

App Store Connect and Google Play both refuse a build number they have seen before, and both only say so at upload, after a long build. Worse, a release that half worked leaves the two stores at different numbers.

So the build number is not computed by the pipeline. It is the `+N` in `pubspec.yaml`, raised by the release commit, and the tag carries it:

```
version: 1.3.0+24
```

The version job checks that it is higher than the number at every earlier release tag. Then each platform job asks its own store before it builds anything:

- If the store's highest number is lower, the job builds and uploads.
- If it is the same number, an earlier run already uploaded this build. The job says so, uploads nothing and succeeds.
- If it is higher, the job fails and says which number to beat.

The second case is what makes a failed release cheap. If the iOS job dies halfway and Android went through, I run the workflow again and the Android job skips itself. The GitHub Release is treated the same way: it is made once, and a later run leaves it alone.

An existing tag can also be released again by hand, to one store only, or as a dry run that builds and signs everything and uploads nothing. I use the dry run after changing the workflow, before the next real release has to depend on it.

## iOS code signing in GitHub Actions with an App Store Connect API key

Android is simple: the job needs the upload keystore, and that is all.

iOS is where signing secrets usually pile up. The common setup keeps a distribution certificate and a provisioning profile for every target in CI (Velorki has four targets), plus a private repository or a script to keep them current.

This pipeline keeps none of those. It lets Xcode sign automatically and gives it an App Store Connect API key in place of a logged-in account. That takes two steps:

1. **Archive.** `xcodebuild archive` signs with a development identity and fetches the development profiles itself, using the API key.
2. **Export.** `xcodebuild -exportArchive` signs again, this time with Apple's cloud-managed distribution certificate, and uploads the result to App Store Connect.

```
xcodebuild -exportArchive -archivePath "$ARCHIVE_PATH" \
  -exportOptionsPlist "$RUNNER_TEMP/ExportUpload.plist" \
  -allowProvisioningUpdates \
  -authenticationKeyPath "$ASC_KEY_PATH" \
  -authenticationKeyID "$ASC_KEY_ID" \
  -authenticationKeyIssuerID "$ASC_ISSUER_ID"
```

The distribution certificate never leaves Apple, so there is nothing to export, renew or leak. What is left in CI is the API key and one development certificate.

I would have liked to drop that certificate too, but the archive cannot be left unsigned. The export reads each target's entitlements (App Groups, HealthKit, push) from the archive's signature.

Two things cost me time here:

- `flutter build ipa` cannot pass the API key on to `xcodebuild`. So Flutter only writes its configuration, with `flutter build ios --config-only`, and `xcodebuild` does the archive.
- The export options need `destination` set to `upload`. That signs and sends the build in one go and leaves no `.ipa` behind.

The setup, with the roles the API key needs, is in [RELEASE_IOS.md](https://github.com/orkitec/velorki/blob/main/docs/RELEASE_IOS.md).

## Store screenshots and texts come from the repository too

The store listings are not made by hand either. A second workflow, [store-assets.yml](https://github.com/orkitec/velorki/blob/main/.github/workflows/store-assets.yml), builds them:

- **Screenshots from the real app.** An integration test opens every screen the listing shows, on an iPhone simulator, an iPad and an Android emulator, and takes the pictures in each of the app's six languages.
- **Slides from the screenshots.** A script places each picture in its frame with its caption. Nothing is drawn by hand, so a new language or a changed screen is a rerun.
- **Texts from files.** The description, the keywords and the "What's New" notes are text files in the repository, one folder per language, each checked against its store's length limit.

![The first five App Store screenshots of Velorki, as the store shows them in the United States and, below, in Germany: route planning, the rain radar, spoken navigation, loops and the cycle map, each with its headline and the app's screen in that language.](app-store-screenshots.webp)

These are the first five screenshots as the App Store shows them today, in the United States and in Germany. Nobody drew them. Each headline is a text file, and everything inside the phone is the app itself, running in that language, down to the 9:41 in the status bar.

The workflow always leaves the finished set as a download to look at. Putting it on the App Store or the Play listing is a separate choice, and it waits for the same approval as a release.

## fastlane, xcodebuild or a GitHub Action: which tool does which job

I did not pick one tool for everything. Each does the part it is good at:

| Job | Tool |
|---|---|
| Ask a store for its highest build number | fastlane |
| Store listing texts and screenshots | fastlane (`supply`, `deliver`) |
| Android build | `flutter build appbundle` |
| Upload to Google Play | the `upload-google-play` action |
| iOS archive, signing and upload | `xcodebuild` |
| Where each release stands afterwards | a small Node script |

fastlane is very good at talking to the two store APIs, and I would not want to write that myself. For building and signing, the plain tools had fewer surprises, and when one fails its error message is the one you can search for.

## What went wrong, and what Google Play's "completed" really means

**Every listing upload restarted Play's review.** Each upload of screenshots or texts was sent for review on its own, and a review already running started over. Now those uploads are staged with `changes_not_sent_for_review`, and I send the release and the listing for review together, once.

**Google Play says "completed", but the store still shows the old version.** The Play API reported the production release of 1.3.0 as `completed` while the store still offered 1.2.3, for about a day. The API cannot see Google's review at all. I had written a script that reports where each release stands in both stores, and its first version made exactly this mistake and told me the release was out. It now calls that state "Sent" and reads the version off the public store page, which is the only place that knows.

**A download failed a build before it started.** The Gradle wrapper downloads Gradle with no retry, and one 504 from the download server ended a build before it had compiled anything. The workflow now fetches Gradle itself, with retries, before the build.

**Texts that silently were not uploaded.** fastlane parses the `Fastfile` from inside its own folder, and a relative path built there pointed somewhere else once the lane ran. The upload found no texts, uploaded none and reported success. Every path in the file is absolute now.

## The release workflow still runs in a fork

One more thing an open-source app needs: the workflow has to work for someone who has none of my secrets. Without them, every publishing step is skipped and the run finishes green with an unsigned debug APK and an unsigned iOS build. A contributor can change the release workflow and see that it still builds, and nobody needs my keys to find out.

## Read the real thing

The whole pipeline is public:

- [release.yml](https://github.com/orkitec/velorki/blob/main/.github/workflows/release.yml), the workflow this post describes
- [Fastfile](https://github.com/orkitec/velorki/blob/main/app/fastlane/Fastfile), the store queries and the listing uploads
- [RELEASE_IOS.md](https://github.com/orkitec/velorki/blob/main/docs/RELEASE_IOS.md), the one-time iOS setup

Two parts of the app have since become packages of their own, with a post about each: [text-to-speech that doesn't fight the rider's music](/blog/speak-text-to-speech-for-flutter) and [Bluetooth cycling sensors in Dart](/blog/flutter-bluetooth-cycling-sensors).

Velorki itself is free on the [App Store](https://apps.apple.com/app/id6816790504) and [Google Play](https://play.google.com/store/apps/details?id=com.orkitec.velorki), if you want to see what all this ships.
