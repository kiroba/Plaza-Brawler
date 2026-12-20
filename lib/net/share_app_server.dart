// Share the app phone-to-phone (Plan A: QR code + local share, approved by
// Kiro Dec 19, 2026; B1 Quick Share lives in the share screen).
//
// Pure Dart on purpose (dart:io only, no Flutter imports) so the whole
// server/token/landing-page behaviour is unit-testable without a device:
// test/share_app_server_test.dart.
//
// The phone serves exactly two things, both behind a one-time token that
// only exists inside the QR code on the sender's screen:
//   GET /?t=<token>        the landing page (what the receiver's browser sees)
//   GET /app.apk?t=<token> this app's own installed APK
// Everything else is a 404. The server stops itself after one completed APK
// download, or when its TTL runs out, whichever comes first. Leaving the
// share screen stops it too (the screen owns the lifecycle).
//
// The landing page is HTML/CSS only — no JavaScript (house rule).
import 'dart:async';
import 'dart:io';
import 'dart:math';

/// Where a share session is in its life. The share screen renders these as
/// plain words for the sender.
enum ShareAppStatus {
  /// Server up, QR on screen, nobody has downloaded yet.
  waiting,

  /// The receiver tapped Download and the APK is moving.
  downloading,

  /// One full download finished; the server has shut itself off.
  done,

  /// The TTL ran out before a download completed; server is off.
  expired,

  /// Stopped early (Stop button, or the sender left the screen).
  stopped,
}

/// Serves this app's own APK to one nearby phone over the local network.
class ShareAppServer {
  ShareAppServer({
    required this.apkFile,
    required this.appName,
    required this.version,
    this.ttl = const Duration(minutes: 10),
    String? token,
  }) : token = token ?? newShareToken();

  /// This app's own installed APK (Android `applicationInfo.sourceDir`).
  final File apkFile;

  /// Display name shown on the landing page and used in the file name.
  final String appName;

  /// Version name shown big on the landing page, so the receiver knows
  /// exactly which build they are getting.
  final String version;

  /// How long the QR stays good before the server shuts itself off.
  final Duration ttl;

  /// One-time token. It only ever travels inside the QR code.
  final String token;

  HttpServer? _server;
  Timer? _ttlTimer;
  ShareAppStatus _status = ShareAppStatus.stopped;
  final StreamController<ShareAppStatus> _statuses =
      StreamController<ShareAppStatus>.broadcast();

  ShareAppStatus get status => _status;

  /// Status changes, for the share screen's live status line.
  Stream<ShareAppStatus> get statuses => _statuses.stream;

  bool get isRunning => _server != null;

  /// The bound port. Only meaningful after [start].
  int get port => _server?.port ?? 0;

  /// The URL the QR code encodes. [lanIp] comes from [findLanIp].
  String shareUrl(String lanIp) => 'http://$lanIp:$port/?t=$token';

  /// Binds a free port on all interfaces and starts serving.
  Future<void> start() async {
    if (_server != null) return;
    final server = await HttpServer.bind(InternetAddress.anyIPv4, 0);
    _server = server;
    _setStatus(ShareAppStatus.waiting);
    _ttlTimer = Timer(ttl, () {
      if (_status == ShareAppStatus.waiting ||
          _status == ShareAppStatus.downloading) {
        _shutdown(ShareAppStatus.expired);
      }
    });
    server.listen(_handle, onError: (_) {});
  }

  /// Stops serving now (Stop button / leaving the screen). A session that
  /// already finished or expired keeps its final status.
  Future<void> stop() async {
    if (_status == ShareAppStatus.waiting ||
        _status == ShareAppStatus.downloading) {
      await _shutdown(ShareAppStatus.stopped);
    } else {
      await _closeServer();
    }
  }

  Future<void> _shutdown(ShareAppStatus end) async {
    _setStatus(end);
    await _closeServer();
  }

  Future<void> _closeServer() async {
    _ttlTimer?.cancel();
    _ttlTimer = null;
    final server = _server;
    _server = null;
    await server?.close(force: true);
  }

  void _setStatus(ShareAppStatus s) {
    _status = s;
    if (!_statuses.isClosed) _statuses.add(s);
  }

  Future<void> _handle(HttpRequest request) async {
    final response = request.response;
    try {
      final uri = request.uri;
      final tokenOk = uri.queryParameters['t'] == token;
      if (!tokenOk) {
        await _notFound(response);
        return;
      }
      if (uri.path == '/') {
        final size = await apkFile.length();
        response.headers.contentType = ContentType.html;
        response.write(
          shareAppLandingHtml(
            appName: appName,
            version: version,
            sizeBytes: size,
            token: token,
          ),
        );
        await response.close();
        return;
      }
      if (uri.path == '/app.apk') {
        _setStatus(ShareAppStatus.downloading);
        final size = await apkFile.length();
        response.headers.contentType = ContentType(
          'application',
          'vnd.android.package-archive',
        );
        response.headers.set(
          'Content-Disposition',
          'attachment; filename="${apkDownloadName(appName, version)}"',
        );
        response.contentLength = size;
        await response.addStream(apkFile.openRead());
        await response.close();
        // One completed download is the whole job: shut the server off.
        await _shutdown(ShareAppStatus.done);
        return;
      }
      await _notFound(response);
    } catch (_) {
      // A receiver who cancels mid-download lands here; if we never
      // finished, go back to waiting so they can retry while the QR lives.
      try {
        await response.close();
      } catch (_) {}
      if (_status == ShareAppStatus.downloading && _server != null) {
        _setStatus(ShareAppStatus.waiting);
      }
    }
  }

  Future<void> _notFound(HttpResponse response) async {
    response.statusCode = HttpStatus.notFound;
    response.headers.contentType = ContentType.text;
    response.write('Not found.');
    await response.close();
  }

  /// Releases the status stream. Call when the owning screen is done.
  Future<void> dispose() async {
    await stop();
    await _statuses.close();
  }

  /// This phone's address on the local network, for the QR URL. Prefers a
  /// private IPv4 (home Wi-Fi or this phone's own hotspot). Null when the
  /// phone is on no network at all — the screen then tells the sender to
  /// join Wi-Fi or turn on their hotspot.
  static Future<String?> findLanIp() async {
    final interfaces = await NetworkInterface.list(
      type: InternetAddressType.IPv4,
      includeLoopback: false,
    );
    String? fallback;
    for (final iface in interfaces) {
      for (final addr in iface.addresses) {
        if (addr.isLoopback) continue;
        if (_isPrivateIpv4(addr.address)) return addr.address;
        fallback ??= addr.address;
      }
    }
    return fallback;
  }

  static bool _isPrivateIpv4(String ip) {
    final parts = ip.split('.').map(int.tryParse).toList();
    if (parts.length != 4 || parts.any((p) => p == null)) return false;
    final a = parts[0]!, b = parts[1]!;
    return a == 10 ||
        (a == 172 && b >= 16 && b <= 31) ||
        (a == 192 && b == 168);
  }
}

/// A fresh one-time token: 16 random bytes as hex.
String newShareToken([Random? random]) {
  final rng = random ?? Random.secure();
  return List.generate(
    16,
    (_) => rng.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join();
}

/// The file name the receiver's browser saves the APK as.
String apkDownloadName(String appName, String version) {
  final safe = appName.replaceAll(RegExp(r'[^A-Za-z0-9]+'), '-');
  return '$safe-$version.apk';
}

/// "23.3 MB" style size for the landing page.
String formatApkSize(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(0)} KB';
  return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
}

/// The landing page the receiver's browser opens after scanning the QR.
///
/// DRAFT COPY: Kiro approves the exact words before this ships anywhere,
/// same as anything public-facing. HTML/CSS only, no JavaScript.
String shareAppLandingHtml({
  required String appName,
  required String version,
  required int sizeBytes,
  required String token,
}) {
  final name = _escapeHtml(appName);
  final ver = _escapeHtml(version);
  final size = formatApkSize(sizeBytes);
  final href = '/app.apk?t=${Uri.encodeQueryComponent(token)}';
  return '''
<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>$name — get the app</title>
<style>
  body { margin: 0; font-family: sans-serif; background: #062a2e; color: #eafff8;
         display: flex; justify-content: center; }
  main { max-width: 26rem; padding: 2rem 1.25rem 3rem; text-align: center; }
  .ring { width: 4.5rem; height: 4.5rem; margin: 0 auto 1rem; border-radius: 50%;
          border: 0.45rem solid #2ee6a8; box-shadow: 0 0 1.4rem #2ee6a8aa; }
  h1 { margin: 0.2rem 0; font-size: 2rem; color: #a7f3d0; }
  .version { font-size: 1.15rem; color: #99f6e4; margin: 0.2rem 0 1.4rem; }
  a.download { display: block; background: #14b8a6; color: #04211d; font-weight: 800;
               font-size: 1.3rem; text-decoration: none; padding: 1rem;
               border-radius: 0.9rem; }
  .size { color: #99f6e4; margin-top: 0.6rem; }
  ol { text-align: left; line-height: 1.55; padding-left: 1.4rem; }
  .calm { background: #0b3b40; border-radius: 0.9rem; padding: 0.9rem 1rem;
          line-height: 1.5; }
  footer { color: #5eead4; font-size: 0.85rem; margin-top: 2rem; }
</style>
</head>
<body>
<main>
  <div class="ring"></div>
  <h1>$name</h1>
  <p class="version">Version $ver</p>
  <a class="download" href="$href">Download the app</a>
  <p class="size">$size &middot; straight from the phone next to you, no store, no account</p>
  <ol>
    <li>Tap <strong>Download the app</strong> above.</li>
    <li>When it finishes, tap the downloaded file to install it.</li>
    <li>Open $name and you're in. Welcome to the Omniverse.</li>
  </ol>
  <p class="calm">One heads-up: Android will ask if this browser may install
  apps. That's normal for an app handed phone-to-phone instead of coming from
  a store — allow it once, and the install goes ahead.</p>
  <footer>Hactik Games Studios &middot; The Omniverse</footer>
</main>
</body>
</html>
''';
}

String _escapeHtml(String s) => s
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;');
