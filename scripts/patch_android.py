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
    manifest_path = Path("android/app/src/main/AndroidManifest.xml")
    if not manifest_path.exists():
        raise FileNotFoundError("AndroidManifest.xml was not generated.")

    xml = manifest_path.read_text(encoding="utf-8")
    permissions = [
        "android.permission.INTERNET",
        "android.permission.WAKE_LOCK",
        "android.permission.FOREGROUND_SERVICE",
        "android.permission.FOREGROUND_SERVICE_MEDIA_PLAYBACK",
        "android.permission.POST_NOTIFICATIONS",
    ]

    # Add each permission independently, including when an older manifest is partial.
    for permission in permissions:
        marker = f'android:name="{permission}"'
        if marker not in xml:
            declaration = f'    <uses-permission {marker} />\n'
            if "<application" not in xml:
                raise ValueError("AndroidManifest.xml has no application element.")
            xml = xml.replace("<application", declaration + "    <application", 1)

    if 'android:name=".MainActivity"' in xml:
        xml = xml.replace(
            'android:name=".MainActivity"',
            'android:name="com.ryanheise.audioservice.AudioServiceActivity"',
            1,
        )

    if 'android:name="com.ryanheise.audioservice.AudioService"' not in xml:
        service = (
            '        <service\n'
            '            android:name="com.ryanheise.audioservice.AudioService"\n'
            '            android:foregroundServiceType="mediaPlayback"\n'
            '            android:stopWithTask="false"\n'
            '            android:exported="true">\n'
            '            <intent-filter>\n'
            '                <action android:name="android.media.browse.MediaBrowserService" />\n'
            '            </intent-filter>\n'
            '        </service>\n'
        )
        xml = xml.replace("</application>", service + "    </application>", 1)
    else:
        # Patch the existing service opening tag in one pass. Recomputing the
        # tag avoids stale string offsets when multiple attributes are missing.
        service_pattern = re.compile(
            r'(<service\b(?=[^>]*android:name="com\.ryanheise\.audioservice\.AudioService")[^>]*>)(.*?)(</service>)',
            re.DOTALL,
        )

        def patch_service(match):
            opening = match.group(1)
            body = match.group(2)
            if 'android:foregroundServiceType=' not in opening:
                opening = opening[:-1] + ' android:foregroundServiceType="mediaPlayback">'
            if 'android:exported=' not in opening:
                opening = opening[:-1] + ' android:exported="true">'
            if 'android:stopWithTask=' not in opening:
                opening = opening[:-1] + ' android:stopWithTask="false">'
            if 'android.media.browse.MediaBrowserService' not in body:
                body += (
                    '\n            <intent-filter>\n'
                    '                <action android:name="android.media.browse.MediaBrowserService" />\n'
                    '            </intent-filter>\n'
                )
            return opening + body + match.group(3)

        xml, patched_count = service_pattern.subn(patch_service, xml, count=1)
        if patched_count == 0:
            raise ValueError("Could not patch the existing AudioService manifest entry.")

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

    manifest_path.write_text(xml, encoding="utf-8")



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
    patch_notification_icon()
    patch_gradle()
    patch_widget_test()
