import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:hive_flutter/hive_flutter.dart';

/// ノートごとのパスコードロック(この端末だけに保存する)。
///
/// パスコードそのものは保存せず、ランダムな塩を加えて何度もハッシュした値だけを残す。
class NoteLock {
  NoteLock._();

  static const _boxName = 'settings';
  static const _key = 'noteLocks';
  static const _rounds = 20000;

  /// このアプリを起動している間に解除したノート。
  static final Set<String> _unlocked = {};

  static Box<dynamic>? get _box =>
      Hive.isBoxOpen(_boxName) ? Hive.box<dynamic>(_boxName) : null;

  static Map<String, dynamic> _locks() {
    final saved = _box?.get(_key);
    return saved is Map ? saved.cast<String, dynamic>() : <String, dynamic>{};
  }

  static bool isLocked(String docId) => _locks().containsKey(docId);

  /// ロックされていて、まだ解除していないノートか。
  static bool needsUnlock(String docId) =>
      isLocked(docId) && !_unlocked.contains(docId);

  static void setPasscode(String docId, String passcode) {
    final random = Random.secure();
    final salt =
        base64Encode([for (var i = 0; i < 16; i++) random.nextInt(256)]);
    final locks = _locks()
      ..[docId] = {'salt': salt, 'hash': _hash(passcode, salt)};
    unawaited(_box?.put(_key, locks));
    _unlocked.add(docId);
  }

  static void removeLock(String docId) {
    final locks = _locks()..remove(docId);
    unawaited(_box?.put(_key, locks));
    _unlocked.remove(docId);
  }

  static bool unlock(String docId, String passcode) {
    final entry = _locks()[docId];
    if (entry is! Map) return true;
    final salt = entry['salt'] as String? ?? '';
    final ok = _hash(passcode, salt) == entry['hash'];
    if (ok) _unlocked.add(docId);
    return ok;
  }

  static String _hash(String passcode, String salt) {
    var digest = sha256.convert(utf8.encode('$salt:$passcode')).bytes;
    for (var i = 0; i < _rounds; i++) {
      digest = sha256.convert([...digest, ...utf8.encode(salt)]).bytes;
    }
    return base64Encode(digest);
  }
}
