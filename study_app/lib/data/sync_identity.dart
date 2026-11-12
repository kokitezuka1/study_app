import 'dart:math';

import 'package:hive_flutter/hive_flutter.dart';
import 'app_boxes.dart';

/// パスワード不要の端末連携ID。
/// ランダムなコードをローカル(Hive)に保存し、キーチェーンや認証は一切使わない。
/// 同じコードを別の端末で入力すると、その端末が同じクラウドデータを共有する。
class SyncIdentity {
  static const _boxName = 'settings';
  static const _key = 'syncId';
  static const _length = 20;

  // 紛らわしい文字(0/O, 1/I/L など)を除いた英数字。
  static const _alphabet = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';

  late Box<dynamic> _box;
  String _id = '';

  /// 現在の連携ID(Firestoreのパスにそのまま使う正規化済み文字列)。
  String get id => _id;

  Future<void> init() async {
    _box = await AppBoxes.open(_boxName);
    final existing = _box.get(_key);
    if (existing is String && existing.isNotEmpty) {
      _id = existing;
    } else {
      _id = _generate();
      await _box.put(_key, _id);
    }
  }

  /// 入力コードの正規化(大文字化・区切り除去)。
  static String normalize(String code) =>
      code.toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]'), '');

  static String _generate() {
    final rand = Random.secure();
    return List.generate(
        _length, (_) => _alphabet[rand.nextInt(_alphabet.length)]).join();
  }
}
