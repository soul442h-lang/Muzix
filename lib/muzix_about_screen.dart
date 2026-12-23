import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';

class MuzixAboutScreen extends StatefulWidget {
  const MuzixAboutScreen({super.key});

  @override
  State<MuzixAboutScreen> createState() => _MuzixAboutScreenState();
}

class _MuzixAboutScreenState extends State<MuzixAboutScreen> {
  late final Future<PackageInfo> _packageInfo = PackageInfo.fromPlatform();
  static const String _iconSource = 'https://share.google/RWPtUsmLSAwNExN2J';

  Widget _creditLogo(String url, IconData fallback) => SizedBox(
        width: 34,
        height: 34,
        child: SvgPicture.network(
          url,
          fit: BoxFit.contain,
          placeholderBuilder: (_) =>
              Icon(fallback, color: Colors.white70, size: 28),
        ),
      );

  Widget _creditRow({
    required Widget logo,
    required String name,
    String? sourceUrl,
  }) =>
      ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
        leading: logo,
        title: Text(name, style: const TextStyle(fontWeight: FontWeight.w600)),
        trailing: sourceUrl == null
            ? null
            : TextButton(
                onPressed: () async {
                  final uri = Uri.tryParse(sourceUrl);
                  if (uri != null) {
                    await launchUrl(uri, mode: LaunchMode.externalApplication);
                  }
                },
                child: const Text('Source'),
              ),
      );

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF121212),
      appBar: AppBar(
        backgroundColor: const Color(0xFF121212),
        title: const Text('About Muzix'),
      ),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          Center(
            child: Column(
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(22),
                  child: Image.asset('assets/icon.png', width: 88, height: 88),
                ),
                const SizedBox(height: 12),
                const Text('M U Z I X',
                    style: TextStyle(
                        fontSize: 22,
                        fontWeight: FontWeight.w900,
                        letterSpacing: 4)),
                const SizedBox(height: 6),
                FutureBuilder<PackageInfo>(
                  future: _packageInfo,
                  builder: (context, snapshot) {
                    final version = snapshot.hasData
                        ? 'Version ${snapshot.data!.version} (${snapshot.data!.buildNumber})'
                        : 'Loading version…';
                    return Text(version,
                        style: const TextStyle(color: Colors.white60));
                  },
                ),
              ],
            ),
          ),
          const SizedBox(height: 28),
          const Text('AI CREDITS',
              style: TextStyle(
                  color: Color(0xFF2979FF),
                  fontWeight: FontWeight.bold,
                  letterSpacing: 1.3)),
          const SizedBox(height: 8),
          _creditRow(
            logo: _creditLogo(
                'https://cdn.simpleicons.org/googlegemini/8E75B2',
                Icons.auto_awesome),
            name: 'Gemini',
          ),
          _creditRow(
            logo: _creditLogo('https://cdn.simpleicons.org/openai/FFFFFF',
                Icons.smart_toy_outlined),
            name: 'ChatGPT',
          ),
          _creditRow(
            logo: _creditLogo('https://cdn.simpleicons.org/claude/CC785C',
                Icons.lightbulb_outline),
            name: 'Claude',
          ),
          const Divider(color: Colors.white12, height: 28),
          const Text('APP ICON',
              style: TextStyle(
                  color: Color(0xFF2979FF),
                  fontWeight: FontWeight.bold,
                  letterSpacing: 1.3)),
          _creditRow(
            logo: ClipRRect(
              borderRadius: BorderRadius.circular(7),
              child: Image.asset('assets/icon.png', width: 34, height: 34),
            ),
            name: 'App Icon',
            sourceUrl: _iconSource,
          ),
        ],
      ),
    );
  }
}
