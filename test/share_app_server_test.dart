// Share-app server (Plan A): token gate, landing page, APK download, and
// the auto-stop after one completed download. Runs against a real loopback
// HttpServer with a stand-in APK file — no device needed.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:plaza_brawler/net/share_app_server.dart';

void main() {
  late Directory tmp;
  late File apk;
  late ShareAppServer server;
  late HttpClient client;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('share_app_test');
    apk = File('${tmp.path}/base.apk');
    await apk.writeAsBytes(List.generate(4096, (i) => i % 251));
    server = ShareAppServer(
      apkFile: apk,
      appName: 'OmniBrawler',
      version: '5.5.1',
      token: 'test-token-123',
    );
    await server.start();
    client = HttpClient();
  });

  tearDown(() async {
    client.close(force: true);
    await server.dispose();
    await tmp.delete(recursive: true);
  });

  Future<HttpClientResponse> get(String path) async {
    final req = await client.get('127.0.0.1', server.port, path);
    return req.close();
  }

  test('no token and wrong token are both 404', () async {
    expect((await get('/')).statusCode, HttpStatus.notFound);
    expect((await get('/?t=nope')).statusCode, HttpStatus.notFound);
    expect((await get('/app.apk')).statusCode, HttpStatus.notFound);
    expect((await get('/app.apk?t=nope')).statusCode, HttpStatus.notFound);
    expect((await get('/anything?t=test-token-123')).statusCode,
        HttpStatus.notFound);
    expect(server.status, ShareAppStatus.waiting);
    expect(server.isRunning, isTrue);
  });

  test('landing page serves with name, version, size and download link',
      () async {
    final res = await get('/?t=test-token-123');
    expect(res.statusCode, HttpStatus.ok);
    expect(res.headers.contentType?.mimeType, 'text/html');
    final body = await res.transform(utf8.decoder).join();
    expect(body, contains('OmniBrawler'));
    expect(body, contains('Version 5.5.1'));
    expect(body, contains('4 KB'));
    expect(body, contains('/app.apk?t=test-token-123'));
    expect(body, contains('install'));
    // House rule: no JavaScript anywhere in this project.
    expect(body.toLowerCase(), isNot(contains('<script')));
    // Looking at the page does not end the session.
    expect(server.status, ShareAppStatus.waiting);
    expect(server.isRunning, isTrue);
  });

  test('APK serves with the package-archive content type, then auto-stops',
      () async {
    final res = await get('/app.apk?t=test-token-123');
    expect(res.statusCode, HttpStatus.ok);
    expect(res.headers.contentType?.mimeType,
        'application/vnd.android.package-archive');
    expect(res.headers.value('content-disposition'),
        contains('OmniBrawler-5.5.1.apk'));
    final bytes = await res.fold<List<int>>([], (a, b) => a..addAll(b));
    expect(bytes, await apk.readAsBytes());

    // One completed download shuts the server off by itself.
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(server.status, ShareAppStatus.done);
    expect(server.isRunning, isFalse);
  });

  test('TTL expiry stops the server', () async {
    final short = ShareAppServer(
      apkFile: apk,
      appName: 'OmniBrawler',
      version: '5.5.1',
      ttl: const Duration(milliseconds: 120),
      token: 'ttl-token',
    );
    await short.start();
    expect(short.status, ShareAppStatus.waiting);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(short.status, ShareAppStatus.expired);
    expect(short.isRunning, isFalse);
    await short.dispose();
  });

  test('stop() ends a waiting session as stopped', () async {
    await server.stop();
    expect(server.status, ShareAppStatus.stopped);
    expect(server.isRunning, isFalse);
  });

  test('shareUrl carries host, port and token', () {
    expect(server.shareUrl('192.168.1.5'),
        'http://192.168.1.5:${server.port}/?t=test-token-123');
  });

  test('tokens are 32 hex chars and differ between calls', () {
    final a = newShareToken();
    final b = newShareToken();
    expect(a, matches(RegExp(r'^[0-9a-f]{32}$')));
    expect(a, isNot(b));
  });
}
