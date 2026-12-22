# Muzix

Muzix is a personal Flutter music player with online search, offline downloads, lyrics, listening statistics, and Android background media controls.

## Build with GitHub Actions

1. Push the repository to the `main` branch or run **Build Muzix APK** manually from the Actions tab.
2. The workflow creates the Android scaffold when needed, patches media playback permissions/service declarations, generates the launcher icon, formats Dart sources, runs `flutter analyze`, and builds a release APK.
3. Download the `muzix-release` artifact from the successful workflow run.

## Updating an existing installation

For an APK to update an existing installation, the Android application ID must remain the same and the APK must be signed with the same signing key as the installed version. Configure the `KEYSTORE_BASE64`, `KEYSTORE_PASSWORD`, `KEY_PASSWORD`, and `KEY_ALIAS` GitHub repository secrets with your existing upload key. If you do not have the old signing key, Android will not allow an in-place update over an APK signed with a different key.

## Notes

- Online music search uses community-run, unofficial JioSaavn-compatible API deployments. Muzix tries multiple documented providers, but their availability and catalogue responses are outside the app's control. For dependable long-term use, connect a licensed music provider or use music files you own.

- Android media notification, lock-screen controls, and system media controls are provided through one `audio_service` handler connected to the same `just_audio` player used by the app UI.
- Android notification permission may need to be allowed in system settings on Android 13 and later.
- The current single-player fade is a track fade-out, not a true overlapping crossfade.
- See `PRIORITY_1_CHANGES.md` for the update summary and verification limitations.
