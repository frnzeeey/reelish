import 'dart:convert';
import 'dart:io';

import 'package:flutter_js/flutter_js.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:onfeed/src/services/provider_fetch_bridge.dart';
import 'package:onfeed/src/services/provider_node_compat.dart';
import 'package:onfeed/src/services/network_target_policy.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('plugin runtime exposes no native or secret-bearing APIs', () async {
    final runtime = QuickJsRuntime2()..enableHandlePromises();
    final mock = MockClient((request) async {
      fail('private network request reached the HTTP client: ${request.url}');
    });
    final validator = NetworkDestinationValidator(
      lookup: (_) async => [InternetAddress('93.184.216.34')],
    );
    final bridge = ProviderFetchBridge(runtime, mock, validator);

    try {
      final globals = runtime.evaluate('''
        JSON.stringify({
          process: typeof process,
          require: typeof require,
          localStorage: typeof localStorage,
          document: typeof document,
          dart: typeof Dart,
          fetch: typeof fetch,
          cookies: typeof document === 'undefined'
        })
      ''');
      expect(globals.isError, isFalse);
      expect(globals.stringResult, contains('"process":"undefined"'));
      expect(globals.stringResult, contains('"require":"undefined"'));
      expect(globals.stringResult, contains('"localStorage":"undefined"'));
      expect(globals.stringResult, contains('"dart":"undefined"'));
      expect(globals.stringResult, contains('"fetch":"function"'));

      final privateFetch = await runtime.evaluateAsync('''
        fetch('http://127.0.0.1/private')
          .then(() => 'unexpected success')
          .catch(error => 'blocked')
      ''');
      final result = await runtime
          .handlePromise(privateFetch)
          .timeout(const Duration(seconds: 5));
      expect(result.stringResult, 'blocked');
    } finally {
      bridge.dispose();
      mock.close();
      final runtimeId = runtime.getEngineInstanceId();
      runtime.dispose();
      JavascriptRuntime.channelFunctionsRegistered.remove(runtimeId);
    }
  });

  group('provider requests as browser fetch makes them', () {
    Future<({String result, http.Request? sent})> run(
      String script,
      http.Response Function(http.Request request) respond,
    ) async {
      http.Request? sent;
      final runtime = QuickJsRuntime2()..enableHandlePromises();
      final client = MockClient((request) async {
        sent = request;
        return respond(request);
      });
      final validator = NetworkDestinationValidator(
        lookup: (_) async => [InternetAddress('93.184.216.34')],
      );
      final bridge = ProviderFetchBridge(runtime, client, validator);
      try {
        final call = await runtime.evaluateAsync(script);
        final result = await runtime
            .handlePromise(call)
            .timeout(const Duration(seconds: 5));
        return (result: result.stringResult, sent: sent);
      } finally {
        bridge.dispose();
        client.close();
        final runtimeId = runtime.getEngineInstanceId();
        runtime.dispose();
        JavascriptRuntime.channelFunctionsRegistered.remove(runtimeId);
      }
    }

    test('connection headers a script sets are left out', () async {
      // 39 of 125 providers in three common repositories send
      // `Connection: keep-alive` (three also `TE`); every such request used
      // to fail before reaching the network.
      final (:result, :sent) = await run('''
        fetch('https://provider.example.org/data', {
          headers: {
            'User-Agent': 'Provider/1.0',
            'Accept': 'application/json',
            'Connection': 'keep-alive',
            'TE': 'trailers',
          }
        }).then(r => r.text()).catch(e => 'failed: ' + e.message)
      ''', (_) => http.Response('ok', 200));
      expect(result, 'ok');
      final names = sent!.headers.keys.map((h) => h.toLowerCase()).toSet();
      expect(names, containsAll(['user-agent', 'accept']));
      expect(names, isNot(contains('connection')));
      expect(names, isNot(contains('te')));
    });

    test('a Host header still fails the request', () async {
      final (:result, :sent) = await run('''
        fetch('https://provider.example.org/data', {
          headers: { 'Host': 'internal.example' }
        }).then(r => 'sent').catch(e => 'failed')
      ''', (_) => http.Response('ok', 200));
      expect(result, 'failed');
      expect(sent, isNull);
    });

    test(
      'a cookie dated as browsers accept it does not fail the request',
      () async {
        // `19-Oct-2026` with dashes: Dart's HttpDate rejects it with an
        // HttpException, which failed the whole provider request.
        final (:result, sent: _) = await run(
          '''
        fetch('https://provider.example.org/login')
          .then(r => r.text()).catch(e => 'failed: ' + e.message)
      ''',
          (_) => http.Response(
            'signed in',
            200,
            headers: {
              'set-cookie':
                  'session=abc; Expires=Mon, 19-Oct-2099 10:00:00 GMT; Path=/',
            },
          ),
        );
        expect(result, 'signed in');
      },
    );

    test('cookie expiry dates are read as browsers read them', () {
      expect(
        ProviderFetchBridge.cookieExpiry('Mon, 19-Oct-2026 10:00:00 GMT'),
        DateTime.utc(2026, 10, 19, 10),
      );
      expect(
        ProviderFetchBridge.cookieExpiry('Mon, 19 Oct 2026 10:00:00 GMT'),
        DateTime.utc(2026, 10, 19, 10),
      );
      // Two-digit years: 70-99 are 19xx, 00-69 are 20xx (RFC 6265).
      expect(
        ProviderFetchBridge.cookieExpiry(
          'Monday, 19-Oct-26 10:00:00 GMT',
        )!.year,
        2026,
      );
      expect(
        ProviderFetchBridge.cookieExpiry(
          'Sunday, 06-Nov-94 08:49:37 GMT',
        )!.year,
        1994,
      );
      expect(ProviderFetchBridge.cookieExpiry('not a date'), isNull);
    });
  });

  group('gaps real provider scripts ran into', () {
    late QuickJsRuntime2 runtime;
    late ProviderFetchBridge bridge;
    final sent = <Uri>[];

    void start(http.Response Function(http.Request request) respond) {
      sent.clear();
      runtime = QuickJsRuntime2()..enableHandlePromises();
      bridge = ProviderFetchBridge(
        runtime,
        MockClient((request) async {
          sent.add(request.url);
          // Slow enough for a short timeout signal to end first.
          if (request.url.path == '/slow') {
            await Future<void>.delayed(const Duration(milliseconds: 400));
          }
          return respond(request);
        }),
        NetworkDestinationValidator(
          lookup: (_) async => [InternetAddress('93.184.216.34')],
        ),
      );
    }

    tearDown(() {
      bridge.dispose();
      final runtimeId = runtime.getEngineInstanceId();
      runtime.dispose();
      JavascriptRuntime.channelFunctionsRegistered.remove(runtimeId);
    });

    Future<String> run(String script) async {
      final call = await runtime.evaluateAsync(script);
      final result = await runtime
          .handlePromise(call)
          .timeout(const Duration(seconds: 5));
      return result.stringResult;
    }

    http.Response moved(String location) =>
        http.Response('', 301, headers: {'location': location});

    test('follows a chain of moved domains, up to ten', () async {
      start((request) {
        final hop = int.parse(request.url.host.split('.').first.substring(1));
        return hop == 6
            ? http.Response('found', 200)
            : moved('https://s${hop + 1}.example.org/');
      });
      expect(
        await run('fetch("https://s0.example.org/").then(r => r.text())'),
        'found',
      );
      sent.clear();
      expect(
        await run('''
          fetch("https://s7.example.org/").then(() => 'endless')
            .catch(e => String(e.message))
        '''),
        contains('Too many provider redirects'),
      );
      expect(sent, hasLength(11));
    });

    test('asks for a plain HTTP redirect over HTTPS', () async {
      start(
        (request) => request.url.host == 'old.example.org'
            ? moved('http://new.example.org/?s=a')
            : http.Response('found', 200),
      );
      expect(
        await run('fetch("https://old.example.org/").then(r => r.text())'),
        'found',
      );
      expect('${sent.last}', 'https://new.example.org/?s=a');
    });

    test('a redirect to an address or odd port stays refused', () async {
      for (final location in [
        'http://93.184.216.34/',
        'http://new.example.org:8080/',
        'http://127.0.0.1/',
      ]) {
        expect(
          ProviderFetchBridge.httpsRedirect(
            Uri.parse('https://old.example.org/'),
            location,
          ),
          location,
        );
      }
      start((_) => moved('http://new.example.org:8080/'));
      expect(
        await run('''
          fetch("https://old.example.org/").then(() => 'sent')
            .catch(() => 'refused')
        '''),
        'refused',
      );
      expect(sent, hasLength(1));
    });

    test('URLSearchParams has keys, values, sort and size', () async {
      start((_) => http.Response('', 200));
      expect(
        await run('''
          (async () => {
            const url = new URL('https://a.example.org/?b=2&a=1&b=3');
            const keys = Array.from(url.searchParams.keys()).join();
            const values = [...url.searchParams.values()].join();
            url.searchParams.sort();
            return [keys, values, url.searchParams.size, url.search].join('|');
          })()
        '''),
        'b,a,b|2,1,3|3|?a=1&b=2&b=3',
      );
    });

    test('AbortSignal.timeout ends a slow request and no other', () async {
      start((_) => http.Response('ok', 200));
      expect(
        await run('''
          (async () => {
            const slow = await fetch('https://a.example.org/slow', {
              signal: AbortSignal.timeout(50)
            }).then(() => 'late', e => e.name);
            const quick = await fetch('https://a.example.org/quick', {
              signal: AbortSignal.timeout(4000)
            }).then(r => r.text());
            const any = await fetch('https://a.example.org/slow', {
              signal: AbortSignal.any([
                new AbortController().signal, AbortSignal.timeout(50)
              ])
            }).then(() => 'late', e => e.name);
            const controller = new AbortController();
            const stopped = fetch('https://a.example.org/slow', {
              signal: controller.signal
            }).then(() => 'late', e => e.name + ':' + e.message);
            controller.abort();
            return [slow, quick, any, await stopped,
              controller.signal.aborted].join('|');
          })()
        '''),
        'TimeoutError|ok|TimeoutError|'
        'AbortError:The operation was aborted.|true',
      );
    });

    test('answered requests leave no timeout timers behind', () async {
      // A run may hold 64 timers; one kept per request would use them up,
      // and every later setTimeout would never fire.
      start((_) => http.Response('ok', 200));
      expect(
        await run('''
          (async () => {
            for (let i = 0; i < 70; i++) {
              await fetch('https://a.example.org/' + i, {
                signal: AbortSignal.timeout(20000)
              });
            }
            await new Promise(resolve => setTimeout(resolve, 5));
            return 'done';
          })()
        '''),
        'done',
      );
    });

    test('getSetCookie lists every cookie', () async {
      start(
        (_) => http.Response(
          '',
          200,
          headers: {
            'set-cookie':
                'a=1; Expires=Mon, 19 Oct 2099 10:00:00 GMT; Path=/, b=2',
          },
        ),
      );
      expect(
        await run('''
          fetch('https://a.example.org/').then(r =>
            r.headers.getSetCookie().map(c => c.split(';')[0]).join('|'))
        '''),
        'a=1|b=2',
      );
    });
  });

  test('fetch bridge rejects a public-to-private redirect', () async {
    var requestCount = 0;
    final runtime = QuickJsRuntime2()..enableHandlePromises();
    final client = MockClient((request) async {
      requestCount++;
      return http.Response(
        '',
        302,
        headers: {'location': 'http://127.0.0.1/private'},
      );
    });
    final validator = NetworkDestinationValidator(
      lookup: (_) async => [InternetAddress('93.184.216.34')],
    );
    final bridge = ProviderFetchBridge(runtime, client, validator);

    try {
      final call = await runtime.evaluateAsync('''
        fetch('https://provider.example.org/start')
          .then(() => 'unexpected success')
          .catch(() => 'blocked')
      ''');
      final result = await runtime
          .handlePromise(call)
          .timeout(const Duration(seconds: 5));
      expect(result.stringResult, 'blocked');
      expect(requestCount, 1);
    } finally {
      bridge.dispose();
      client.close();
      final runtimeId = runtime.getEngineInstanceId();
      runtime.dispose();
      JavascriptRuntime.channelFunctionsRegistered.remove(runtimeId);
    }
  });

  test('fetch returns actual status, response body, and headers', () async {
    final runtime = QuickJsRuntime2()..enableHandlePromises();
    final client = MockClient((request) async {
      expect(request.url.path, '/test');
      if (request.url.queryParameters.containsKey('q')) {
        expect(request.url.queryParameters['q'], 'hello world');
        expect(request.headers['x-test'], 'sent');
      }
      if (request.method == 'POST') {
        expect(request.body, 'token=abc123&name=Reelish+App');
      }
      return http.Response(
        'sample provider response',
        418,
        headers: {'x-provider-check': 'present'},
        request: request,
      );
    });
    final validator = NetworkDestinationValidator(
      lookup: (_) async => [InternetAddress('93.184.216.34')],
    );
    final bridge = ProviderFetchBridge(runtime, client, validator);

    try {
      final result = runtime.evaluateAsync('''
        (async function() {
          const url = new URL('/test?old=1', 'https://provider.example.org/base');
          url.searchParams.set('q', 'hello world');
          const response = await fetch(url, {
            headers: new Headers({ 'X-Test': 'sent' })
          });
          return JSON.stringify({
            status: response.status,
            ok: response.ok,
            header: response.headers.get('x-provider-check'),
            body: await response.text()
          });
        })()
      ''');
      final value = await runtime
          .handlePromise(await result)
          .timeout(const Duration(seconds: 5));
      final decoded = jsonDecode(value.stringResult) as Map<String, dynamic>;

      expect(decoded['status'], 418);
      expect(decoded['ok'], isFalse);
      expect(decoded['header'], 'present');
      expect(decoded['body'], 'sample provider response');

      final formCall = await runtime.evaluateAsync('''
        (async function() {
          const body = new URLSearchParams({
            token: 'abc123',
            name: 'Reelish App'
          }).toString();
          const response = await fetch('https://provider.example.org/test', {
            method: 'POST', body
          });
          return response.status;
        })()
      ''');
      final formValue = await runtime
          .handlePromise(formCall)
          .timeout(const Duration(seconds: 5));
      expect(formValue.stringResult, '418');

      final xhrCall = await runtime.evaluateAsync('''
        new Promise(resolve => {
          const xhr = new XMLHttpRequest();
          xhr.open('GET', 'https://provider.example.org/test');
          xhr.onload = () => resolve(JSON.stringify({
            status: xhr.status,
            header: xhr.getResponseHeader('x-provider-check'),
            body: xhr.responseText
          }));
          xhr.onerror = () => resolve('xhr failed');
          xhr.send();
        })
      ''');
      final xhrValue = await runtime
          .handlePromise(xhrCall)
          .timeout(const Duration(seconds: 5));
      final xhrDecoded =
          jsonDecode(xhrValue.stringResult) as Map<String, dynamic>;
      expect(xhrDecoded['status'], 418);
      expect(xhrDecoded['header'], 'present');
      expect(xhrDecoded['body'], 'sample provider response');
    } finally {
      bridge.dispose();
      client.close();
      final runtimeId = runtime.getEngineInstanceId();
      runtime.dispose();
      JavascriptRuntime.channelFunctionsRegistered.remove(runtimeId);
    }
  });

  test('fetch preserves binary bodies and replays provider cookies', () async {
    var count = 0;
    final runtime = QuickJsRuntime2()..enableHandlePromises();
    final client = MockClient((request) async {
      if (request.url.path == '/compressed') {
        return http.Response.bytes(
          gzip.encode(utf8.encode('compressed text')),
          200,
          headers: {
            'content-encoding': 'gzip',
            'content-type': 'text/plain; charset=utf-8',
          },
          request: request,
        );
      }
      count++;
      if (count == 1) {
        return http.Response(
          '',
          307,
          headers: {
            'location': '/continue',
            'set-cookie': 'session=xyz; Path=/; Secure; HttpOnly',
          },
          request: request,
        );
      }
      expect(request.url.path, '/continue');
      expect(request.headers['cookie'], 'session=xyz');
      expect(request.bodyBytes, [0, 255, 17, 128]);
      return http.Response.bytes([0, 255, 17, 128], 200, request: request);
    });
    final validator = NetworkDestinationValidator(
      lookup: (_) async => [InternetAddress('93.184.216.34')],
    );
    final bridge = ProviderFetchBridge(runtime, client, validator);

    try {
      final call = await runtime.evaluateAsync('''
        (async function() {
          const body = new Uint8Array([0, 255, 17, 128]);
          const response = await fetch('https://provider.example.org/start', {
            method: 'POST', body
          });
          const buffer = await response.arrayBuffer();
          const result = new Uint8Array(buffer);
          let values = '';
          for (let index = 0; index < result.length; index++) {
            values += (index ? ',' : '') + String(result[index]);
          }
          return JSON.stringify({length: buffer.byteLength, values});
        })()
      ''');
      final value = await runtime
          .handlePromise(call)
          .timeout(const Duration(seconds: 5));
      expect(value.stringResult, '{"length":4,"values":"0,255,17,128"}');
      expect(count, 2);

      final compressedCall = await runtime.evaluateAsync('''
        fetch('https://provider.example.org/compressed')
          .then(response => response.text())
      ''');
      final compressedValue = await runtime
          .handlePromise(compressedCall)
          .timeout(const Duration(seconds: 5));
      expect(compressedValue.stringResult, 'compressed text');
    } finally {
      bridge.dispose();
      client.close();
      final runtimeId = runtime.getEngineInstanceId();
      runtime.dispose();
      JavascriptRuntime.channelFunctionsRegistered.remove(runtimeId);
    }
  });

  test(
    'fetch retries malformed compressed GET responses with identity',
    () async {
      var requestCount = 0;
      final runtime = QuickJsRuntime2()..enableHandlePromises();
      final client = MockClient((request) async {
        requestCount++;
        if (requestCount == 1) {
          return http.Response.bytes(
            [1, 2, 3, 4],
            200,
            headers: {
              'content-encoding': 'gzip',
              'content-type': 'application/json',
            },
            request: request,
          );
        }
        expect(request.headers['accept-encoding'], 'identity');
        return http.Response(
          '{"ok":true}',
          200,
          headers: {'content-type': 'application/json'},
          request: request,
        );
      });
      final validator = NetworkDestinationValidator(
        lookup: (_) async => [InternetAddress('93.184.216.34')],
      );
      final bridge = ProviderFetchBridge(runtime, client, validator);

      try {
        final call = await runtime.evaluateAsync('''
        fetch('https://provider.example.org/data').then(response => response.json())
          .then(value => JSON.stringify(value))
      ''');
        final value = await runtime
            .handlePromise(call)
            .timeout(const Duration(seconds: 5));
        expect(value.stringResult, '{"ok":true}');
        expect(requestCount, 2);
      } finally {
        bridge.dispose();
        client.close();
        final runtimeId = runtime.getEngineInstanceId();
        runtime.dispose();
        JavascriptRuntime.channelFunctionsRegistered.remove(runtimeId);
      }
    },
  );
  group('Node compatibility (axios, process, crypto)', () {
    Future<Map<String, dynamic>> runScript(
      String body,
      Future<http.Response> Function(http.Request request) handler, {
      String address = '93.184.216.34',
    }) async {
      final runtime = QuickJsRuntime2()..enableHandlePromises();
      final client = MockClient(handler);
      final validator = NetworkDestinationValidator(
        lookup: (_) async => [InternetAddress(address)],
      );
      final bridge = ProviderFetchBridge(runtime, client, validator);
      try {
        final compat = runtime.evaluate(providerNodeCompatScript);
        expect(compat.isError, isFalse, reason: compat.stringResult);
        final pending = runtime.evaluateAsync(
          '(async function() { const axios = globalThis.__onfeedAxios; '
          '$body })().then(JSON.stringify)',
        );
        final value = await runtime
            .handlePromise(await pending)
            .timeout(const Duration(seconds: 5));
        return jsonDecode(value.stringResult) as Map<String, dynamic>;
      } finally {
        bridge.dispose();
        client.close();
        final runtimeId = runtime.getEngineInstanceId();
        runtime.dispose();
        JavascriptRuntime.channelFunctionsRegistered.remove(runtimeId);
      }
    }

    test('axios.get parses JSON, sends params and headers, and lists '
        'cookies as axios does', () async {
      final result = await runScript(
        '''
        const response = await axios.get('https://provider.example.org/api', {
          params: { q: 'fight club', page: 2 },
          headers: { Referer: 'https://provider.example.org/' },
          timeout: 4000,
        });
        return {
          status: response.status,
          title: response.data.title,
          cookies: response.headers['set-cookie'],
          type: response.headers['content-type'],
        };
      ''',
        (request) async {
          expect(request.url.queryParameters, {'q': 'fight club', 'page': '2'});
          expect(request.headers['Referer'], 'https://provider.example.org/');
          return http.Response(
            '{"title":"Fight Club"}',
            200,
            headers: {
              'content-type': 'text/plain',
              'set-cookie':
                  'a=1; Path=/, b=2; Expires=Wed, 21 Oct 2026 07:28:00 GMT',
            },
            request: request,
          );
        },
      );
      expect(result['status'], 200);
      // Parsed although the server called it text, as axios does.
      expect(result['title'], 'Fight Club');
      expect(result['type'], 'text/plain');
      expect(result['cookies'], [
        'a=1; Path=/',
        'b=2; Expires=Wed, 21 Oct 2026 07:28:00 GMT',
      ]);
    });

    test(
      'axios.post sends objects as JSON, and errors carry the response',
      () async {
        final result = await runScript(
          '''
        const ok = await axios.post('https://provider.example.org/api', { id: 550 });
        let failure;
        try {
          await axios.get('https://provider.example.org/missing');
        } catch (error) {
          failure = { status: error.response.status, code: error.code, axios: axios.isAxiosError(error) };
        }
        const allowed = await axios.get('https://provider.example.org/missing', {
          validateStatus: () => true,
        });
        return { echoed: ok.data, failure, allowed: allowed.status };
      ''',
          (request) async {
            if (request.url.path == '/missing') {
              return http.Response('nope', 404, request: request);
            }
            expect(
              request.headers['Content-Type'],
              startsWith('application/json'),
            );
            return http.Response(request.body, 200, request: request);
          },
        );
        expect(result['echoed'], {'id': 550});
        expect(result['failure'], {
          'status': 404,
          'code': 'ERR_BAD_REQUEST',
          'axios': true,
        });
        expect(result['allowed'], 404);
      },
    );

    test('axios goes through the destination policy like fetch', () async {
      final result = await runScript(
        '''
        try {
          await axios.get('https://provider.example.org/');
          return { reached: true };
        } catch (error) {
          return { reached: false, code: error.code };
        }
      ''',
        (request) async =>
            fail('a private destination reached the HTTP client'),
        address: '192.168.1.10',
      );
      expect(result, {'reached': false, 'code': 'ERR_NETWORK'});
    });

    test(
      'process has an empty environment and crypto fills random bytes',
      () async {
        final result = await runScript('''
        const bytes = crypto.getRandomValues(new Uint8Array(32));
        return {
          env: Object.keys(process.env).length,
          filled: bytes.some(byte => byte !== 0),
          uuid: /^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}\$/.test(crypto.randomUUID()),
          subtle: typeof crypto.subtle,
        };
      ''', (request) async => fail('no request expected'));
        expect(result, {
          'env': 0,
          'filled': true,
          'uuid': true,
          // No pretend Web Crypto beyond random values.
          'subtle': 'undefined',
        });
      },
    );
  });
}
