import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Injectable secret storage boundary used by connection credentials and
/// embedded-tailnet settings. Tests use deterministic in-memory fakes.
abstract interface class CredentialStore {
  /// Last read-back only; callers needing authority must await [read].
  String? readCached(String key);

  /// Read physical storage and refresh the cache, including removal on null.
  Future<String?> read(String key);

  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

class CredentialStorageException implements Exception {
  final String message;

  const CredentialStorageException(this.message);

  @override
  String toString() => message;
}

/// Production credential storage backed by the platform secure store.
class FlutterSecureCredentialStore implements CredentialStore {
  static const AndroidOptions _androidOptions = AndroidOptions(
    resetOnError: false,
    migrateWithBackup: true,
    storageNamespace: 'hermes_android_connections',
  );

  static const MacOsOptions _macOsOptions = MacOsOptions(
    usesDataProtectionKeychain: false,
  );

  final FlutterSecureStorage _storage;
  final Map<String, String> _cache = <String, String>{};

  FlutterSecureCredentialStore({FlutterSecureStorage? storage})
    : _storage = storage ??
          FlutterSecureStorage(
            aOptions: _androidOptions,
            mOptions: _macOsOptions,
          );

  @override
  String? readCached(String key) => _cache[key];

  @override
  Future<String?> read(String key) async {
    final value = await _storage.read(key: key);
    if (value == null) {
      _cache.remove(key);
    } else {
      _cache[key] = value;
    }
    return value;
  }

  @override
  Future<void> write(String key, String value) async {
    await _storage.write(key: key, value: value);
  }

  @override
  Future<void> delete(String key) async {
    await _storage.delete(key: key);
    _cache.remove(key);
  }
}
