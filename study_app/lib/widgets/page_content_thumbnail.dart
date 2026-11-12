import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../data/freeboard_layout.dart';
import '../data/repository.dart';
import '../models/models.dart';
import 'image_note_thumb.dart';
import 'page_painter.dart';
import 'text_note_style.dart';

/// 先頭ページの「現在の見た目」を軽量に表示するサムネイル。
///
/// 背景画像だけでなく、手書き、配置画像、テキスト、付箋、
/// 質問マーカー、白い拡張領域とレイヤー表示設定を反映する。
/// 背景はImage.memoryのダウンサンプルを使い、一覧で複数の
/// フル解像度ui.Imageを保持しない。
class PageContentThumbnail extends StatefulWidget {
  const PageContentThumbnail({
    super.key,
    required this.repository,
    required this.page,
    this.revision = 0,
  });

  final StudyRepository repository;
  final StudyPage page;

  /// 同じListインスタンス内の手書き更新も再描画する世代番号。
  final int revision;

  @override
  State<PageContentThumbnail> createState() => _PageContentThumbnailState();
}

class _PageContentThumbnailState extends State<PageContentThumbnail> {
  static const _backgroundDecodeExtent = 512;
  static const _imageNoteDecodeWidth = 256;

  Uint8List? _backgroundBytes;
  bool _loading = true;
  int _loadGeneration = 0;

  @override
  void initState() {
    super.initState();
    _readLocalOrLoad();
  }

  @override
  void didUpdateWidget(PageContentThumbnail oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.repository != oldWidget.repository ||
        widget.page.imageKey != oldWidget.page.imageKey) {
      _loadGeneration++;
      _readLocalOrLoad();
    }
  }

  void _readLocalOrLoad() {
    // ファイルの読み込みは非同期で行う(一覧の描画中に、全ノート分の大きな画像を
    // 同期で読んで画面を止めない)。
    _loading = _backgroundBytes == null;
    _loadBackground();
  }

  Future<void> _loadBackground({bool showLoading = false}) async {
    final generation = ++_loadGeneration;
    final imageKey = widget.page.imageKey;
    final repository = widget.repository;
    if (showLoading && mounted) setState(() => _loading = true);
    final bytes = await repository.ensureImageBytes(imageKey);
    if (!mounted ||
        generation != _loadGeneration ||
        repository != widget.repository ||
        imageKey != widget.page.imageKey) {
      return;
    }
    setState(() {
      _backgroundBytes = bytes;
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final page = widget.page;
    final insets = freeboardInsets(page);
    final boardWidth = page.imageWidth + insets.horizontal;
    final boardHeight = page.imageHeight + insets.vertical;
    if (boardWidth <= 0 || boardHeight <= 0) {
      return const ColoredBox(color: Colors.white);
    }

    final theme = Theme.of(context);
    final pageRect = Rect.fromLTWH(
      insets.left,
      insets.top,
      page.imageWidth,
      page.imageHeight,
    );
    final handwritingVisible =
        page.layerSettings.isVisible(PageLayer.handwriting);

    return RepaintBoundary(
      child: Semantics(
        image: true,
        label: 'ページ内容のサムネイル',
        child: ColoredBox(
          color: theme.colorScheme.surfaceContainerHighest,
          child: Center(
            child: FittedBox(
              fit: BoxFit.contain,
              clipBehavior: Clip.hardEdge,
              child: SizedBox(
                width: boardWidth,
                height: boardHeight,
                child: Stack(
                  clipBehavior: Clip.hardEdge,
                  children: [
                    const Positioned.fill(
                      child: ColoredBox(color: Colors.white),
                    ),
                    Positioned.fromRect(
                      rect: pageRect,
                      child: _backgroundPage(page, insets),
                    ),
                    // 重ね順: 画像 → 手書き → テキスト(画像の上から書いた線が見える)
                    if (page.layerSettings.isVisible(PageLayer.images))
                      for (final note in page.imageNotes)
                        _imageNote(note, insets),
                    Positioned.fill(
                      child: IgnorePointer(
                        child: CustomPaint(
                          painter: PagePainter(
                            imageSize: Size(page.imageWidth, page.imageHeight),
                            strokes:
                                handwritingVisible ? page.strokes : const [],
                            drawImage: false,
                            revision: widget.revision,
                            workspaceInsets: insets,
                          ),
                        ),
                      ),
                    ),
                    if (page.layerSettings.isVisible(PageLayer.text))
                      for (final note in page.textNotes)
                        _textNote(note, insets),
                    if (page.layerSettings.isVisible(PageLayer.studyMarks)) ...[
                      for (final (index, sticker) in page.stickers.indexed)
                        _sticker(page, sticker, index, insets),
                      for (final marker in page.questionMarkers)
                        _questionMarker(page, marker, insets),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _backgroundPage(StudyPage page, EdgeInsets insets) {
    final visible = page.layerSettings.isVisible(PageLayer.background);
    final bytes = _backgroundBytes;
    final radius = page.imageWidth * 0.004;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(radius),
        boxShadow: insets == EdgeInsets.zero || page.infiniteBoard
            ? null
            : [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.24),
                  blurRadius: page.imageWidth * 0.015,
                  spreadRadius: page.imageWidth * 0.002,
                ),
              ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(radius),
        child: !visible
            ? const ColoredBox(color: Colors.white)
            : bytes != null
                ? Image.memory(
                    bytes,
                    key: ValueKey(
                      'page-thumbnail-background-${page.imageKey}',
                    ),
                    fit: BoxFit.fill,
                    cacheWidth: page.imageWidth >= page.imageHeight
                        ? _backgroundDecodeExtent
                        : null,
                    cacheHeight: page.imageHeight > page.imageWidth
                        ? _backgroundDecodeExtent
                        : null,
                    gaplessPlayback: true,
                  )
                : _backgroundPlaceholder(page),
      ),
    );
  }

  Widget _backgroundPlaceholder(StudyPage page) {
    final extent = (page.imageWidth * 0.09).clamp(24.0, 180.0);
    if (_loading) {
      return ColoredBox(
        color: const Color(0xFFEEEEEE),
        child: Center(
          child: SizedBox(
            width: extent,
            height: extent,
            child: CircularProgressIndicator(
              strokeWidth: (extent * 0.08).clamp(2.0, 12.0),
            ),
          ),
        ),
      );
    }
    return ColoredBox(
      color: const Color(0xFFEEEEEE),
      child: Center(
        child: IconButton(
          tooltip: '画像を再読み込み',
          iconSize: extent,
          constraints: BoxConstraints.tight(Size.square(extent * 1.5)),
          onPressed: () => _loadBackground(showLoading: true),
          icon: const Icon(Icons.refresh),
        ),
      ),
    );
  }

  Rect _onBoard(Rect rect, EdgeInsets insets) =>
      rect.shift(Offset(insets.left, insets.top));

  Widget _imageNote(ImageNote note, EdgeInsets insets) {
    return Positioned.fromRect(
      key: ValueKey('thumbnail-image-note-${note.id}:${note.imageKey}'),
      rect: _onBoard(note.rect, insets),
      child: IgnorePointer(
        child: Transform.rotate(
          angle: note.rotation * math.pi / 180,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: ImageNoteThumb(
              imageKey: note.imageKey,
              repository: widget.repository,
              cacheWidth: _imageNoteDecodeWidth,
            ),
          ),
        ),
      ),
    );
  }

  Widget _textNote(TextNote note, EdgeInsets insets) {
    return Positioned.fromRect(
      key: ValueKey('thumbnail-text-note-${note.id}'),
      rect: _onBoard(note.rect, insets),
      child: IgnorePointer(
        child: Transform.rotate(
          angle: note.rotation * math.pi / 180,
          child: DecoratedBox(
            decoration: note.fillDecoration(1) ?? const BoxDecoration(),
            position: DecorationPosition.background,
            child: DecoratedBox(
              decoration: note.borderDecoration(1) ?? const BoxDecoration(),
              position: DecorationPosition.foreground,
              child: ClipRect(
                child: Padding(
                  padding: EdgeInsets.all(note.padding),
                  child: SizedBox(
                    width: double.infinity,
                    child: Text(
                      note.text,
                      overflow: TextOverflow.clip,
                      textAlign: note.textAlign,
                      style: note.style(1),
                      strutStyle: note.strut(1),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _sticker(
    StudyPage page,
    Sticker sticker,
    int index,
    EdgeInsets insets,
  ) {
    final color = Color(sticker.color);
    final dotSize = (page.imageWidth * 0.012).clamp(6.0, 24.0);
    return Positioned.fromRect(
      key: ValueKey('thumbnail-sticker-${sticker.id}'),
      rect: _onBoard(sticker.rect, insets),
      child: IgnorePointer(
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.28),
            borderRadius: BorderRadius.circular(page.imageWidth * 0.004),
            border: Border.all(
              color: color.withValues(alpha: 0.95),
              width: (page.imageWidth * 0.0015).clamp(1.0, 5.0),
            ),
          ),
          child: Stack(
            children: [
              Center(
                child: Padding(
                  padding: EdgeInsets.all(page.imageWidth * 0.002),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      sticker.label.isEmpty ? '${index + 1}' : sticker.label,
                      style: TextStyle(
                        color: const Color(0xCC000000),
                        fontSize: (sticker.rect.height * 0.48).clamp(
                          page.imageWidth * 0.012,
                          page.imageWidth * 0.04,
                        ),
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
              ),
              if (sticker.lastWrong)
                Positioned(
                  top: dotSize * 0.4,
                  right: dotSize * 0.4,
                  child: Container(
                    width: dotSize,
                    height: dotSize,
                    decoration: const BoxDecoration(
                      color: Color(0xFFD93025),
                      shape: BoxShape.circle,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _questionMarker(
    StudyPage page,
    QuestionMarker marker,
    EdgeInsets insets,
  ) {
    final color = marker.resolved ? Colors.green : Colors.orange;
    final badgeSize = (page.imageWidth * 0.035).clamp(18.0, 64.0);
    return Positioned.fromRect(
      key: ValueKey('thumbnail-question-${marker.id}'),
      rect: _onBoard(marker.rect, insets),
      child: IgnorePointer(
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(page.imageWidth * 0.005),
            border: Border.all(
              color: color,
              width: (page.imageWidth * 0.0015).clamp(1.0, 5.0),
            ),
          ),
          child: Align(
            alignment: Alignment.topRight,
            child: Container(
              width: badgeSize,
              height: badgeSize,
              decoration: BoxDecoration(color: color, shape: BoxShape.circle),
              child: Icon(
                marker.resolved ? Icons.check : Icons.question_mark,
                size: badgeSize * 0.65,
                color: Colors.white,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
