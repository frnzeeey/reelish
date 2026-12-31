import 'dart:async';
import 'dart:convert';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:flutter_js/flutter_js.dart';

import 'provider_fetch_bridge.dart';
import 'provider_node_compat.dart';

/// Everything one provider run needs. All fields can cross an isolate
/// boundary.
class ProviderRunRequest {
  const ProviderRunRequest({
    required this.pluginId,
    required this.code,
    required this.codeUrl,
    required this.tmdbId,
    required this.mediaType,
    this.season,
    this.episode,
    this.bundle,
    this.needsCheerio = false,
    this.needsCryptoJs = false,
    this.memoryLimit = 64 * 1024 * 1024,
    this.interruptAfter = const Duration(seconds: 40),
  });

  final String pluginId;
  final String code;
  final String codeUrl;
  final String tmdbId;
  final String mediaType;
  final int? season;
  final int? episode;

  /// The Cheerio/CryptoJS bundle, sent only when the script refers to it.
  final String? bundle;
  final bool needsCheerio;
  final bool needsCryptoJs;

  /// QuickJS heap limit in bytes. Null only where the native library lacks
  /// the memory-limit symbol (desktop test builds of flutter_js).
  final int? memoryLimit;

  /// Script code still running this long after the run starts is stopped,
  /// synchronous loops included, where the platform's QuickJS supports it.
  /// Null leaves only the engine's own timeout.
  final Duration? interruptAfter;
}

/// Thrown on the calling isolate when a provider run fails. Its text is the
/// provider's own error message.
class ProviderRunException implements Exception {
  const ProviderRunException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Thrown by [ProviderRunner.run] when its abort signal stopped the run.
class ProviderRunCancelled implements Exception {
  const ProviderRunCancelled();

  @override
  String toString() => "The provider lookup was cancelled.";
}

/// What one run produced; sent back from the isolate.
typedef _RunResult = ({
  List<Map<String, dynamic>> streams,
  String? error,
  bool timedOut,
  bool aborted,
});

const _RunResult _stopped = (
  streams: <Map<String, dynamic>>[],
  error: null,
  timedOut: false,
  aborted: true,
);

/// Runs provider scripts on a background isolate.
///
/// QuickJS evaluates synchronously through FFI on the calling isolate. On the
/// UI isolate, parsing the 700 KB Cheerio/CryptoJS bundle and running provider
/// code dropped frames during every stream search. Each run gets a fresh
/// isolate holding its own QuickJS runtime, fetch bridge and timers, so the
/// provider sandbox is unchanged; only the thread it runs on moved.
abstract final class ProviderRunner {
  /// Longest a whole provider run may take; a backstop behind
  /// [ProviderRunRequest.interruptAfter]. Synchronous script code (an
  /// endless loop, a runaway regular expression) runs inside native QuickJS
  /// and only stops when the engine interrupts it: the QuickJS builds in use
  /// ignore their own timeout for such code, so the run's interrupt
  /// deadline does it where the native library supports one (Android, and
  /// Windows with Reelish's bridge DLL; third_party/flutter_js/REELISH_PATCH.md).
  /// Where it does not, the caller still gets a timeout here and frees the
  /// provider's runtime slot, so one stuck provider cannot stall every later
  /// stream search, though the stuck isolate keeps running.
  static const hardTimeout = Duration(seconds: 45);

  /// How long a provider's `getStreams` may take. Scrapers that follow
  /// several hosting pages are slow but work: MoviesDrive needed 16-24 s
  /// for one title. Dead providers end at this limit, holding a runtime
  /// slot meanwhile; at 30 s that cost no other provider its turn in a
  /// replay of measured runs. It stays below [ProviderRunRequest
  /// .interruptAfter] and [hardTimeout].
  static const getStreamsTimeout = Duration(seconds: 30);

  /// Returns the raw stream objects from the provider's `getStreams`.
  /// Throws [TimeoutException] or [ProviderRunException] on failure.
  static Future<List<Map<String, dynamic>>> run(
    ProviderRunRequest request, {
    @visibleForTesting Duration timeout = hardTimeout,
    Future<void>? abort,
  }) async {
    final result = abort == null
        ? await Isolate.run(() => _run(request)).timeout(
            timeout,
            onTimeout: () => throw TimeoutException(
              'Provider ${request.pluginId} timed out.',
            ),
          )
        : await _runAbortable(request, abort, timeout);
    if (result.aborted) throw const ProviderRunCancelled();
    if (result.timedOut) {
      throw TimeoutException('Provider ${request.pluginId} timed out.');
    }
    final error = result.error;
    if (error != null) throw ProviderRunException(error);
    return result.streams;
  }

  /// [run] with a way to stop: when [abort] completes, the isolate stops
  /// waiting for getStreams (and its fetches) and disposes its runtime. The
  /// returned future still waits for that, so a caller that bounds live
  /// runtimes (the scheduler's slots) frees its slot only once the heap is
  /// gone. A script busy computing reads the message only when it yields;
  /// the interrupt deadline bounds that case as before.
  static Future<_RunResult> _runAbortable(
    ProviderRunRequest request,
    Future<void> abort,
    Duration timeout,
  ) async {
    final port = RawReceivePort();
    final done = Completer<_RunResult>();
    SendPort? control;
    var abortRequested = false;
    void requestAbort() {
      abortRequested = true;
      control?.send(null);
    }

    port.handler = (Object? message) {
      if (message is SendPort) {
        control = message;
        if (abortRequested) message.send(null);
      } else if (message is _RunResult) {
        if (!done.isCompleted) done.complete(message);
      } else if (!done.isCompleted) {
        // onError ([error, stack]) or onExit (null) before a result.
        done.completeError(
          message is List && message.isNotEmpty
              ? ProviderRunException('${message.first}')
              : const ProviderRunException('The provider runtime stopped.'),
        );
      }
    };
    unawaited(abort.then((_) => requestAbort()));
    try {
      await Isolate.spawn(
        _abortableEntry,
        (request, port.sendPort),
        onError: port.sendPort,
        onExit: port.sendPort,
        debugName: 'provider ${request.pluginId}',
      );
      return await done.future.timeout(
        timeout,
        onTimeout: () {
          // Ask a stuck run to stop; Isolate.run could not.
          requestAbort();
          throw TimeoutException('Provider ${request.pluginId} timed out.');
        },
      );
    } finally {
      port.close();
    }
  }

  static Future<void> _abortableEntry(
    (ProviderRunRequest, SendPort) message,
  ) async {
    final (request, reply) = message;
    final control = ReceivePort();
    final aborted = Completer<void>();
    control.listen((_) {
      if (!aborted.isCompleted) aborted.complete();
    });
    reply.send(control.sendPort);
    final result = await _run(request, aborted: aborted.future);
    control.close();
    // Exits like Isolate.run: a stopped run's promise poller keeps a timer
    // queued, which would otherwise keep this isolate alive.
    Isolate.exit(reply, result);
  }

  static Future<_RunResult> _run(
    ProviderRunRequest request, {
    Future<void>? aborted,
  }) async {
    final interruptAfter = request.interruptAfter;
    final deadline = interruptAfter == null
        ? null
        : DateTime.now().add(interruptAfter);
    QuickJsRuntime2? runtime;
    ProviderFetchBridge? fetchBridge;
    try {
      // The local flutter_js bridge resolves Android's exported QuickJS
      // memory-limit symbol so each provider keeps a bounded JS heap.
      final activeRuntime = QuickJsRuntime2(
        timeout: getStreamsTimeout.inMilliseconds,
        memoryLimit: request.memoryLimit,
        hostPromiseRejectionHandler: (reason) {
          if (!kDebugMode) return;
          // ignore: avoid_print
          print(
            '[Provider JS] ${request.pluginId} unhandled rejection: '
            '${safeProviderDiagnostic(reason)}',
          );
        },
      )..enableHandlePromises();
      runtime = activeRuntime;
      if (deadline != null) activeRuntime.setInterruptDeadline(deadline);
      fetchBridge = ProviderFetchBridge(activeRuntime);
      final bundle = request.bundle;
      if (bundle != null) {
        final loadedBundle = activeRuntime.evaluate(bundle);
        if (loadedBundle.isError) {
          throw ProviderRunException(loadedBundle.stringResult);
        }
        void expectModule(String global, String name) {
          final status = activeRuntime.evaluate(
            'typeof globalThis.$global + ":" + String(!!globalThis.$global)',
          );
          if (status.isError ||
              !const {
                'function:true',
                'object:true',
              }.contains(status.stringResult)) {
            throw ProviderRunException(
              'The bundled $name module did not initialize '
              '(${status.stringResult}).',
            );
          }
        }

        if (request.needsCheerio) expectModule('__onfeedCheerio', 'Cheerio');
        if (request.needsCryptoJs) {
          expectModule('__onfeedCryptoJs', 'CryptoJS');
        }
      }
      final setup = activeRuntime.evaluate('''
        globalThis.module = { exports: {} };
        globalThis.exports = globalThis.module.exports;
        globalThis.SCRAPER_ID = ${jsonEncode(request.pluginId)};
        globalThis.SCRAPER_SETTINGS = {};
        globalThis.require = function(name) {
          const requestedModule = String(name).replace(/^node:/, '').toLowerCase();
          if ((requestedModule === 'cheerio' || requestedModule === 'cheerio-without-node-native' || requestedModule === 'react-native-cheerio') && globalThis.__onfeedCheerio) {
            return globalThis.__onfeedCheerio;
          }
          if (requestedModule === 'crypto-js' && globalThis.__onfeedCryptoJs) {
            return globalThis.__onfeedCryptoJs;
          }
          if (requestedModule === 'axios' && globalThis.__onfeedAxios) {
            return globalThis.__onfeedAxios;
          }
          throw new Error('Unsupported provider module: ' + requestedModule);
        };
        globalThis.global = globalThis;
        globalThis.window = globalThis;
        globalThis.self = globalThis;
        globalThis.__providerLogs = [];
        const __captureProviderLog = (...args) => {
          if (globalThis.__providerLogs.length >= 20) globalThis.__providerLogs.shift();
          globalThis.__providerLogs.push(args.map(String).join(' ').slice(0, 400));
        };
        globalThis.console = {};
        for (const name of ['log', 'info', 'debug', 'warn', 'error', 'trace', 'dir', 'table', 'group', 'groupCollapsed']) {
          globalThis.console[name] = __captureProviderLog;
        }
        for (const name of ['assert', 'count', 'groupEnd', 'time', 'timeEnd', 'timeLog']) {
          globalThis.console[name] = () => {};
        }
        // Scripts written for Nuvio use these without requiring them.
        if (globalThis.__onfeedCheerio) globalThis.cheerio = globalThis.__onfeedCheerio;
        if (globalThis.__onfeedCryptoJs) globalThis.CryptoJS = globalThis.__onfeedCryptoJs;
      ''');
      if (setup.isError) throw ProviderRunException(setup.stringResult);
      // axios, process and crypto.getRandomValues, built on the fetch
      // bridge above (see provider_node_compat.dart).
      final compat = activeRuntime.evaluate(providerNodeCompatScript);
      if (compat.isError) throw ProviderRunException(compat.stringResult);
      final loaded = activeRuntime.evaluate(
        '(function() {\n${request.code}\n})();',
        sourceUrl: request.codeUrl,
      );
      if (loaded.isError) throw ProviderRunException(loaded.stringResult);
      final call = await activeRuntime.evaluateAsync('''
        (async function() {
          const provider = globalThis.module.exports || globalThis.exports || {};
          const getStreams = provider.getStreams || globalThis.getStreams;
          if (typeof getStreams !== 'function') {
            throw new Error('Provider must export getStreams(tmdbId, mediaType, season, episode).');
          }
          const streams = await getStreams(
            ${jsonEncode(request.tmdbId)}, ${jsonEncode(request.mediaType)},
            ${request.season?.toString() ?? 'undefined'}, ${request.episode?.toString() ?? 'undefined'}
          );
          return JSON.stringify({
            streams: Array.isArray(streams) ? streams : [],
            logs: globalThis.__providerLogs
          });
        })()
      ''');
      final pending = activeRuntime
          .handlePromise(call)
          .timeout(getStreamsTimeout);
      final JsEvalResult value;
      if (aborted == null) {
        value = await pending;
      } else {
        // Stopped: the runtime is disposed below, and getStreams' promise
        // (with its fetches) is dropped with it.
        pending.ignore();
        final first = await Future.any<JsEvalResult?>([
          pending,
          aborted.then((_) => null),
        ]);
        if (first == null) return _stopped;
        value = first;
      }
      final decoded = jsonDecode(value.stringResult);
      // An empty result is normal for a title a provider does not index.
      final List<dynamic> entries = decoded is List
          ? decoded
          : (decoded is Map && decoded['streams'] is List
                ? decoded['streams'] as List
                : const []);
      return (
        streams: [
          for (final entry in entries.whereType<Map>())
            Map<String, dynamic>.from(entry),
        ],
        error: null,
        timedOut: false,
        aborted: false,
      );
    } on TimeoutException {
      return (
        streams: <Map<String, dynamic>>[],
        error: null,
        timedOut: true,
        aborted: false,
      );
    } catch (error) {
      // An interrupted script fails with QuickJS's "interrupted" error.
      if (deadline != null && !DateTime.now().isBefore(deadline)) {
        return (
          streams: <Map<String, dynamic>>[],
          error: null,
          timedOut: true,
          aborted: false,
        );
      }
      return (
        streams: <Map<String, dynamic>>[],
        error: error.toString(),
        timedOut: false,
        aborted: false,
      );
    } finally {
      try {
        fetchBridge?.dispose();
      } finally {
        final activeRuntime = runtime;
        if (activeRuntime != null) {
          final runtimeId = activeRuntime.getEngineInstanceId();
          try {
            activeRuntime.dispose();
          } finally {
            JavascriptRuntime.channelFunctionsRegistered.remove(runtimeId);
          }
        }
      }
    }
  }

  /// Provider text with URLs reduced to their host, for development logs.
  static String safeProviderDiagnostic(Object? error) {
    final message = '$error'.replaceAllMapped(
      RegExp(r"""https?://[^\s"'<>]+""", caseSensitive: false),
      (match) {
        final host = Uri.tryParse(match.group(0)!)?.host;
        return host == null || host.isEmpty ? '[URL]' : host;
      },
    );
    return message.length > 400 ? '${message.substring(0, 397)}...' : message;
  }
}
