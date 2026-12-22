import re
from pathlib import Path


def patch_manifest() -> None:
    manifest_path = Path("android/app/src/main/AndroidManifest.xml")
    if not manifest_path.exists():
        print("ERROR: AndroidManifest.xml not found!")
        return

    xml = manifest_path.read_text(encoding="utf-8")

    perms = (
        '    <uses-permission android:name="android.permission.INTERNET"/>\n'
        '    <uses-permission android:name="android.permission.WAKE_LOCK"/>\n'
        '    <uses-permission android:name="android.permission.FOREGROUND_SERVICE"/>\n'
        '    <uses-permission android:name="android.permission.FOREGROUND_SERVICE_MEDIA_PLAYBACK"/>\n'
        '    <uses-permission android:name="android.permission.POST_NOTIFICATIONS"/>\n'
        '    <application'
    )
    if "FOREGROUND_SERVICE_MEDIA_PLAYBACK" not in xml:
        xml = xml.replace("<application", perms, 1)

    if 'android:name=".MainActivity"' in xml:
        xml = xml.replace(
            'android:name=".MainActivity"',
            'android:name="com.ryanheise.audioservice.AudioServiceActivity"',
        )
        print("Patched MainActivity -> AudioServiceActivity")
    else:
        print("Note: .MainActivity not found (may already be patched)")

    if 'android:name="com.ryanheise.audioservice.AudioService"' not in xml:
        service = (
            '        <service\n'
            '            android:name="com.ryanheise.audioservice.AudioService"\n'
            '            android:foregroundServiceType="mediaPlayback"\n'
            '            android:exported="true">\n'
            '            <intent-filter>\n'
            '                <action android:name="android.media.browse.MediaBrowserService" />\n'
            '            </intent-filter>\n'
            '        </service>\n'
        )
        xml = xml.replace("</application>", service + "    </application>", 1)
        print("Added AudioService")

    if 'android:name="com.ryanheise.audioservice.MediaButtonReceiver"' not in xml:
        receiver = (
            '        <receiver\n'
            '            android:name="com.ryanheise.audioservice.MediaButtonReceiver"\n'
            '            android:exported="true">\n'
            '            <intent-filter>\n'
            '                <action android:name="android.intent.action.MEDIA_BUTTON" />\n'
            '            </intent-filter>\n'
            '        </receiver>\n'
        )
        xml = xml.replace("</application>", receiver + "    </application>", 1)
        print("Added MediaButtonReceiver")

    manifest_path.write_text(xml, encoding="utf-8")


def patch_gradle() -> None:
    gradle_kts = Path("android/app/build.gradle.kts")
    gradle_gro = Path("android/app/build.gradle")

    if gradle_kts.exists():
        text = gradle_kts.read_text(encoding="utf-8")

        if "keystoreProperties" not in text:
            loader = (
                "import java.io.FileInputStream\n"
                "import java.util.Properties\n\n"
                'val keystorePropertiesFile = rootProject.file("key.properties")\n'
                "val keystoreProperties = Properties()\n"
                "if (keystorePropertiesFile.exists()) {\n"
                "    keystoreProperties.load(FileInputStream(keystorePropertiesFile))\n"
                "}\n\n"
            )
            text = loader + text

        release_config_kts = (
            'signingConfigs {\n'
            '        create("release") {\n'
            '            keyAlias = keystoreProperties.getProperty("keyAlias") ?: "muzix"\n'
            '            keyPassword = keystoreProperties.getProperty("keyPassword") ?: ""\n'
            '            val storeFilePath = keystoreProperties.getProperty("storeFile")\n'
            '            if (!storeFilePath.isNullOrBlank()) {\n'
            '                storeFile = file(storeFilePath)\n'
            '            }\n'
            '            storePassword = keystoreProperties.getProperty("storePassword") ?: ""\n'
            '        }'
        )

        if 'create("release")' not in text:
            if re.search(r"signingConfigs\s*\{", text):
                text = re.sub(r"signingConfigs\s*\{", release_config_kts, text, count=1)
            elif re.search(r"\nandroid\s*\{", text):
                text = re.sub(
                    r"\nandroid\s*\{",
                    "\nandroid {\n    " + release_config_kts.replace("\n", "\n    ") + "\n    }",
                    text,
                    count=1,
                )

        if "signingConfigs.getByName(\"release\")" not in text:
            text = re.sub(
                r'signingConfig\s*=\s*signingConfigs\.getByName\("debug"\)',
                'signingConfig = if (keystorePropertiesFile.exists()) signingConfigs.getByName("release") else signingConfigs.getByName("debug")',
                text,
            )

        gradle_kts.write_text(text, encoding="utf-8")

    elif gradle_gro.exists():
        text = gradle_gro.read_text(encoding="utf-8")
        if "key.properties" not in text:
            loader = (
                'def keystorePropertiesFile = rootProject.file("key.properties")\n'
                "def keystoreProperties = new Properties()\n"
                "if (keystorePropertiesFile.exists()) {\n"
                "    keystoreProperties.load(new FileInputStream(keystorePropertiesFile))\n"
                "}\n\n"
            )
            text = loader + text
            if re.search(r"signingConfigs\s*\{", text) and "release {" not in text:
                text = re.sub(
                    r"signingConfigs\s*\{",
                    "signingConfigs {\n"
                    "        release {\n"
                    "            keyAlias keystoreProperties.getProperty('keyAlias')\n"
                    "            keyPassword keystoreProperties.getProperty('keyPassword')\n"
                    "            if (keystorePropertiesFile.getProperty('storeFile') != null) {\n"
                    "                storeFile file(keystoreProperties.getProperty('storeFile'))\n"
                    "            }\n"
                    "            storePassword keystoreProperties.getProperty('storePassword')\n"
                    "        }",
                    text,
                    count=1,
                )
            text = text.replace(
                "buildTypes {\n        release {",
                "buildTypes {\n        release {\n            signingConfig signingConfigs.release",
                1,
            )
            gradle_gro.write_text(text, encoding="utf-8")


def patch_widget_test() -> None:
    """Replace Flutter's generated template test with one matching MuzixApp."""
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
    patch_gradle()
    patch_widget_test()
