# Muzix recovery and update summary

## Search and connectivity recovery
- The original and previous updated `music_service.dart` both depended on the same older JioSaavn API hosts. The update now tries a newer documented community API first, then the existing Saavn-compatible hosts.
- Search now continues to another provider when a server responds with an empty list, an unsupported response shape, or results without playable links.
- Song parsing accepts both the older Saavn response envelope and the newer documented `data.results` envelope, and handles alternate image, artist, album, and download-link field shapes.
- The app no longer labels every provider failure as a device internet failure. It displays a music-provider-specific retry message.
- Official-track ranking is now connected to the actual search results instead of remaining an unused helper.

## Android playback integration
- The app uses one `AudioService` handler connected to the same `AudioPlayer` used by the visible player. It does not initialise a second background media service.
- Current track metadata, artwork, queue, duration, play/pause, seek, next, and previous actions are published to the Android media session.
- Notification and lock-screen next/previous actions are connected to the active queue.
- The Android scaffold patch now adds each required permission independently, so an existing partial manifest cannot accidentally miss `INTERNET` or notification permissions.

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
