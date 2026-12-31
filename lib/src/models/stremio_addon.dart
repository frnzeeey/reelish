import 'dart:convert';

import 'subtitle_addon.dart';

/// Which titles one `stream` resource of a manifest answers for.
class StremioStreamRule {
  const StremioStreamRule({required this.types, this.idPrefixes = const []});

  /// Stremio content types, lower case. `tv` means live channels in Stremio,
  /// not series, so it is never treated as one.
  final List<String> types;

  /// Id prefixes it accepts; empty when it names none.
  final List<String> idPrefixes;

  Map<String, Object?> toJson() => {'types': types, 'idPrefixes': idPrefixes};
}

/// An installed Stremio add-on used for its `stream` resource: an HTTPS JSON
/// service, unlike a provider plugin, so none of its code runs here.
///
/// [manifestUrl] can hold the viewer's configuration, tokens included. Never
/// log it, show more than its [host], or use it as an identifier: [sourceId]
/// is the one for settings and sources.
class StremioAddon {
  const StremioAddon({
    required this.manifestUrl,
    required this.id,
    required this.name,
    required this.version,
    required this.streams,
    this.enabled = true,
    this.setup = 1,
    this.checkedAt,
  });

  final String manifestUrl;
  final String id;
  final String name;
  final String version;
  final List<StremioStreamRule> streams;
  final bool enabled;

  /// Which setup of the same add-on this is, from 1. A second link with the
  /// same manifest id is another setup, with its own source id.
  final int setup;

  /// When the manifest was last read; null when not known.
  final DateTime? checkedAt;

  /// [name], numbered for a second setup so its sources can be told apart.
  String get displayName => setup == 1 ? name : '$name ($setup)';

  /// The types Reelish can ask for.
  static const playableTypes = {'movie', 'series'};

  static const sourceIdPrefix = 'stremio:';

  /// The provider id of this add-on's sources, and its key in Playback
  /// settings. Provider plugins use `repositoryUrl|pluginId`, always HTTPS,
  /// so the two cannot collide.
  String get sourceId => '$sourceIdPrefix$id${setup == 1 ? '' : '#$setup'}';

  String get host => Uri.tryParse(manifestUrl)?.host ?? '';

  StremioAddon copyWith({bool? enabled, int? setup, DateTime? checkedAt}) =>
  StremioAddon(
    manifestUrl: manifestUrl,
    id: id,
    name: name,
    version: version,
    streams: streams,
    enabled: enabled ?? this.enabled,
    setup: setup ?? this.setup,
    checkedAt: checkedAt ?? this.checkedAt,
  );

  bool supportsType(String type) =>
      streams.any((rule) => rule.types.contains(type));

  /// The video id to ask this add-on for, or null when it serves neither.
  ///
  /// [imdb] (`tt0944947:2:3`) goes to add-ons that accept it or name no
  /// prefix. [tmdb] (`tmdb:1399:2:3`) goes only to add-ons that declare a
  /// `tmdb` prefix themselves.
  String? videoIdFor(String type, {String? imdb, String? tmdb}) {
    final rules = streams.where((rule) => rule.types.contains(type)).toList();
    if (imdb != null &&
        rules.any(
          (rule) =>
              rule.idPrefixes.isEmpty || rule.idPrefixes.any(imdb.startsWith),
        )) {
      return imdb;
    }
    if (tmdb != null &&
        rules.any(
          (rule) => rule.idPrefixes.any(
            (prefix) => prefix.startsWith('tmdb') && tmdb.startsWith(prefix),
          ),
        )) {
      return tmdb;
    }
    return null;
  }

  /// `{base}/stream/{type}/{id}.json`, keeping the base path and the query of
  /// a configured add-on.
  Uri streamUri(String type, String videoId) {
    final question = manifestUrl.indexOf('?');
    final path = question < 0
        ? manifestUrl
        : manifestUrl.substring(0, question);
    final query = question < 0 ? '' : manifestUrl.substring(question);
    final base = path.replaceFirst(RegExp(r'/manifest\.json$'), '');
    return Uri.parse(
      '$base/stream/${SubtitleAddon.encodeSegment(type)}/'
      '${SubtitleAddon.encodeSegment(videoId)}.json$query',
    );
  }

  /// The manifest address in a link the viewer pasted. Accepts
  /// `stremio://` install links and an add-on's base address. Throws
  /// [FormatException] with a user-facing message.
  static String manifestUrlOf(String raw) {
    final text = raw.trim();
    final link = Uri.tryParse(text);
    final scheme = link?.scheme.toLowerCase() ?? '';
    if (scheme == 'ipfs' || scheme == 'ipns') {
      throw const FormatException(
        'IPFS add-ons are not supported. Use an HTTPS manifest link.',
      );
    }
    if (scheme == 'http') {
      throw const FormatException(
        'This add-on uses an unencrypted HTTP address. Reelish only supports '
        'HTTPS add-ons.',
      );
    }
    final uri = scheme == 'stremio' ? link!.replace(scheme: 'https') : link;
    if (uri == null || uri.scheme != 'https' || uri.host.isEmpty) {
      throw const FormatException(
        'Enter the full add-on link, starting with https://',
      );
    }
    if (uri.userInfo.isNotEmpty) {
      throw const FormatException(
        'Links with a user name or password are not supported.',
      );
    }
    final segments = uri.pathSegments.where((part) => part.isNotEmpty).toList();
    if (segments.length >= 2 &&
        segments[segments.length - 2] == 'stremio' &&
        segments.last == 'v1') {
      throw const FormatException(
        'This add-on uses Stremio’s old protocol, which is not supported.',
      );
    }
    if (segments.isNotEmpty && segments.last == 'configure') {
      throw const FormatException(
        'That is the add-on’s setup page. Finish the setup there, then copy '
        'its install or manifest link.',
      );
    }
    final clean = uri.removeFragment();
    if (clean.path.endsWith('/manifest.json')) return clean.toString();
    return clean
        .replace(
          path: clean.path.endsWith('/')
              ? '${clean.path}manifest.json'
              : '${clean.path}/manifest.json',
        )
        .toString();
  }

  /// Reads an untrusted manifest. Throws [FormatException] with a
  /// user-facing message.
  static StremioAddon fromManifest(String manifestUrl, Object? json) {
    if (json is! Map) {
      throw const FormatException('That link is not a Stremio add-on.');
    }
    final resources = json['resources'];
    if (resources is! List) {
      throw const FormatException(
        'That link is not a Stremio add-on: its manifest lists no resources.',
      );
    }
    final id = _text(json['id'], 200);
    final name = _text(json['name'], 80);
    final version = _text(json['version'], 40);
    final missing = [
      if (id.isEmpty) 'id',
      if (name.isEmpty) 'name',
      if (version.isEmpty) 'version',
    ];
    if (missing.isNotEmpty) {
      throw FormatException(
        'This add-on’s manifest is not valid (missing ${missing.join(', ')}).',
      );
    }
    final types = _strings(json['types']);
    final idPrefixes = _strings(json['idPrefixes']);
    final rules = <StremioStreamRule>[];
    for (final resource in resources) {
      if (resource == 'stream') {
        rules.add(
          StremioStreamRule(
            types: _lower(types ?? const []),
            idPrefixes: idPrefixes ?? const [],
          ),
        );
      } else if (resource is Map && resource['name'] == 'stream') {
        // What the resource leaves out comes from the manifest.
        rules.add(
          StremioStreamRule(
            types: _lower(_strings(resource['types']) ?? types ?? const []),
            idPrefixes:
                _strings(resource['idPrefixes']) ?? idPrefixes ?? const [],
          ),
        );
      }
    }
    if (rules.isEmpty) {
      throw FormatException(
        '$name does not provide streams, so Reelish cannot use it here.',
      );
    }
    final hints = json['behaviorHints'];
    if (hints is Map && hints['configurationRequired'] == true) {
      throw FormatException(
        '$name must be set up first. Finish the setup on its website, then '
        'use the link it gives you.',
      );
    }
    if (!rules.any((rule) => rule.types.any(playableTypes.contains))) {
      throw FormatException(
        '$name has no movie or series streams, the only kinds Reelish plays.',
      );
    }
    return StremioAddon(
      manifestUrl: manifestUrl,
      id: id,
      name: name,
      version: version,
      streams: List.unmodifiable(rules),
    );
  }

  /// Whether [other] was read from a manifest saying the same.
  bool sameManifest(StremioAddon other) {
    String text(StremioAddon addon) => jsonEncode([
      addon.name,
      addon.version,
      for (final rule in addon.streams) rule.toJson(),
    ]);
    return text(this) == text(other);
  }

  Map<String, Object?> toJson() => {
    'manifestUrl': manifestUrl,
    'id': id,
    'name': name,
    'version': version,
    'streams': [for (final rule in streams) rule.toJson()],
    'enabled': enabled,
    if (setup != 1) 'setup': setup,
    'checkedAt': ?checkedAt?.toUtc().toIso8601String(),
  };

  /// A saved add-on, or null when the record is unusable.
  static StremioAddon? fromJson(Object? json) {
    if (json is! Map) return null;
    final url = json['manifestUrl'], id = json['id'], streams = json['streams'];
    if (url is! String || id is! String || streams is! List) return null;
    return StremioAddon(
      manifestUrl: url,
      id: id,
      name: '${json['name'] ?? id}',
      version: '${json['version'] ?? ''}',
      streams: [
        for (final rule in streams)
          if (rule is Map)
            StremioStreamRule(
              types: _strings(rule['types']) ?? const [],
              idPrefixes: _strings(rule['idPrefixes']) ?? const [],
            ),
      ],
      enabled: json['enabled'] != false,
      setup: switch (json['setup']) {
        final int setup when setup > 1 => setup,
        _ => 1,
      },
      checkedAt: DateTime.tryParse('${json['checkedAt'] ?? ''}'),
    );
  }

  /// One line of text without control characters, at most [limit] long;
  /// empty when [value] is not text.
  static String _text(Object? value, int limit) {
    if (value is! String) return '';
    final line = value
        .replaceAll(RegExp(r'[\x00-\x1f\x7f\s]+'), ' ')
        .trim()
        .characters(limit);
    return line.trim();
  }

  /// The strings in a list, or null when [value] is not a list.
  static List<String>? _strings(Object? value) => value is List
      ? [
          for (final item in value.take(100))
            if (item is String && item.trim().isNotEmpty) item.trim(),
        ]
      : null;

  static List<String> _lower(List<String> values) => [
    for (final value in values) value.toLowerCase(),
  ];
}

extension on String {
  /// The first [limit] characters, never splitting one in half.
  String characters(int limit) =>
      runes.length <= limit ? this : String.fromCharCodes(runes.take(limit));
}
