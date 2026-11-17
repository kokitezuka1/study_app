import 'package:flutter/foundation.dart';

/// 利用者には短い日本語だけを見せ、例外の中身はログにだけ残す。
String userError(String message, Object error) {
  debugPrint('$message: $error');
  return message;
}
