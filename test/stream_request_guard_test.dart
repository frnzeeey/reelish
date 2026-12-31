// The proxy libmpv's stream requests go through: what it lets by, what it
// refuses, and that it passes content on unchanged.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:onfeed/src/services/network_target_policy.dart';
import 'package:onfeed/src/services/stream_request_guard.dart';

/// Lets `cdn.example` stand for a public host that is really the test's own
/// server; every other name and address meets the real policy.
class _Destinations extends NetworkDestinationValidator {
  _Destinations(this.names)
    : super(lookup: (host) async => names[host] ?? (throw const OSError()));

  final Map<String, List<InternetAddress>> names;

  @override
  Future<List<InternetAddress>> publicAddresses(String host) async =>
      host == 'cdn.example'
      ? [InternetAddress.loopbackIPv4]
      : super.publicAddresses(host);
}

void main() {
  late StreamRequestGuard guard;
  late HttpServer server;
  late List<HttpRequest> seen;

  setUp(() async {
    seen = [];
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      seen.add(request);
      request.response.write('body of ${request.uri}');
      await request.response.close();
    });
    guard = await StreamRequestGuard.bind(
      destinations: _Destinations({
        'router.example': [InternetAddress('192.168.1.1')],
        'mixed_name.example': [InternetAddress('10.0.0.1')],
      }),
    );
  });

  tearDown(() async {
    await guard.close();
    await server.close(force: true);
  });

  String authorization() =>
      'Proxy-Authorization: Basic '
      '${base64Encode(utf8.encode(Uri.parse(guard.proxyUrl).userInfo))}\r\n';

  /// Sends [request] as it is and reads until the guard closes.
  Future<String> send(String request) async {
    final socket = await Socket.connect(
      '127.0.0.1',
      Uri.parse(guard.proxyUrl).port,
    );
    addTearDown(socket.destroy);
    socket.write(request);
    return utf8.decodeStream(socket).timeout(const Duration(seconds: 20));
  }

  Future<String> connect(String target) =>
      send('CONNECT $target HTTP/1.1\r\n${authorization()}\r\n');

  test('passes a plain request on as its server expects it', () async {
    final answer = await send(
      'GET http://cdn.example:${server.port}/a%20b.ts?token=x|y HTTP/1.1\r\n'
      '${authorization()}'
      'Host: cdn.example:${server.port}\r\n'
      'Referer: https://provider.example/\r\n'
      'Proxy-Connection: keep-alive\r\n'
      'Connection: keep-alive\r\n\r\n',
    );
    expect(answer, startsWith('HTTP/1.1 200'));
    expect(answer, contains('body of /a%20b.ts?token='));
    final headers = seen.single.headers;
    expect(headers.value('referer'), 'https://provider.example/');
    expect(headers.value('host'), 'cdn.example:${server.port}');
    expect(headers.value('connection'), 'close');
    expect(headers.value('proxy-authorization'), isNull);
    expect(headers.value('proxy-connection'), isNull);
  });

  test('a second request on the same connection is not passed on', () async {
    final request =
        'GET http://cdn.example:${server.port}/one HTTP/1.1\r\n'
        '${authorization()}Host: cdn.example\r\n\r\n';
    final answer = await send('$request${request.replaceAll('one', 'two')}');
    expect(answer, isNot(contains('/two')));
    expect(seen.map((request) => request.uri.path), isNot(contains('/two')));
  });

  test('tunnels a CONNECT both ways, unchanged', () async {
    final echo = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(echo.close);
    echo.listen((socket) => socket.addStream(socket).ignore());
    final socket = await Socket.connect(
      '127.0.0.1',
      Uri.parse(guard.proxyUrl).port,
    );
    addTearDown(socket.destroy);
    final sent = List.generate(3 * 1024 * 1024, (i) => i * 31 % 256);
    final received = BytesBuilder();
    final whole = Completer<void>();
    const established = 'HTTP/1.1 200 Connection established\r\n\r\n';
    socket.listen((data) {
      received.add(data);
      if (received.length >= established.length + sent.length) {
        whole.complete();
      }
    });
    socket
      ..write('CONNECT cdn.example:${echo.port} HTTP/1.1\r\n')
      ..write('${authorization()}\r\n')
      ..add(sent);
    await whole.future.timeout(const Duration(seconds: 20));
    final bytes = received.takeBytes();
    expect(latin1.decode(bytes.sublist(0, established.length)), established);
    expect(bytes.sublist(established.length), sent);
  });

  test('refuses private destinations, however they are named', () async {
    for (final target in [
      '127.0.0.1:${server.port}',
      '[::1]:${server.port}',
      '[::ffff:127.0.0.1]:${server.port}',
      '169.254.169.254:80',
      'router.example:443',
      'mixed_name.example:443',
    ]) {
      expect(await connect(target), startsWith('HTTP/1.1 403'), reason: target);
    }
    expect(
      await send(
        'GET http://127.0.0.1:${server.port}/admin HTTP/1.1\r\n'
        '${authorization()}\r\n',
      ),
      startsWith('HTTP/1.1 403'),
    );
    expect(seen, isEmpty);
  });

  test('says so when a host does not resolve or answer', () async {
    final closed = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final port = closed.port;
    await closed.close();
    for (final target in ['gone.example:443', 'cdn.example:$port']) {
      expect(await connect(target), startsWith('HTTP/1.1 502'), reason: target);
    }
  });

  test('serves no one without the credentials', () async {
    for (final header in ['', 'Proxy-Authorization: Basic d3Jvbmc6b25l\r\n']) {
      final answer = await send(
        'GET http://cdn.example:${server.port}/ HTTP/1.1\r\n$header\r\n',
      );
      expect(answer, startsWith('HTTP/1.1 407'));
      expect(answer, contains('Proxy-Authenticate: Basic'));
    }
    expect(seen, isEmpty);
  });

  test('refuses what is not a proxy request', () async {
    for (final line in [
      'GET / HTTP/1.1',
      'CONNECT cdn.example HTTP/1.1',
      'CONNECT cdn.example:99999 HTTP/1.1',
      'GET file:///etc/hosts HTTP/1.1',
      'nonsense',
    ]) {
      expect(
        await send('$line\r\n${authorization()}\r\n'),
        startsWith('HTTP/1.1 400'),
        reason: line,
      );
    }
  });

  test('only http(s) streams of other hosts use it', () {
    expect(StreamRequestGuard.guards(Uri.parse('https://a.example/v')), isTrue);
    expect(StreamRequestGuard.guards(Uri.parse('http://a.example/v')), isTrue);
    // The torrent streamer's address, and protocols that have no proxy.
    expect(
      StreamRequestGuard.guards(Uri.parse('http://127.0.0.1:9000/stream')),
      isFalse,
    );
    expect(StreamRequestGuard.guards(Uri.parse('rtmp://a.example/v')), isFalse);
  });

  test('runs on its own isolate and is shared', () async {
    final first = await StreamRequestGuard.proxyFor(
      Uri.parse('https://a.example/v'),
    );
    expect(first, startsWith('http://reelish:'));
    expect(
      await StreamRequestGuard.proxyFor(Uri.parse('https://b.example/v')),
      first,
    );
  });

  test('one that stopped answering is replaced', () async {
    final closed = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final dead = 'http://reelish:x@127.0.0.1:${closed.port}';
    await closed.close();
    StreamRequestGuard.debugShared = Future.value(dead);
    final proxy = await StreamRequestGuard.proxyFor(
      Uri.parse('https://a.example/v'),
    );
    expect(proxy, isNotNull);
    expect(proxy, isNot(dead));
  });
}
