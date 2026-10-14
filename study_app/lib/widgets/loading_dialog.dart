import 'package:flutter/material.dart';

import 'activity_bar.dart';

/// [message]を画面の上の読み込み中の表示に出しつつ[action]を実行する。
/// 画面はふさがないので、その間もほかの操作はできる。
/// 完了(成功・失敗どちらも)したら表示は自動で消える。
Future<T> withLoadingDialog<T>(
  BuildContext context,
  String message,
  Future<T> Function() action,
) =>
    ActivityCenter.instance.run(message, (_) => action());
