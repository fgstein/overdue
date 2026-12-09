import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Where GitLab access tokens live. Never in SQLite, the settings, backups,
/// exports, IPC files or logs.
abstract class TokenStore {
  Future<String?> read(String hostKey);

  /// Returns whether the token was saved persistently (false: kept in memory
  /// for this session only).
  Future<bool> write(String hostKey, String token);
  Future<void> delete(String hostKey);

  /// False once the OS keychain turned out to be unavailable.
  bool get persistent;
}

/// The operating system's keychain (flutter_secure_storage):
/// * Windows: encrypted with DPAPI for the current Windows user;
/// * Linux: Secret Service (GNOME Keyring, KWallet) through libsecret.
///
/// When no keychain is available (Linux without a Secret Service), the token
/// is kept in memory only and asked again at the next start: it is never
/// written in clear.
class SecureTokenStore implements TokenStore {
  SecureTokenStore({FlutterSecureStorage? storage}) : _storage = storage ?? const FlutterSecureStorage();

  final FlutterSecureStorage _storage;
  final _memory = <String, String>{};
  bool _persistent = true;

  static String _key(String hostKey) => 'gitlab-token:$hostKey';

  @override
  bool get persistent => _persistent;

  @override
  Future<String?> read(String hostKey) async {
    final m = _memory[hostKey];
    if (m != null) return m;
    try {
      return await _storage.read(key: _key(hostKey));
    } catch (e) {
      debugPrint('Keychain unavailable: ${e.runtimeType}');
      _persistent = false;
      return null;
    }
  }

  @override
  Future<bool> write(String hostKey, String token) async {
    try {
      await _storage.write(key: _key(hostKey), value: token);
      _memory.remove(hostKey);
      return true;
    } catch (e) {
      debugPrint('Keychain unavailable, token kept in memory: ${e.runtimeType}');
      _persistent = false;
      _memory[hostKey] = token;
      return false;
    }
  }

  @override
  Future<void> delete(String hostKey) async {
    _memory.remove(hostKey);
    try {
      await _storage.delete(key: _key(hostKey));
    } catch (_) {}
  }
}

/// Tests and platforms without GitLab synchronisation.
class MemoryTokenStore implements TokenStore {
  final values = <String, String>{};

  @override
  bool get persistent => true;

  @override
  Future<String?> read(String hostKey) async => values[hostKey];

  @override
  Future<bool> write(String hostKey, String token) async {
    values[hostKey] = token;
    return true;
  }

  @override
  Future<void> delete(String hostKey) async => values.remove(hostKey);
}

/// `glpat-••••a1b2`: enough to recognise a token, useless to anyone else.
String maskToken(String token) {
  if (token.length <= 8) return '••••';
  final dash = token.indexOf('-');
  final prefix = dash > 0 && dash < 8 ? token.substring(0, dash + 1) : '';
  return '$prefix••••${token.substring(token.length - 4)}';
}
