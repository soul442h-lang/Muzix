# Muzix recovery and update summary

## Search and connectivity recovery
- The original and previous updated `music_service.dart` both depended on the same older JioSaavn API hosts. The update now tries a newer documented community API first, then the existing Saavn-compatible hosts.
- Search now continues to another provider when a server responds with an empty list, an unsupported response shape, or results without playable links.
- Song parsing accepts both the older Saavn response envelope and the newer documented `data.results` envelope, and handles alternate image, artist, album, and download-link field shapes.
- The app no longer labels every provider failure as a device internet failure. It displays a music-provider-specific retry message.
- Official-track ranking is now connected to the actual search results instead of remaining an unused helper.

## Android playback integration
- The app uses `JustAudioBackground` with one shared `AudioPlayer`; the package internally owns the `audio_service` media session. The older custom `MuzixAudioHandler` file is not initialized and is not part of the active playback path.
- The shared player is constructed only after `JustAudioBackground.init()` completes, ensuring it attaches to the background platform wrapper.
- Every source loaded by the app is created through `_buildAudioSource()` with a `MediaItem` tag. Online and local/downloaded sources both receive track metadata.
- The active queue, metadata, duration, play/pause, seek, next, and previous controls are handled by `just_audio_background` for the notification and lock screen.
- The generated monochrome notification icon is explicitly selected by the background service and preserved in Android resources.
- The Android scaffold patch adds required permissions independently. The app checks/requests notification permission on Android 13+ when the user first starts playback.

## Other app updates retained
- Separate persisted liked-song IDs from downloaded-file state.
- Stream downloads into temporary `.part` files, show progress, validate responses, and remove partial files after failures.
- Avoid duplicate initial play-count recording and persist/restore the queue, current index, and playback position.
- Keep the Track Fade-out label honest; it is not a true overlapping crossfade.
- Keep the existing UI and launcher icon assets.
- Add parser tests and run `flutter test` in GitHub Actions.

## Important limitations
- The music API deployments are community-run and unofficial, not guaranteed services. They can be blocked, rate-limited, changed, or discontinued. This update adds fallback handling but cannot guarantee availability of a third-party catalogue. A production-grade app needs a licensed/authorized music provider or user-owned local music.
- Flutter/Dart SDKs are not installed in the editing environment. The source archive has been inspected and its ZIP/Python/YAML structure checked, but `flutter pub get`, `dart format`, `flutter analyze`, `flutter test`, Android Gradle compilation, APK generation, and real-device playback have not been run here. GitHub Actions must pass, followed by device testing, before calling the APK verified.
- For in-place APK updates, keep the same Android application ID and signing key as the currently installed APK.
- Android 13+ may require notification permission. The user must allow notifications for media controls to appear. Force-stopping Muzix from Android Settings stops playback.


## Custom playlists (added in this update)
- Create named playlists from Your Library.
- Add any displayed song to an existing playlist from its More menu, or create a playlist while adding.
- Open a playlist, play all tracks in order, remove individual tracks, and delete the playlist.
- Playlist metadata and song lists persist locally with SharedPreferences. Deleting a playlist does not delete liked songs or downloaded audio files.
