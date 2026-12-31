// Checks where libmpv's own network requests go. libmpv follows redirects and
// playlist entries by itself, so it is given a proxy on this device that
// every http(s) connection must pass, and that connects only to public
// addresses. HTTPS stays encrypted end to end: the proxy sees host names,
// never content. docs/streaming_security.md (SEC-01).

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

import 'network_target_policy.dart';

/// The loopback HTTP proxy libmpv's stream requests go through.
///
/// It resolves each host once and connects to the addresses it checked, so a
/// name cannot pass the check and then resolve elsewhere. A request to a
/// private or local address is answered 403, which the player handles like
/// any stream its host refuses.
class StreamRequestGuard {
  StreamRequestGuard._(this._server, this._credentials, this._destinations) {
    _server.listen(_serve, onError: (Object _) {});
  }

  final ServerSocket _server;
  final String _credentials;
  final NetworkDestinationValidator _destinations;
  final Set<Socket> _open = {};

  /// Longest request head accepted: a stream's headers are capped at 32 KiB
  /// ([NetworkDestinationValidator.validateHeaders]) and its URL is extra.
  static const _maxHeadBytes = 128 * 1024;
  static const _headTimeout = Duration(seconds: 15);
  static const _connectTimeout = Duration(seconds: 15);

  /// How long one address may take before the next is tried beside it, so an
  /// unreachable IPv6 route does not hold up a stream.
  static const _nextAddressAfter = Duration(milliseconds: 250);

  static Future<StreamRequestGuard> bind({
    NetworkDestinationValidator? destinations,
  }) async {
    final random = Random.secure();
    final secret = [
      for (var i = 0; i < 16; i++)
        random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ].join();
    return StreamRequestGuard._(
      await ServerSocket.bind(InternetAddress.loopbackIPv4, 0),
      'reelish:$secret',
      destinations ?? NetworkDestinationValidator(),
    );
  }

  /// The proxy's address with its credentials: other apps on the device can
  /// reach a loopback port, and must not get a proxy out of it.
  String get proxyUrl => 'http://$_credentials@127.0.0.1:${_server.port}';

  Future<void> close() async {
    await _server.close();
    for (final socket in _open.toList()) {
      socket.destroy();
    }
  }

  // The app's guard ---------------------------------------------------------

  static Future<String>? _shared;

  @visibleForTesting
  static set debugShared(Future<String>? guard) => _shared = guard;

  /// The proxy for a stream at [uri], started on first use; null when the
  /// stream does not use one (other protocols, and the torrent streamer's own
  /// loopback address) or none could be started.
  ///
  /// Every stream depends on it, so one that no longer answers (its port can
  /// be lost while the computer sleeps) is replaced rather than handed out.
  static Future<String?> proxyFor(Uri uri) async {
    if (!guards(uri)) return null;
    for (var attempt = 0; attempt < 2; attempt++) {
      final guard = _shared ??= _spawn();
      try {
        final proxy = await guard;
        final probe = await Socket.connect(
          InternetAddress.loopbackIPv4,
          Uri.parse(proxy).port,
          timeout: const Duration(seconds: 1),
        );
        probe.destroy();
        return proxy;
      } catch (error) {
        if (identical(_shared, guard)) _shared = null;
        debugPrint('[Playback][Guard] not answering: ${error.runtimeType}');
      }
    }
    return null;
  }

  @visibleForTesting
  static bool guards(Uri uri) =>
      (uri.isScheme('http') || uri.isScheme('https')) &&
      uri.host != InternetAddress.loopbackIPv4.address;

  /// Runs the guard on its own isolate: calls into libmpv can block the main
  /// one while libmpv waits for the network, and video data would compete
  /// with the interface for it.
  static Future<String> _spawn() async {
    final messages = ReceivePort();
    final ready = Completer<String>();
    messages.listen((message) {
      if (message is String && !ready.isCompleted) {
        ready.complete(message);
      } else {
        // It could not start, or it ended: [proxyFor] finds out and starts a
        // new one.
        messages.close();
        if (!ready.isCompleted) ready.completeError(StateError('guard ended'));
      }
    });
    await Isolate.spawn(
      _run,
      messages.sendPort,
      onExit: messages.sendPort,
      errorsAreFatal: false,
      debugName: 'stream-request-guard',
    );
    return ready.future.timeout(const Duration(seconds: 5));
  }

  static Future<void> _run(SendPort ready) async {
    try {
      final guard = await bind();
      ready.send(guard.proxyUrl);
    } catch (_) {
      ready.send(null);
    }
  }

  // One connection from libmpv ----------------------------------------------

  Future<void> _serve(Socket client) async {
    _open.add(client);
    client.done.ignore();
    Socket? upstream;
    final input = StreamIterator<Uint8List>(client);
    try {
      final (:head, :rest) = await _readHead(input).timeout(_headTimeout);
      final lines = head.split('\r\n');
      final request = lines.first.split(' ');
      final headers = lines.skip(1).where((line) => line.isNotEmpty).toList();
      if (request.length != 3) return await _refuse(client, 400);
      final [method, target, version] = request;

      final expected = 'basic ${base64Encode(utf8.encode(_credentials))}';
      final authorized = headers.any((line) {
        final colon = line.indexOf(':');
        return colon > 0 &&
            line.substring(0, colon).toLowerCase() == 'proxy-authorization' &&
            _sameCredentials(line.substring(colon + 1).trim(), expected);
      });
      // FFmpeg offers its credentials only once asked for them.
      if (!authorized) return await _refuse(client, 407);

      final tunnel = method == 'CONNECT';
      if (!tunnel && method != 'GET' && method != 'HEAD') {
        return await _refuse(client, 405);
      }
      final plain = tunnel
          ? null
          : RegExp(
              r'^http://([^/?#]+)([^#]*)',
              caseSensitive: false,
            ).firstMatch(target);
      final destination = _hostAndPort(
        tunnel ? target : plain?.group(1) ?? '',
        defaultPort: tunnel ? null : 80,
      );
      if (destination == null) return await _refuse(client, 400);

      final List<InternetAddress> addresses;
      try {
        addresses = await _destinations.publicAddresses(destination.host);
      } on FormatException {
        return await _refuse(client, 403);
      } catch (_) {
        return await _refuse(client, 502); // The host did not resolve.
      }
      final connected = await _connect(addresses, destination.port);
      if (connected == null) return await _refuse(client, 502);
      upstream = connected;
      _open.add(connected);
      connected.done.ignore();

      if (tunnel) {
        client.write('HTTP/1.1 200 Connection established\r\n\r\n');
        if (rest.isNotEmpty) connected.add(rest);
      } else {
        // As a server expects it, one request per connection: the next one,
        // whatever its host, is then checked again.
        final path = plain!.group(2)!;
        connected.add(
          latin1.encode(
            [
              '$method ${path.startsWith('/') ? path : '/$path'} $version',
              for (final line in headers)
                if (!_ownHeader.hasMatch(line)) line,
              'Connection: close',
              '\r\n',
            ].join('\r\n'),
          ),
        );
      }
      // Either side ending ends both: a player that closes is done with the
      // stream, and a server's end is passed on once its last byte is.
      await Future.any([
        client.addStream(connected).then((_) => client.flush()),
        _forward(input, tunnel ? connected : null),
      ]);
    } catch (_) {
      // A connection that broke; closing it is how libmpv learns.
    } finally {
      _open
        ..remove(client)
        ..remove(upstream);
      upstream?.destroy();
      client.destroy();
    }
  }

  static final _ownHeader = RegExp(
    r'^(?:proxy-[a-z-]*|connection)\s*:',
    caseSensitive: false,
  );

  static bool _sameCredentials(String given, String expected) {
    // The scheme's name is case-insensitive; the encoded secret is not.
    final space = given.indexOf(' ');
    return space > 0 &&
        '${given.substring(0, space).toLowerCase()} '
                '${given.substring(space + 1).trim()}' ==
            expected;
  }

  /// Sends what the player sends on to [upstream]. A plain request has been
  /// sent whole already, so anything after it ends the connection.
  static Future<void> _forward(
    StreamIterator<Uint8List> input,
    Socket? upstream,
  ) async {
    while (await input.moveNext()) {
      if (upstream == null) return;
      upstream.add(input.current);
      await upstream.flush();
    }
  }

  static Future<({String head, Uint8List rest})> _readHead(
    StreamIterator<Uint8List> input,
  ) async {
    final bytes = BytesBuilder();
    while (await input.moveNext()) {
      bytes.add(input.current);
      final received = bytes.toBytes();
      for (var i = 0; i + 3 < received.length; i++) {
        if (received[i] == 13 &&
            received[i + 1] == 10 &&
            received[i + 2] == 13 &&
            received[i + 3] == 10) {
          return (
            head: latin1.decode(Uint8List.sublistView(received, 0, i)),
            rest: Uint8List.sublistView(received, i + 4),
          );
        }
      }
      if (received.length > _maxHeadBytes) break;
    }
    throw const FormatException('No complete request.');
  }

  static ({String host, int port})? _hostAndPort(
    String authority, {
    int? defaultPort,
  }) {
    final match = RegExp(
      r'^(?:[^@]*@)?(?:\[([^\]]+)\]|([^:\[\]]+))(?::(\d{1,5}))?$',
    ).firstMatch(authority);
    if (match == null) return null;
    final port = match.group(3) == null
        ? defaultPort
        : int.parse(match.group(3)!);
    if (port == null || port < 1 || port > 65535) return null;
    return (host: match.group(1) ?? match.group(2)!, port: port);
  }

  Future<void> _refuse(Socket client, int status) async {
    client.write(
      'HTTP/1.1 $status ${switch (status) {
        400 => 'Bad Request',
        403 => 'Forbidden',
        405 => 'Method Not Allowed',
        407 => 'Proxy Authentication Required',
        _ => 'Bad Gateway',
      }}\r\n'
      '${status == 407 ? 'Proxy-Authenticate: Basic realm="reelish"\r\n' : ''}'
      'Content-Length: 0\r\n'
      'Connection: close\r\n\r\n',
    );
    await client.flush();
    await client.close();
  }

  /// The first of [addresses] to accept a connection, or null.
  static Future<Socket?> _connect(
    List<InternetAddress> addresses,
    int port,
  ) async {
    final winner = Completer<Socket?>();
    var pending = 0;
    var allStarted = false;
    void finish() {
      if (allStarted && pending == 0 && !winner.isCompleted) {
        winner.complete(null);
      }
    }

    for (final address in addresses) {
      if (winner.isCompleted) break;
      pending++;
      final attempt = Socket.connect(address, port, timeout: _connectTimeout)
          .then<void>((socket) {
            if (winner.isCompleted) {
              socket.destroy();
            } else {
              socket.setOption(SocketOption.tcpNoDelay, true);
              winner.complete(socket);
            }
          })
          .catchError((Object _) {})
          .whenComplete(() {
            pending--;
            finish();
          });
      await Future.any([
        winner.future,
        attempt,
        Future<void>.delayed(_nextAddressAfter),
      ]);
    }
    allStarted = true;
    finish();
    return winner.future;
  }
}
