import re
from pathlib import Path


def _matching_brace(text: str, open_index: int) -> int:
    """Return the matching closing brace, ignoring braces inside strings/comments."""
    depth = 0
    quote = None
    escaped = False
    line_comment = False
    block_comment = False
    index = open_index

    while index < len(text):
        char = text[index]
        next_char = text[index + 1] if index + 1 < len(text) else ""

        if line_comment:
            if char == "\n":
                line_comment = False
            index += 1
            continue
        if block_comment:
            if char == "*" and next_char == "/":
                block_comment = False
                index += 2
            else:
                index += 1
            continue
        if quote is not None:
            if escaped:
                escaped = False
            elif char == "\\":
                escaped = True
            elif char == quote:
                quote = None
            index += 1
            continue

        if char == "/" and next_char == "/":
            line_comment = True
            index += 2
            continue
        if char == "/" and next_char == "*":
            block_comment = True
            index += 2
            continue
        if char in ("'", '"'):
            quote = char
            index += 1
            continue
        if char == "{":
            depth += 1
        elif char == "}":
            depth -= 1
            if depth == 0:
                return index
        index += 1

    raise ValueError("Unclosed Gradle block while patching Android build files.")


def _find_block(text: str, name: str):
    match = re.search(rf"\b{re.escape(name)}\s*\{{", text)
    if not match:
        return None
    open_index = text.find("{", match.start())
    return open_index, _matching_brace(text, open_index)


def _insert_inside_block(text: str, name: str, content: str) -> str:
    block = _find_block(text, name)
    if block is None:
        raise ValueError(f"Could not find the Gradle {name} block.")
    open_index, _ = block
    return text[: open_index + 1] + "\n" + content + text[open_index + 1 :]


def patch_manifest() -> None:
    """Install the native Muzix media service and remove legacy AudioService entries."""
    import xml.etree.ElementTree as ET

    path = Path("android/app/src/main/AndroidManifest.xml")
    if not path.exists():
        raise FileNotFoundError("AndroidManifest.xml was not generated.")
    tree = ET.parse(path)
    root = tree.getroot()
    android = "{http://schemas.android.com/apk/res/android}"
    app = root.find("application")
    if app is None:
        raise ValueError("AndroidManifest.xml has no application element.")

    permissions = [
        "android.permission.INTERNET",
        "android.permission.WAKE_LOCK",
        "android.permission.FOREGROUND_SERVICE",
        "android.permission.FOREGROUND_SERVICE_MEDIA_PLAYBACK",
        "android.permission.POST_NOTIFICATIONS",
    ]
    for permission in permissions:
        if not any(node.get(android + "name") == permission for node in root.findall("uses-permission")):
            ET.SubElement(root, "uses-permission", {android + "name": permission})

    for activity in app.findall("activity"):
        if activity.get(android + "name") == "com.ryanheise.audioservice.AudioServiceActivity":
            activity.set(android + "name", ".MainActivity")
    for tag in ("service", "receiver"):
        for node in list(app.findall(tag)):
            if node.get(android + "name", "").startswith("com.ryanheise.audioservice."):
                app.remove(node)

    if not any(node.get(android + "name") == ".MuzixMediaSessionService" for node in app.findall("service")):
        ET.SubElement(app, "service", {
            android + "name": ".MuzixMediaSessionService",
            android + "exported": "false",
            android + "foregroundServiceType": "mediaPlayback",
            android + "stopWithTask": "false",
        })
    # Keep Android attributes in the canonical android: namespace. Flutter's
    # embedding detector reads android:name/android:value by namespace URI,
    # and the manifest should remain conventionally serialized as android:*.
    ET.register_namespace("android", "http://schemas.android.com/apk/res/android")
    ET.indent(tree, space="    ")
    tree.write(path, encoding="utf-8", xml_declaration=True)


def patch_notification_icon() -> None:
    """Create a dedicated monochrome Android status-bar notification icon."""
    drawable_dir = Path("android/app/src/main/res/drawable")
    drawable_dir.mkdir(parents=True, exist_ok=True)
    icon_path = drawable_dir / "ic_notification.xml"
    icon_path.write_text(
        '<?xml version="1.0" encoding="utf-8"?>\n'
        '<vector xmlns:android="http://schemas.android.com/apk/res/android"\n'
        '    android:width="24dp"\n'
        '    android:height="24dp"\n'
        '    android:viewportWidth="24"\n'
        '    android:viewportHeight="24">\n'
        '    <path\n'
        '        android:fillColor="#FFFFFFFF"\n'
        '        android:pathData="M12,3v10.55A4,4 0,1 1 10,9.6V5h8V3z" />\n'
        '</vector>\n',
        encoding="utf-8",
    )
    keep_dir = Path("android/app/src/main/res/raw")
    keep_dir.mkdir(parents=True, exist_ok=True)
    keep_path = keep_dir / "keep.xml"
    keep_path.write_text(
        '<?xml version="1.0" encoding="utf-8"?>\n'
        '<resources xmlns:tools="http://schemas.android.com/tools" '
        'tools:keep="@drawable/ic_notification" />\n',
        encoding="utf-8",
    )
    print("Created monochrome notification icon and resource keep rule")


def patch_gradle() -> None:
    gradle_kts = Path("android/app/build.gradle.kts")
    gradle_gro = Path("android/app/build.gradle")

    if gradle_kts.exists():
        text = gradle_kts.read_text(encoding="utf-8")
        imports = "import java.io.FileInputStream\nimport java.util.Properties\n"
        if "import java.io.FileInputStream" not in text:
            text = imports + "\n" + text

        if "val keystorePropertiesFile" not in text:
            loader = (
                'val keystorePropertiesFile = rootProject.file("key.properties")\n'
                "val keystoreProperties = Properties()\n"
                "if (keystorePropertiesFile.exists()) {\n"
                "    keystoreProperties.load(FileInputStream(keystorePropertiesFile))\n"
                "}\n"
            )
            plugins_block = _find_block(text, "plugins")
            if plugins_block is not None:
                _, plugins_end = plugins_block
                text = text[: plugins_end + 1] + "\n\n" + loader + text[plugins_end + 1 :]
            else:
                android_match = re.search(r"\bandroid\s*\{", text)
                insert_at = android_match.start() if android_match is not None else len(text)
                text = text[:insert_at] + loader + "\n" + text[insert_at:]

        release_config = (
            'create("release") {\n'
            '    keyAlias = keystoreProperties.getProperty("keyAlias") ?: "muzix"\n'
            '    keyPassword = keystoreProperties.getProperty("keyPassword") ?: ""\n'
            '    val storeFilePath = keystoreProperties.getProperty("storeFile")\n'
            '    if (!storeFilePath.isNullOrBlank()) {\n'
            '        storeFile = file(storeFilePath)\n'
            '    }\n'
            '    storePassword = keystoreProperties.getProperty("storePassword") ?: ""\n'
            '}\n'
        )
        if 'create("release")' not in text:
            if _find_block(text, "signingConfigs") is not None:
                text = _insert_inside_block(text, "signingConfigs", "    " + release_config.replace("\n", "\n    "))
            else:
                text = _insert_inside_block(
                    text,
                    "android",
                    "    signingConfigs {\n        " + release_config.replace("\n", "\n        ") + "    }\n",
                )

        release_signing = (
            'signingConfig = if (keystorePropertiesFile.exists()) '
            'signingConfigs.getByName("release") else signingConfigs.getByName("debug")'
        )
        if 'signingConfigs.getByName("release")' not in text:
            debug_signing = 'signingConfig = signingConfigs.getByName("debug")'
            if debug_signing in text:
                text = text.replace(debug_signing, release_signing, 1)
            else:
                build_types = _find_block(text, "buildTypes")
                if build_types is None:
                    raise ValueError("Could not find buildTypes block in build.gradle.kts.")
                release_block = _find_block(text[build_types[0] : build_types[1] + 1], "release")
                if release_block is None:
                    raise ValueError("Could not find release build type in build.gradle.kts.")
                release_open = build_types[0] + release_block[0]
                text = text[: release_open + 1] + "\n            " + release_signing + text[release_open + 1 :]

        gradle_kts.write_text(text, encoding="utf-8")

    elif gradle_gro.exists():
        text = gradle_gro.read_text(encoding="utf-8")
        imports = "import java.io.FileInputStream\nimport java.util.Properties\n"
        if "import java.io.FileInputStream" not in text:
            text = imports + "\n" + text

        if "keystorePropertiesFile" not in text:
            loader = (
                'def keystorePropertiesFile = rootProject.file("key.properties")\n'
                "def keystoreProperties = new Properties()\n"
                "if (keystorePropertiesFile.exists()) {\n"
                "    keystoreProperties.load(new FileInputStream(keystorePropertiesFile))\n"
                "}\n"
            )
            plugins_block = _find_block(text, "plugins")
            if plugins_block is not None:
                _, plugins_end = plugins_block
                text = text[: plugins_end + 1] + "\n\n" + loader + text[plugins_end + 1 :]
            else:
                android_match = re.search(r"\bandroid\s*\{", text)
                insert_at = android_match.start() if android_match is not None else len(text)
                text = text[:insert_at] + loader + "\n" + text[insert_at:]

        release_config = (
            "release {\n"
            "    keyAlias keystoreProperties.getProperty('keyAlias') ?: 'muzix'\n"
            "    keyPassword keystoreProperties.getProperty('keyPassword') ?: ''\n"
            "    def storeFilePath = keystoreProperties.getProperty('storeFile')\n"
            "    if (storeFilePath != null && !storeFilePath.isEmpty()) {\n"
            "        storeFile file(storeFilePath)\n"
            "    }\n"
            "    storePassword keystoreProperties.getProperty('storePassword') ?: ''\n"
            "}\n"
        )
        signing_block = _find_block(text, "signingConfigs")
        has_release_signing = False
        if signing_block is not None:
            signing_body = text[signing_block[0] + 1 : signing_block[1]]
            has_release_signing = re.search(r"\brelease\s*\{", signing_body) is not None
        if not has_release_signing:
            if signing_block is not None:
                text = _insert_inside_block(text, "signingConfigs", "    " + release_config.replace("\n", "\n    "))
            else:
                text = _insert_inside_block(
                    text,
                    "android",
                    "    signingConfigs {\n        " + release_config.replace("\n", "\n        ") + "    }\n",
                )

        release_signing = (
            "signingConfig keystorePropertiesFile.exists() ? "
            "signingConfigs.release : signingConfigs.debug"
        )
        if "keystorePropertiesFile.exists() ? signingConfigs.release" not in text:
            debug_signing = "signingConfig signingConfigs.debug"
            if debug_signing in text:
                text = text.replace(debug_signing, release_signing, 1)
            else:
                build_types = _find_block(text, "buildTypes")
                if build_types is None:
                    raise ValueError("Could not find buildTypes block in build.gradle.")
                release_block = _find_block(text[build_types[0] : build_types[1] + 1], "release")
                if release_block is None:
                    raise ValueError("Could not find release build type in build.gradle.")
                release_open = build_types[0] + release_block[0]
                text = text[: release_open + 1] + "\n            " + release_signing + text[release_open + 1 :]

        gradle_gro.write_text(text, encoding="utf-8")



def patch_native_android() -> None:
    """Generate the native MediaSession service and Flutter method-channel host."""
    gradle_files = [Path("android/app/build.gradle.kts"), Path("android/app/build.gradle")]
    gradle_text = next((p.read_text(encoding="utf-8") for p in gradle_files if p.exists()), "")
    match = re.search(r"""namespace\s*[= ]\s*["']([^"']+)["']""", gradle_text)
    package_name = match.group(1) if match else "com.muzix.muzix"
    package_path = Path("android/app/src/main/kotlin") / Path(*package_name.split("."))
    package_path.mkdir(parents=True, exist_ok=True)

    activity = r'''package __PACKAGE__

import android.content.Intent
import android.os.Build
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "muzix/native_media")
        commandChannel = channel
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "start" -> {
                    val intent = Intent(this, MuzixMediaSessionService::class.java)
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) startForegroundService(intent)
                    else startService(intent)
                    result.success(null)
                }
                "update" -> {
                    val intent = Intent(this, MuzixMediaSessionService::class.java)
                        .setAction(MuzixMediaSessionService.ACTION_UPDATE)
                    val data = call.arguments as? Map<*, *>
                    data?.forEach { (key, value) ->
                        when (value) {
                            is String -> intent.putExtra(key as String, value)
                            is Int -> intent.putExtra(key as String, value)
                            is Boolean -> intent.putExtra(key as String, value)
                        }
                    }
                    startService(intent)
                    result.success(null)
                }
                "equalizer" -> {
                    val data = call.arguments as? Map<*, *>
                    val sessionId = (data?.get("audioSessionId") as? Number)?.toInt() ?: 0
                    val enabled = data?.get("enabled") as? Boolean ?: false
                    val bands = (data?.get("bands") as? List<*>)?.mapNotNull { (it as? Number)?.toInt() } ?: emptyList()
                    if (sessionId <= 0) {
                        result.error("NO_AUDIO_SESSION", "Audio session is not ready yet", null)
                    } else {
                        try {
                            if (MuzixEqualizer.apply(sessionId, enabled, bands)) result.success(null)
                            else result.error("EQUALIZER_UNAVAILABLE", "Equalizer could not be attached to the player", null)
                        } catch (error: Exception) {
                            result.error("EQUALIZER_ERROR", error.message, null)
                        }
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    companion object {
        @Volatile private var commandChannel: MethodChannel? = null
        fun sendMediaCommand(action: String, positionMs: Long? = null) {
            val args = if (positionMs == null) null else mapOf("positionMs" to positionMs.toInt())
            commandChannel?.invokeMethod(action, args)
        }
    }
}
'''.replace("__PACKAGE__", package_name)

    service = r'''package __PACKAGE__

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.media.MediaMetadata
import android.media.session.MediaSession
import android.media.session.PlaybackState
import android.os.Build
import android.os.IBinder
import android.util.Log
import java.net.URL

class MuzixMediaSessionService : Service() {
    private var session: MediaSession? = null
    private var title = "Muzix"
    private var artist = ""
    private var album = "Muzix"
    private var durationMs = 0L
    private var positionMs = 0L
    private var playing = false
    private var artworkUri: String? = null
    private var artwork: Bitmap? = null

    override fun onCreate() {
        super.onCreate()
        createChannel()
        val media = MediaSession(this, "MuzixNativeMediaSession")
        session = media
        media.setFlags(MediaSession.FLAG_HANDLES_MEDIA_BUTTONS or MediaSession.FLAG_HANDLES_TRANSPORT_CONTROLS)
        media.setCallback(object : MediaSession.Callback() {
            override fun onPlay() = send("play")
            override fun onPause() = send("pause")
            override fun onSkipToNext() = send("next")
            override fun onSkipToPrevious() = send("previous")
            override fun onSeekTo(pos: Long) = send("seek", pos)
        })
        media.isActive = true
        Log.i(TAG, "Native MediaSession created and activated")
    }

    private fun send(action: String, position: Long? = null) {
        Log.i(TAG, "MediaSession command: $action")
        MainActivity.sendMediaCommand(action, position)
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_PLAY -> send("play")
            ACTION_PAUSE -> send("pause")
            ACTION_NEXT -> send("next")
            ACTION_PREVIOUS -> send("previous")
            ACTION_UPDATE -> readUpdate(intent)
        }
        if (intent?.action == ACTION_UPDATE && !playing) {
            updateSession()
            stopForeground(STOP_FOREGROUND_REMOVE)
            stopSelf()
            return START_NOT_STICKY
        }
        startForeground(NOTIFICATION_ID, buildNotification())
        updateSession()
        return START_STICKY
    }

    override fun onTaskRemoved(rootIntent: Intent?) {
        // Keep an actively playing session alive after the app is swiped away.
        // A paused session has no reason to retain the foreground service.
        if (!playing) {
            session?.isActive = false
            stopForeground(STOP_FOREGROUND_REMOVE)
            stopSelf()
        }
        super.onTaskRemoved(rootIntent)
    }

    private fun readUpdate(intent: Intent) {
        title = intent.getStringExtra("title") ?: title
        artist = intent.getStringExtra("artist") ?: artist
        album = intent.getStringExtra("album") ?: album
        durationMs = intent.getIntExtra("durationMs", durationMs.toInt()).toLong()
        positionMs = intent.getIntExtra("positionMs", positionMs.toInt()).toLong()
        playing = intent.getBooleanExtra("playing", playing)
        val nextArt = intent.getStringExtra("artworkUri")
        if (nextArt != artworkUri) {
            artworkUri = nextArt
            if (!nextArt.isNullOrBlank()) Thread {
                try {
                    val bitmap = URL(nextArt).openStream().use { BitmapFactory.decodeStream(it) }
                    if (bitmap != null) {
                        artwork = bitmap
                        updateSession()
                        (getSystemService(NOTIFICATION_SERVICE) as NotificationManager)
                            .notify(NOTIFICATION_ID, buildNotification())
                    }
                } catch (error: Exception) {
                    Log.w(TAG, "Artwork load failed", error)
                }
            }.start()
        }
    }

    private fun updateSession() {
        val media = session ?: return
        val metadata = MediaMetadata.Builder()
            .putString(MediaMetadata.METADATA_KEY_TITLE, title)
            .putString(MediaMetadata.METADATA_KEY_ARTIST, artist)
            .putString(MediaMetadata.METADATA_KEY_ALBUM, album)
            .putLong(MediaMetadata.METADATA_KEY_DURATION, durationMs)
        artwork?.let { metadata.putBitmap(MediaMetadata.METADATA_KEY_ALBUM_ART, it) }
        media.setMetadata(metadata.build())
        val actions = PlaybackState.ACTION_PLAY or PlaybackState.ACTION_PAUSE or
            PlaybackState.ACTION_PLAY_PAUSE or PlaybackState.ACTION_SKIP_TO_NEXT or
            PlaybackState.ACTION_SKIP_TO_PREVIOUS or PlaybackState.ACTION_SEEK_TO
        media.setPlaybackState(
            PlaybackState.Builder().setActions(actions)
                .setState(if (playing) PlaybackState.STATE_PLAYING else PlaybackState.STATE_PAUSED,
                    positionMs, if (playing) 1.0f else 0.0f).build()
        )
        media.isActive = true
    }

    private fun createChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val channel = NotificationChannel(CHANNEL_ID, "Muzix playback", NotificationManager.IMPORTANCE_LOW)
            channel.description = "Playback controls for music played in Muzix"
            (getSystemService(NOTIFICATION_SERVICE) as NotificationManager).createNotificationChannel(channel)
        }
    }

    private fun actionIntent(action: String, requestCode: Int): PendingIntent {
        val intent = Intent(this, MuzixMediaSessionService::class.java).setAction(action)
        return PendingIntent.getService(this, requestCode, intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
    }

    private fun buildNotification(): Notification {
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O)
            Notification.Builder(this, CHANNEL_ID) else Notification.Builder(this)
        val launch = packageManager.getLaunchIntentForPackage(packageName)
        val contentIntent = launch?.let {
            PendingIntent.getActivity(this, 0, it,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        }
        builder.setContentTitle(title).setContentText(artist.ifBlank { album })
            .setSmallIcon(R.drawable.ic_notification).setContentIntent(contentIntent)
            .setVisibility(Notification.VISIBILITY_PUBLIC).setOngoing(playing)
            .addAction(Notification.Action.Builder(android.R.drawable.ic_media_previous,
                "Previous", actionIntent(ACTION_PREVIOUS, 1)).build())
            .addAction(Notification.Action.Builder(
                if (playing) android.R.drawable.ic_media_pause else android.R.drawable.ic_media_play,
                if (playing) "Pause" else "Play",
                actionIntent(if (playing) ACTION_PAUSE else ACTION_PLAY, 2)).build())
            .addAction(Notification.Action.Builder(android.R.drawable.ic_media_next,
                "Next", actionIntent(ACTION_NEXT, 3)).build())
        artwork?.let { builder.setLargeIcon(it) }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.LOLLIPOP) {
            builder.setStyle(Notification.MediaStyle().setMediaSession(session?.sessionToken)
                .setShowActionsInCompactView(0, 1, 2))
        }
        return builder.build()
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onDestroy() {
        session?.isActive = false
        session?.release()
        session = null
        super.onDestroy()
    }

    companion object {
        const val ACTION_UPDATE = "com.muzix.action.UPDATE"
        const val ACTION_PLAY = "com.muzix.action.PLAY"
        const val ACTION_PAUSE = "com.muzix.action.PAUSE"
        const val ACTION_NEXT = "com.muzix.action.NEXT"
        const val ACTION_PREVIOUS = "com.muzix.action.PREVIOUS"
        private const val CHANNEL_ID = "muzix.native.playback"
        private const val NOTIFICATION_ID = 4107
        private const val TAG = "MuzixMediaSession"
    }
}
'''.replace("__PACKAGE__", package_name)

    equalizer = r'''package __PACKAGE__

import android.media.audiofx.Equalizer

object MuzixEqualizer {
    @Volatile private var effect: Equalizer? = null
    @Volatile private var attachedSessionId: Int = 0

    @Synchronized
    fun apply(audioSessionId: Int, enabled: Boolean, levels: List<Int>): Boolean {
        if (audioSessionId <= 0) return false
        val current = effect
        if (current == null || attachedSessionId != audioSessionId) {
            try { current?.release() } catch (_: Exception) {}
            effect = Equalizer(0, audioSessionId)
            attachedSessionId = audioSessionId
        }
        val eq = effect ?: return false
        val range = eq.bandLevelRange
        val count = eq.numberOfBands.toInt()
        for (index in 0 until minOf(count, levels.size)) {
            val level = levels[index].coerceIn(range[0].toInt(), range[1].toInt())
            eq.setBandLevel(index.toShort(), level.toShort())
        }
        eq.enabled = enabled
        return true
    }
}
'''.replace("__PACKAGE__", package_name)

    (package_path / "MainActivity.kt").write_text(activity, encoding="utf-8")
    (package_path / "MuzixMediaSessionService.kt").write_text(service, encoding="utf-8")
    (package_path / "MuzixEqualizer.kt").write_text(equalizer, encoding="utf-8")
    print(f"Generated native MediaSession host in {package_path}")



def patch_widget_test() -> None:
    """Create a small smoke test that matches the actual Muzix root widget."""
    test_path = Path("test/widget_test.dart")
    test_path.parent.mkdir(parents=True, exist_ok=True)
    test_path.write_text(
        "import 'package:flutter/material.dart';\n"
        "import 'package:flutter_test/flutter_test.dart';\n"
        "import 'package:muzix/main.dart';\n\n"
        "void main() {\n"
        "  testWidgets('Muzix app builds successfully', (WidgetTester tester) async {\n"
        "    await tester.pumpWidget(const MuzixApp());\n"
        "    expect(find.byType(MaterialApp), findsOneWidget);\n"
        "  });\n"
        "}\n",
        encoding="utf-8",
    )
    print("Created/updated test/widget_test.dart for MuzixApp")


if __name__ == "__main__":
    patch_manifest()
    patch_native_android()
    patch_notification_icon()
    patch_gradle()
    patch_widget_test()
