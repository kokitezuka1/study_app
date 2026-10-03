import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../data/repository.dart';

/// 画像メモの中身を非同期に読み込んで表示する。
/// 編集画面(EditorCanvas)・暗記モード(QuizScreen)の両方で使う。
class ImageNoteThumb extends StatefulWidget {
  const ImageNoteThumb({
    super.key,
    required this.imageKey,
    this.repository,
    this.cacheWidth,
  });

  final String imageKey;
  final StudyRepository? repository;

  /// 一覧サムネイルなど、小さく表示する場合のデコード幅。
  final int? cacheWidth;

  @override
  State<ImageNoteThumb> createState() => _ImageNoteThumbState();
}

class _ImageNoteThumbState extends State<ImageNoteThumb> {
  Uint8List? _bytes;
  bool _loading = true;
  int _loadGeneration = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(ImageNoteThumb oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.imageKey != oldWidget.imageKey ||
        widget.repository != oldWidget.repository) {
      _bytes = null;
      _loading = true;
      _load();
    }
  }

  Future<void> _load({bool showLoading = false}) async {
    if (showLoading && mounted) {
      setState(() => _loading = true);
    }
    final repo = widget.repository ?? context.read<StudyRepository>();
    final requestedKey = widget.imageKey;
    final generation = ++_loadGeneration;
    final bytes = await repo.ensureImageBytes(requestedKey);
    if (mounted &&
        generation == _loadGeneration &&
        widget.imageKey == requestedKey) {
      setState(() {
        _bytes = bytes;
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final bytes = _bytes;
    if (bytes == null) {
      return Container(
        color: const Color(0xFFEEEEEE),
        child: Center(
          child: _loading
              ? const SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : IconButton(
                  tooltip: '画像を再読み込み',
                  onPressed: () => _load(showLoading: true),
                  icon: const Icon(Icons.refresh),
                ),
        ),
      );
    }
    return Image.memory(
      bytes,
      fit: BoxFit.cover,
      cacheWidth: widget.cacheWidth,
      gaplessPlayback: true,
    );
  }
}
