import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:flutter/foundation.dart'
    show TargetPlatform, compute, defaultTargetPlatform;
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:provider/provider.dart';
import 'package:printing/printing.dart';
import 'package:share_plus/share_plus.dart';

import '../data/power_saver.dart';
import '../data/recording_insights.dart';
import '../data/assignment_service.dart';
import '../data/app_windows.dart';
import '../data/export_service.dart';
import '../data/freeboard_layout.dart';
import '../data/function_graph_service.dart';
import '../data/ai_image_cache.dart';
import '../data/claude_service.dart';
import '../data/handwriting_recognition_service.dart';
import '../data/image_rotation.dart';
import '../data/home_server.dart';
import '../data/import_service.dart';
import '../data/word_locator.dart';
import '../data/marker_suggestion_service.dart';
import '../data/notebook_template.dart';
import '../data/podcast_service.dart';
import '../data/note_recorder.dart';
import '../data/note_lock.dart';
import '../data/version_history.dart';
import '../data/page_text_layout.dart';
import '../data/chat_edit_tools.dart';
import '../data/note_ai_editor.dart';
import '../data/pdf_export_service.dart';
import '../widgets/activity_bar.dart';
import '../data/pencil_input_service.dart';
import '../data/raw_export_service.dart';
import '../data/share_helper.dart';
import '../data/user_error.dart';
import '../data/quiz_progress.dart';
import '../data/repository.dart';
import '../ink/native_ink_bridge.dart';
import '../ink/pen_case.dart';
import '../models/models.dart';
import '../state/document_controller.dart';
import '../state/editor_shortcuts.dart';
import '../state/library_provider.dart';
import '../data/kobun_grammar.dart';
import '../data/kobun_table_image.dart';
import '../data/ref_book.dart';
import '../widgets/go_to_page_dialog.dart';
import '../widgets/class_question_sheet.dart';
import '../widgets/kobun_grammar_sheet.dart';
import '../widgets/ref_book_sheet.dart';
import '../widgets/page_column.dart';
import '../widgets/page_snap.dart';
import '../widgets/page_turn_settings.dart';
import '../widgets/apple_design.dart';
import '../widgets/image_source_menu.dart';
import '../widgets/liquid_glass.dart';
import '../widgets/pen_case_rail.dart';
import '../widgets/ai_sidebar.dart';
import '../widgets/ai_study_sheet.dart';
import '../widgets/apple_tool_palette.dart';
import '../widgets/editor_canvas.dart';
import '../widgets/note_settings_popover.dart';
import '../widgets/adaptive_sheet.dart';
import '../widgets/export_popover.dart';
import '../widgets/note_title_label.dart';
import '../widgets/note_popovers.dart';
import '../widgets/toc_panel.dart';
import '../state/toc_coordinator.dart';
import '../widgets/note_search_panel.dart';
import '../widgets/note_tab_bar.dart';
import '../widgets/secretary_dock.dart';
import '../widgets/secretary_flight.dart';
import '../widgets/podcast_sheet.dart';
import '../widgets/pencil_arc_palette.dart';
import '../widgets/pen_slot_panel.dart';
import '../widgets/pen_preset_strip.dart';
import '../widgets/recordings_popover.dart';
import '../widgets/translation_sheet.dart';
import '../widgets/toolbar_customize.dart';
import '../widgets/glass_controls.dart';
import '../widgets/home_server_sheet.dart';
import '../widgets/image_note_thumb.dart';
import '../widgets/import_sheet.dart';
import '../widgets/loading_dialog.dart';
import '../widgets/weak_point_export_sheet.dart';
import 'ai_written_screen.dart';
import 'document_chat_screen.dart';
import 'image_crop_screen.dart';
import '../widgets/page_sidebar.dart';
import 'quiz_screen.dart';
import 'study_guide_screen.dart';
import 'vocabulary_screen.dart';

class DocumentScreen extends StatefulWidget {
  /// 見るだけの状態で開く端末か(iPhone)。テストで差し替える。
  @visibleForTesting
  static bool Function() opensReadOnly = _isPhone;

  static bool _isPhone() {
    if (defaultTargetPlatform != TargetPlatform.iOS) return false;
    final view = WidgetsBinding.instance.platformDispatcher.implicitView;
    if (view == null) return false;
    final display = view.display;
    return display.size.shortestSide / display.devicePixelRatio < 600;
  }

  const DocumentScreen({
    super.key,
    required this.doc,
    this.initialPageIndex,
    this.onClose,
  });

  final StudyDocument doc;

  /// アプリ内スプリットスクリーンの右側に開いたとき、閉じる処理。
  /// あるときは「戻る」で画面全体を閉じず、右側だけを閉じる。
  final VoidCallback? onClose;

  bool get embedded => onClose != null;

  /// 開いたときに表示するページ(検索結果から特定ページに飛ぶ用)。
  /// 最初に開くページ。省略すると、前回このノートで最後に開いていたページ。
  final int? initialPageIndex;

  @override
  State<DocumentScreen> createState() => _DocumentScreenState();
}

class _MenuRow extends StatelessWidget {
  const _MenuRow({required this.icon, required this.label, this.color});

  final IconData icon;
  final String label;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Icon(icon, size: 20, color: color),
        const SizedBox(width: 12),
        Expanded(child: Text(label, style: TextStyle(color: color))),
      ],
    );
  }
}

/// 付箋のラベル・色編集シート。
class _StickerEditSheet extends StatefulWidget {
  const _StickerEditSheet({
    required this.ctrl,
    required this.page,
    required this.sticker,
  });

  final DocumentController ctrl;
  final StudyPage page;
  final Sticker sticker;

  @override
  State<_StickerEditSheet> createState() => _StickerEditSheetState();
}

class _StickerEditSheetState extends State<_StickerEditSheet> {
  /// 保存せずに閉じた(スワイプなど)ときの入力。次に同じ付箋を開いたとき戻す。
  static final Map<String, ({String label, int color})> _drafts = {};

  late final TextEditingController _label;
  late int _color;
  bool _finished = false;

  @override
  void initState() {
    super.initState();
    final draft = _drafts[widget.sticker.id];
    _label = TextEditingController(text: draft?.label ?? widget.sticker.label);
    _color = draft?.color ?? widget.sticker.color;
  }

  @override
  void dispose() {
    if (!_finished &&
        (_label.text != widget.sticker.label ||
            _color != widget.sticker.color)) {
      _drafts[widget.sticker.id] = (label: _label.text, color: _color);
    }
    _label.dispose();
    super.dispose();
  }

  void _finish() {
    _finished = true;
    _drafts.remove(widget.sticker.id);
  }

  @override
  Widget build(BuildContext context) {
    final sticker = widget.sticker;
    final keyboardInset = MediaQuery.viewInsetsOf(context).bottom;
    return SafeArea(
      top: false,
      child: AnimatedPadding(
        duration: Motion.fast,
        curve: Motion.enter,
        padding: EdgeInsets.only(bottom: keyboardInset),
        child: SingleChildScrollView(
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('付箋の編集', style: Theme.of(context).textTheme.titleMedium),
              const SizedBox(height: 12),
              TextField(
                controller: _label,
                decoration: const InputDecoration(
                  labelText: 'ラベル(任意)',
                  hintText: '例: 意味 / 問3の答え',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  for (final c in stickerColors)
                    GestureDetector(
                      onTap: () => setState(() => _color = c),
                      child: Container(
                        width: 32,
                        height: 32,
                        margin: const EdgeInsets.only(right: 10),
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: Color(c),
                          border: Border.all(
                            color: _color == c
                                ? Theme.of(context).colorScheme.onSurface
                                : Colors.black26,
                            width: _color == c ? 3 : 1,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 12),
              Text(
                'これまでの成績: ○ ${sticker.correctCount} 回 / × ${sticker.wrongCount} 回',
                style: Theme.of(context).textTheme.bodySmall,
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  TextButton.icon(
                    onPressed: () {
                      _finish();
                      widget.ctrl.deleteSticker(widget.page, sticker);
                      Navigator.pop(context);
                    },
                    icon: const Icon(Icons.delete_outline),
                    label: const Text('削除'),
                    style: TextButton.styleFrom(
                        foregroundColor: Colors.red.shade700),
                  ),
                  const Spacer(),
                  FilledButton(
                    onPressed: () {
                      _finish();
                      widget.ctrl.updateSticker(sticker,
                          label: _label.text.trim(), color: _color);
                      Navigator.pop(context);
                    },
                    child: const Text('保存'),
                  ),
                ],
              ),
              const SizedBox(height: 8),
            ],
          ),
        ),
      ),
    );
  }
}

/// テキストノートの文字・色編集シート。
class _ImageNoteEditSheet extends StatelessWidget {
  const _ImageNoteEditSheet({
    required this.ctrl,
    required this.page,
    required this.note,
  });

  final DocumentController ctrl;
  final StudyPage page;
  final ImageNote note;

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      top: false,
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('画像メモ', style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 12),
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: SizedBox(
                height: 200,
                width: double.infinity,
                child: ImageNoteThumb(imageKey: note.imageKey),
              ),
            ),
            const SizedBox(height: 12),
            ListenableBuilder(
              listenable: ctrl,
              builder: (context, _) => Wrap(
                spacing: 8,
                children: [
                  OutlinedButton.icon(
                    key: const ValueKey('image-rotate-left'),
                    onPressed: () => ctrl.rotateImageNote(note, -90),
                    icon: const Icon(Icons.rotate_left),
                    label: const Text('左に90°'),
                  ),
                  OutlinedButton.icon(
                    key: const ValueKey('image-rotate-right'),
                    onPressed: () => ctrl.rotateImageNote(note, 90),
                    icon: const Icon(Icons.rotate_right),
                    label: const Text('右に90°'),
                  ),
                  if (note.rotation != 0)
                    TextButton(
                      onPressed: () =>
                          ctrl.rotateImageNote(note, -note.rotation),
                      child: const Text('回転を戻す'),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                TextButton.icon(
                  onPressed: () {
                    ctrl.deleteImageNote(page, note);
                    Navigator.pop(context);
                  },
                  icon: const Icon(Icons.delete_outline),
                  label: const Text('削除'),
                  style: TextButton.styleFrom(
                      foregroundColor: Colors.red.shade700),
                ),
                const Spacer(),
                OutlinedButton.icon(
                  onPressed: () => Navigator.pop(context, 'crop'),
                  icon: const Icon(Icons.crop),
                  label: const Text('切り取り'),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('閉じる'),
                ),
              ],
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }
}

class _DocumentScreenState extends State<DocumentScreen>
    with WidgetsBindingObserver {
  late final DocumentController _ctrl;
  late final TocCoordinator _toc;
  late final PageController _pageController;

  /// 横めくり: 指に合わせて動かし、離したらページに合わせる。
  late final PageSnapDriver _snap;

  /// 縦スクロール表示の、全ページ共通の拡大率・位置。
  final PageColumnController _column = PageColumnController();

  /// アプリ内スプリットスクリーン: 右側に並べて開いている別のノート。
  StudyDocument? _splitDoc;
  final ImportService _import = ImportService();
  bool _aiGenerating = false;
  bool _sidebarVisible = false;
  bool _writtenGenerating = false;
  bool _studyGuideGenerating = false;
  bool _backgroundChanging = false;
  bool _aiStickerSuggesting = false;

  /// ノート内検索のサイドバーを開いているか。
  bool _searchVisible = false;
  bool _pageSidebarVisible = false; // 左のページ一覧(サムネイル)

  /// AIとのチャットを、ノートの横の枠(パネル)に出しているか(幅が足りるとき)。
  bool _chatVisible = false;

  /// チャットを横の枠に出せる幅。
  static final _chatPanelMinWidth = SidePanel.chat.minWidth;
  bool _functionGraphDetecting = false;
  final Set<String> _locatingVocabularyIds = {};
  final Set<String> _suggestedFunctionGraphs = {};
  final FunctionGraphService _functionGraphService =
      const FunctionGraphService();
  Timer? _functionGraphTimer;
  late final StreamSubscription<PencilInteractionEvent> _pencilInteractionSub;
  OverlayEntry? _pencilPaletteEntry;

  static const _dropChannel = MethodChannel('study_app/drop');

  /// ほかのアプリからページへドラッグした画像を、落とした位置に置く。
  Future<Object?> _onDrop(MethodCall call) async {
    if (!mounted) return null;
    // 読み取り専用のノートには置かない(iOS側でもドロップを断っているが、念のため)。
    if (_ctrl.readOnly) return null;
    switch (call.method) {
      case 'dropImages':
        return _onDropImages(call.arguments as Map);
      case 'dropPdfs':
        return _onDropPdfs(call.arguments as Map);
      case 'dropText':
        return _onDropText(call.arguments as Map);
    }
    return null;
  }

  Offset _dropPoint(Map args) =>
      Offset((args['x'] as num).toDouble(), (args['y'] as num).toDouble());

  /// 落とした位置にあるページ(見開きなら隣も候補)と、そのページ上の座標。
  (StudyPage, Offset)? _pageAtDrop(Offset at) {
    final doc = _ctrl.doc;
    final candidates = [
      _ctrl.pageIndex,
      if (_ctrl.pageIndex + 1 < doc.pages.length) _ctrl.pageIndex + 1,
      if (_ctrl.pageIndex > 0) _ctrl.pageIndex - 1,
    ];
    for (final index in candidates) {
      final page = doc.pages[index];
      final p = EditorCanvas.imagePointAt(page.id, at);
      if (p != null) return (page, p);
    }
    return null;
  }

  Future<Object?> _onDropImages(Map args) async {
    final images = [
      for (final i in args['images'] as List? ?? const [])
        if (i is Uint8List) i,
    ];
    final hit = _pageAtDrop(_dropPoint(args));
    if (hit == null) return null;
    final (page, p) = hit;
    final w = page.imageWidth * 0.4;
    for (final (n, bytes) in images.indexed) {
      final shift = Offset(n * w * 0.08, n * w * 0.08);
      await _ctrl.addImageNote(
          page, Rect.fromCenter(center: p + shift, width: w, height: w), bytes);
    }
    _ctrl.setTool(EditorTool.image);
    return null;
  }

  /// PDFを落としたら、いまのページのあとにページとして入れる。
  Future<Object?> _onDropPdfs(Map args) async {
    if (_pageAtDrop(_dropPoint(args)) == null) return null;
    for (final pdf in args['pdfs'] as List? ?? const []) {
      if (pdf is! Uint8List) continue;
      try {
        final images = await withLoadingDialog(
            context, 'PDFを取り込んでいます…', () => _import.fromPdfBytes(pdf));
        if (images.isEmpty || !mounted) continue;
        await _ctrl.addPages(images, afterCurrent: true);
        _syncPageView();
      } catch (error) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text(userError('PDFを取り込めませんでした', error))));
        }
      }
    }
    return null;
  }

  /// 文字を落としたら、その位置にテキストボックスとして置く。
  Future<Object?> _onDropText(Map args) async {
    final text = (args['text'] as String? ?? '').trim();
    if (text.isEmpty) return null;
    final hit = _pageAtDrop(_dropPoint(args));
    if (hit == null) return null;
    final (page, p) = hit;
    final width = page.imageWidth * 0.5;
    final fontSize = _ctrl.textFontSize(page);
    final lines = text.split('\n').length;
    final note = _ctrl.addTextNote(
      page,
      Rect.fromLTWH(p.dx, p.dy, width, fontSize * 1.4 * lines + fontSize * 0.3),
    );
    _ctrl.updateTextNote(note, text: text);
    return null;
  }

  bool? _dropEnabledSent;

  /// iOS側へ「いまドロップを受けられるか」を伝える(読み取り専用なら断らせる)。
  void _reportDropState() {
    if (widget.embedded) return;
    final enabled = !_ctrl.readOnly;
    if (_dropEnabledSent == enabled) return;
    _dropEnabledSent = enabled;
    unawaited(_dropChannel.invokeMethod<void>(
        'setDropState', {'enabled': enabled}).catchError((Object _) {}));
  }

  /// iPhone(画面の短い辺が600pt未満の iOS)か。iPad の狭いウインドウは含めない。
  bool _opensReadOnly() => DocumentScreen.opensReadOnly();


  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _ctrl = DocumentController(
      context.read<StudyRepository>(),
      widget.doc,
      pencilInput: context.read<PencilInputService>(),
    );
    // iPhone は Goodnotes と同じく、見るだけの状態で開く(指のスワイプでページをめくる)。
    // 書くときは上のバーの鉛筆のボタンで書く状態にする。
    if (_opensReadOnly()) _ctrl.setReadOnly(true);
    // 目次づくり: 開いている間、見ていないときにページの文字を1ページずつ集める。
    _toc = TocCoordinator(_ctrl, context.read<StudyRepository>());
    _ctrl.addListener(_toc.pagesMayHaveChanged);
    // 開いた直後は、最初のページを描くことを優先する。裏の仕事(文字集め・他の端末の最新の取り込み・
    // 単語の位置の補い・履歴の自動保存)は、画面が落ち着いてから順に始める
    // (どれも大きなノートでは数百ミリ秒〜数秒、画面を止めうる。ノートを開くたびに重なっていた)。
    final repo = context.read<StudyRepository>();
    _afterOpenQuiet(const Duration(milliseconds: 1200), repo.homeSync.noteOpened);
    _afterOpenQuiet(const Duration(milliseconds: 2500), _toc.startCollecting);
    final maxIndex = widget.doc.pages.isEmpty ? 0 : widget.doc.pages.length - 1;
    final initial =
        (widget.initialPageIndex ?? DocumentController.lastPageOf(widget.doc))
            .clamp(0, maxIndex);
    _ctrl.pageIndex = initial;
    _pageController = PageController(initialPage: initial);
    _snap = PageSnapDriver(_pageController)..onPastEnd = _addPageAfterLast;
    _column.onPastEnd = _addPageAfterLast;
    _column.pageCount = _ctrl.doc.pages.length;
    // 取り消し・サイドバーの操作などで、コントローラ側のページ位置だけが動いたとき、
    // 見えているページを合わせる。
    _ctrl.addListener(_onControllerForPageSync);
    // 右側に並べたノートは、ドロップの受け口を左(元の画面)に任せる。
    if (!widget.embedded) {
      _dropChannel.setMethodCallHandler(_onDrop);
      _ctrl.addListener(_reportDropState);
      _reportDropState();
    }
    DocumentController.inkFocus.value = _ctrl;
    _pencilInteractionSub = context
        .read<PencilInputService>()
        .interactions
        .listen(_handlePencilInteraction);
    _afterOpenQuiet(const Duration(seconds: 6),
        () => unawaited(_backfillVocabularyLocations()));
    NoteTabs.open(widget.doc.id);
    _podcastSub = PodcastService.instance.completed.listen((job) {
      if (!mounted || job.docId != widget.doc.id) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('Podcast「${job.title}」ができました。録音の一覧から再生できます'),
      ));
    });
    // 履歴の自動保存は、ノート全体を文字にして書くので、書いていない間にだけする。
    _afterOpen(const Duration(seconds: 20), _autoSaveVersion);
  }

  final List<Timer> _afterOpenTimers = [];

  /// 開いてから[delay]たって、まだ開いていれば[task]をする。
  void _afterOpen(Duration delay, void Function() task) {
    late final Timer timer;
    timer = Timer(delay, () {
      _afterOpenTimers.remove(timer);
      if (mounted) task();
    });
    _afterOpenTimers.add(timer);
  }

  /// [_afterOpen]と同じだが、書いている・消している最中(離した直後を含む)は、手が止まるまで待つ。
  /// 開いた直後に消しゴムやペンを使い始める頃にちょうど裏の仕事が入って、カクつくのを防ぐ。
  void _afterOpenQuiet(Duration delay, void Function() task) {
    _afterOpen(delay, () {
      if (_ctrl.isActivelyEditing) {
        _afterOpenQuiet(const Duration(seconds: 1), task);
      } else {
        task();
      }
    });
  }

  /// 書いている最中・保存中は待って(最大10回=約100秒)、手が止まったときに自動保存する。
  Future<void> _autoSaveVersion([int attempt = 0]) async {
    if (!mounted) return;
    if (_ctrl.isActivelyEditing && attempt < 10) {
      _afterOpen(const Duration(seconds: 10), () => _autoSaveVersion(attempt + 1));
      return;
    }
    try {
      await VersionHistory.autoSaveIfStale(_ctrl.doc);
    } catch (error) {
      debugPrint('Auto version failed: $error');
    }
  }

  @override
  void dispose() {
    for (final timer in _afterOpenTimers) {
      timer.cancel();
    }
    _afterOpenTimers.clear();
    _podcastSub?.cancel();
    _unlockInput.dispose();
    WidgetsBinding.instance.removeObserver(this);
    _pencilInteractionSub.cancel();
    if (!widget.embedded) {
      _ctrl.removeListener(_reportDropState);
      _dropChannel.setMethodCallHandler(null);
      unawaited(_dropChannel.invokeMethod<void>(
          'setDropState', {'enabled': false}).catchError((Object _) {}));
    }
    if (identical(DocumentController.inkFocus.value, _ctrl)) {
      DocumentController.inkFocus.value = null;
    }
    _functionGraphTimer?.cancel();
    _hidePencilPalette();
    unawaited(_ctrl.flush());
    _ctrl.removeListener(_toc.pagesMayHaveChanged);
    _ctrl.removeListener(_onControllerForPageSync);
    _toc.dispose();
    _pageController.dispose();
    _column.dispose();
    _spreadZoom.dispose();
    _ctrl.dispose();
    super.dispose();
  }

  void _handlePencilInteraction(PencilInteractionEvent event) {
    if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
    switch (event.preferredAction) {
      case 'ignore':
      case 'runSystemShortcut':
        return;
      case 'switchEraser':
        _ctrl.toggleEraserTool();
      case 'switchPrevious':
        _ctrl.switchToPreviousTool();
      case 'showColorPalette':
      case 'showInkAttributes':
      case 'showContextualPalette':
        _togglePencilPalette(event.hoverLocation);
      default:
        if (event.gesture == PencilGesture.squeeze) {
          _togglePencilPalette(event.hoverLocation);
        } else {
          _ctrl.switchToPreviousTool();
        }
    }
  }

  void _togglePencilPalette(Offset? hoverLocation) {
    if (_pencilPaletteEntry != null) {
      _hidePencilPalette();
      return;
    }
    final overlay = Overlay.of(context);
    final screen = MediaQuery.sizeOf(context);
    final padding = MediaQuery.paddingOf(context);
    const size = PencilArcPalette.size;
    // ペン先のまわりを弧が囲むように置く(画面からはみ出さないよう寄せる)。
    final anchor =
        hoverLocation ?? Offset(screen.width / 2, screen.height * 0.62);
    final left = (anchor.dx - PencilArcPalette.center.dx)
        .clamp(8.0, math.max(8.0, screen.width - size.width - 8))
        .toDouble();
    final top = (anchor.dy - PencilArcPalette.center.dy + 40)
        .clamp(padding.top + 8,
            math.max(padding.top + 8, screen.height - size.height - 8))
        .toDouble();
    // ペンの詳細設定を開いている間は、外側で閉じる層を外す(設定を操作できるように)。
    final settingsOpen = ValueNotifier(false);
    final entry = OverlayEntry(
      builder: (overlayContext) => Stack(
        children: [
          // 外側をタップしたら閉じる(その操作では書き込まない)。
          ValueListenableBuilder<bool>(
            valueListenable: settingsOpen,
            builder: (context, open, _) => open
                ? const SizedBox.shrink()
                : Positioned.fill(
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: _hidePencilPalette,
                      onPanStart: (_) => _hidePencilPalette(),
                    ),
                  ),
          ),
          Positioned(
            left: left,
            top: top,
            child: PencilArcPalette(
              ctrl: _ctrl,
              onClose: _hidePencilPalette,
              onPenSettings: (slotId, rect) async {
                // メニューは出したまま、その横(空いている側)に詳細設定を開く。
                settingsOpen.value = true;
                await PenSlotPanel.show(
                  context,
                  ctrl: _ctrl,
                  slotId: slotId,
                  anchor: rect,
                  side: rect.center.dx < MediaQuery.sizeOf(context).width / 2
                      ? AxisDirection.right
                      : AxisDirection.left,
                );
                settingsOpen.value = false;
              },
              onMore: (rect) {
                _hidePencilPalette();
                showGlassPopover<void>(
                  context: context,
                  anchor: rect,
                  side: AxisDirection.up,
                  width: 260,
                  builder: (_) => PencilMoreMenu(
                    ctrl: _ctrl,
                    onPenSettings: _ctrl.activeSlot == null
                        ? null
                        : () => PenSlotPanel.show(
                              context,
                              ctrl: _ctrl,
                              slotId: _ctrl.activeSlot!.id,
                              anchor: rect,
                            ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
    _pencilPaletteEntry = entry;
    overlay.insert(entry);
    unawaited(NativeInkBridge.instance.setSuspended(true));
  }

  void _hidePencilPalette() {
    if (_pencilPaletteEntry == null) return;
    _pencilPaletteEntry?.remove();
    _pencilPaletteEntry = null;
    unawaited(NativeInkBridge.instance.setSuspended(false));
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      // 入力中の文字の箱を確定してから保存する(裏に回す・強制終了で消えないように)。
      _ctrl.textEditCommitter?.call();
      unawaited(_ctrl.flush());
    }
  }

  Future<void> _addPages() async {
    final images = await pickImages(context, _import);
    if (images.isEmpty || !mounted) return;
    await withLoadingDialog<void>(
      context,
      images.length > 1 ? '${images.length}ページを追加しています…' : 'ページを追加しています…',
      () => _ctrl.addPages(images),
    );
    if (mounted && _hasPageClients) {
      _jumpToPage(_ctrl.pageIndex);
    }
  }

  /// 手書きが一段落するまで待ってからVision OCRを1回だけ実行する。
  /// 連続して書いている間はタイマーを延長し、入力ラグを増やさない。
  void _scheduleFunctionGraphSuggestion(StudyPage page) {
    if (!HandwritingRecognitionService.isAvailablePlatform) return;
    _functionGraphTimer?.cancel();
    // ページ全体を画像にして文字認識するので重い。手が止まって3秒たってから、
    // 前に調べてから20秒あけて、1回だけ調べる。低電力モード(電源なし)では15秒止まってから。
    final sinceLast = _lastFunctionGraphCheck == null
        ? null
        : DateTime.now().difference(_lastFunctionGraphCheck!);
    var delay = PowerSaver.instance.saving
        ? const Duration(seconds: 15)
        : const Duration(seconds: 3);
    if (sinceLast != null && sinceLast < const Duration(seconds: 20)) {
      final wait = const Duration(seconds: 20) - sinceLast;
      if (wait > delay) delay = wait;
    }
    _functionGraphTimer = Timer(delay, () {
      _lastFunctionGraphCheck = DateTime.now();
      unawaited(_detectFunctionAndSuggestGraph(page));
    });
  }

  DateTime? _lastFunctionGraphCheck;

  Future<void> _detectFunctionAndSuggestGraph(StudyPage page) async {
    if (!mounted ||
        _functionGraphDetecting ||
        _ctrl.currentPage.id != page.id ||
        page.strokes.where((stroke) => !stroke.isMarker).isEmpty) {
      return;
    }
    _functionGraphDetecting = true;
    try {
      final repository = context.read<StudyRepository>();
      final sizingImage = await repository.uiImage(page.imageKey);
      String? text;
      try {
        text = await HandwritingRecognitionService().recognizePage(
          page,
          sizingImage,
        );
      } finally {
        sizingImage.dispose();
      }
      if (!mounted || text == null || text.trim().isEmpty) return;
      final suggestion = _functionGraphService.detect(text);
      if (suggestion == null) return;
      final suggestionKey = '${page.id}:${suggestion.expression}';
      if (!_suggestedFunctionGraphs.add(suggestionKey)) return;

      final messenger = ScaffoldMessenger.of(context);
      messenger.showSnackBar(
        SnackBar(
          duration: const Duration(seconds: 9),
          content: Text('${suggestion.equation} を検出しました。グラフを表示しますか？'),
          action: SnackBarAction(
            label: 'グラフを追加',
            onPressed: () => unawaited(
              _insertFunctionGraph(page, suggestion),
            ),
          ),
        ),
      );
    } catch (error, stackTrace) {
      // 提案機能の失敗で手書き編集を止めない。
      debugPrint('Function graph detection failed: $error\n$stackTrace');
    } finally {
      _functionGraphDetecting = false;
    }
  }

  Future<void> _insertFunctionGraph(
    StudyPage page,
    FunctionGraphSuggestion suggestion,
  ) async {
    if (!mounted) return;
    final layers = page.layerSettings;
    if (!layers.isVisible(PageLayer.images) ||
        layers.isLocked(PageLayer.images)) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('配置画像レイヤーの表示・ロックを確認してください')),
      );
      return;
    }
    try {
      final bytes = await _functionGraphService.render(suggestion);
      if (!mounted) return;
      final bounds = freeboardBounds(page);
      final width = math.min(page.imageWidth * 0.52, bounds.width * 0.72);
      final height = width * 820 / 1200;
      final inset = page.imageWidth * 0.035;
      final maxLeft = math.max(bounds.left, bounds.right - width);
      final maxTop = math.max(bounds.top, bounds.bottom - height);
      final rect = Rect.fromLTWH(
        (bounds.right - width - inset).clamp(bounds.left, maxLeft).toDouble(),
        (bounds.top + inset).clamp(bounds.top, maxTop).toDouble(),
        width,
        height,
      );
      await _ctrl.addImageNote(page, rect, bytes);
      _ctrl.setTool(EditorTool.image);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('${suggestion.equation} のグラフを追加しました')),
        );
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(userError('グラフを追加できませんでした', error))),
        );
      }
    }
  }

  Future<void> _showFreeboardSettings() async {
    final page = _ctrl.currentPage;
    var enabled = page.freeboardExpansion > 0;
    var expansion = enabled ? page.freeboardExpansion : 0.18;
    var infinite = page.infiniteBoard;
    final selected = await showAdaptiveSheet<(double, bool)>(context, builder: (sheetContext) => StatefulBuilder(
        builder: (context, setSheetState) => SafeArea(
          top: false,
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'ページ周囲の拡張',
                  style: Theme.of(context).textTheme.titleLarge,
                ),
                const SizedBox(height: 4),
                const Text('このページだけに適用されます。'),
                const SizedBox(height: 10),
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('無限に広げる(フリーボード)'),
                  subtitle: const Text('書いたところが端に近づくと、その向きへ自動で広がります'),
                  value: infinite,
                  onChanged: (value) => setSheetState(() => infinite = value),
                ),
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('フリーボード領域を追加'),
                  subtitle: const Text('OFFにしても領域外の書き込みは削除されません'),
                  value: enabled,
                  onChanged: (value) => setSheetState(() => enabled = value),
                ),
                AnimatedOpacity(
                  opacity: enabled ? 1 : 0.45,
                  duration: Motion.fast,
                  child: IgnorePointer(
                    ignoring: !enabled,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            const Text('拡張の割合'),
                            const Spacer(),
                            Text(
                              '${(expansion * 100).round()}%',
                              style: Theme.of(context).textTheme.titleMedium,
                            ),
                          ],
                        ),
                        Slider(
                          value: expansion.clamp(0.05, 1.0).toDouble(),
                          min: 0.05,
                          max: 1,
                          divisions: 95,
                          label: '${(expansion * 100).round()}%',
                          onChanged: (value) =>
                              setSheetState(() => expansion = value),
                        ),
                        Wrap(
                          spacing: 8,
                          children: [
                            for (final percentage in const [10, 20, 30, 50])
                              ChoiceChip(
                                label: Text('$percentage%'),
                                selected:
                                    (expansion * 100).round() == percentage,
                                onSelected: (_) => setSheetState(
                                  () => expansion = percentage / 100,
                                ),
                              ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Text(
                          '上下左右それぞれに、ページ幅の ${(expansion * 100).round()}% を追加します。',
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 20),
                Row(
                  children: [
                    TextButton(
                      onPressed: () => Navigator.pop(sheetContext),
                      child: const Text('キャンセル'),
                    ),
                    const Spacer(),
                    FilledButton(
                      onPressed: () => Navigator.pop(
                        sheetContext,
                        (enabled ? expansion : 0.0, infinite),
                      ),
                      child: const Text('適用'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
    if (selected != null && mounted) {
      _ctrl.setFreeboardExpansion(page, selected.$1);
      _ctrl.setInfiniteBoard(page, selected.$2);
    }
  }

  Future<void> _showLayers() {
    final page = _ctrl.currentPage;
    const definitions = [
      (PageLayer.background, Icons.wallpaper_outlined, '元ページ'),
      (PageLayer.images, Icons.image_outlined, '配置画像'),
      (PageLayer.handwriting, Icons.draw_outlined, '手書き・図形'),
      (PageLayer.text, Icons.text_fields, 'テキスト'),
      (PageLayer.studyMarks, Icons.school_outlined, '付箋・質問'),
    ];
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (sheetContext) => StatefulBuilder(
        builder: (context, setSheetState) => SafeArea(
          top: false,
          child: DraggableScrollableSheet(
            expand: false,
            initialChildSize: 0.68,
            minChildSize: 0.42,
            maxChildSize: 0.9,
            builder: (context, scrollController) => ListView(
              controller: scrollController,
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(8, 2, 8, 8),
                  child: Text(
                    'ページのレイヤー',
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                ),
                for (final (layer, icon, label) in definitions)
                  ListTile(
                    leading: Icon(icon),
                    title: Text(label),
                    subtitle: Text(
                      page.layerSettings.isLocked(layer) ? 'ロック中' : '編集可能',
                    ),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          tooltip: page.layerSettings.isVisible(layer)
                              ? '非表示にする'
                              : '表示する',
                          icon: Icon(
                            page.layerSettings.isVisible(layer)
                                ? Icons.visibility
                                : Icons.visibility_off,
                          ),
                          onPressed: () {
                            _ctrl.setLayerVisibility(
                              page,
                              layer,
                              !page.layerSettings.isVisible(layer),
                            );
                            setSheetState(() {});
                          },
                        ),
                        IconButton(
                          tooltip: page.layerSettings.isLocked(layer)
                              ? 'ロック解除'
                              : 'ロック',
                          icon: Icon(
                            page.layerSettings.isLocked(layer)
                                ? Icons.lock
                                : Icons.lock_open,
                          ),
                          onPressed: layer == PageLayer.background
                              ? null
                              : () {
                                  _ctrl.setLayerLocked(
                                    page,
                                    layer,
                                    !page.layerSettings.isLocked(layer),
                                  );
                                  setSheetState(() {});
                                },
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _changeBackgroundTemplate() async {
    if (_backgroundChanging) return;
    final page = _ctrl.currentPage;
    final currentStyle =
        notebookPageStyleFromName(page.backgroundTemplateStyle) ??
            NotebookPageStyle.blank;
    final template = await showNotebookTemplateSheet(
      context,
      initial: NotebookPageTemplate(
        style: currentStyle,
        spacingMm: page.backgroundSpacingMm,
      ),
    );
    if (template == null || !mounted) return;
    // 同じテンプレートのページが他にもあるときは、全ページに当てるか聞く。
    var targets = [page];
    final others = [
      for (final p in _ctrl.doc.pages)
        if (p != page && p.backgroundTemplateStyle != null) p
    ];
    if (others.isNotEmpty) {
      final all = await showCupertinoDialog<bool>(
        context: context,
        builder: (dialogContext) => CupertinoAlertDialog(
          title: const Text('テンプレートを変更'),
          content: const Text('ほかのテンプレートのページにも同じ設定を当てますか?'),
          actions: [
            CupertinoDialogAction(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('このページだけ'),
            ),
            CupertinoDialogAction(
              key: const ValueKey('template-apply-all'),
              isDefaultAction: true,
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('全ページに適用'),
            ),
          ],
        ),
      );
      if (all == null || !mounted) return;
      if (all) targets = [page, ...others];
    }
    setState(() => _backgroundChanging = true);
    try {
      for (final target in targets) {
        final bytes = await _import.notebookPageBytes(
          template,
          width: target.imageWidth,
          height: target.imageHeight,
        );
        await _ctrl.replacePageBackground(target, bytes, template);
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(userError('背景を変更できませんでした', error))),
        );
      }
    } finally {
      if (mounted) setState(() => _backgroundChanging = false);
    }
  }

  /// 新規ページの追加とは分けて、現在のページ／フリーボードへ画像を置く。
  Future<void> _addImageToCurrentPage() {
    final size = MediaQuery.sizeOf(context);
    return _onImageToolPressed(Rect.fromCenter(
        center: Offset(size.width / 2, size.height / 2),
        width: 44,
        height: 44));
  }

  /// 「写真・図」を押した(もう一度押した)とき、すぐ入れ方のメニューを開く。
  Future<void> _onImageToolPressed(Rect anchor) async {
    final hasClipboard = await ImportService.hasClipboardImage();
    if (!mounted) return;
    final source = await ImageSourceMenu.show(
      context,
      anchor: anchor,
      cameraAvailable: _import.cameraAvailable,
      hasClipboardImage: hasClipboard,
      hasCopiedNote: _ctrl.hasCopiedImageNote,
    );
    if (source == null || !mounted) return;
    if (source == 'note') {
      _ctrl.pasteImageNote(_ctrl.currentPage);
      return;
    }
    await _insertImages(_ctrl.currentPage, source: source);
  }

  /// 写真をページに入れる。[source] は photos(複数選べる)・camera・clipboard。
  /// null なら選ぶメニューを出す。[frame] に枠を引いていればその中に、[at] を押していれば
  /// そこを中心に、どちらもなければ見えているところの真ん中に、写真の縦横の比のまま置く。
  /// 入れた画像は選んだ状態になり、そのまま動かす・大きさや向きを変えるができる。
  /// 画面の真ん中あたりのページ上の点(見えている場所に貼るため)。
  Offset _viewCenterOn(StudyPage page) =>
      EditorCanvas.imagePointAt(
          page.id, MediaQuery.sizeOf(context).center(Offset.zero)) ??
      Offset(page.imageWidth / 2, page.imageHeight / 2);

  Future<void> _openKobunGrammar() {
    return showKobunGrammarSheet(
      context,
      onPasteTable: _pasteKobunTable,
      onPasteText: _pasteKobunText,
    );
  }

  /// 古典のノートか(ノートの名前・入っているフォルダとその親の名前で見分ける)。
  bool get _isClassical =>
      isClassicalNote(title: _ctrl.doc.title, group: _ctrl.doc.group);

  /// 参考書のページを、本のページ番号で選んで貼る。
  Future<void> _openRefBook({bool settings = false}) {
    final repo = context.read<StudyRepository>();
    final library = context.read<LibraryProvider>();
    return showRefBookSheet(
      context,
      documents: [
        for (final d in library.documents)
          if (d.id != _ctrl.doc.id) d
      ],
      loadImage: repo.ensureImageBytes,
      onPaste: (bytes, label) async {
        final size = await imageSizeOf(bytes);
        await _pasteImageNearCenter(bytes,
            size == null || size.height <= 0 ? 0.7 : size.width / size.height);
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          duration: const Duration(seconds: 3),
          content: Text('「$label」を貼りました。ドラッグで移動、四隅で大きさを変えられます'),
        ));
      },
      onBuildTable: (book, doc) => RefBooks.instance.buildTable(
        book,
        doc,
        loadImage: repo.ensureImageBytes,
        isBusy: () => _ctrl.isActivelyEditing,
      ),
      openSettings: settings,
    );
  }

  Future<void> _openKanbunGrammar() {
    return showKanbunGrammarSheet(
      context,
      onPasteTable: _pasteKobunTable,
      onPasteText: _pasteKobunText,
    );
  }

  /// 画像を、いま見ているページの中央付近に置いて、動かせる・大きさを変えられる状態にする。
  Future<void> _pasteImageNearCenter(Uint8List png, double aspect) async {
    final page = _ctrl.currentPage;
    final bounds = freeboardBounds(page);
    var width = page.imageWidth * 0.7;
    var height = width / aspect;
    final maxHeight = page.imageHeight * 0.6;
    if (height > maxHeight) {
      height = maxHeight;
      width = height * aspect;
    }
    var rect = Rect.fromCenter(
        center: _viewCenterOn(page), width: width, height: height);
    rect = rect.shift(Offset(
      rect.left < bounds.left
          ? bounds.left - rect.left
          : rect.right > bounds.right
              ? bounds.right - rect.right
              : 0,
      rect.top < bounds.top
          ? bounds.top - rect.top
          : rect.bottom > bounds.bottom
              ? bounds.bottom - rect.bottom
              : 0,
    ));
    await _ctrl.addImageNote(page, rect, png);
    _ctrl.setTool(EditorTool.image);
  }

  Future<void> _pasteKobunTable(KobunEntry entry, KobunImage image) async {
    await _pasteImageNearCenter(image.png, image.aspect);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      duration: const Duration(seconds: 3),
      content: Text('「${entry.title}」の表を貼りました。ドラッグで移動、四隅で大きさを変えられます'),
    ));
  }

  void _pasteKobunText(KobunEntry entry) {
    final page = _ctrl.currentPage;
    final bounds = freeboardBounds(page);
    final fontSize = _ctrl.textFontSize(page);
    final center = _viewCenterOn(page);
    final width = math.min(page.imageWidth * 0.6, bounds.width);
    final text = entry.pasteText;
    final probe = TextNote(
        id: '', rect: Rect.zero, text: text, color: 0, fontSize: fontSize);
    var rect = NoteAiContext.fitText(
        probe, Rect.fromLTWH(center.dx - width / 2, center.dy, width, 0));
    rect = rect.shift(Offset(
      rect.left < bounds.left
          ? bounds.left - rect.left
          : rect.right > bounds.right
              ? bounds.right - rect.right
              : 0,
      rect.bottom > bounds.bottom ? bounds.bottom - rect.bottom : 0,
    ));
    _ctrl.runAsOneUndo(() {
      final note = _ctrl.addTextNote(page, rect);
      _ctrl.updateTextNote(note, text: text);
    });
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      duration: const Duration(seconds: 3),
      content: Text('「${entry.title}」を文字で貼りました。あとから書き換えられます'),
    ));
  }

  Future<void> _insertImages(StudyPage page,
      {required String source, Offset? at}) async {
    if (_ctrl.readOnly) return; // 読み取り専用では写真・画像を入れない
    final List<Uint8List> images;
    switch (source) {
      case 'camera':
        images = await _import.fromCamera();
      case 'files':
        images = await _import.fromImageFiles();
      case 'clipboard':
        final bytes = await ImportService.clipboardImage();
        if (bytes == null) {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
                content:
                    Text('コピーした画像がありません。写真やWebの画像を長押しして「コピー」してから貼り付けてください')));
          }
          return;
        }
        images = [bytes];
      default:
        images = await _import.fromGallery();
    }
    if (images.isEmpty || !mounted) return;
    final bounds = freeboardBounds(page);
    final center = at ??
        EditorCanvas.imagePointAt(
            page.id, MediaQuery.sizeOf(context).center(Offset.zero)) ??
        Offset(page.imageWidth / 2, page.imageHeight / 2);
    try {
      for (final (n, bytes) in images.indexed) {
        Rect rect;
        {
          final size = await imageSizeOf(bytes);
          final aspect = size == null || size.height == 0
              ? 4 / 3
              : size.width / size.height;
          // 画像そのものの大きさで置く。大きい画像はページの約80%に収め、小さい画像は引き伸ばさない。
          var width = size?.width ?? page.imageWidth * 0.45;
          var height = size?.height ?? width / aspect;
          final fit = math.min(
              1.0,
              math.min(page.imageWidth * 0.8 / width,
                  page.imageHeight * 0.8 / height));
          width *= fit;
          height *= fit;
          // 何枚か選んだときは、少しずつずらして重ねる。
          final shift = Offset(n * width * 0.08, n * width * 0.08);
          rect = Rect.fromCenter(
              center: center + shift, width: width, height: height);
          rect = rect.shift(Offset(
            rect.left < bounds.left
                ? bounds.left - rect.left
                : rect.right > bounds.right
                    ? bounds.right - rect.right
                    : 0,
            rect.top < bounds.top
                ? bounds.top - rect.top
                : rect.bottom > bounds.bottom
                    ? bounds.bottom - rect.bottom
                    : 0,
          ));
        }
        await _ctrl.addImageNote(page, rect, bytes);
      }
      _ctrl.setTool(EditorTool.lasso);
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(userError('写真を入れられませんでした', error))),
      );
    }
  }

  Future<void> _deletePage() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('ページを削除'),
        content: Text('ページ ${_ctrl.pageIndex + 1} を削除しますか?\n書き込みと付箋も削除されます。'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('キャンセル')),
          FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('削除')),
        ],
      ),
    );
    if (ok != true) return;
    await _ctrl.deleteCurrentPage();
    if (mounted && _hasPageClients) {
      _jumpToPage(_ctrl.pageIndex);
    }
  }

  Future<void> _editVocabulary({String? word, VocabularyEntry? entry}) async {
    final wordController =
        TextEditingController(text: entry?.word ?? word ?? '');
    final readingController = TextEditingController(text: entry?.reading ?? '');
    final meaningController = TextEditingController(text: entry?.meaning ?? '');
    final exampleController = TextEditingController(text: entry?.example ?? '');
    final saved = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(entry == null ? '単語帳に追加' : '単語を編集'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: wordController,
                autofocus: true,
                decoration: const InputDecoration(labelText: '単語・語句'),
              ),
              TextField(
                controller: readingController,
                decoration: const InputDecoration(labelText: '読み方'),
              ),
              TextField(
                controller: meaningController,
                decoration: const InputDecoration(labelText: '意味'),
                maxLines: 2,
              ),
              TextField(
                controller: exampleController,
                decoration: const InputDecoration(labelText: '例文・メモ'),
                maxLines: 2,
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('キャンセル'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    if (saved == true && wordController.text.trim().isNotEmpty) {
      late final VocabularyEntry savedEntry;
      if (entry == null) {
        savedEntry = VocabularyEntry(
          id: newId(),
          word: wordController.text.trim(),
          reading: readingController.text.trim(),
          meaning: meaningController.text.trim(),
          example: exampleController.text.trim(),
          pageId: _ctrl.currentPage.id,
          createdAt: DateTime.now(),
        );
        _ctrl.addVocabulary(savedEntry);
      } else {
        final wordChanged = entry.word != wordController.text.trim();
        if (wordChanged) entry.sourceRect = null;
        _ctrl.updateVocabulary(
          entry,
          word: wordController.text.trim(),
          reading: readingController.text.trim(),
          meaning: meaningController.text.trim(),
          example: exampleController.text.trim(),
        );
        savedEntry = entry;
      }
      unawaited(_locateVocabularyEntry(savedEntry, announce: true));
    }
    _disposeAfterDialogCloses([
      wordController,
      readingController,
      meaningController,
      exampleController,
    ]);
  }

  /// ダイアログの入力欄は、閉じるアニメーションの間も描画され続ける。
  /// 閉じた直後に破棄すると「破棄済みのコントローラを使用」で画面が壊れるため、
  /// アニメーションが終わってから破棄する。
  void _disposeAfterDialogCloses(List<ChangeNotifier> controllers) {
    Future<void>.delayed(const Duration(milliseconds: 500), () {
      for (final controller in controllers) {
        controller.dispose();
      }
    });
  }

  Future<void> _backfillVocabularyLocations() async {
    // 既存データには位置情報がないため、iPad/iPhone上で一度だけローカルOCRする。
    // 保存後は同期され、他端末でも同じマーカー位置を使える。
    if (!WordLocator.isAvailablePlatform) return;
    for (final entry in _ctrl.doc.vocabulary.toList()) {
      if (!mounted) return;
      // 1語ずつ、手が止まっているときにだけ(OCRは重いので、書いている最中に入れない)。
      while (mounted && _ctrl.isActivelyEditing) {
        await Future<void>.delayed(const Duration(seconds: 1));
      }
      if (!mounted) return;
      if (entry.pageId != null && entry.sourceRect == null) {
        await _locateVocabularyEntry(entry);
      }
    }
  }

  Future<void> _locateVocabularyEntry(
    VocabularyEntry entry, {
    bool announce = false,
  }) async {
    if (entry.sourceRect != null ||
        entry.pageId == null ||
        !_locatingVocabularyIds.add(entry.id)) {
      return;
    }
    final pageIndex =
        _ctrl.doc.pages.indexWhere((candidate) => candidate.id == entry.pageId);
    if (pageIndex < 0) {
      _locatingVocabularyIds.remove(entry.id);
      return;
    }
    final page = _ctrl.doc.pages[pageIndex];
    final messenger = ScaffoldMessenger.of(context);
    if (announce) {
      messenger.showSnackBar(
        SnackBar(
          content: Text('「${entry.word}」の位置を認識しています…'),
          duration: const Duration(seconds: 2),
        ),
      );
    }
    try {
      final bytes =
          await context.read<StudyRepository>().ensureImageBytes(page.imageKey);
      if (bytes == null) return;
      Rect? normalized;
      if (WordLocator.isAvailablePlatform) {
        try {
          normalized = await WordLocator.locate(bytes, entry.word);
        } on PlatformException {
          // Visionが認識できない手書きや特殊書体はAIへフォールバックする。
        }
      }
      normalized ??= await ClaudeService().locateTerm(bytes, entry.word);
      if (normalized == null || !mounted) {
        if (announce && mounted) {
          messenger.showSnackBar(
            SnackBar(content: Text('「${entry.word}」の位置を特定できませんでした')),
          );
        }
        return;
      }
      final imageBounds = Rect.fromLTWH(
        0,
        0,
        page.imageWidth,
        page.imageHeight,
      );
      var rect = Rect.fromLTWH(
        normalized.left * page.imageWidth,
        normalized.top * page.imageHeight,
        normalized.width * page.imageWidth,
        normalized.height * page.imageHeight,
      );
      final padding = (rect.height * 0.16)
          .clamp(page.imageWidth * 0.002, page.imageWidth * 0.012)
          .toDouble();
      rect = rect.inflate(padding).intersect(imageBounds);
      _ctrl.updateVocabulary(entry, sourceRect: rect);
      if (announce && mounted) {
        messenger.showSnackBar(
          SnackBar(content: Text('「${entry.word}」をページ上でマークしました')),
        );
      }
    } catch (error) {
      if (announce && mounted) {
        messenger.showSnackBar(
          SnackBar(content: Text(userError('単語の位置を認識できませんでした', error))),
        );
      }
    } finally {
      _locatingVocabularyIds.remove(entry.id);
    }
  }

  Future<void> _showVocabularyEntry(VocabularyEntry entry) async {
    final edit = await showModalBottomSheet<bool>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 0, 24, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(Icons.menu_book_rounded, color: Color(0xFFEFAF00)),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(entry.word,
                        style: Theme.of(context).textTheme.headlineSmall),
                  ),
                ],
              ),
              if (entry.reading.isNotEmpty) ...[
                const SizedBox(height: 6),
                Text(entry.reading,
                    style: Theme.of(context).textTheme.titleMedium),
              ],
              if (entry.meaning.isNotEmpty) ...[
                const SizedBox(height: 14),
                Text(entry.meaning,
                    style: Theme.of(context).textTheme.bodyLarge),
              ],
              if (entry.example.isNotEmpty) ...[
                const SizedBox(height: 12),
                Text(entry.example,
                    style: Theme.of(context).textTheme.bodyMedium),
              ],
              const SizedBox(height: 20),
              SizedBox(
                width: double.infinity,
                child: FilledButton.tonalIcon(
                  onPressed: () => Navigator.pop(sheetContext, true),
                  icon: const Icon(Icons.edit_outlined),
                  label: const Text('単語カードを編集'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    if (edit == true && mounted) await _editVocabulary(entry: entry);
  }

  Future<void> _openVocabulary() {
    return Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => ChangeNotifierProvider.value(
          value: _ctrl,
          child: VocabularyScreen(
            onEdit: (entry) => _editVocabulary(entry: entry),
            onAdd: () => _editVocabulary(),
          ),
        ),
      ),
    );
  }

  /// 自宅サーバーのClaudeに、このページで暗記マーカーを引く箇所を選んでもらう。
  /// 候補はページ上に枠で表示し、その場で採用/不採用を選ぶ。
  Future<void> _suggestStickerLocations() async {
    if (_aiStickerSuggesting) return;
    final page = _ctrl.currentPage;
    final studyMarks = page.layerSettings;
    if (!studyMarks.isVisible(PageLayer.studyMarks) ||
        studyMarks.isLocked(PageLayer.studyMarks)) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('学習マークレイヤーの表示・ロックを確認してください')),
      );
      return;
    }
    var config = HomeServerConfig.load();
    if (!config.hasAi) {
      final saved = await HomeServerSheet.show(context);
      if (saved != true || !mounted) return;
      config = HomeServerConfig.load();
      if (!config.hasAi) return;
    }
    final repo = context.read<StudyRepository>();
    setState(() => _aiStickerSuggesting = true);
    ui.Image? image;
    try {
      image = await repo.uiImage(page.imageKey);
      PageTextLayout? layout;
      if (PageTextLayoutService.isAvailablePlatform) {
        layout = await PageTextLayoutService.instance.layoutFor(page, image);
      }
      final suggestions = await MarkerSuggestionService(config).suggest(
        page: page,
        image: image,
        title: _ctrl.doc.title,
        layout: layout,
      );
      if (!mounted) return;
      if (suggestions.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('このページでは新しい暗記箇所を見つけられませんでした')),
        );
        return;
      }
      _ctrl.setMarkerSuggestions(page, suggestions);
      _ctrl.setTool(EditorTool.sticker);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(userError('暗記箇所を提案できませんでした', error))),
        );
      }
    } finally {
      image?.dispose();
      if (mounted) setState(() => _aiStickerSuggesting = false);
    }
  }

  /// AIの候補があるとき(または解析中)にページ上部へ出す帯。
  Widget? _suggestionBar(DocumentController ctrl) {
    final page = ctrl.currentPage;
    final suggestions = ctrl.markerSuggestionsFor(page);
    if (!_aiStickerSuggesting && suggestions.isEmpty) return null;
    final label = TextStyle(
      fontSize: 14,
      letterSpacing: AppleDesign.tracking(14),
      color: AppleDesign.label(context),
    );
    return LiquidGlass(
      borderRadius: AppleDesign.radiusMd,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: _aiStickerSuggesting
              ? [
                  const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                  const SizedBox(width: 10),
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Text('Claudeが暗記する箇所を選んでいます…', style: label),
                  ),
                ]
              : [
                  Icon(LucideIcons.highlighter300,
                      size: 18, color: AppleDesign.secondaryLabel(context)),
                  const SizedBox(width: 8),
                  Text('候補 ${suggestions.length}件 ・ ✓で採用 ✕で不採用', style: label),
                  const SizedBox(width: 8),
                  TextButton(
                    onPressed: () {
                      final count = ctrl.acceptAllMarkerSuggestions(page);
                      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                        content: Text('$count か所を暗記マーカーで隠しました'),
                      ));
                    },
                    child: const Text('すべて採用'),
                  ),
                  TextButton(
                    onPressed: () => ctrl.setMarkerSuggestions(page, const []),
                    child: const Text('すべて不採用'),
                  ),
                ],
        ),
      ),
    );
  }

  Future<void> _editQuestion(StudyPage page, QuestionMarker marker) async {
    final controller = TextEditingController(text: marker.question);
    var resolved = marker.resolved;
    final action = await showDialog<int>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('あとで質問'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: controller,
                autofocus: true,
                maxLines: 3,
                decoration: const InputDecoration(
                  labelText: 'わからないこと',
                  hintText: '例: この公式を使う理由を先生に聞く',
                ),
              ),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('解決済みにする'),
                value: resolved,
                onChanged: (value) =>
                    setDialogState(() => resolved = value ?? false),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, 1),
              style: TextButton.styleFrom(foregroundColor: Colors.red),
              child: const Text('削除'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('キャンセル'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, 0),
              child: const Text('保存'),
            ),
          ],
        ),
      ),
    );
    if (action == 0) {
      _ctrl.updateQuestionMarker(marker,
          question: controller.text.trim(), resolved: resolved);
    } else if (action == 1) {
      _ctrl.deleteQuestionMarker(page, marker);
    }
    _disposeAfterDialogCloses([controller]);
  }

  Future<void> _openQuestions() async {
    final entries = [
      for (final (pageIndex, page) in _ctrl.doc.pages.indexed)
        for (final marker in page.questionMarkers)
          (pageIndex: pageIndex, page: page, marker: marker),
    ]..sort((a, b) {
        if (a.marker.resolved != b.marker.resolved) {
          return a.marker.resolved ? 1 : -1;
        }
        return b.marker.createdAt.compareTo(a.marker.createdAt);
      });
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (sheetContext) => SafeArea(
        top: false,
        child: SizedBox(
          height: MediaQuery.sizeOf(sheetContext).height * 0.72,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.all(16),
                child: Row(
                  children: [
                    Text('あとで質問',
                        style: Theme.of(sheetContext).textTheme.titleLarge),
                    const Spacer(),
                    Text('未解決 ${_ctrl.doc.unresolvedQuestionCount}件'),
                  ],
                ),
              ),
              const Divider(height: 1),
              Expanded(
                child: entries.isEmpty
                    ? const Center(child: Text('「あとで質問」ツールで範囲を囲んでください'))
                    : ListView.builder(
                        itemCount: entries.length,
                        itemBuilder: (context, index) {
                          final item = entries[index];
                          return ListTile(
                            leading: Icon(
                              item.marker.resolved
                                  ? Icons.check_circle
                                  : Icons.help,
                              color: item.marker.resolved
                                  ? Colors.green
                                  : Colors.orange,
                            ),
                            title: Text(item.marker.question.isEmpty
                                ? '質問内容未入力'
                                : item.marker.question),
                            subtitle: Text('${item.pageIndex + 1}ページ目'),
                            onTap: () async {
                              Navigator.pop(sheetContext);
                              _ctrl.setPageIndex(item.pageIndex);
                              if (_hasPageClients) {
                                _jumpToPage(item.pageIndex);
                              }
                              await _editQuestion(item.page, item.marker);
                            },
                          );
                        },
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  bool get _hasWeakPoints =>
      _ctrl.doc.pages.any((p) => p.stickers.any((s) => s.wrongCount > 0));

  Future<void> _exportWeakPoints() async {
    final messenger = ScaffoldMessenger.of(context);
    final repo = context.read<StudyRepository>();
    final export = await ExportService().exportWeakPoints(_ctrl.doc, repo);
    if (!mounted) return;
    if (export == null) {
      messenger.showSnackBar(
        const SnackBar(content: Text('書き出せる苦手ポイントがありません')),
      );
      return;
    }
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => SafeArea(
        top: false,
        child: FractionallySizedBox(
          heightFactor: 0.9,
          child: SingleChildScrollView(
            child: WeakPointExportSheet(export: export),
          ),
        ),
      ),
    );
  }

  /// 書き出しのエラーは短く日本語で伝え、詳細はログにだけ残す。
  void _exportFailed(String what, Object error) {
    debugPrint('$what: $error');
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text('$whatに失敗しました')));
  }

  String _safeTitle() =>
      _ctrl.doc.title.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');

  /// 上部バーの「共有」から開く: 範囲・形式・書き込みの有無を選んで、共有か印刷。
  /// ボタンの位置が分からないとき(古いメニューなど)の、画面上部中央あたりの基準。
  Rect _fallbackAnchor() {
    final size = MediaQuery.sizeOf(context);
    return Rect.fromLTWH(size.width / 2 - 22, 60, 44, 44);
  }

  Future<void> _showExportPopover(Rect anchor) async {
    final doc = _ctrl.doc;
    if (doc.pages.isEmpty) return;
    final request = await ExportPopover.show(
      context,
      anchor: anchor,
      pageCount: doc.pages.length,
      currentPage: _ctrl.pageIndex,
      hasWeakPoints: _hasWeakPoints,
    );
    if (request == null || !mounted) return;
    switch (request.action) {
      case ExportAction.weak:
        await _exportWeakPoints();
      case ExportAction.raw:
        await _exportRawData(anchor);
      case ExportAction.share:
      case ExportAction.print:
        await _exportPages(request, anchor);
    }
  }

  Future<void> _exportPages(ExportRequest request, Rect anchor) async {
    final repo = context.read<StudyRepository>();
    final doc = _ctrl.doc;
    final service = PdfExportService();
    try {
      await _ctrl.flush();
      if (!mounted) return;
      if (request.format == ExportFormat.png) {
        final files =
            await ActivityCenter.instance.run('画像を作成しています…', (task) async {
          task.enableCancel();
          task.update(progress: 0);
          final pngs = await service.buildPngs(doc, repo,
              pages: request.pages,
              includeAnnotations: request.annotations,
              includeBackground: request.background,
              onProgress: (f) => task.update(progress: f),
              isCancelled: () => task.cancelled);
          final dir = await getTemporaryDirectory();
          final out = <XFile>[];
          for (final (i, png) in pngs.indexed) {
            final file =
                File('${dir.path}/${_safeTitle()}-${request.pages[i] + 1}.png');
            await file.writeAsBytes(png);
            out.add(XFile(file.path, mimeType: 'image/png'));
          }
          return out;
        });
        if (!mounted) return;
        await shareFilesWithOrigin(
            files: files, subject: doc.title, context: context, origin: anchor);
        return;
      }
      final bytes =
          await ActivityCenter.instance.run('PDFを作成しています…', (task) async {
        task.enableCancel();
        task.update(progress: 0);
        return service.buildPdf(doc, repo,
            pages: request.pages,
            includeAnnotations: request.annotations,
            includeBackground: request.background,
            onProgress: (f) => task.update(progress: f),
            isCancelled: () => task.cancelled);
      });
      if (!mounted) return;
      if (request.action == ExportAction.print) {
        await Printing.layoutPdf(
          name: doc.title,
          onLayout: (_) async => bytes,
        );
        return;
      }
      final dir = await getTemporaryDirectory();
      final file = File('${dir.path}/${_safeTitle()}.pdf');
      await file.writeAsBytes(bytes);
      if (!mounted) return;
      await shareFilesWithOrigin(
        files: [XFile(file.path, mimeType: 'application/pdf')],
        subject: doc.title,
        context: context,
        origin: anchor,
      );
    } on PdfExportCancelled {
      // 本人がキャンセルした。何も出さない。
    } catch (e) {
      _exportFailed(
          request.action == ExportAction.print ? '印刷' : 'ノートの書き出し', e);
    }
  }

  Future<void> _exportRawData(Rect anchor) async {
    final repo = context.read<StudyRepository>();
    final doc = _ctrl.doc;
    try {
      final bytes = await withLoadingDialog(
          context, '書き出しています…', () => RawExportService().buildZip(doc, repo));
      final dir = await getTemporaryDirectory();
      final file = File('${dir.path}/${_safeTitle()}.zip');
      await file.writeAsBytes(bytes);
      if (!mounted) return;
      await shareFilesWithOrigin(
        files: [XFile(file.path, mimeType: 'application/zip')],
        subject: doc.title,
        context: context,
        origin: anchor,
      );
    } catch (e) {
      _exportFailed('生データの書き出し', e);
    }
  }

  Future<void> _generateAiQuiz() async {
    if (_aiGenerating) return;
    final messenger = ScaffoldMessenger.of(context);
    final repo = context.read<StudyRepository>();
    final doc = _ctrl.doc;
    setState(() => _aiGenerating = true);

    AiQuizBatch? batch;
    Object? error;
    try {
      batch = await ClaudeService().generateQuizFromWeakPoints(doc, repo);
    } catch (e) {
      error = e;
    }
    if (!mounted) return;
    setState(() => _aiGenerating = false);

    if (error != null) {
      messenger.showSnackBar(
        SnackBar(content: Text(userError('AI生成に失敗しました', error))),
      );
      return;
    }
    if (batch == null || batch.items.isEmpty) {
      messenger.showSnackBar(
        const SnackBar(content: Text('生成できる苦手ポイントがありません')),
      );
      return;
    }

    _ctrl.addAiQuizBatch(batch);
    final saved = batch;
    messenger.showSnackBar(
      SnackBar(
        content: const Text('AIが類似問題を作成し、保存しました'),
        duration: const Duration(seconds: 6),
        action: SnackBarAction(
          label: '見る',
          onPressed: () {
            if (!mounted) return;
            _openAiBatch(saved);
          },
        ),
      ),
    );
  }

  Future<void> _openAiBatch(AiQuizBatch batch) {
    return openAiStudy(
      context,
      items: batch.items,
      onAnswer: (item, correct) => _ctrl.recordAiAnswer(item, correct),
      wrap: (child) => ChangeNotifierProvider.value(value: _ctrl, child: child),
    );
  }

  Future<void> _deleteAiBatch(AiQuizBatch batch) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('AIの問題セットを削除'),
        content: Text('${batch.items.length}問のセットを削除しますか?'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('キャンセル')),
          FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('削除')),
        ],
      ),
    );
    if (ok != true) return;
    _ctrl.deleteAiQuizBatch(batch);
  }

  /// 記述問題の生成対象を「現在のページだけ」か「ドキュメント全体」から選ばせる。
  Future<int?> _pickWrittenScope() {
    final doc = _ctrl.doc;
    return showModalBottomSheet<int>(
      context: context,
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 16, 16, 8),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text('記述問題を作る',
                    style:
                        TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
              ),
            ),
            ListTile(
              leading: const Icon(Icons.description_outlined),
              title: const Text('現在のページだけ'),
              subtitle: Text('${_ctrl.pageIndex + 1}ページ目'),
              onTap: () => Navigator.pop(sheetContext, 0),
            ),
            ListTile(
              leading: const Icon(Icons.library_books_outlined),
              title: const Text('ドキュメント全体'),
              subtitle: Text('全${doc.pages.length}ページ'),
              onTap: () => Navigator.pop(sheetContext, 1),
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  Future<void> _generateAiWritten() async {
    if (_writtenGenerating) return;
    final scope = await _pickWrittenScope();
    if (scope == null || !mounted) return;

    final messenger = ScaffoldMessenger.of(context);
    final repo = context.read<StudyRepository>();
    final doc = _ctrl.doc;
    final pages = scope == 0 ? [_ctrl.currentPage] : doc.pages;
    setState(() => _writtenGenerating = true);

    AiWrittenBatch? batch;
    Object? error;
    try {
      batch = await ClaudeService()
          .generateWrittenQuestions(doc, repo, pages: pages);
    } catch (e) {
      error = e;
    }
    if (!mounted) return;
    setState(() => _writtenGenerating = false);

    if (error != null) {
      messenger.showSnackBar(
        SnackBar(content: Text(userError('AI生成に失敗しました', error))),
      );
      return;
    }
    if (batch == null || batch.items.isEmpty) {
      messenger.showSnackBar(
        const SnackBar(content: Text('記述問題を生成できませんでした')),
      );
      return;
    }

    _ctrl.addAiWrittenBatch(batch);
    final saved = batch;
    messenger.showSnackBar(
      SnackBar(
        content: const Text('AIが記述問題を作成し、保存しました'),
        duration: const Duration(seconds: 6),
        action: SnackBarAction(
          label: '見る',
          onPressed: () {
            if (!mounted) return;
            _openAiWrittenBatch(saved);
          },
        ),
      ),
    );
  }

  Future<void> _openAiWrittenBatch(AiWrittenBatch batch) {
    final claude = ClaudeService();
    return Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => ChangeNotifierProvider.value(
          value: _ctrl,
          child: AiWrittenScreen(
            items: batch.items,
            onGrade: (item, answer) => claude.gradeWrittenAnswer(
              question: item.question,
              modelAnswer: item.modelAnswer,
              rubric: item.rubric,
              userAnswer: answer,
            ),
            onAnswer: (item, answer, score, feedback) =>
                _ctrl.recordWrittenAnswer(
              item,
              userAnswer: answer,
              score: score,
              feedback: feedback,
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _deleteAiWrittenBatch(AiWrittenBatch batch) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('記述問題セットを削除'),
        content: Text('${batch.items.length}問のセットを削除しますか?'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('キャンセル')),
          FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('削除')),
        ],
      ),
    );
    if (ok != true) return;
    _ctrl.deleteAiWrittenBatch(batch);
  }

  Future<void> _generateStudyGuide() async {
    if (_studyGuideGenerating) return;
    final scope = await showModalBottomSheet<StudyGuideScope>(
      context: context,
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(20, 18, 20, 8),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  '学習ガイドの対象',
                  style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
                ),
              ),
            ),
            ListTile(
              leading: const Icon(Icons.insert_drive_file_outlined),
              title: Text('現在の${_ctrl.pageIndex + 1}ページ目だけ'),
              subtitle: const Text('表示中のページに集中した要点・用語・FAQ'),
              onTap: () => Navigator.pop(sheetContext, StudyGuideScope.page),
            ),
            ListTile(
              leading: const Icon(Icons.auto_stories_outlined),
              title: Text('ノートの全${_ctrl.doc.pages.length}ページ'),
              subtitle: const Text('ページをまたいで内容を整理した総合ガイド'),
              onTap: () =>
                  Navigator.pop(sheetContext, StudyGuideScope.document),
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (scope == null || !mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    final repo = context.read<StudyRepository>();
    final doc = _ctrl.doc;
    final pageIndex = _ctrl.pageIndex;
    setState(() => _studyGuideGenerating = true);

    StudyGuide? guide;
    Object? error;
    try {
      guide = await ClaudeService().generateStudyGuide(
        doc,
        repo,
        scope: scope,
        pageIndex: scope == StudyGuideScope.page ? pageIndex : null,
      );
    } catch (e) {
      error = e;
    }
    if (!mounted) return;
    setState(() => _studyGuideGenerating = false);

    if (error != null) {
      messenger.showSnackBar(
        SnackBar(content: Text(userError('AI生成に失敗しました', error))),
      );
      return;
    }
    if (guide == null) {
      messenger.showSnackBar(
        const SnackBar(content: Text('学習ガイドを生成できませんでした')),
      );
      return;
    }

    _ctrl.addStudyGuide(guide);
    final saved = guide;
    messenger.showSnackBar(
      SnackBar(
        content: Text('AIが${guide.scopeLabel}の学習ガイドを作成し、保存しました'),
        duration: const Duration(seconds: 6),
        action: SnackBarAction(
          label: '見る',
          onPressed: () {
            if (!mounted) return;
            _openStudyGuide(saved);
          },
        ),
      ),
    );
  }

  Future<void> _openStudyGuide(StudyGuide guide) {
    return Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => StudyGuideScreen(guide: guide)),
    );
  }

  Future<void> _deleteStudyGuide(StudyGuide guide) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('学習ガイドを削除'),
        content: const Text('この学習ガイドを削除しますか?'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('キャンセル')),
          FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('削除')),
        ],
      ),
    );
    if (ok != true) return;
    _ctrl.deleteStudyGuide(guide);
  }

  Future<void> _openChat() async {
    final repo = context.read<StudyRepository>();
    final doc = _ctrl.doc;
    // 質問を打っている間に、ページ画像を送れる形にしておく。
    AiImageCache.instance.prewarm(doc.pages.take(30).toList(), repo);
    if (MediaQuery.sizeOf(context).width >= _chatPanelMinWidth) {
      // 幅があるときは全画面にせず、ノートを見ながら横の枠で話す。
      // AIの下からのシート(幅が狭いとき)から開いたときは、シートを閉じる。
      Navigator.of(context).popUntil((route) => route is! PopupRoute);
      setState(() {
        _chatVisible = true;
        _sidebarVisible = false;
        _searchVisible = false;
      });
      return;
    }
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => ChangeNotifierProvider.value(
          value: _ctrl,
          child: _chatView(repo),
        ),
      ),
    );
  }

  Widget _chatView(StudyRepository repo, {VoidCallback? onClose}) {
    final doc = _ctrl.doc;
    final claude = ClaudeService();
    return DocumentChatScreen(
      key: ValueKey('chat-${doc.id}'),
      initialHistory: doc.chatHistory,
      onAsk: (history, question, onPartial) => claude.askAboutDocument(
        doc: doc,
        repo: repo,
        history: history,
        question: question,
        onDelta: onPartial,
      ),
      onMessage: _ctrl.addChatMessage,
      onClear: _ctrl.clearChat,
      onClose: onClose,
      // 編集: 写真ではなく読み取った文字で頼み、変更案は本人が「適用」して入れる。
      onEdit: (history, question) async {
        final (proposal, ctx) = await NoteAiEditor().ask(
          doc: doc,
          repo: repo,
          currentPage: _ctrl.pageIndex,
          history: history,
          question: question,
        );
        final applier = ChatEditApplier(
          ctx: ctx,
          ctrl: _ctrl,
          insertPage: _insertAiPage,
          backend: HomeChatEditBackend(repo),
        );
        return ChatEditResult(
          reply: proposal.reply,
          changes: [
            for (final op in proposal.ops)
              ChatChange(title: op.describe(ctx), details: op.details()),
          ],
          apply: (picked) async {
            final out = await applier.apply([
              for (final (i, op) in proposal.ops.indexed)
                if (picked.contains(i)) op,
            ]);
            if (mounted) _syncPageView();
            return ChatApplyReport(
              message: [
                '${out.count}件を入れました'
                    '${out.noteUndoable ? '(ノートの変更は「元に戻す」でまとめて戻せます)' : ''}',
                ...out.errors,
              ].join('\n'),
              undoNote: out.noteUndoable
                  ? () {
                      final ok = applier.undoNote(out);
                      if (ok && mounted) _syncPageView();
                      return ok;
                    }
                  : null,
              undoCreated: out.cards != null || out.problems.isNotEmpty
                  ? () => applier.undoCreated(out)
                  : null,
            );
          },
        );
      },
    );
  }

  /// チャットのAIが頼んだページを、[at](0から)の位置に入れる(「元に戻す」で消せる)。
  /// 文章があれば文字のページ、無ければ[template](白紙・罫線など)のページ。
  Future<void> _insertAiPage(
      int at, String title, String text, NotebookPageTemplate? template) async {
    if (text.isNotEmpty) {
      final images = await _import.textPages(plainFromMarkdown(text),
          title: title.isEmpty ? _ctrl.doc.title : title);
      await _ctrl.addPages(images, at: at, undoable: true);
      return;
    }
    final t =
        template ?? const NotebookPageTemplate(style: NotebookPageStyle.blank);
    final page = _ctrl.currentPage;
    final sameSize = page.backgroundTemplateStyle != null;
    final bytes = await _import.notebookPageBytes(
      t,
      width: sameSize ? page.imageWidth : 1600,
      height: sameSize ? page.imageHeight : 2100,
    );
    await _ctrl.addPages([bytes], at: at, template: t, undoable: true);
  }

  Future<void> _editSticker(StudyPage page, Sticker sticker) {
    return showAdaptiveSheet<void>(context, builder: (_) =>
          _StickerEditSheet(ctrl: _ctrl, page: page, sticker: sticker),
    );
  }

  Future<void> _editImageNote(StudyPage page, ImageNote note) async {
    final action = await showAdaptiveSheet<String>(context, builder: (_) => _ImageNoteEditSheet(ctrl: _ctrl, page: page, note: note),
    );
    if (action == 'crop' && mounted) await _cropImageNote(page, note);
  }

  Future<void> _cropImageNote(StudyPage page, ImageNote note) async {
    final repo = context.read<StudyRepository>();
    final bytes = await repo.ensureImageBytes(note.imageKey);
    if (bytes == null || !mounted) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('画像データを読み込めませんでした')),
        );
      }
      return;
    }
    final cropped = await ImageCropScreen.show(context, bytes);
    if (cropped == null || !mounted) return;
    // 自由な四角で切ったので、画像メモの枠も切り取り後の縦横比に合わせる(幅はそのまま)。
    final decoded = await decodeUiImage(cropped);
    final aspect = decoded.width / decoded.height;
    decoded.dispose();
    final center = note.rect.center;
    final width = note.rect.width;
    await _ctrl.replaceImageNoteImage(
      note,
      cropped,
      rect: Rect.fromCenter(center: center, width: width, height: width / aspect),
    );
  }

  Future<void> _startQuiz() async {
    final doc = _ctrl.doc;
    final all = <QuizTarget>[
      for (final page in doc.pages)
        for (final s in page.stickers) QuizTarget(doc, page, s),
    ];
    final weak = [
      for (final t in all)
        if (t.sticker.lastWrong) t
    ];
    if (all.isEmpty) return;

    // 他の端末で進めた分を取り込む(つながらなければ待たずに手元の分で進む)。
    try {
      await context
          .read<StudyRepository>()
          .homeSync
          .syncNow()
          .timeout(const Duration(seconds: 3));
    } catch (_) {}
    if (!mounted) return;

    // 途中まで進めた周が残っていれば、続きから再開できるようにする。
    final allKey = QuizProgress.keyForNote(doc.id, weak: false);
    final weakKey = QuizProgress.keyForNote(doc.id, weak: true);
    RestoredQuiz? resumeOf(String key, List<QuizTarget> targets) {
      final r = QuizProgress.read(key)?.resolve(targets);
      return r == null || r.finished || r.remaining <= 0 ? null : r;
    }

    final resumeAll = resumeOf(allKey, all);
    final resumeWeak = resumeOf(weakKey, weak);
    // 保存が無いときは、直近の暗記の記録(さっきの分)から復元できる。
    final fromRecords = resumeAll == null && resumeWeak == null
        ? QuizProgress.fromReviews(doc, all)?.resolve(all)
        : null;

    final mode = await showModalBottomSheet<int>(
      context: context,
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 16, 16, 8),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text('暗記モードを開始',
                    style:
                        TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
              ),
            ),
            for (final (m, r) in [(2, resumeAll), (3, resumeWeak)])
              if (r != null)
                ListTile(
                  leading: const Icon(Icons.play_arrow),
                  title: const Text('続きから'),
                  subtitle: Text(
                      '${resumeAll != null && resumeWeak != null ? (m == 2 ? 'すべての付箋・' : '×だった付箋・') : ''}'
                      '残り${r.remaining}枚・${r.total}枚中'),
                  onTap: () => Navigator.pop(sheetContext, m),
                ),
            if (fromRecords != null)
              ListTile(
                leading: const Icon(Icons.play_arrow),
                title: const Text('続きから(さっきの記録から)'),
                subtitle:
                    Text('残り${fromRecords.remaining}枚・${fromRecords.total}枚中'),
                onTap: () => Navigator.pop(sheetContext, 4),
              ),
            ListTile(
              leading: const Icon(Icons.style),
              title: const Text('すべての付箋'),
              subtitle: Text('${all.length}枚'),
              onTap: () => Navigator.pop(sheetContext, 0),
            ),
            ListTile(
              leading: Icon(Icons.replay,
                  color: weak.isEmpty ? null : Colors.red.shade700),
              title: const Text('前回×だった付箋だけ'),
              subtitle: Text('${weak.length}枚'),
              enabled: weak.isNotEmpty,
              onTap: () => Navigator.pop(sheetContext, 1),
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (mode == null || !mounted) return;

    final isWeak = mode == 1 || mode == 3;
    final targets = isWeak ? weak : all;
    final key = isWeak ? weakKey : allKey;
    // 「続きから」以外は、その種類の保存を消して最初から。
    if (mode == 0 || mode == 1) QuizProgress.clear(key);
    if (mode == 4) {
      // 記録から組み立てた進み具合を保存し、QuizScreenが普通に復元する。
      final p = QuizProgress.fromReviews(doc, all);
      if (p != null) QuizProgress.write(allKey, p);
    }
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => ChangeNotifierProvider.value(
          value: _ctrl,
          child: QuizScreen(
            targets: targets,
            progressKey: key,
            onAnswer: (t, grade) =>
                _ctrl.recordAnswer(t.page, t.sticker, grade),
          ),
        ),
      ),
    );
  }

  Widget _aiSidebar({VoidCallback? onClose}) {
    final doc = _ctrl.doc;
    return AiSidebar(
      batches: doc.aiQuizBatches,
      generating: _aiGenerating,
      canGenerate: _hasWeakPoints,
      onGenerate: _generateAiQuiz,
      onOpenBatch: _openAiBatch,
      onDeleteBatch: _deleteAiBatch,
      writtenBatches: doc.aiWrittenBatches,
      writtenGenerating: _writtenGenerating,
      onGenerateWritten: _generateAiWritten,
      onOpenWrittenBatch: _openAiWrittenBatch,
      onDeleteWrittenBatch: _deleteAiWrittenBatch,
      studyGuides: doc.studyGuides,
      studyGuideGenerating: _studyGuideGenerating,
      onGenerateStudyGuide: _generateStudyGuide,
      onOpenStudyGuide: _openStudyGuide,
      onDeleteStudyGuide: _deleteStudyGuide,
      chatHistory: doc.chatHistory,
      onOpenChat: _openChat,
      onClose: onClose,
    );
  }

  Future<void> _toggleAiPanel([Rect? anchor]) async {
    if (SidePanel.ai.fits(MediaQuery.sizeOf(context).width)) {
      setState(() {
        _sidebarVisible = !_sidebarVisible;
        if (_sidebarVisible) _chatVisible = false;
      });
      return;
    }
    await showAdaptiveSheet<void>(context, anchor: anchor, builder: (sheetContext) => SafeArea(
        top: false,
        child: FractionallySizedBox(
          heightFactor: 0.84,
          child: _aiSidebar(
            onClose: () => Navigator.pop(sheetContext),
          ),
        ),
      ),
    );
  }

  Future<void> _openDisplaySettings() async {
    final ctrl = _ctrl;
    final action = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        top: false,
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 2, 8, 8),
              child: Text(
                '表示と編集',
                style: Theme.of(sheetContext).textTheme.titleLarge,
              ),
            ),
            ListTile(
              leading: const Icon(Icons.visibility_off_outlined),
              title: const Text('解き直しモード'),
              subtitle: const Text('自分の書き込みとメモを隠す'),
              trailing: ctrl.redoMode ? const Icon(Icons.check) : null,
              onTap: () => Navigator.pop(sheetContext, 'redoMode'),
            ),
            ListTile(
              leading: const Icon(Icons.local_fire_department_outlined),
              title: const Text('苦手ヒートマップ'),
              subtitle: const Text('間違えが多い場所を色で表示'),
              enabled: ctrl.doc.weakCount > 0,
              trailing: ctrl.showWeakHeatmap ? const Icon(Icons.check) : null,
              onTap: ctrl.doc.weakCount > 0
                  ? () => Navigator.pop(sheetContext, 'heatmap')
                  : null,
            ),
            ListTile(
              leading: const Icon(Icons.auto_fix_high_outlined),
              title: const Text('長押しで図形を自動補正'),
              trailing:
                  ctrl.shapeCorrectionEnabled ? const Icon(Icons.check) : null,
              onTap: () => Navigator.pop(sheetContext, 'shapeCorrection'),
            ),
            const Divider(),
            ListTile(
              leading: const Icon(Icons.open_in_full),
              title: const Text('ページ周囲の拡張'),
              subtitle: Text(
                ctrl.currentPage.infiniteBoard
                    ? '無限フリーボード'
                    : ctrl.currentPage.freeboardExpansion > 0
                        ? '${(ctrl.currentPage.freeboardExpansion * 100).round()}% 拡張中'
                        : '拡張なし',
              ),
              trailing: const Icon(CupertinoIcons.chevron_forward, size: 18),
              onTap: () => Navigator.pop(sheetContext, 'freeboard'),
            ),
            ListTile(
              leading: const Icon(Icons.grid_on_outlined),
              title: const Text('背景テンプレートを変更'),
              trailing: const Icon(CupertinoIcons.chevron_forward, size: 18),
              enabled: !_backgroundChanging,
              onTap: !_backgroundChanging
                  ? () => Navigator.pop(sheetContext, 'background')
                  : null,
            ),
            ListTile(
              leading: const Icon(Icons.restore),
              title: const Text('元のページ背景に戻す'),
              enabled: ctrl.currentPage.originalImageKey != null,
              onTap: ctrl.currentPage.originalImageKey != null
                  ? () => Navigator.pop(sheetContext, 'restoreBackground')
                  : null,
            ),
          ],
        ),
      ),
    );
    if (!mounted || action == null) return;
    switch (action) {
      case 'redoMode':
        ctrl.toggleRedoMode();
      case 'heatmap':
        ctrl.toggleWeakHeatmap();
      case 'shapeCorrection':
        ctrl.toggleShapeCorrection();
      case 'freeboard':
        await _showFreeboardSettings();
      case 'background':
        await _changeBackgroundTemplate();
      case 'restoreBackground':
        ctrl.restoreOriginalBackground(ctrl.currentPage);
    }
  }

  // ---- 上部のフローティングツールバー(自由ノートの配置、Liquid Glassの見た目) ----

  Widget _topToolbar(DocumentController ctrl) => AnimatedBuilder(
        animation: Listenable.merge([
          NoteRecorder.instance,
          PodcastService.instance,
          AssignmentService.instance,
        ]),
        builder: (context, _) => _topToolbarContent(ctrl),
      );

  /// 読み取り専用のあいだは隠す(ノートを書き換えるボタン)。
  static const _editingToolbarItems = {
    ToolbarItem.undo,
    ToolbarItem.redo,
    ToolbarItem.addPage,
    ToolbarItem.layers,
    ToolbarItem.record,
    ToolbarItem.translate,
    ToolbarItem.stickers,
    ToolbarItem.duplicate,
  };

  Widget _topToolbarContent(DocumentController ctrl) {
    return LayoutBuilder(
      builder: (context, constraints) =>
          _topToolbarBody(ctrl, constraints.maxWidth),
    );
  }

  /// バーに並べる分と、入りきらずに「その他」へ回す分を、幅から決める。
  /// 戻る・読み取り専用・その他・ページ番号は常にバーに残す。
  Widget _topToolbarBody(DocumentController ctrl, double maxWidth) {
    final doc = ctrl.doc;
    final recorder = NoteRecorder.instance;
    final recordingHere =
        recorder.recording && recorder.recordingDocId == doc.id;
    const button = 44.0;
    final hasAssignment = AssignmentService.instance.forNote(doc.id) != null;
    final fixed = 28 +
        button * 3 +
        (ctrl.readOnly ? 96 : 0) +
        (hasAssignment ? 110 : 0) +
        (_isClassical ? button : 0) +
        (ctrl.currentToc != null ? 250 : 76) +
        (maxWidth > 640 ? 120 : 40);
    var room = maxWidth - fixed;
    final shown = <ToolbarItem>[];
    for (final item in ToolbarLayout.load()) {
      if (ctrl.readOnly && _editingToolbarItems.contains(item)) continue;
      if (_toolbarSpec(ctrl, item) == null) continue;
      final width =
          button + (item == ToolbarItem.record && recordingHere ? 52 : 0);
      if (width > room) break;
      room -= width;
      shown.add(item);
    }
    final overflow = [
      for (final item in ToolbarItem.values)
        if (!shown.contains(item) &&
            (!ctrl.readOnly || !_editingToolbarItems.contains(item)))
          if (_toolbarSpec(ctrl, item) case final spec?)
            ToolbarOverflowEntry(
              icon: spec.icon,
              label: spec.label,
              selected: spec.selected,
              onTap: spec.onTap,
            ),
    ];
    return LiquidGlass(
      borderRadius: 30,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            GlassToolbarButton(
              key: const ValueKey('toolbar-back'),
              icon: LucideIcons.chevronLeft300,
              tooltip: widget.embedded ? '閉じる' : '戻る',
              onTap: (_) => widget.embedded
                  ? widget.onClose!()
                  : Navigator.maybePop(context),
            ),
            // 読み取り専用(Goodnotes): 鉛筆のボタンで切り替える。オンの間はバーの色が変わり、
            // 書き込みに関わるボタンは隠れる。
            GlassToolbarButton(
              key: const ValueKey('read-only-toggle'),
              icon: ctrl.readOnly
                  ? LucideIcons.pencilOff300
                  : LucideIcons.pencil300,
              tooltip: ctrl.readOnly ? '読み取り専用をやめる' : '読み取り専用にする',
              selected: ctrl.readOnly,
              onTap: (_) => ctrl.toggleReadOnly(),
            ),
            if (ctrl.readOnly)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: Text(
                  '読み取り専用',
                  key: const ValueKey('read-only-label'),
                  style: AppleDesign.caption(context).copyWith(
                    color: AppleDesign.tint(context),
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            for (final item in shown)
              ..._toolbarButton(ctrl, item, recordingHere),
            if (_assignmentButton(ctrl) case final assignment?) assignment,
            if (_isClassical)
              GlassToolbarButton(
                key: const ValueKey('ref-book-button'),
                icon: Icons.menu_book_outlined,
                tooltip: '参考書のページを貼る',
                onTap: (_) => _openRefBook(),
              ),
            GlassToolbarButton(
              key: const ValueKey('toolbar-more'),
              icon: LucideIcons.ellipsis300,
              tooltip: 'その他',
              onTap: (anchor) => NoteSettingsPopover.show(
                context,
                anchor: anchor,
                ctrl: ctrl,
                actions: _settingsActions(ctrl, overflow: overflow),
              ),
            ),
            Flexible(child: _pageLabel(ctrl, doc)),
          ],
        ),
      ),
    );
  }

  /// ページ番号。いまの章があれば、その題を小さく添える(タップで目次を開く)。
  Widget _pageLabel(DocumentController ctrl, StudyDocument doc) {
    final caption = AppleDesign.caption(context).copyWith(
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final chapter = ctrl.currentToc;
    final number =
        Text('${ctrl.pageIndex + 1} / ${doc.pages.length}', style: caption);
    final title = NoteTitleLabel(
      title: doc.title,
      enabled: !ctrl.readOnly,
      onRename: (value) => ctrl.setDocumentInfo(title: value, undoable: true),
    );
    if (chapter == null) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(child: title),
            const SizedBox(width: 10),
            number,
          ],
        ),
      );
    }
    final chapterLabel = Builder(
      builder: (labelContext) => Tooltip(
        message: '目次を開く',
        child: GestureDetector(
          key: const ValueKey('toc-chapter-label'),
          behavior: HitTestBehavior.opaque,
          onTap: () {
            final box = labelContext.findRenderObject() as RenderBox?;
            if (box == null) return;
            _showOutline(box.localToGlobal(Offset.zero) & box.size);
          },
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 150),
                  child: Text(chapter.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: caption.copyWith(
                          color: AppleDesign.tint(context),
                          fontWeight: FontWeight.w600)),
                ),
                Text(' · ', style: caption),
                number,
              ],
            ),
          ),
        ),
      ),
    );
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(
            child: Padding(
                padding: const EdgeInsets.only(left: 10), child: title)),
        chapterLabel,
      ],
    );
  }

  /// 学習支援の問題のノートなら、「提出」(採点待ち・点数)を出す。
  Widget? _assignmentButton(DocumentController ctrl) {
    final assignment = AssignmentService.instance.forNote(ctrl.doc.id);
    if (assignment == null) return null;
    final tint = AppleDesign.tint(context);
    if (assignment.selfGrade) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4),
        child: Tooltip(
          message: '本の解答をノートの最後に加えて、自分で丸つけする',
          child: Pressable(
            onTap: () => _showSelfGradeAnswers(ctrl, assignment),
            child: Container(
              key: const ValueKey('assignment-answers-button'),
              height: 34,
              padding: const EdgeInsets.symmetric(horizontal: 14),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: tint,
                borderRadius: BorderRadius.circular(17),
              ),
              child: const Text(
                '解答を見る',
                style:
                    TextStyle(color: Colors.white, fontWeight: FontWeight.w600),
              ),
            ),
          ),
        ),
      );
    }
    final (label, filled) = switch (assignment.status) {
      'graded' => (
          assignment.score != null && assignment.total != null
              ? '${assignment.score}/${assignment.total}'
              : '採点済み',
          false
        ),
      'submitted' => ('採点待ち', false),
      _ => ('提出', true),
    };
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: Tooltip(
        message: filled ? '解いたページを提出して採点してもらう' : assignment.statusLabel,
        child: Pressable(
          onTap: assignment.status == 'graded'
              ? null
              : () => _submitAssignment(ctrl, assignment),
          child: Container(
            height: 34,
            padding: const EdgeInsets.symmetric(horizontal: 14),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: filled ? tint : tint.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(17),
            ),
            child: Text(
              label,
              style: TextStyle(
                color: filled ? Colors.white : tint,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 自分で採点する問題: 解答のページを加えて、そこへ移る。
  Future<void> _showSelfGradeAnswers(
      DocumentController ctrl, Assignment assignment) async {
    final repo = context.read<StudyRepository>();
    final messenger = ScaffoldMessenger.of(context);
    try {
      await ctrl.flush();
      if (!mounted) return;
      final start = await withLoadingDialog(
        context,
        '解答を取り込んでいます…',
        () => AssignmentService.instance
            .showAnswersForSelfGrade(assignment, repo: repo, into: ctrl.doc),
      );
      if (!mounted) return;
      ctrl.setPageIndex(start);
      if (_hasPageClients) _jumpToPage(start);
    } catch (error) {
      messenger.showSnackBar(
          SnackBar(content: Text(userError('解答を取り込めませんでした', error))));
    }
  }

  Future<void> _submitAssignment(
      DocumentController ctrl, Assignment assignment) async {
    final again = assignment.status == 'submitted';
    final ok = await showCupertinoDialog<bool>(
      context: context,
      builder: (dialogContext) => CupertinoAlertDialog(
        title: Text(again ? '提出し直す' : '提出する'),
        content: Text(again
            ? '今のページで提出し直します。前の提出の代わりに、こちらが採点されます。'
            : '${ctrl.doc.pages.length}ページを家のサーバーに送り、採点してもらいます。'),
        actions: [
          CupertinoDialogAction(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('キャンセル'),
          ),
          CupertinoDialogAction(
            isDefaultAction: true,
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(again ? '提出し直す' : '提出'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final repo = context.read<StudyRepository>();
    final messenger = ScaffoldMessenger.of(context);
    try {
      await ctrl.flush();
      if (!mounted) return;
      await withLoadingDialog(
        context,
        '提出しています…',
        () =>
            AssignmentService.instance.submit(assignment, ctrl.doc, repo: repo),
      );
      messenger.showSnackBar(
          const SnackBar(content: Text('提出しました。採点が終わると「問題」に点数が出ます')));
    } catch (error) {
      messenger.showSnackBar(
          SnackBar(content: Text(userError('提出できませんでした', error))));
    }
  }

  /// ツールバーのボタン1つぶんの中身(バーに並べるときも、「その他」に回すときも同じもの)。
  /// 出さないとき(暗記マーカーが無いなど)はnull。
  _ToolbarSpec? _toolbarSpec(DocumentController ctrl, ToolbarItem item) {
    final doc = ctrl.doc;
    final page = ctrl.currentPage;
    final recorder = NoteRecorder.instance;
    _ToolbarSpec spec({
      void Function(Rect anchor)? onTap,
      IconData? icon,
      String? tooltip,
      bool selected = false,
      bool badge = false,
    }) =>
        _ToolbarSpec(
          icon: icon ?? item.icon,
          label: tooltip ?? item.label,
          selected: selected,
          badge: badge,
          onTap: onTap,
        );
    return switch (item) {
      ToolbarItem.overview =>
        spec(onTap: doc.pages.length > 1 ? (_) => _openOverview() : null),
      ToolbarItem.undo => spec(onTap: ctrl.canUndo ? (_) => ctrl.undo() : null),
      ToolbarItem.redo => spec(onTap: ctrl.canRedo ? (_) => ctrl.redo() : null),
      ToolbarItem.addPage => spec(onTap: _showAddPagePopover),
      ToolbarItem.layers => spec(
          onTap: (anchor) =>
              LayersPopover.show(context, anchor: anchor, ctrl: ctrl),
        ),
      ToolbarItem.search =>
        spec(selected: _searchVisible, onTap: _toggleSearch),
      ToolbarItem.record => spec(
          icon: recorder.recording ? LucideIcons.square300 : null,
          tooltip: recorder.recording ? '録音を止める' : null,
          selected: recorder.recording,
          badge: recorder.recording,
          onTap: (_) => _toggleRecording(),
        ),
      ToolbarItem.recordings => spec(
          onTap: (anchor) => RecordingsPopover.show(
            context,
            anchor: anchor,
            docId: doc.id,
            onOpenPage: _goToPage,
            noteTitle: doc.title,
            onAddToNote: _addTextPages,
          ),
        ),
      ToolbarItem.present => spec(onTap: (_) => _togglePresentation()),
      ToolbarItem.translate => spec(onTap: (_) => _translatePage()),
      ToolbarItem.podcast => spec(
          badge: PodcastService.instance
              .jobsFor(doc.id)
              .any((job) => !job.finished),
          onTap: (_) => _openPodcast(),
        ),
      ToolbarItem.outline => spec(onTap: _showOutline),
      ToolbarItem.duplicate => spec(
          selected: _duplicateIndex != null,
          onTap: (_) => _toggleDuplicateReading(),
        ),
      ToolbarItem.study =>
        spec(onTap: doc.stickerCount > 0 ? (_) => _startQuiz() : null),
      ToolbarItem.stickers => page.stickers.isEmpty
          ? null
          : spec(
              icon: ctrl.stickersHidden(page)
                  ? LucideIcons.eyeOff300
                  : LucideIcons.eye300,
              tooltip:
                  ctrl.stickersHidden(page) ? '暗記マーカーをすべて表示' : '暗記マーカーをすべて隠す',
              selected: ctrl.stickersHidden(page),
              onTap: (_) =>
                  ctrl.setStickersHidden(page, !ctrl.stickersHidden(page)),
            ),
      ToolbarItem.ai =>
        spec(selected: _sidebarVisible, onTap: _toggleAiPanel),
      ToolbarItem.share => spec(onTap: _showExportPopover),
      ToolbarItem.bookmark => spec(
          icon: ctrl.isBookmarked(page)
              ? LucideIcons.bookmarkCheck300
              : LucideIcons.bookmark300,
          tooltip: ctrl.isBookmarked(page) ? 'しおりを外す' : 'このページにしおりを付ける',
          selected: ctrl.isBookmarked(page),
          onTap: (_) => ctrl.toggleBookmark(page),
        ),
    };
  }

  /// 「ツールバーのカスタマイズ」で選んだボタン。
  List<Widget> _toolbarButton(
    DocumentController ctrl,
    ToolbarItem item,
    bool recordingHere,
  ) {
    final spec = _toolbarSpec(ctrl, item);
    if (spec == null) return const [];
    final recorder = NoteRecorder.instance;
    return [
      GlassToolbarButton(
        key: ValueKey('toolbar-${item.name}'),
        icon: spec.icon,
        tooltip: spec.label,
        selected: spec.selected,
        badge: spec.badge,
        onTap: spec.onTap,
      ),
      if (item == ToolbarItem.record && recordingHere)
        Padding(
          padding: const EdgeInsets.only(right: 4),
          child: ValueListenableBuilder<int>(
            valueListenable: recorder.secondTick,
            builder: (context, _, __) => Text(
              NoteRecorder.format(recorder.elapsed),
              style: const TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: Color(0xFFFF3B30),
                fontFeatures: [FontFeature.tabularFigures()],
              ),
            ),
          ),
        ),
    ];
  }

  // ---- プレゼンテーション・複製して読む・翻訳・アウトライン ----

  /// プレゼンテーション中か(ツールを隠し、ペンはレーザーポインターになる)。
  bool _presenting = false;
  EditorTool? _toolBeforePresenting;

  /// 「複製して読む」で右側に開いているページ(nullなら閉じている)。
  int? _duplicateIndex;

  /// 見開きの2ページを1枚として拡大縮小するためのズーム。
  final SharedCanvasZoom _spreadZoom = SharedCanvasZoom();
  int? _spreadZoomStart;

  void _togglePresentation() {
    setState(() {
      _presenting = !_presenting;
      if (_presenting) {
        _toolBeforePresenting = _ctrl.tool;
        _searchVisible = false;
        _sidebarVisible = false;
        _chatVisible = false;
        final laser = _ctrl.penCase.indexWhere((s) => s.type == PenType.laser);
        if (laser >= 0) {
          _ctrl.selectPenSlot(laser);
        } else {
          _ctrl.setTool(EditorTool.laser);
        }
      } else {
        _ctrl.setTool(DocumentController.sanitizeTool(
            _toolBeforePresenting ?? EditorTool.pen));
      }
    });
  }

  Widget _presentationControls(DocumentController ctrl) => LiquidGlass(
        borderRadius: 28,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              GlassToolbarButton(
                icon: LucideIcons.chevronLeft300,
                tooltip: '前のページ',
                onTap: ctrl.pageIndex > 0
                    ? (_) => _goToPage(ctrl.pageIndex - 1)
                    : null,
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: Text('${ctrl.pageIndex + 1} / ${ctrl.doc.pages.length}',
                    style: AppleDesign.caption(context)),
              ),
              GlassToolbarButton(
                icon: LucideIcons.chevronRight300,
                tooltip: '次のページ',
                onTap: ctrl.pageIndex < ctrl.doc.pages.length - 1
                    ? (_) => _goToPage(ctrl.pageIndex + 1)
                    : null,
              ),
              const SizedBox(width: 6),
              TextButton(
                onPressed: _togglePresentation,
                child: const Text('終了'),
              ),
            ],
          ),
        ),
      );

  /// この幅より狭い画面(iPhoneなど)ではスプリットスクリーンを出さない。
  static final double _splitMinWidth = SidePanel.split.minWidth;

  /// アプリ内スプリットスクリーン: 別のノートを選んで右に並べる/閉じる。
  Future<void> _toggleSplitScreen() async {
    if (_splitDoc != null) {
      setState(() => _splitDoc = null);
      return;
    }
    final picked = await _pickSplitNote();
    if (picked != null && mounted) setState(() => _splitDoc = picked);
  }

  Future<StudyDocument?> _pickSplitNote() async {
    final docs = (await context.read<StudyRepository>().watchAll().first)
        .where((d) => !d.trashed && d.id != _ctrl.doc.id)
        .toList();
    if (!mounted) return null;
    var query = '';
    return showAdaptiveSheet<StudyDocument>(context, builder: (sheetContext) => StatefulBuilder(
        builder: (sheetContext, setSheetState) {
          final q = query.trim().toLowerCase();
          final shown = [
            for (final d in docs)
              if (q.isEmpty ||
                  '${d.title} ${d.subject} ${d.group}'
                      .toLowerCase()
                      .contains(q))
                d,
          ];
          return SizedBox(
            height: MediaQuery.sizeOf(sheetContext).height * 0.7,
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
                  child: Text('右に並べるノート',
                      style: Theme.of(sheetContext).textTheme.titleMedium),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: TextField(
                    autofocus: false,
                    decoration: const InputDecoration(
                      prefixIcon: Icon(Icons.search),
                      hintText: 'ノートを検索',
                    ),
                    onChanged: (v) => setSheetState(() => query = v),
                  ),
                ),
                Expanded(
                  child: ListView.builder(
                    itemCount: shown.length,
                    itemBuilder: (_, i) {
                      final d = shown[i];
                      return ListTile(
                        leading: const Icon(LucideIcons.notebook300),
                        title: Text(d.title.isEmpty ? '(無題)' : d.title,
                            maxLines: 1, overflow: TextOverflow.ellipsis),
                        subtitle: Text(
                          [
                            if (d.group.isNotEmpty) d.group,
                            if (d.subject.isNotEmpty) d.subject,
                            '${d.pages.length}ページ',
                          ].join('  ·  '),
                          maxLines: 1,
                        ),
                        onTap: () => Navigator.pop(sheetContext, d),
                      );
                    },
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  void _toggleDuplicateReading() {
    setState(() {
      _duplicateIndex = _duplicateIndex == null ? _ctrl.pageIndex : null;
    });
  }

  /// 同じノートの別のページを、右側に並べて読む(書き込みもできる)。
  Widget _duplicatePane(DocumentController ctrl) {
    final pages = ctrl.doc.pages;
    final index = _duplicateIndex!.clamp(0, pages.length - 1);
    void go(int next) {
      if (next < 0 || next >= pages.length) return;
      setState(() => _duplicateIndex = next);
    }

    return Stack(
      children: [
        Positioned.fill(
          child: _canvasFor(
            ctrl,
            pages[index],
            onPageSwipe: (direction) => go(index + direction),
          ),
        ),
        Positioned(
          top: MediaQuery.paddingOf(context).top + 10,
          left: 0,
          right: 0,
          child: Center(
            child: LiquidGlass(
              borderRadius: 26,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    GlassToolbarButton(
                      icon: LucideIcons.chevronLeft300,
                      tooltip: '前のページ',
                      onTap: index > 0 ? (_) => go(index - 1) : null,
                    ),
                    Text('${index + 1} / ${pages.length}',
                        style: AppleDesign.caption(context)),
                    GlassToolbarButton(
                      icon: LucideIcons.chevronRight300,
                      tooltip: '次のページ',
                      onTap: index < pages.length - 1
                          ? (_) => go(index + 1)
                          : null,
                    ),
                    GlassToolbarButton(
                      icon: LucideIcons.x300,
                      tooltip: '複製して読むを閉じる',
                      onTap: (_) => setState(() => _duplicateIndex = null),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Future<void> _showGestureSettings() => showAdaptiveSheet<void>(context, builder: (sheetContext) => AnimatedBuilder(
          animation: _ctrl,
          builder: (context, _) => SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(4, 0, 4, 12),
                    child: Text('ジェスチャの設定',
                        style: AppleDesign.heading(context)
                            .copyWith(fontSize: 20)),
                  ),
                  GlassGroup(children: [
                    GlassRow(
                      icon: LucideIcons.undo2300,
                      label: '2本指でタップして元に戻す',
                      toggle: _ctrl.writingFlag('gesture2Undo', fallback: true),
                      onToggle: (v) => _ctrl.setWritingFlag('gesture2Undo', v),
                    ),
                    GlassRow(
                      icon: LucideIcons.redo2300,
                      label: '3本指でタップしてやり直す',
                      toggle: _ctrl.writingFlag('gesture3Redo', fallback: true),
                      onToggle: (v) => _ctrl.setWritingFlag('gesture3Redo', v),
                    ),
                    GlassRow(
                      icon: LucideIcons.galleryHorizontal300,
                      label: '指でスワイプしてページをめくる',
                      subtitle: 'Apple Pencilで書いているときの1本指スワイプ',
                      toggle:
                          _ctrl.writingFlag('gestureSwipePage', fallback: true),
                      onToggle: (v) =>
                          _ctrl.setWritingFlag('gestureSwipePage', v),
                    ),
                  ]),
                ],
              ),
            ),
          ),
        ),
      );

  Future<void> _openPodcast() {
    final repo = context.read<StudyRepository>();
    final doc = _ctrl.doc;
    return PodcastSheet.show(
      context,
      docId: doc.id,
      title: doc.title,
      pageCount: doc.pages.length,
      currentPage: _ctrl.pageIndex,
      loadPages: (all) async {
        final pages = all ? doc.pages.take(30).toList() : [_ctrl.currentPage];
        return [
          for (final page in pages)
            if (await repo.ensureImageBytes(page.imageKey) case final bytes?)
              bytes,
        ];
      },
    );
  }

  Future<void> _translatePage() async {
    final page = _ctrl.currentPage;
    final repo = context.read<StudyRepository>();
    final ocr = PageTextLayoutService.instance.cached(page)?.fullText ??
        page.extractedText ??
        '';
    await TranslationSheet.show(
      context,
      title: '${_ctrl.pageIndex + 1}ページを翻訳',
      initialTarget: TranslationSheet.targetFor(ocr),
      translate: (to) async {
        final bytes = await repo.ensureImageBytes(page.imageKey);
        if (bytes == null) throw StateError('ページ画像を読み込めませんでした');
        return ClaudeService().translatePage(bytes, to: to, ocrText: ocr);
      },
    );
  }

  /// 目次(自動の章+しおり)。iPhone は下からのシート、iPad・Mac はポップオーバー。
  Future<void> _showOutline(Rect anchor) => TocPanel.isNarrow(context)
      ? TocPanel.showSheet(
          context,
          ctrl: _ctrl,
          coordinator: _toc,
          onOpenPage: _goToPage,
          onAddCurrent: _addOutlineForCurrentPage,
        )
      : TocPanel.showPopover(
          context,
          anchor: anchor,
          ctrl: _ctrl,
          coordinator: _toc,
          onOpenPage: _goToPage,
          onAddCurrent: _addOutlineForCurrentPage,
        );

  Future<void> _addOutlineForCurrentPage() async {
    final controller = TextEditingController(text: '${_ctrl.pageIndex + 1}ページ');
    final title = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('アウトラインにページを追加'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(labelText: '見出し'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('キャンセル'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, controller.text),
            child: const Text('追加'),
          ),
        ],
      ),
    );
    _disposeAfterDialogCloses([controller]);
    if (title == null || title.trim().isEmpty || !mounted) return;
    _ctrl.addOutline(_ctrl.currentPage, title.trim());
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('「${title.trim()}」をアウトラインに追加しました')),
    );
  }

  /// 要約などの文章を、ノートの最後にページとして加える。
  Future<void> _addTextPages(String title, String markdown) async {
    final images = await ImportService()
        .textPages(plainFromMarkdown(markdown), title: title);
    await _ctrl.addPages(images);
  }

  Future<void> _toggleRecording() async {
    final recorder = NoteRecorder.instance;
    if (recorder.recording) {
      final saved = await recorder.stop();
      if (!mounted || saved == null) return;
      final insights = RecordingInsights.instance;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('録音を保存しました(${NoteRecorder.format(saved.duration)})'
            '${insights.auto ? '。文字起こしと要約を始めます' : ''}'),
      ));
      unawaited(insights.onRecordingSaved(saved, noteTitle: _ctrl.doc.title));
      return;
    }
    try {
      final started = await recorder.start(
        docId: _ctrl.doc.id,
        pageIndex: _ctrl.pageIndex,
      );
      if (!started && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('マイクを使えません。設定アプリでマイクの使用を許可してください'),
        ));
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(userError('録音を始められませんでした', error))),
        );
      }
    }
  }

  Future<void> _toggleSearch([Rect? anchor]) async {
    if (SidePanel.search.fits(MediaQuery.sizeOf(context).width)) {
      setState(() {
        _searchVisible = !_searchVisible;
        if (_searchVisible) {
          _sidebarVisible = false;
          _chatVisible = false;
        }
      });
      if (!_searchVisible) _ctrl.setSearchQuery('');
      return;
    }
    await showAdaptiveSheet<void>(context, anchor: anchor, builder: (sheetContext) => FractionallySizedBox(
        heightFactor: 0.8,
        child: NoteSearchPanel(
          ctrl: _ctrl,
          onClose: () => Navigator.pop(sheetContext),
          onOpenPage: (index) {
            Navigator.pop(sheetContext);
            _goToPage(index);
          },
        ),
      ),
    );
  }

  void _goToPage(int index) {
    _ctrl.setPageIndex(index);
    _syncPageView();
  }

  /// 「ページへ移動」(⌥⌘G・「…」メニュー): ページ番号を入力して移動する。
  Future<void> _showGoToPage() async {
    final index = await showGoToPageDialog(
      context,
      pageCount: _ctrl.doc.pages.length,
      currentIndex: _ctrl.pageIndex,
    );
    if (index != null && mounted) _goToPage(index);
  }

  // ---- ロック ----

  final TextEditingController _unlockInput = TextEditingController();
  StreamSubscription<PodcastJob>? _podcastSub;
  String? _unlockError;

  Widget _lockScreen() {
    void tryUnlock() {
      if (NoteLock.unlock(widget.doc.id, _unlockInput.text)) {
        _unlockInput.clear();
        setState(() => _unlockError = null);
      } else {
        setState(() => _unlockError = 'パスコードが違います');
      }
    }

    return Scaffold(
      backgroundColor: AppleDesign.background(context),
      body: SafeArea(
        child: Stack(
          children: [
            Positioned(
              top: 8,
              left: 8,
              child: GlassToolbarButton(
                icon: LucideIcons.chevronLeft300,
                tooltip: widget.embedded ? '閉じる' : '戻る',
                onTap: (_) => widget.embedded
                    ? widget.onClose!()
                    : Navigator.maybePop(context),
              ),
            ),
            Center(
              child: SizedBox(
                width: 340,
                child: LiquidGlass(
                  padding: const EdgeInsets.fromLTRB(24, 28, 24, 24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(LucideIcons.lock300,
                          size: 40, color: AppleDesign.label(context)),
                      const SizedBox(height: 12),
                      Text(widget.doc.title,
                          textAlign: TextAlign.center,
                          style: AppleDesign.heading(context)
                              .copyWith(fontSize: 20)),
                      const SizedBox(height: 4),
                      Text('このノートはロックされています',
                          style: AppleDesign.caption(context)),
                      const SizedBox(height: 20),
                      TextField(
                        controller: _unlockInput,
                        autofocus: true,
                        obscureText: true,
                        keyboardType: TextInputType.number,
                        textAlign: TextAlign.center,
                        onSubmitted: (_) => tryUnlock(),
                        decoration: InputDecoration(
                          hintText: 'パスコード',
                          errorText: _unlockError,
                        ),
                      ),
                      const SizedBox(height: 16),
                      SizedBox(
                        width: double.infinity,
                        child: FilledButton(
                          onPressed: tryUnlock,
                          child: const Text('ロックを解除'),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _toggleLock() async {
    final id = _ctrl.doc.id;
    if (NoteLock.isLocked(id)) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('ロックを解除'),
          content: const Text('このノートのパスコードロックを外しますか?'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('キャンセル'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('解除'),
            ),
          ],
        ),
      );
      if (ok == true) {
        NoteLock.removeLock(id);
        setState(() {});
      }
      return;
    }
    final first = TextEditingController();
    final second = TextEditingController();
    String? error;
    final passcode = await showDialog<String>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('ロックを追加'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text('ノートを開くときにパスコードを求めます。この端末だけの設定です。'),
              const SizedBox(height: 12),
              TextField(
                controller: first,
                autofocus: true,
                obscureText: true,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(labelText: 'パスコード(4桁以上)'),
              ),
              TextField(
                controller: second,
                obscureText: true,
                keyboardType: TextInputType.number,
                decoration: InputDecoration(
                  labelText: 'もう一度入力',
                  errorText: error,
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('キャンセル'),
            ),
            FilledButton(
              onPressed: () {
                if (first.text.length < 4) {
                  setDialogState(() => error = '4桁以上にしてください');
                } else if (first.text != second.text) {
                  setDialogState(() => error = '入力が一致しません');
                } else {
                  Navigator.pop(dialogContext, first.text);
                }
              },
              child: const Text('ロック'),
            ),
          ],
        ),
      ),
    );
    _disposeAfterDialogCloses([first, second]);
    if (passcode == null || !mounted) return;
    NoteLock.setPasscode(id, passcode);
    setState(() {});
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('ロックしました。次に開くときからパスコードが必要です')),
    );
  }

  // ---- 履歴バージョン ----

  Future<void> _saveVersion() async {
    await VersionHistory.save(_ctrl.doc, '手動で保存');
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('現在のノートを履歴バージョンに保存しました')),
    );
  }

  Future<void> _showVersions() async {
    final versions = await VersionHistory.list(_ctrl.doc.id);
    if (!mounted) return;
    String date(DateTime d) => '${d.year}/${d.month}/${d.day} '
        '${d.hour}:${d.minute.toString().padLeft(2, '0')}';
    final chosen = await showAdaptiveSheet<NoteVersion>(context, builder: (sheetContext) => SafeArea(
        top: false,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(sheetContext).height * 0.7,
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('履歴バージョンを復元',
                    style: AppleDesign.heading(sheetContext)
                        .copyWith(fontSize: 20)),
                const SizedBox(height: 4),
                Text('1日1回の自動保存と、手動で保存したものが残ります(最大20件)。',
                    style: AppleDesign.caption(sheetContext)),
                const SizedBox(height: 12),
                if (versions.isEmpty)
                  Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text('まだ保存されたバージョンはありません',
                        textAlign: TextAlign.center,
                        style: AppleDesign.caption(sheetContext)),
                  )
                else
                  Flexible(
                    child: SingleChildScrollView(
                      child: GlassGroup(children: [
                        for (final v in versions)
                          GlassRow(
                            icon: LucideIcons.history300,
                            label: date(v.savedAt),
                            subtitle: '${v.label} ・ ${v.pageCount}ページ',
                            chevron: true,
                            onTap: () => Navigator.pop(sheetContext, v),
                          ),
                      ]),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
    if (chosen == null || !mounted) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('このバージョンに戻しますか?'),
        content: Text('${date(chosen.savedAt)} の状態に戻します。'
            '今の状態は「復元前」として履歴に残すので、あとから戻せます。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('キャンセル'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('復元'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    await VersionHistory.save(_ctrl.doc, '復元前');
    _ctrl.restoreVersion(chosen);
    _syncPageView();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('${date(chosen.savedAt)} の状態に戻しました')),
    );
  }

  // ---- ノートのタブ ----

  bool get _tabsEnabled => _ctrl.writingFlag('tabsVisible', fallback: true);

  /// 広い画面では、画面上端に開いているノートのタブを並べる。
  Widget _withTabs(DocumentController ctrl, bool phoneLayout, Widget body) {
    if (phoneLayout || !_tabsEnabled || _presenting) return body;
    final activeDoc = ctrl.doc;
    // ライブラリの変更(ほかのノートの保存・同期)のたびに画面全体を作り直さないよう、
    // タブに出すノートが変わったときだけ、タブの帯を作り直す(本体はchildで使い回す)。
    return Selector<LibraryProvider, int>(
      selector: (_, library) => Object.hashAll([
        for (final id in NoteTabs.load())
          if (id == activeDoc.id)
            activeDoc.id
          else
            for (final d in library.documents.where((d) => d.id == id))
              identityHashCode(d),
      ]),
      builder: (context, _, child) {
        final library = context.read<LibraryProvider>();
        final tabs = [
          for (final id in NoteTabs.load())
            if (id == activeDoc.id)
              activeDoc
            else
              ...library.documents.where((d) => d.id == id),
        ];
        // タブが1つだけのときは帯を出さない(Goodnotesと同じ)。本体は同じ位置に置いたままにして、
        // タブが増減しても作り直さない。
        final showBar = tabs.length > 1;
        return Column(
          children: [
            if (showBar)
              SafeArea(
                bottom: false,
                child: NoteTabBar(
                  tabs: tabs,
                  activeId: activeDoc.id,
                  onSelect: _switchToNote,
                  onClose: _closeTab,
                  onReorder: (doc, to) {
                    NoteTabs.move(doc.id, to > tabs.indexOf(doc) ? to - 1 : to);
                    setState(() {});
                  },
                  onOpenInNewWindow: (doc) =>
                      AppWindows.openWindow(documentId: doc.id),
                  onCloseOthers: (keep) {
                    for (final other in tabs) {
                      if (other.id != keep.id) NoteTabs.close(other.id);
                    }
                    if (keep.id != _ctrl.doc.id) {
                      _switchToNote(keep);
                    } else {
                      setState(() {});
                    }
                  },
                ),
              )
            else
              const SizedBox.shrink(),
            Expanded(
              child: MediaQuery.removePadding(
                context: context,
                removeTop: showBar,
                child: child!,
              ),
            ),
          ],
        );
      },
      child: body,
    );
  }

  void _switchToNote(StudyDocument doc) {
    Navigator.of(context).pushReplacement(PageRouteBuilder<void>(
      pageBuilder: (_, __, ___) => DocumentScreen(doc: doc),
      transitionDuration: const Duration(milliseconds: 120),
      transitionsBuilder: (_, animation, __, child) =>
          FadeTransition(opacity: animation, child: child),
    ));
  }

  void _closeTab(StudyDocument doc) {
    final remaining = NoteTabs.close(doc.id);
    if (doc.id != _ctrl.doc.id) {
      setState(() {});
      return;
    }
    final library = context.read<LibraryProvider>();
    for (final id in remaining.reversed) {
      final next = library.documents.where((d) => d.id == id);
      if (next.isNotEmpty) {
        _switchToNote(next.first);
        return;
      }
    }
    Navigator.of(context).maybePop();
  }

  NoteSettingsActions _settingsActions(DocumentController ctrl,
          {List<ToolbarOverflowEntry> overflow = const []}) =>
      NoteSettingsActions(
        toolbarOverflow: overflow,
        export: _showExportPopover,
        changeTemplate: _changeBackgroundTemplate,
        addPage: _showAddPagePopover,
        copyPage: _copyPage,
        rotatePage: _rotatePage,
        freeboard: _showFreeboardSettings,
        deletePage: _deletePage,
        pageTurn: (anchor) {
          PageTurnSettings.show(context, ctrl: ctrl, anchor: anchor)
              .then((_) => _syncPageView());
        },
        basicInfo: _showBasicInfo,
        aiAssistantVisible: _sidebarVisible,
        setAiAssistantVisible: (value) =>
            setState(() => _sidebarVisible = value),
        restoreBackground: ctrl.currentPage.originalImageKey != null
            ? () => ctrl.restoreOriginalBackground(ctrl.currentPage)
            : null,
        takePhoto: _import.cameraAvailable ? _addPhotoToCurrentPage : null,
        vocabulary: _openVocabulary,
        questions: _openQuestions,
        aiMarkers: _suggestStickerLocations,
        addImage: _addImageToCurrentPage,
        secretaryVisible: SecretaryDock.instance.enabled,
        setSecretaryVisible: (value) => SecretaryDock.instance.enabled = value,
        lock: _toggleLock,
        lockLabel: NoteLock.isLocked(ctrl.doc.id) ? 'ロックを解除' : 'ロックを追加',
        saveVersion: _saveVersion,
        restoreVersion: _showVersions,
        addOutline: _addOutlineForCurrentPage,
        customizeToolbar: () async {
          await ToolbarCustomizeSheet.show(context);
          if (mounted) setState(() {});
        },
        duplicateReading: _toggleDuplicateReading,
        duplicateReadingOn: _duplicateIndex != null,
        splitScreen:
            widget.embedded || MediaQuery.sizeOf(context).width < _splitMinWidth
                ? null
                : _toggleSplitScreen,
        splitScreenOn: _splitDoc != null,
        classQuestion: () async {
          final ok = await showClassQuestionSheet(context,
              subject: _ctrl.doc.subject,
              noteId: _ctrl.doc.id,
              page: _ctrl.pageIndex,
              noteTitle: _ctrl.doc.title);
          if (ok && mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('記録しました。明日の予定で振り返りのタスクになります')));
          }
        },
        gestures: _showGestureSettings,
        podcast: _openPodcast,
        tabsVisible: _tabsEnabled,
        setTabsVisible: (value) => _ctrl.setWritingFlag('tabsVisible', value),
      );

  bool get _vertical => _ctrl.pageTurnMode == PageTurnMode.vertical;

  bool get _hasPageClients =>
      _vertical ? _column.hasClients : _pageController.hasClients;

  void _jumpToPage(int index) {
    if (_vertical) {
      _column.pageCount = _ctrl.doc.pages.length;
      _column.jumpToPage(index);
    } else {
      _pageController.jumpToPage(index);
    }
  }

  /// プログラムからのページ移動(アニメーション)の最中の数。途中のページを
  /// 通り過ぎるたびに設定の保存・画面の作り直しをしないよう、終わってから位置を決める。
  int _pageAnimations = 0;
  final GlobalKey _pageViewKey = GlobalKey(debugLabel: 'documentPageView');
  bool _desyncCheckQueued = false;

  void _animateToPage(int index,
      {Duration duration = Motion.medium, Curve curve = Motion.enter}) {
    _pageAnimations++;
    final Future<void> done = _vertical
        ? _column.animateToPage(index, duration: duration, curve: curve)
        : _pageController.animateToPage(index,
            duration: duration, curve: curve);
    unawaited(done.whenComplete(() {
      _pageAnimations = math.max(0, _pageAnimations - 1);
      if (!mounted || _pageAnimations > 0) return;
      final shown = _shownPageIndex;
      if (shown != null && shown != _ctrl.pageIndex) _ctrl.setPageIndex(shown);
    }));
  }

  /// PageView/PageColumnが、ページの移動を知らせてきたとき。
  void _onShownPageChanged(int index) {
    if (_pageAnimations > 0) return; // アニメーションが終わってから決める
    _ctrl.setPageIndex(index);
  }

  /// いま画面の真ん中にあるページ(見開き・未表示はnull)。
  int? get _shownPageIndex {
    if (_ctrl.spreadView || !_hasPageClients) return null;
    return _vertical
        ? _column.currentIndex
        : _pageController.page?.round();
  }

  void _onControllerForPageSync() {
    if (_desyncCheckQueued) return;
    _desyncCheckQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _desyncCheckQueued = false;
      if (mounted) _syncPageViewIfDesynced();
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  /// コントローラのページ位置と、見えているページがずれていたら、見えているほうを合わせる
  /// (サイドバーでの削除・複製・並べ替え・回転、ページが動く取り消し/やり直しのあと、
  /// 「ページを消す」「貼り付け」などが見えていないページに効かないように)。
  void _syncPageViewIfDesynced() {
    if (_pageAnimations > 0 || _ctrl.spreadView || !_hasPageClients) return;
    final target = _ctrl.pageIndex;
    if (_vertical) {
      // 縦つなぎ: 指で触れたページが今のページになる(真ん中でなくてよい)。見えていれば合っている。
      _column.pageCount = _ctrl.doc.pages.length;
      if (pageViewDesynced(target: target, visible: _column.isPageVisible)) {
        _jumpToPage(target);
      }
    } else {
      final shown = _pageController.page?.round();
      if (pageViewDesynced(target: target, shown: shown)) _jumpToPage(target);
    }
  }

  void _syncPageView() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _hasPageClients) {
        _jumpToPage(_ctrl.pageIndex);
      }
    });
  }

  Future<void> _showAddPagePopover(Rect anchor) async {
    final page = _ctrl.currentPage;
    final style = notebookPageStyleFromName(page.backgroundTemplateStyle);
    final choice = await AddPagePopover.show(
      context,
      anchor: anchor,
      current: style == null
          ? null
          : NotebookPageTemplate(
              style: style, spacingMm: page.backgroundSpacingMm),
      scannerAvailable: _import.scannerAvailable,
    );
    if (choice == null || !mounted) return;
    List<Uint8List> images = const [];
    NotebookPageTemplate? template;
    try {
      switch (choice) {
        case AddTemplatePage(:final template):
          await _addTemplatePage(template);
          return;
        case AddPageMoreTemplates():
          template = await showNotebookTemplateSheet(context);
          if (template == null) return;
          await _addTemplatePage(template);
          return;
        case AddPageImport():
          images = await pickImages(context, _import, sheetTitle: 'インポート');
        case AddPageImage():
          images = await _import.fromGallery();
        case AddPageScan():
          images = await _import.fromScanner();
        case AddPageCamera():
          images = await _import.fromCamera();
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(userError('ページを追加できませんでした', error))),
        );
      }
      return;
    }
    if (images.isEmpty || !mounted) return;
    await withLoadingDialog<void>(
      context,
      images.length > 1 ? '${images.length}ページを追加しています…' : 'ページを追加しています…',
      () => _ctrl.addPages(images, afterCurrent: true),
    );
    _syncPageView();
  }

  bool _addingPastEnd = false;

  /// 最後のページをさらに引っ張った(はじいた)とき: 最後のページと同じ
  /// テンプレートの新しいページを足し、そこへ進む(Goodnotesと同じ。元に戻せる)。
  Future<void> _addPageAfterLast() async {
    if (_addingPastEnd || _presenting || _ctrl.readOnly) return;
    _addingPastEnd = true;
    try {
      final last = _ctrl.doc.pages.last;
      final style = notebookPageStyleFromName(last.backgroundTemplateStyle) ??
          NotebookPageStyle.blank;
      final template = NotebookPageTemplate(
        style: style,
        spacingMm:
            last.backgroundTemplateStyle == null ? 8 : last.backgroundSpacingMm,
      );
      final bytes = await _import.notebookPageBytes(
        template,
        width: last.imageWidth,
        height: last.imageHeight,
      );
      if (!mounted) return;
      await _ctrl.addPages([bytes], template: template, undoable: true);
      HapticFeedback.selectionClick();
      final index = _ctrl.pageIndex;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (_vertical) _column.pageCount = _ctrl.doc.pages.length;
        _animateToPage(index);
      });
    } finally {
      _addingPastEnd = false;
    }
  }

  Future<void> _addTemplatePage(NotebookPageTemplate template) async {
    final page = _ctrl.currentPage;
    final options = AddPageOptions.last;
    // 大きさを選んでいなければ、今のページと同じ大きさにそろえる(取り込んだプリントは標準の大きさ)。
    final sameSize = page.backgroundTemplateStyle != null;
    final chosen = options.size.pixels(landscape: options.landscape);
    final width = chosen?.$1 ?? (sameSize ? page.imageWidth : 1600.0);
    final height = chosen?.$2 ?? (sameSize ? page.imageHeight : 2263.0);
    final bytes = await _import.notebookPageBytes(
      template,
      width: width,
      height: height,
      paper: options.paper,
    );
    if (!mounted) return;
    await _ctrl.addPages(
      [bytes],
      afterCurrent: options.position == AddPagePosition.after,
      at: switch (options.position) {
        AddPagePosition.before => _ctrl.pageIndex,
        AddPagePosition.last => _ctrl.doc.pages.length,
        AddPagePosition.after => null,
      },
      template: template,
    );
    _syncPageView();
  }

  Future<void> _copyPage() async {
    final copy = await _ctrl.duplicateCurrentPage();
    if (!mounted) return;
    if (copy == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('ページをコピーできませんでした')),
      );
      return;
    }
    _syncPageView();
  }

  Future<void> _rotatePage() async {
    final page = _ctrl.currentPage;
    final bytes =
        await context.read<StudyRepository>().ensureImageBytes(page.imageKey);
    if (bytes == null || !mounted) return;
    await withLoadingDialog<void>(context, 'ページを回転しています…', () async {
      final rotated = await compute(rotateImageClockwise, bytes);
      await _ctrl.rotateCurrentPage(rotatedImage: rotated);
    });
  }

  Future<void> _addPhotoToCurrentPage() async {
    final images = await _import.fromCamera();
    if (images.isEmpty || !mounted) return;
    await _ctrl.addPages(images, afterCurrent: true);
    _syncPageView();
  }

  Future<void> _showBasicInfo() async {
    final doc = _ctrl.doc;
    final title = TextEditingController(text: doc.title);
    final subject = TextEditingController(text: doc.subject);
    String date(DateTime d) =>
        '${d.year}/${d.month}/${d.day} ${d.hour}:${d.minute.toString().padLeft(2, '0')}';
    final saved = await showCupertinoDialog<bool>(
      context: context,
      builder: (dialogContext) => CupertinoAlertDialog(
        title: const Text('基本情報'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const SizedBox(height: 12),
            CupertinoTextField(
              controller: title,
              placeholder: 'ノート名',
            ),
            const SizedBox(height: 8),
            CupertinoTextField(
              controller: subject,
              placeholder: '教科',
            ),
            const SizedBox(height: 12),
            Text(
              [
                'ページ数: ${doc.pages.length}',
                '暗記マーカー・付箋: ${doc.stickerCount}',
                '作成: ${date(doc.createdAt)}',
                '更新: ${date(doc.updatedAt)}',
              ].join('\n'),
              style: AppleDesign.caption(dialogContext),
            ),
          ],
        ),
        actions: [
          CupertinoDialogAction(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('キャンセル'),
          ),
          CupertinoDialogAction(
            isDefaultAction: true,
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    if (saved == true) {
      _ctrl.setDocumentInfo(title: title.text, subject: subject.text);
    }
    _disposeAfterDialogCloses([title, subject]);
  }

  @override
  Widget build(BuildContext context) {
    if (NoteLock.needsUnlock(widget.doc.id)) return _lockScreen();
    final split = _splitDoc;
    if (split != null && MediaQuery.sizeOf(context).width >= _splitMinWidth) {
      // アプリ内スプリットスクリーン: 左にこのノート、右に別のノート。
      // それぞれが自分のツールバー・ペンケースを持つ。
      return ColoredBox(
        color: AppleDesign.background(context),
        child: Row(
          children: [
            Expanded(child: _noteView(context)),
            VerticalDivider(width: 1, color: AppleDesign.hairline(context)),
            Expanded(
              child: DocumentScreen(
                key: ValueKey('split-${split.id}'),
                doc: split,
                onClose: () {
                  if (mounted) setState(() => _splitDoc = null);
                },
              ),
            ),
          ],
        ),
      );
    }
    return _noteView(context);
  }

  Widget _noteView(BuildContext context) {
    return ChangeNotifierProvider.value(
      value: _ctrl,
      // 手書き・消しゴム・選んだものの移動(1ページの中身だけが変わる操作)では
      // 作り直さない。ツール・ページ・設定などが変わったときだけ、枠を作り直す。
      // ページの中身は、各ページのキャンバスが自分で聞いている。
      child: ListenableBuilder(
        listenable: _ctrl.shell,
        builder: (context, _) {
          final ctrl = _ctrl;
          final doc = ctrl.doc;
          final screenWidth = MediaQuery.sizeOf(context).width;
          final phoneLayout = screenWidth < 600;
          return Listener(
              behavior: HitTestBehavior.translucent,
              onPointerDown: (_) {
                // スプリットスクリーン: 触った側のノートが Pencil の描画を受け持つ。
                DocumentController.inkFocus.value = _ctrl;
              },
              child: Scaffold(
                backgroundColor: AppleDesign.background(context),
                resizeToAvoidBottomInset: !phoneLayout,
                // iPadなどの広い画面では、上部バーの代わりにページの上へ浮かぶ
                // ツールバーを出す(自由ノートと同じ配置)。
                appBar: !phoneLayout
                    ? null
                    : AppBar(
                        toolbarHeight: 54,
                        title: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              doc.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(context).textTheme.titleSmall,
                            ),
                            Text(
                              [
                                if (doc.subject.isNotEmpty) doc.subject,
                                '${ctrl.pageIndex + 1} / ${doc.pages.length}ページ',
                              ].join('  ·  '),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(context)
                                  .textTheme
                                  .labelSmall
                                  ?.copyWith(
                                    color: Theme.of(context)
                                        .colorScheme
                                        .onSurfaceVariant,
                                    fontWeight: FontWeight.w400,
                                  ),
                            ),
                          ],
                        ),
                        actions: [
                          // 自由ノート方式: ページの付箋をまとめて隠す/表示する。
                          // 隠している間は、指でタップした付箋だけめくれる。
                          if (ctrl.currentPage.stickers.isNotEmpty)
                            IconButton(
                              tooltip: ctrl.stickersHidden(ctrl.currentPage)
                                  ? '付箋をすべて表示'
                                  : '付箋をすべて隠す',
                              isSelected: ctrl.stickersHidden(ctrl.currentPage),
                              icon: const Icon(Icons.visibility_off_outlined),
                              selectedIcon: const Icon(Icons.visibility_off),
                              onPressed: () => ctrl.setStickersHidden(
                                ctrl.currentPage,
                                !ctrl.stickersHidden(ctrl.currentPage),
                              ),
                            ),
                          if (_isClassical)
                            IconButton(
                              key: const ValueKey('ref-book-button'),
                              tooltip: '参考書のページを貼る',
                              icon: const Icon(Icons.menu_book_outlined),
                              onPressed: () => _openRefBook(),
                            ),
                          PopupMenuButton<String>(
                            onSelected: (v) {
                              if (v == 'study') _startQuiz();
                              if (v == 'overview') _openOverview();
                              if (v == 'goToPage') _showGoToPage();
                              if (v == 'vocabulary') _openVocabulary();
                              if (v == 'aiStickers') _suggestStickerLocations();
                              if (v == 'questions') _openQuestions();
                              if (v == 'layers') _showLayers();
                              if (v == 'addImage') _addImageToCurrentPage();
                              if (v == 'kobun') _openKobunGrammar();
                              if (v == 'kanbun') _openKanbunGrammar();
                              if (v == 'refBookSettings') {
                                _openRefBook(settings: true);
                              }
                              if (v == 'displaySettings') {
                                _openDisplaySettings();
                              }
                              if (v == 'export') {
                                _showExportPopover(_fallbackAnchor());
                              }
                              if (v == 'deletePage') _deletePage();
                            },
                            itemBuilder: (context) => [
                              PopupMenuItem(
                                value: 'study',
                                enabled: doc.stickerCount > 0,
                                child: const _MenuRow(
                                  icon: Icons.style_outlined,
                                  label: '暗記モード',
                                ),
                              ),
                              PopupMenuItem(
                                value: 'overview',
                                enabled: doc.pages.length > 1,
                                child: const _MenuRow(
                                  icon: CupertinoIcons.square_grid_2x2,
                                  label: 'ページ一覧',
                                ),
                              ),
                              PopupMenuItem(
                                value: 'goToPage',
                                enabled: doc.pages.length > 1,
                                child: const _MenuRow(
                                  icon: CupertinoIcons.arrow_right_square,
                                  label: 'ページへ移動(⌥⌘G)',
                                ),
                              ),
                              PopupMenuItem(
                                value: 'vocabulary',
                                child: _MenuRow(
                                  icon: Icons.menu_book_outlined,
                                  label: '単語帳 (${doc.vocabulary.length})',
                                ),
                              ),
                              PopupMenuItem(
                                value: 'aiStickers',
                                enabled: !_aiStickerSuggesting,
                                child: _MenuRow(
                                  icon: LucideIcons.highlighter300,
                                  label: _aiStickerSuggesting
                                      ? 'Claudeが暗記箇所を解析中…'
                                      : 'AIで暗記マーカーを提案',
                                ),
                              ),
                              PopupMenuItem(
                                value: 'questions',
                                child: _MenuRow(
                                  icon: Icons.help_outline,
                                  label:
                                      'あとで質問 (${doc.unresolvedQuestionCount})',
                                ),
                              ),
                              const PopupMenuItem(
                                value: 'layers',
                                child: _MenuRow(
                                  icon: Icons.layers_outlined,
                                  label: 'レイヤー',
                                ),
                              ),
                              const PopupMenuItem(
                                value: 'kobun',
                                child: _MenuRow(
                                  icon: Icons.menu_book_outlined,
                                  label: '古典文法を貼る',
                                ),
                              ),
                              const PopupMenuItem(
                                value: 'kanbun',
                                child: _MenuRow(
                                  icon: Icons.translate,
                                  label: '漢文の句形を貼る',
                                ),
                              ),
                              if (_isClassical)
                                const PopupMenuItem(
                                  value: 'refBookSettings',
                                  child: _MenuRow(
                                    icon: Icons.menu_book_outlined,
                                    label: '参考書の設定',
                                  ),
                                ),
                              const PopupMenuItem(
                                value: 'addImage',
                                child: _MenuRow(
                                  icon: Icons.add_photo_alternate_outlined,
                                  label: '現在のページに画像を追加',
                                ),
                              ),
                              const PopupMenuDivider(),
                              const PopupMenuItem(
                                value: 'displaySettings',
                                child: _MenuRow(
                                  icon: Icons.tune,
                                  label: '表示と編集',
                                ),
                              ),
                              const PopupMenuItem(
                                value: 'export',
                                child: _MenuRow(
                                  icon: CupertinoIcons.share,
                                  label: '書き出し・共有',
                                ),
                              ),
                              const PopupMenuDivider(),
                              PopupMenuItem(
                                value: 'deletePage',
                                enabled: doc.pages.length > 1,
                                child: _MenuRow(
                                  icon: CupertinoIcons.trash,
                                  label: 'このページを削除',
                                  color: doc.pages.length > 1
                                      ? Theme.of(context).colorScheme.error
                                      : null,
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                body: _withTabs(ctrl, phoneLayout, LayoutBuilder(
                  builder: (context, constraints) {
                    final inlineAi =
                        _sidebarVisible && SidePanel.ai.fits(constraints.maxWidth);
                    return Focus(
                      autofocus: true,
                      onKeyEvent: _handleKeyEvent,
                      child: Row(
                        children: [
                          if (_pageSidebarVisible &&
                              SidePanel.pageList.fits(constraints.maxWidth)) ...[
                            SizedBox(
                              width: 216,
                              child: _pageSidebar(
                                onOpen: _goToPage,
                                onClose: () =>
                                    setState(() => _pageSidebarVisible = false),
                              ),
                            ),
                            VerticalDivider(
                                width: 1, color: AppleDesign.hairline(context)),
                          ],
                          Expanded(
                            child: Column(
                              children: [
                                AnimatedSize(
                                  duration: Motion.medium,
                                  child: !_aiGenerating
                                      ? const SizedBox(width: double.infinity)
                                      : Container(
                                          width: double.infinity,
                                          color: Theme.of(context)
                                              .colorScheme
                                              .primaryContainer,
                                          padding: const EdgeInsets.symmetric(
                                              horizontal: 16, vertical: 8),
                                          child: Row(
                                            children: [
                                              const SizedBox(
                                                width: 16,
                                                height: 16,
                                                child:
                                                    CircularProgressIndicator(
                                                        strokeWidth: 2),
                                              ),
                                              const SizedBox(width: 12),
                                              Text(
                                                'AIが問題を作成中(バックグラウンド実行中)...',
                                                style: TextStyle(
                                                  color: Theme.of(context)
                                                      .colorScheme
                                                      .onPrimaryContainer,
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                ),
                                if (ctrl.redoMode)
                                  MaterialBanner(
                                    content: const Text(
                                        '解き直しモード: 自分の書き込みとメモを隠しています'),
                                    leading: const Icon(
                                        Icons.visibility_off_outlined),
                                    actions: [
                                      TextButton(
                                        onPressed: ctrl.toggleRedoMode,
                                        child: const Text('終了'),
                                      ),
                                    ],
                                  ),
                                Expanded(
                                  child: Builder(
                                    builder: (context) {
                                      final vertical = ctrl.pageTurnMode ==
                                          PageTurnMode.vertical;
                                      final pageViewCore = vertical
                                          ? PageColumn(
                                              key: const ValueKey('column'),
                                              controller: _column,
                                              pageCount: doc.pages.length,
                                              currentIndex: ctrl.pageIndex,
                                              // ページは画面の幅いっぱいで、それぞれの形のまま
                                              // 細いすき間でつながる(Goodnotesと同じ)。
                                              pageAspect: (i) {
                                                final pages = doc.pages;
                                                if (i < 0 || i >= pages.length) {
                                                  return 1;
                                                }
                                                final b =
                                                    freeboardBounds(pages[i]);
                                                return b.width <= 0
                                                    ? 1
                                                    : b.height / b.width;
                                              },
                                              // 表示ツールの指のドラッグも、キャンバスが
                                              // 受け取って動かす(横めくりと同じ経路)。
                                              panEnabled: false,
                                              onPageChanged: _onShownPageChanged,
                                              itemBuilder: (context, i) =>
                                                  _canvasFor(
                                                ctrl,
                                                doc.pages[i],
                                                swipeAxis: Axis.vertical,
                                                column: _column,
                                                onPanBy: _column.scrollBy,
                                                onPanEnd: _column.fling,
                                                onPageSwipe: (_) {},
                                              ),
                                            )
                                          : PageView.builder(
                                              key: const ValueKey('pages'),
                                              controller: _pageController,
                                              // 右とじ: 次のページは左から来る。指の向きも逆にする。
                                              reverse: ctrl.rightToLeft,
                                              // ページ合わせは指を離したときに自前で行う
                                              // (指についてくる・続けてはじける)。
                                              pageSnapping: false,
                                              physics:
                                                  const _FlingOnlyPhysics(),
                                              itemCount: doc.pages.length,
                                              onPageChanged: _onShownPageChanged,
                                              itemBuilder: (context, i) =>
                                                  _canvasFor(
                                                ctrl,
                                                doc.pages[i],
                                                swipeAxis: Axis.horizontal,
                                                onPanBy: (d) => _snap.dragBy(
                                                    ctrl.rightToLeft
                                                        ? -d.dx
                                                        : d.dx),
                                                onPanEnd: (v) => _snap.dragEnd(
                                                    ctrl.rightToLeft
                                                        ? -v.dx
                                                        : v.dx,
                                                    doc.pages.length),
                                                onPageSwipe: (d) => _snap.step(
                                                    ctrl.rightToLeft ? -d : d,
                                                    doc.pages.length),
                                              ),
                                            );
                                      // 画面の幅(スプリットビューで600ptをまたぐ)・タブの有無などで
                                      // 置く親が変わっても、ページの表示(拡大・選択・入力中の文字)を
                                      // 作り直さないよう、GlobalKeyで同じ状態のまま付け替える。
                                      final pageView = KeyedSubtree(
                                          key: _pageViewKey,
                                          child: pageViewCore);
                                      final suggestionBar =
                                          _suggestionBar(ctrl);
                                      if (phoneLayout) {
                                        return Column(
                                          children: [
                                            Expanded(
                                              child: Stack(
                                                children: [
                                                  Positioned.fill(
                                                      child: pageView),
                                                  if (suggestionBar != null)
                                                    Positioned(
                                                      top: 8,
                                                      left: 8,
                                                      right: 8,
                                                      child: Center(
                                                        child: FittedBox(
                                                          fit: BoxFit.scaleDown,
                                                          child: suggestionBar,
                                                        ),
                                                      ),
                                                    ),
                                                ],
                                              ),
                                            ),
                                            _toolbar(ctrl),
                                          ],
                                        );
                                      }
                                      final mainView = ctrl.spreadView
                                          ? _spreadView(ctrl)
                                          : pageView;
                                      if (_presenting) {
                                        return Stack(
                                          children: [
                                            Positioned.fill(child: mainView),
                                            Positioned(
                                              bottom: 16,
                                              left: 0,
                                              right: 0,
                                              child: Center(
                                                child:
                                                    _presentationControls(ctrl),
                                              ),
                                            ),
                                          ],
                                        );
                                      }
                                      return Stack(
                                        children: [
                                          // ページは上の浮かぶツールバーの下から始める
                                          // (ツールバーとページの上端が重ならない)。
                                          Positioned.fill(
                                            top: MediaQuery.paddingOf(context)
                                                    .top +
                                                66,
                                            child: _duplicateIndex == null
                                                ? mainView
                                                : Row(
                                                    children: [
                                                      Expanded(child: mainView),
                                                      VerticalDivider(
                                                        width: 1,
                                                        color: AppleDesign
                                                            .hairline(context),
                                                      ),
                                                      Expanded(
                                                        child: _duplicatePane(
                                                            ctrl),
                                                      ),
                                                    ],
                                                  ),
                                          ),
                                          if (suggestionBar != null)
                                            Positioned(
                                              top: MediaQuery.paddingOf(context)
                                                      .top +
                                                  70,
                                              left: ctrl.railOnLeft
                                                  ? PenCaseRail.width + 24
                                                  : 12,
                                              right: ctrl.railOnLeft
                                                  ? 12
                                                  : PenCaseRail.width + 24,
                                              child:
                                                  Center(child: suggestionBar),
                                            ),
                                          Positioned(
                                            left: ctrl.railOnLeft
                                                ? PenCaseRail.width + 20
                                                : 0,
                                            right: ctrl.railOnLeft
                                                ? 0
                                                : PenCaseRail.width + 20,
                                            bottom: 4,
                                            child: _toolbar(ctrl,
                                                penCaseRail: true),
                                          ),
                                          // 自由ノートと同じく、ペンケースは端の縦レール
                                          // (設定の「サイドバーの位置」で左右を選べる)。
                                          Positioned(
                                            right: ctrl.railOnLeft ? null : 12,
                                            left: ctrl.railOnLeft ? 12 : null,
                                            top: MediaQuery.paddingOf(context)
                                                    .top +
                                                72,
                                            bottom: 12,
                                            child: Center(
                                              child: ctrl.readOnly
                                                  ? const SizedBox.shrink()
                                                  : PenCaseRail(
                                                      ctrl: ctrl,
                                                      onOpenVocabulary:
                                                          _openVocabulary,
                                                      onPickImage:
                                                          _onImageToolPressed,
                                                    ),
                                            ),
                                          ),
                                          // 選んでいるペンの色・太さのプリセット(レールのすぐ内側)。
                                          if (!ctrl.readOnly)
                                            Positioned(
                                              right: ctrl.railOnLeft
                                                  ? null
                                                  : PenCaseRail.width + 20,
                                              left: ctrl.railOnLeft
                                                  ? PenCaseRail.width + 20
                                                  : null,
                                              top: MediaQuery.paddingOf(context)
                                                      .top +
                                                  72,
                                              bottom: 12,
                                              child: Center(
                                                child: PenPresetStrip(
                                                  ctrl: ctrl,
                                                  railOnLeft: ctrl.railOnLeft,
                                                ),
                                              ),
                                            ),
                                          Positioned(
                                            bottom: 20,
                                            right: ctrl.railOnLeft
                                                ? 16
                                                : PenCaseRail.width + 28,
                                            child: ListenableBuilder(
                                              listenable:
                                                  SecretaryDock.instance,
                                              // 秘書はアプリの根元の1つ。ここは場所だけ空ける。
                                              builder: (context, _) =>
                                                  FlightDock(
                                                showSecretary: SecretaryDock
                                                    .instance.enabled,
                                                secretarySlot: true,
                                              ),
                                            ),
                                          ),
                                          Positioned(
                                            top: MediaQuery.paddingOf(context)
                                                    .top +
                                                10,
                                            left: ctrl.railOnLeft
                                                ? PenCaseRail.width + 24
                                                : 12,
                                            right: ctrl.railOnLeft
                                                ? 12
                                                : PenCaseRail.width + 24,
                                            child: Align(
                                              alignment: Alignment.topLeft,
                                              child: _topToolbar(ctrl),
                                            ),
                                          ),
                                        ],
                                      );
                                    },
                                  ),
                                ),
                              ],
                            ),
                          ),
                          if (_searchVisible &&
                              !_chatVisible &&
                              SidePanel.search.fits(constraints.maxWidth)) ...[
                            VerticalDivider(
                                width: 1, color: AppleDesign.hairline(context)),
                            SizedBox(
                              width: 330,
                              child: NoteSearchPanel(
                                ctrl: ctrl,
                                onClose: () =>
                                    setState(() => _searchVisible = false),
                                onOpenPage: _goToPage,
                              ),
                            ),
                          ],
                          if (_chatVisible &&
                              constraints.maxWidth >= _chatPanelMinWidth) ...[
                            VerticalDivider(
                                width: 1, color: AppleDesign.hairline(context)),
                            SizedBox(
                              width: (constraints.maxWidth * 0.32)
                                  .clamp(300.0, 400.0),
                              child: _chatView(context.read<StudyRepository>(),
                                  onClose: () =>
                                      setState(() => _chatVisible = false)),
                            ),
                          ] else if (inlineAi && !_searchVisible) ...[
                            const VerticalDivider(width: 1),
                            SizedBox(
                              width: (constraints.maxWidth * 0.29)
                                  .clamp(330.0, 390.0),
                              child: _aiSidebar(
                                onClose: () =>
                                    setState(() => _sidebarVisible = false),
                              ),
                            ),
                          ],
                        ],
                      ),
                    );
                  },
                )),
              ));
        },
      ),
    );
  }

  /// ページ一覧(サムネイル)。iPad・Macではページの左にサイドバーとして出し(もう一度で閉じる)、
  /// 狭い画面(iPhone)では下からのシートに出す。
  Future<void> _openOverview() async {
    if (SidePanel.pageList.fits(MediaQuery.sizeOf(context).width)) {
      setState(() => _pageSidebarVisible = !_pageSidebarVisible);
      return;
    }
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (sheetContext) => FractionallySizedBox(
        heightFactor: 0.9,
        child: _pageSidebar(
            onOpen: (index) {
              Navigator.pop(sheetContext);
              _goToPage(index);
            },
            onClose: () => Navigator.pop(sheetContext)),
      ),
    );
  }

  Widget _pageSidebar({
    required void Function(int index) onOpen,
    required VoidCallback onClose,
  }) =>
      PageSidebar(
        ctrl: _ctrl,
        onOpenPage: onOpen,
        onClose: onClose,
        onInsertBlankPage: _insertBlankPageAt,
        onRotatePage: _rotatePageAt,
        onAddPage: _showAddPagePopover,
      );

  /// サイドバーの「前に追加・後ろに追加」: そのページと同じ大きさ・用紙の白紙を[at]に入れる。
  Future<void> _insertBlankPageAt(int at) async {
    final neighbor =
        _ctrl.doc.pages[(at - 1).clamp(0, _ctrl.doc.pages.length - 1)];
    final style = notebookPageStyleFromName(neighbor.backgroundTemplateStyle) ??
        NotebookPageStyle.blank;
    final template = NotebookPageTemplate(
        style: style, spacingMm: neighbor.backgroundSpacingMm);
    final bytes = await _import.notebookPageBytes(
      template,
      width: neighbor.imageWidth,
      height: neighbor.imageHeight,
    );
    if (!mounted) return;
    final current = _ctrl.currentPage.id;
    await _ctrl.addPages([bytes], at: at, template: template, undoable: true);
    // 追加しても、いま見ているページはそのまま。
    final index = _ctrl.doc.pages.indexWhere((p) => p.id == current);
    if (index >= 0) _ctrl.setPageIndex(index);
    _syncPageView();
  }

  Future<void> _rotatePageAt(int index) async {
    final page = _ctrl.doc.pages[index];
    final bytes =
        await context.read<StudyRepository>().ensureImageBytes(page.imageKey);
    if (bytes == null || !mounted) return;
    await withLoadingDialog<void>(context, 'ページを回転しています…', () async {
      final rotated = await compute(rotateImageClockwise, bytes);
      await _ctrl.rotatePageAt(index, rotatedImage: rotated);
    });
  }

  /// いま画面に出ているページ(見開きなら2ページ)。
  List<StudyPage> get _visiblePages {
    final pages = _ctrl.doc.pages;
    if (_vertical && !_ctrl.spreadView && _column.hasClients) {
      // 縦つなぎ: 見えているページ全部(いまのページを先頭に)。
      final current = _ctrl.currentPage;
      return [
        current,
        for (var i = 0; i < pages.length; i++)
          if (!identical(pages[i], current) && _column.isPageVisible(i)) pages[i]
      ];
    }
    if (!_ctrl.spreadView) return [_ctrl.currentPage];
    final start = _ctrl.spreadStart;
    return [
      for (var i = start; i < start + 2 && i < pages.length; i++) pages[i]
    ];
  }

  /// ⌘C・⌘X・⌘D・⌘V と Delete/Backspace(選んだものへ)。当てはまらなければ null。
  KeyEventResult? _handleSelectionShortcut(LogicalKeyboardKey key) {
    final keyboard = HardwareKeyboard.instance;
    final command = keyboard.isMetaPressed || keyboard.isControlPressed;
    // ⌥⌘G: ページへ移動(Goodnotes)。
    if (command && keyboard.isAltPressed && key == LogicalKeyboardKey.keyG) {
      unawaited(_showGoToPage());
      return KeyEventResult.handled;
    }
    if (keyboard.isAltPressed) return null;
    // Esc: 検索を閉じる/選びを外す(Goodnotes)。
    if (key == LogicalKeyboardKey.escape) {
      if (_searchVisible) {
        unawaited(_toggleSearch());
        return KeyEventResult.handled;
      }
      for (final page in _visiblePages) {
        if (EditorCanvas.clearSelection(page.id)) return KeyEventResult.handled;
      }
      return null;
    }
    bool onSelected(bool Function(String pageId) action) {
      for (final page in _visiblePages) {
        if (action(page.id)) return true;
      }
      return false;
    }

    if (command && !keyboard.isShiftPressed) {
      // ⌘F: ノート内を検索、⌘A: ページの中身をすべて選ぶ(Goodnotes)。
      if (key == LogicalKeyboardKey.keyF) {
        if (!_searchVisible) unawaited(_toggleSearch());
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.keyA) {
        return onSelected(EditorCanvas.selectAll)
            ? KeyEventResult.handled
            : null;
      }
      if (key == LogicalKeyboardKey.keyC) {
        return onSelected((id) => EditorCanvas.copySelection(id))
            ? KeyEventResult.handled
            : null;
      }
      if (key == LogicalKeyboardKey.keyX) {
        return onSelected((id) => EditorCanvas.copySelection(id, cut: true))
            ? KeyEventResult.handled
            : null;
      }
      if (key == LogicalKeyboardKey.keyD) {
        return onSelected(EditorCanvas.duplicateSelection)
            ? KeyEventResult.handled
            : null;
      }
      if (key == LogicalKeyboardKey.keyV) {
        unawaited(pasteFromClipboard());
        return KeyEventResult.handled;
      }
      return null;
    }
    if (!command &&
        (key == LogicalKeyboardKey.delete ||
            key == LogicalKeyboardKey.backspace)) {
      return onSelected(EditorCanvas.deleteSelection)
          ? KeyEventResult.handled
          : null;
    }
    return null;
  }

  /// 貼り付け(⌘V。長押しメニューの「ペースト」からも呼べる)。アプリ内でコピーしたものがあれば
  /// [at](ページの画像座標。省略は見えている真ん中)に貼り、なければほかのアプリでコピーした画像を入れる。
  Future<void> pasteFromClipboard({StudyPage? page, Offset? at}) async {
    final target = page ?? _ctrl.currentPage;
    if (_ctrl.hasClipboardContent) {
      _ctrl.pasteAt(target, at ?? _viewCenterOn(target));
      return;
    }
    if (await ImportService.hasClipboardImage() && mounted) {
      await _insertImages(target, source: 'clipboard', at: at);
    }
  }

  /// ⌘+ / ⌘- / ⌘0(ページが収まる大きさ) / ⌘9(幅に合わせる)。
  KeyEventResult? _zoomShortcut(LogicalKeyboardKey key) {
    final keyboard = HardwareKeyboard.instance;
    if (!(keyboard.isMetaPressed || keyboard.isControlPressed) ||
        keyboard.isAltPressed) {
      return null;
    }
    final ZoomCommand command;
    if (key == LogicalKeyboardKey.equal ||
        key == LogicalKeyboardKey.add ||
        key == LogicalKeyboardKey.numpadAdd) {
      command = ZoomCommand.zoomIn;
    } else if (key == LogicalKeyboardKey.minus ||
        key == LogicalKeyboardKey.numpadSubtract) {
      command = ZoomCommand.zoomOut;
    } else if (key == LogicalKeyboardKey.digit0 ||
        key == LogicalKeyboardKey.numpad0) {
      command = ZoomCommand.fit;
    } else if (key == LogicalKeyboardKey.digit9 ||
        key == LogicalKeyboardKey.numpad9) {
      command = ZoomCommand.fitWidth;
    } else {
      return null;
    }
    EditorCanvas.zoomPage(_ctrl.currentPage.id, command);
    return KeyEventResult.handled;
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    // 横の枠(チャット・検索)で文字を打っているときは、矢印キーでページを送らない。
    final focused = FocusManager.instance.primaryFocus?.context;
    if (focused != null &&
        (focused.widget is EditableText ||
            focused.findAncestorWidgetOfExactType<EditableText>() != null)) {
      return KeyEventResult.ignored;
    }
    final zoom = _zoomShortcut(event.logicalKey);
    if (zoom != null) return zoom;
    final handled = _handleSelectionShortcut(event.logicalKey);
    if (handled != null) return handled;
    final edit = handleEditShortcut(_ctrl, event.logicalKey);
    if (edit != null) return edit;
    // Goodnotesの「イメージ (I)」: 修飾キーなしの I で、写真・図の入れ方を開く。
    if (event.logicalKey == LogicalKeyboardKey.keyI &&
        !_ctrl.readOnly &&
        !HardwareKeyboard.instance.isMetaPressed &&
        !HardwareKeyboard.instance.isControlPressed &&
        !HardwareKeyboard.instance.isAltPressed &&
        !HardwareKeyboard.instance.isShiftPressed) {
      _ctrl.setTool(EditorTool.image);
      _addImageToCurrentPage();
      return KeyEventResult.handled;
    }
    // 縦めくり: ↑↓・PageUp/PageDown・Space(Shiftで戻る)でページを送る。
    if (_vertical) {
      final key = event.logicalKey;
      final shift = HardwareKeyboard.instance.isShiftPressed;
      final forward = key == LogicalKeyboardKey.arrowDown ||
          key == LogicalKeyboardKey.pageDown ||
          (key == LogicalKeyboardKey.space && !shift);
      final backward = key == LogicalKeyboardKey.arrowUp ||
          key == LogicalKeyboardKey.pageUp ||
          (key == LogicalKeyboardKey.space && shift);
      if (forward || backward) {
        final target = _ctrl.pageIndex + (forward ? 1 : -1);
        if (target >= 0 && target < _ctrl.doc.pages.length) {
          _animateToPage(target);
        }
        return KeyEventResult.handled;
      }
    }
    // 右とじでは ← が次のページ、→ が前のページ。
    final leftKey = _ctrl.rightToLeft
        ? LogicalKeyboardKey.arrowRight
        : LogicalKeyboardKey.arrowLeft;
    final rightKey = _ctrl.rightToLeft
        ? LogicalKeyboardKey.arrowLeft
        : LogicalKeyboardKey.arrowRight;
    if (event.logicalKey == leftKey) {
      if (_ctrl.pageIndex > 0) {
        _animateToPage(
          _ctrl.pageIndex - 1,
          duration: Motion.medium,
          curve: Motion.enter,
        );
      }
      return KeyEventResult.handled;
    }
    if (event.logicalKey == rightKey) {
      if (_ctrl.pageIndex < _ctrl.doc.pages.length - 1) {
        _animateToPage(
          _ctrl.pageIndex + 1,
          duration: Motion.medium,
          curve: Motion.enter,
        );
      }
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  Widget _toolbar(DocumentController ctrl, {bool penCaseRail = false}) {
    // 読み取り専用のあいだは、書くためのツールバーを隠す。
    if (ctrl.readOnly) return const SizedBox.shrink();
    // 見開き+ペンケースレールのときは、見開き単位でページを送る。
    final spreadRail = penCaseRail && ctrl.spreadView;
    final last = ctrl.doc.pages.length - 1;
    VoidCallback? prev;
    VoidCallback? next;
    if (spreadRail) {
      if (ctrl.spreadStart > 0) {
        prev = () => ctrl.setPageIndex(ctrl.spreadStart - 2);
      }
      if (ctrl.spreadStart + 2 <= last) {
        next = () => ctrl.setPageIndex(ctrl.spreadStart + 2);
      }
    } else {
      if (ctrl.pageIndex > 0) {
        prev = () => _animateToPage(
              ctrl.pageIndex - 1,
              duration: Motion.medium,
              curve: Motion.enter,
            );
      }
      if (ctrl.pageIndex < last) {
        next = () => _animateToPage(
              ctrl.pageIndex + 1,
              duration: Motion.medium,
              curve: Motion.enter,
            );
      }
    }
    return AppleToolPalette(
      ctrl: ctrl,
      penCaseRail: penCaseRail,
      onShowAi: _toggleAiPanel,
      onAddPage: _addPages,
      onSuggestStickers: _suggestStickerLocations,
      aiStickerSuggesting: _aiStickerSuggesting,
      onPickImage: _onImageToolPressed,
      onPrevPage: prev,
      onNextPage: next,
    );
  }

  /// 1ページ分の編集キャンバス(通常表示と見開き表示で共通)。
  Widget _canvasFor(
    DocumentController ctrl,
    StudyPage page, {
    required void Function(int direction) onPageSwipe,
    Axis swipeAxis = Axis.horizontal,
    SharedCanvasZoom? sharedZoom,
    PageColumnController? column,
    void Function(Offset delta)? onPanBy,
    void Function(Offset velocity)? onPanEnd,
  }) {
    final doc = ctrl.doc;
    return EditorCanvas(
      key: ValueKey('${page.id}:${page.imageKey}'),
      page: page,
      onStickerTap: (s) => _editSticker(page, s),
      onImageNoteTap: (i) => _editImageNote(page, i),
      onImageNoteCrop: (i) => _cropImageNote(page, i),
      onQuestionTap: (q) => _editQuestion(page, q),
      vocabulary: doc.vocabulary,
      onVocabularyTap: _showVocabularyEntry,
      onHandwritingChanged: () => _scheduleFunctionGraphSuggestion(page),
      onPageSwipe: onPageSwipe,
      pageSwipeAxis: swipeAxis,
      sharedZoom: sharedZoom,
      column: column,
      onPanBy: onPanBy,
      onPanEnd: onPanEnd,
      onPasteAt: (p) => unawaited(pasteFromClipboard(page: page, at: p)),
      onInsertPhotoAt: (p, global) =>
          unawaited(_insertPhotoAt(page, p, global)),
    );
  }

  /// ページの長押しメニューの「写真を入れる」: 押した点に写真を入れる。
  Future<void> _insertPhotoAt(StudyPage page, Offset at, Offset global) async {
    final hasClipboard = await ImportService.hasClipboardImage();
    if (!mounted) return;
    final source = await ImageSourceMenu.show(
      context,
      anchor: Rect.fromCenter(center: global, width: 44, height: 44),
      cameraAvailable: _import.cameraAvailable,
      hasClipboardImage: hasClipboard,
      hasCopiedNote: _ctrl.hasCopiedImageNote,
    );
    if (source == null || !mounted) return;
    if (source == 'note') {
      _ctrl.pasteAt(page, at);
      return;
    }
    await _insertImages(page, source: source, at: at);
  }

  /// 見開き表示: ノートを開いたときのように、左右に2ページを並べる。
  /// 触れた方のページが「今のページ」になり、ツールバーの操作もそちらに効く。
  /// 拡大縮小・移動は2ページを1枚の紙としてまとめて行う。
  Widget _spreadView(DocumentController ctrl) {
    final pages = ctrl.doc.pages;
    final left = ctrl.spreadStart;
    final right = left + 1;
    if (_spreadZoomStart != left) {
      // めくったら、次の見開きは全体が見える大きさから。
      final flipped = _spreadZoomStart != null;
      _spreadZoomStart = left;
      if (flipped) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _spreadZoom.reset();
        });
      }
    }
    void flip(int direction) {
      final target = (left + direction * 2).clamp(0, pages.length - 1).toInt();
      if (target != left) ctrl.setPageIndex(target);
    }

    Widget pane(int index) {
      final active = ctrl.pageIndex == index;
      bool isPencil(PointerEvent e) =>
          e.kind == ui.PointerDeviceKind.stylus ||
          e.kind == ui.PointerDeviceKind.invertedStylus;
      return Listener(
        behavior: HitTestBehavior.translucent,
        // Pencilは書いている途中で今のページを切り替えない(左から右のページへ
        // 続けて書けるように)。書き終えたページが今のページになる。
        onPointerDown: (e) {
          if (!isPencil(e) && ctrl.pageIndex != index) ctrl.setPageIndex(index);
        },
        onPointerUp: (e) {
          if (isPencil(e) && ctrl.pageIndex != index) ctrl.setPageIndex(index);
        },
        child: AnimatedContainer(
          duration: Motion.medium,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppleDesign.radiusMd),
            border: Border.all(
              color: active
                  ? AppleDesign.tint(context).withValues(alpha: 0.35)
                  : Colors.transparent,
              width: 1.5,
            ),
          ),
          child: _canvasFor(ctrl, pages[index],
              onPageSwipe: (d) => flip(ctrl.rightToLeft ? -d : d),
              sharedZoom: _spreadZoom),
        ),
      );
    }

    return Padding(
      padding: ctrl.railOnLeft
          ? const EdgeInsets.only(left: PenCaseRail.width + 20)
          : const EdgeInsets.only(right: PenCaseRail.width + 20),
      child: SharedZoomViewer(
        zoom: _spreadZoom,
        panEnabled: false, // 指の移動はキャンバスの_startTouchNavigationが行う
        child: Row(
          // 右とじ: 若いページを右に置く。
          textDirection:
              ctrl.rightToLeft ? TextDirection.rtl : TextDirection.ltr,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(child: pane(left)),
            // ノートの綴じ目。
            Container(
              width: 10,
              margin: const EdgeInsets.symmetric(vertical: 24),
              decoration: BoxDecoration(
                gradient: LinearGradient(colors: [
                  Colors.black.withValues(alpha: 0),
                  Colors.black.withValues(alpha: 0.18),
                  Colors.black.withValues(alpha: 0),
                ]),
              ),
            ),
            Expanded(
              child: right < pages.length
                  ? pane(right)
                  : Center(
                      child: Tooltip(
                        message: 'ページを追加',
                        child: Pressable(
                          key: const ValueKey('spread-empty-page'),
                          onTap: _addPages,
                          child: Container(
                            width: 56,
                            height: 56,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: AppleDesign.label(context)
                                  .withValues(alpha: 0.05),
                            ),
                            child: Icon(LucideIcons.plus300,
                                size: 24,
                                color: AppleDesign.secondaryLabel(context)
                                    .withValues(alpha: 0.6)),
                          ),
                        ),
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 上部ツールバーのボタン1つぶんの見た目と動作。
class _ToolbarSpec {
  const _ToolbarSpec({
    required this.icon,
    required this.label,
    required this.selected,
    required this.badge,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final bool selected;
  final bool badge;
  final void Function(Rect anchor)? onTap;
}

/// 指では直接動かさず(キャンバスが受け取った動きで動かす)、離したときの慣性だけ使う。
class _FlingOnlyPhysics extends ClampingScrollPhysics {
  const _FlingOnlyPhysics({super.parent});

  @override
  _FlingOnlyPhysics applyTo(ScrollPhysics? ancestor) =>
      _FlingOnlyPhysics(parent: buildParent(ancestor));

  @override
  bool shouldAcceptUserOffset(ScrollMetrics position) => false;
}
