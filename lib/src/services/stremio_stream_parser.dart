// Turns the `streams` of a Stremio add-on's response into Reelish sources.
// Responses are untrusted: only known fields of the right type are read, and
// entries Reelish cannot play safely are left out.

import '../models/stream_source.dart';
import '../models/subtitle_language.dart';
import 'network_target_policy.dart';
import 'stream_normalizer.dart';
import 'stream_validator.dart';
import 'torrent_source_preparer.dart';

abstract final class StremioStreamParser {
  /// Entries read from one response at most.
  static const maxStreams = 200;
  static const _maxSubtitles = 100;
  static const _maxUrlLength = 8192;

  /// The playable sources in [body], and how many entries were left out.
  /// Throws [FormatException] when [body] is not a stream response.
  static ({List<StreamSource> sources, int unusable}) parse(
    Object? body, {
    required String providerId,
    required String providerName,
  }) {
    if (body is! Map) {
      throw const FormatException('Not a Stremio stream response.');
    }
    final entries = body['streams'];
    // Some add-ons leave the list out when they have nothing.
    if (entries == null) return (sources: const [], unusable: 0);
    if (entries is! List) {
      throw const FormatException('Not a Stremio stream response.');
    }
    final sources = <StreamSource>[];
    var unusable = 0;
    for (final entry in entries.take(maxStreams)) {
      final source = entry is Map
          ? _source(entry, providerId: providerId, providerName: providerName)
          : null;
      if (source == null) {
        unusable++;
      } else {
        sources.add(source);
      }
    }
    return (sources: sources, unusable: unusable);
  }

  /// Null for what Reelish does not play (`ytId`, `externalUrl` and other
  /// non-stream entries) and for unsafe or malformed ones.
  static StreamSource? _source(
    Map<Object?, Object?> entry, {
    required String providerId,
    required String providerName,
  }) {
    final url = _string(entry['url']);
    final infoHash = _string(entry['infoHash']).toLowerCase();
    if (url.isEmpty && infoHash.isEmpty || url.length > _maxUrlLength) {
      return null;
    }
    final hints = entry['behaviorHints'];
    final title = _line(entry['title']);
    final description = _line(entry['description']);
    final fileName = _line(hints is Map ? hints['filename'] : null);
    final name = _line(entry['name']);
    final fileIdx = entry['fileIdx'];
    final trackers = entry['sources'];
    try {
      final source = const StreamNormalizer()
          .normalize(
            {
              'name': [
                name,
                title,
                providerName,
              ].firstWhere((text) => text.isNotEmpty),
              // `title` is the older name of `description`.
              'description': [
                description,
                title,
                fileName,
              ].firstWhere((text) => text.isNotEmpty, orElse: () => ''),
              'url': url,
              'headers': _headers(hints),
              // A link plays as a link, whatever hash comes with it.
              if (url.isEmpty) 'infoHash': infoHash,
              if (fileIdx is int && fileIdx >= 0) 'fileIdx': fileIdx,
              if (trackers is List)
                'sources': trackers.whereType<String>().take(50).toList(),
              'subtitles': _subtitles(entry['subtitles']),
            },
            providerId: providerId,
            providerName: providerName,
          )
          .source;
      const StreamValidator().validate(source);
      NetworkDestinationValidator.validateHeaders(source.headers);
      if (source.isTorrent && TorrentSourcePreparer.topicOf(source) == null) {
        return null;
      }
      return source;
    } on FormatException {
      return null;
    }
  }

  /// `behaviorHints.proxyHeaders.request`, without connection headers.
  static Map<String, String> _headers(Object? hints) {
    final proxy = hints is Map ? hints['proxyHeaders'] : null;
    final request = proxy is Map ? proxy['request'] : null;
    if (request is! Map) return const {};
    return NetworkDestinationValidator.withoutHopByHopHeaders({
      for (final header in request.entries)
        if (header.key is String && header.value is String)
          (header.key as String).trim(): header.value as String,
    });
  }

  /// HTTPS subtitles only, as Reelish downloads no others.
  static List<Map<String, dynamic>> _subtitles(Object? value) {
    if (value is! List) return const [];
    final result = <Map<String, dynamic>>[];
    for (final entry in value.take(_maxSubtitles)) {
      if (entry is! Map) continue;
      final url = _string(entry['url']);
      final uri = Uri.tryParse(url);
      if (uri == null ||
          uri.scheme != 'https' ||
          uri.host.isEmpty ||
          uri.userInfo.isNotEmpty ||
          url.length > _maxUrlLength) {
        continue;
      }
      result.add({
        'url': url,
        'id': _line(entry['id']),
        'lang': SubtitleLanguage.normalize(_line(entry['lang'])),
      });
    }
    return result;
  }

  static String _string(Object? value) => value is String ? value.trim() : '';

  /// Text on one line (add-ons lay names out over several), kept short.
  static String _line(Object? value) {
    final line = _string(value).replaceAll(RegExp(r'[\x00-\x1f\x7f\s]+'), ' ');
    return line.length <= 500
        ? line
        : String.fromCharCodes(line.runes.take(500));
  }
}
