// Where installed Stremio add-ons are saved: the platform's secure storage
// (Android Keystore, Windows DPAPI), because a configured add-on's manifest
// URL can hold an account token. SharedPreferences would put it in Android
// backups in plain text.

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Reads and writes the saved add-on list as text. Tests use
/// [MemoryStremioAddonStore].
abstract class StremioAddonStore {
  /// The saved text, or null when nothing was saved. Throws when storage
  /// cannot be read, so callers never save over a list they did not see.
  Future<String?> read();
  Future<void> write(String value);
}

class SecureStremioAddonStore implements StremioAddonStore {
  const SecureStremioAddonStore([this._storage = const FlutterSecureStorage()]);

  static const _key = 'reelish.stremioAddons.v1';
  final FlutterSecureStorage _storage;

  @override
  Future<String?> read() => _storage.read(key: _key);

  @override
  Future<void> write(String value) => _storage.write(key: _key, value: value);
}

class MemoryStremioAddonStore implements StremioAddonStore {
  MemoryStremioAddonStore([this.value]);

  String? value;

  @override
  Future<String?> read() async => value;

  @override
  Future<void> write(String value) async => this.value = value;
}
