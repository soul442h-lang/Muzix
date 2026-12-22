# Muzix update summary

## Changes included
- Added a separate persisted liked-song ID list, with a one-time migration from the older combined saved-song list.
- Unliking a downloaded song no longer deletes its offline file; deleting a download preserves its liked state.
- Changed downloads to stream into a temporary `.part` file, report progress, validate the response, clean up partial files, and show a retryable failure message.
- Improved search handling so a successful empty result differs from a failed music-service request; added retry UI and stale-request protection.
- Removed the second direct play-count recording call; the initial requested track is recorded once and later queue changes are recorded from the player index stream.
- Persisted and restored the playback queue, track index, and playback position. Restored sessions remain paused.
- Enabled persistent `just_audio_background` media notification behavior and retained tagged media items for Android media-session metadata and controls.
- Corrected the launcher asset filename to `assets/icon.png`, configured adaptive launcher icon generation, and included the icon as a Flutter asset.
- Renamed the existing single-player fade behavior to **Track Fade-out** and explained that it is not a true overlapping crossfade.
- Hardened downloaded-track metadata parsing and corrected the lyrics cache-key string.
- Added Dart formatting and Flutter analysis to the GitHub Actions workflow.
- Updated the app version/build suffix to `2.0.0+5`.

## Verification limits
- The ZIP archive integrity was checked successfully.
- `pubspec.yaml` and the GitHub Actions workflow were parsed as YAML.
- `scripts/patch_android.py` passed Python syntax compilation and was tested twice against a sample Android manifest/Gradle project to check idempotence and media-service declarations.
- A lightweight delimiter/string structural check passed for all Dart files. This is not a Dart compiler or analyzer.
- Flutter and Dart SDKs were not installed in the editing environment. Therefore `flutter pub get`, `dart format`, `flutter analyze`, Android Gradle compilation, APK generation, and real-device background playback tests have NOT been run here. GitHub Actions must complete successfully before treating the APK as build-verified.

## Android installation note
For an APK to update an existing installation, it must retain the same Android application ID and be signed with the same signing key. Configure the existing keystore as GitHub Actions secrets (`KEYSTORE_BASE64`, `KEYSTORE_PASSWORD`, `KEY_PASSWORD`, and `KEY_ALIAS`). A different signing key cannot update an already-installed APK in place.

Android media notifications/lock-screen/system media controls are provided through `just_audio_background` and tagged audio sources. On Android 13+, allow notification permission if Android prompts or if notifications are disabled in system settings. Force-stopping the app from Android Settings will stop background playback, as expected by Android.
