import 'dart:ui';

import '../models/models.dart';

/// アプリ内クリップボードの中身。手書き・画像・テキストの深いコピー(新しいid)と、元の範囲。
/// 画像は保存キー(imageKey)を共有するので、貼り付けでも再保存や画質劣化はない。
class ClipboardContent {
  ClipboardContent({
    required this.strokes,
    required this.images,
    required this.texts,
    required this.bounds,
  });

  final List<Stroke> strokes;
  final List<ImageNote> images;
  final List<TextNote> texts;

  /// コピーしたときの外接矩形(画像座標)。貼り付けの置き場所を決めるのに使う。
  final Rect bounds;

  bool get isEmpty => strokes.isEmpty && images.isEmpty && texts.isEmpty;
}

/// ページ・ノートをまたいで使う、アプリ内のクリップボード(アプリが開いている間だけ)。
class NoteClipboard {
  NoteClipboard._();

  static final NoteClipboard instance = NoteClipboard._();

  ClipboardContent? _content;

  /// 続けて同じ場所へ貼るときに少しずつずらすための記録。
  String? _lastPasteKey;
  int _pasteCount = 0;

  ClipboardContent? get content => _content;
  bool get hasContent => _content != null && !_content!.isEmpty;

  void store(ClipboardContent content) {
    _content = content;
    _lastPasteKey = null;
    _pasteCount = 0;
  }

  void clear() {
    _content = null;
    _lastPasteKey = null;
    _pasteCount = 0;
  }

  /// [key](ページと貼る位置)で何回目の貼り付けか。同じ場所へ続けると 1, 2, … と増え、違う場所なら 0 に戻る。
  int nextPasteStep(String key) {
    _pasteCount = key == _lastPasteKey ? _pasteCount + 1 : 0;
    _lastPasteKey = key;
    return _pasteCount;
  }
}
