// Share the app phone-to-phone (Kiro approved Dec 19, 2026: Plan A first,
// B1 as second button).
//
// Primary: "Share app (QR code)" — this phone serves its own installed APK
// over the local network behind a one-time token; the other phone scans the
// QR with its camera, downloads from the landing page, installs. Server and
// landing page live in lib/net/share_app_server.dart (pure Dart, tested).
//
// Secondary: "Share via Quick Share" — the APK file through Android's share
// sheet, where Quick Share does the phone-to-phone transfer. No shared
// Wi-Fi needed, but the sheet and its wording are Android's, not ours.
//
// Android only for now: iOS cannot sideload an app this way.
import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:share_plus/share_plus.dart';

import '../app_state.dart';
import '../net/share_app_server.dart';
import 'brawler_ui.dart';

class ShareAppScreen extends StatefulWidget {
  const ShareAppScreen({super.key});

  @override
  State<ShareAppScreen> createState() => _ShareAppScreenState();
}

class _ShareAppScreenState extends State<ShareAppScreen> {
  static const _channel = MethodChannel(
    'com.omniverse.plazabrawler/share_app',
  );
  static const _appName = 'OmniBrawler';

  ShareAppServer? _server;
  StreamSubscription<ShareAppStatus>? _statusSub;
  String? _shareUrl;
  String? _version;
  String? _error;
  bool _busy = false;

  @override
  void dispose() {
    // Leaving the screen stops the server — the QR dies with the screen.
    _statusSub?.cancel();
    _server?.dispose();
    super.dispose();
  }

  /// This app's own APK path + version from Android, or null off-Android.
  Future<({String apkPath, String version})?> _ownApk() async {
    if (!Platform.isAndroid) return null;
    try {
      final apkPath = await _channel.invokeMethod<String>('getApkPath');
      final version = await _channel.invokeMethod<String>('getVersionName');
      if (apkPath == null || apkPath.isEmpty) return null;
      return (apkPath: apkPath, version: version ?? AppState.appVersion);
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  Future<void> _startQrShare() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    final own = await _ownApk();
    if (!mounted) return;
    if (own == null) {
      setState(() {
        _busy = false;
        _error = 'App sharing works on Android phones.';
      });
      return;
    }
    final lanIp = await ShareAppServer.findLanIp();
    if (!mounted) return;
    if (lanIp == null) {
      setState(() {
        _busy = false;
        _error =
            'No local network found. Join the same Wi-Fi as the other '
            'phone, or turn on this phone\'s hotspot and have them join it, '
            'then try again.';
      });
      return;
    }
    await _statusSub?.cancel();
    await _server?.dispose();
    final server = ShareAppServer(
      apkFile: File(own.apkPath),
      appName: _appName,
      version: own.version,
    );
    try {
      await server.start();
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = 'Could not start sharing on this phone. Try again.';
      });
      return;
    }
    _statusSub = server.statuses.listen((_) {
      if (mounted) setState(() {});
    });
    if (!mounted) {
      await server.dispose();
      return;
    }
    setState(() {
      _busy = false;
      _server = server;
      _version = own.version;
      _shareUrl = server.shareUrl(lanIp);
    });
  }

  Future<void> _stopQrShare() async {
    await _server?.stop();
    if (mounted) setState(() {});
  }

  Future<void> _shareViaQuickShare() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    final own = await _ownApk();
    if (!mounted) return;
    if (own == null) {
      setState(() {
        _busy = false;
        _error = 'App sharing works on Android phones.';
      });
      return;
    }
    try {
      // The installed APK lives under /data/app, which share_plus's file
      // provider cannot hand out — share a copy from the cache dir instead.
      final copy = await File(
        own.apkPath,
      ).copy('${Directory.systemTemp.path}/${apkDownloadName(_appName, own.version)}');
      await SharePlus.instance.share(
        ShareParams(
          title: '$_appName ${own.version}',
          files: [
            XFile(
              copy.path,
              mimeType: 'application/vnd.android.package-archive',
            ),
          ],
        ),
      );
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _error = 'Sharing did not open. Try the QR code instead.';
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String get _statusWords {
    switch (_server?.status) {
      case ShareAppStatus.waiting:
        return 'Waiting — point their camera at the code.';
      case ShareAppStatus.downloading:
        return 'Downloading to their phone...';
      case ShareAppStatus.done:
        return 'Got it — they\'re installing. Sharing is off.';
      case ShareAppStatus.expired:
        return 'This code expired. Show a fresh one to share again.';
      case ShareAppStatus.stopped:
      case null:
        return 'Sharing is off.';
    }
  }

  @override
  Widget build(BuildContext context) {
    final server = _server;
    final sharing =
        server != null &&
        (server.status == ShareAppStatus.waiting ||
            server.status == ShareAppStatus.downloading);
    return BrawlerPage(
      title: 'SHARE APP',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Hand OmniBrawler straight to the phone next to you — no store, '
            'no download link, no account. They scan, download from this '
            'phone, and install.',
            style: TextStyle(color: Colors.white70),
          ),
          const SizedBox(height: 16),
          if (sharing && _shareUrl != null) ...[
            Center(
              child: Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: QrImageView(
                  data: _shareUrl!,
                  version: QrVersions.auto,
                  size: 220,
                  backgroundColor: Colors.white,
                ),
              ),
            ),
            const SizedBox(height: 12),
            Center(
              child: Text(
                '$_appName $_version',
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            const SizedBox(height: 4),
            Center(
              child: Text(
                _statusWords,
                textAlign: TextAlign.center,
                style: const TextStyle(color: BrawlerColors.cyan),
              ),
            ),
            const SizedBox(height: 8),
            const Text(
              'Both phones need the same Wi-Fi — or turn on this phone\'s '
              'hotspot and have them join it. The code works once and '
              'expires in 10 minutes.',
              textAlign: TextAlign.center,
              style: TextStyle(color: Colors.white54, fontSize: 12),
            ),
            const SizedBox(height: 12),
            BigButton(
              'STOP SHARING',
              icon: Icons.stop_circle_outlined,
              color: BrawlerColors.panel,
              textColor: Colors.white,
              onPressed: _stopQrShare,
            ),
          ] else ...[
            if (server != null) ...[
              Text(
                _statusWords,
                style: const TextStyle(color: BrawlerColors.cyan),
              ),
              const SizedBox(height: 12),
            ],
            BigButton(
              server == null ? 'SHARE APP (QR CODE)' : 'SHOW A FRESH CODE',
              icon: Icons.qr_code_2,
              onPressed: _busy ? null : _startQrShare,
            ),
            BigButton(
              'SHARE VIA QUICK SHARE',
              icon: Icons.ios_share,
              color: BrawlerColors.panel,
              textColor: Colors.white,
              onPressed: _busy ? null : _shareViaQuickShare,
            ),
            const SizedBox(height: 4),
            const Text(
              'Quick Share needs no shared Wi-Fi — Android\'s share sheet '
              'finds the other phone. Pick their phone under Quick Share; '
              'they accept, then tap the file to install.',
              style: TextStyle(color: Colors.white54, fontSize: 12),
            ),
          ],
          if (_error != null) ...[
            const SizedBox(height: 12),
            Text(
              _error!,
              style: const TextStyle(color: BrawlerColors.red),
            ),
          ],
        ],
      ),
    );
  }
}
