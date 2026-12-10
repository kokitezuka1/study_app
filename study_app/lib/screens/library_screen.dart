import 'dart:async';

import 'package:app_links/app_links.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:provider/provider.dart';

import '../data/agenda_service.dart';
import '../data/flashcards.dart';
import '../data/assignment_service.dart';
import '../data/claude_service.dart';
import '../data/folder_store.dart';
import '../data/notebook_template.dart';
import '../data/note_lock.dart';
import '../data/import_service.dart';
import '../data/ios_integration_service.dart';
import '../data/morning_audio.dart';
import '../data/notification_service.dart';
import '../data/quiz_progress.dart';
import '../data/raw_import_service.dart';
import '../data/repository.dart';
import '../data/shared_content_import_service.dart';
import '../data/srs.dart';
import '../data/review_done_service.dart';
import '../data/study_goals.dart';
import '../data/theme_service.dart';
import '../models/models.dart';
import '../state/library_provider.dart';
import '../widgets/activity_bar.dart';
import '../widgets/apple_design.dart';
import '../widgets/context_menu.dart';
import '../data/pdf_export_service.dart';
import '../widgets/ai_study_sheet.dart';
import '../widgets/brief_card.dart';
import '../widgets/morning_audio_sheet.dart';
import '../widgets/import_sheet.dart';
import '../widgets/new_note_sheet.dart';
import '../widgets/notification_settings_sheet.dart';
import '../widgets/page_content_thumbnail.dart';
import '../widgets/theme_settings_sheet.dart';
import '../widgets/secretary_dock.dart';
import '../widgets/home_server_sheet.dart';
import '../widgets/prefetch_settings_sheet.dart';
import '../data/note_prefetch.dart';
import '../data/secretary_actions.dart';
import '../data/secretary_service.dart';
import 'agenda_screen.dart';
import 'secretary_screen.dart';
import 'flashcards_screen.dart';
import 'sapuri_screen.dart';
import 'assignments_screen.dart';
import 'document_screen.dart';
import 'quiz_screen.dart';
import 'search_screen.dart';
import 'goals_screen.dart';
import 'weak_point_dashboard_screen.dart';
import '../data/app_boxes.dart';
import '../data/app_windows.dart';

class LibraryScreen extends StatefulWidget {
  const LibraryScreen({super.key});

  @override
  State<LibraryScreen> createState() => _LibraryScreenState();
}

/// タイトル・教科・フォルダの入力ダイアログ。
/// コントローラの破棄はStateのライフサイクルに任せる。
class _MetaDialog extends StatefulWidget {
  const _MetaDialog({
    this.initialTitle,
    this.initialSubject,
    this.initialGroup,
    this.existingGroups = const [],
  });

  final String? initialTitle;
  final String? initialSubject;
  final String? initialGroup;
  final List<String> existingGroups;

  @override
  State<_MetaDialog> createState() => _MetaDialogState();
}

class _MetaDialogState extends State<_MetaDialog> {
  late final TextEditingController _title;
  late final TextEditingController _subject;
  late final TextEditingController _group;

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    _title = TextEditingController(
        text: widget.initialTitle ?? 'ノート ${now.month}/${now.day}');
    _subject = TextEditingController(text: widget.initialSubject ?? '');
    _group = TextEditingController(text: widget.initialGroup ?? '');
  }

  @override
  void dispose() {
    _title.dispose();
    _subject.dispose();
    _group.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isNew = widget.initialTitle == null;
    return AlertDialog(
      title: Text(isNew ? '新しいノート' : '名前を変更'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: _title,
              autofocus: true,
              decoration: const InputDecoration(labelText: 'タイトル'),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _subject,
              decoration: const InputDecoration(
                labelText: '教科(任意)',
                hintText: '数学、英語 など',
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _group,
              decoration: const InputDecoration(
                labelText: 'フォルダ(任意)',
                hintText: '例: 英語、英語/単語(/で区切ると中のフォルダ)',
              ),
            ),
            if (widget.existingGroups.isNotEmpty) ...[
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final g in widget.existingGroups)
                    ActionChip(
                      label: Text(g),
                      onPressed: () => setState(() => _group.text = g),
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('キャンセル'),
        ),
        FilledButton(
          onPressed: () {
            final title = _title.text.trim();
            Navigator.pop(
              context,
              (
                title.isEmpty ? 'ノート' : title,
                _subject.text.trim(),
                _group.text.trim(),
              ),
            );
          },
          child: Text(isNew ? '作成' : '保存'),
        ),
      ],
    );
  }
}

class _LibraryScreenState extends State<LibraryScreen>
    with WidgetsBindingObserver {
  final ImportService _import = ImportService();
  StreamSubscription<List<SharedInboxItem>>? _sharedItemsSubscription;
  StreamSubscription<IosQuickAction>? _quickActionSubscription;
  Future<void> _integrationQueue = Future<void>.value();
  String? _generatingGroup;
  IosQuickAction? _lastQuickAction;
  DateTime? _lastQuickActionAt;
  String _libraryQuery = '';

  /// 開いているフォルダ(''ならいちばん上)。
  String _folder = '';

  /// いま見ている場所(フォルダ・未分類・ゴミ箱)。
  _LibraryPage _page = _LibraryPage.folder;

  /// サイドメニュー(iPad・Mac)を出しているか。フォルダ一覧を開いているか。
  bool _sidebarOpen = true;
  bool _foldersExpanded = true;
  final Set<String> _expandedFolders = {};

  /// 複数選択の最中か、選んでいるノートのID。
  bool _selecting = false;
  final Set<String> _selected = {};

  /// 選んだフォルダ(道筋)。ノートと一緒に選べる。
  final Set<String> _selectedFolders = {};
  final FocusNode _searchFocus = FocusNode(debugLabel: 'ライブラリの検索');

  /// ノートの並び順(端末に覚えておく)。
  _LibrarySort _sort = _LibrarySort.load();

  List<StudyDocument> _sorted(Iterable<StudyDocument> docs) =>
      _sort.apply(docs.toList());

  // ---- build のたびに全ノートを走査・並べ替えしないためのメモ ----
  // LibraryProvider の revision(通知のたびに増える)・ノート一覧そのもの・並び順が
  // 変わったときだけ、集計を捨てて作り直す。

  int _memoRevision = -1;
  List<StudyDocument>? _memoDocs;
  _LibrarySort? _memoSort;
  final Map<String, Object?> _memoValues = {};

  /// フォルダの保存(追加・名前変更・色)が変わるたびに増える。集計の使い回しを捨てる合図。
  int _folderRev = 0;
  int _memoFolderRev = -1;
  void _onFoldersChanged() => _folderRev++;

  /// ノートのフォルダの一覧。ノート・フォルダが変わるまで使い回す(描画のたびに数え直さない)。
  Set<String> _allFolders(LibraryProvider lib) => _memo(
      lib, 'allFolders', () => FolderStore.instance.allFolders(lib.documents));

  List<String> _childFolders(LibraryProvider lib, String parent) =>
      _memo(lib, 'children:$parent',
          () => FolderStore.instance.childrenOf(parent, lib.documents));

  T _memo<T>(LibraryProvider lib, String key, T Function() compute) {
    if (_memoFolderRev != _folderRev) {
      _memoFolderRev = _folderRev;
      _memoValues.clear();
    }
    if (_memoRevision != lib.revision ||
        !identical(_memoDocs, lib.documents) ||
        _memoSort != _sort) {
      _memoRevision = lib.revision;
      _memoDocs = lib.documents;
      _memoSort = _sort;
      _memoValues.clear();
    }
    return (_memoValues[key] ??= compute()) as T;
  }

  void _setSort(_LibrarySort sort) {
    setState(() => _sort = sort);
    sort.save();
  }

  void _toggleSelect(StudyDocument doc) => setState(() {
        if (!_selected.remove(doc.id)) _selected.add(doc.id);
      });

  void _toggleSelectFolder(String path) => setState(() {
        if (!_selectedFolders.remove(path)) _selectedFolders.add(path);
      });

  void _endSelecting() => setState(() {
        _selecting = false;
        _selected.clear();
        _selectedFolders.clear();
      });

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    AgendaService.instance.addListener(_onAgendaChanged);
    StudyGoals.instance.addListener(_onStudyChanged);
    FolderStore.instance.addListener(_onFoldersChanged);
    // カードを答えたら、ウィジェットの「復習」の数も書き直す。
    FlashcardStore.instance.addListener(_onStudyChanged);
    SecretaryActions.openHandler = _openForSecretary;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _bindIosIntegration();
      _bindNotificationTaps();
      _bindWindowRequests();
      _bindDeepLinks();
      AssignmentService.instance.loadCache();
      unawaited(_refreshAssignments());
    });
  }

  /// 家のサーバーの「問題」を取りに行く(最初の同期が終わってから)。
  Future<void> _refreshAssignments() async {
    final repo = context.read<StudyRepository>();
    await repo.homeSync.ready.catchError((_) {});
    if (!mounted) return;
    await Future.wait([
      AssignmentService.instance.refresh(repo),
      AgendaService.instance.refresh(repo, AgendaService.today),
      _offerMorningAudio(repo),
      _refreshSecretary(repo),
    ]);
  }

  /// 秘書の声かけ・承認待ちを読んで、入口の印(バッジ)に出す。
  Future<void> _refreshSecretary(StudyRepository repo) async {
    final api = repo.homeSync.api;
    if (api == null) return;
    SecretaryService.instance.bindApi(api);
    await SecretaryService.instance.refresh();
  }

  /// 秘書(声かけ・承認待ち・会話)を開く。
  Future<void> _openSecretary() {
    _secretaryOpen = true;
    return Navigator.push(
      context,
      MaterialPageRoute(
          builder: (_) => SecretaryScreen(
              api: context.read<StudyRepository>().homeSync.api)),
    ).whenComplete(() => _secretaryOpen = false);
  }

  StreamSubscription<Uri>? _deepLinks;
  bool _secretaryOpen = false;

  /// `printnote://secretary`(秘書の通知を押したとき)で秘書の画面を開く。
  /// 複数ウィンドウのときは、最初のウィンドウだけが受ける。
  Future<void> _bindDeepLinks() async {
    if (!AppWindows.isHost) return;
    try {
      final links = AppLinks();
      _deepLinks = links.uriLinkStream.listen(_onDeepLink, onError: (_) {});
      final initial = await links.getInitialLink();
      if (initial != null) _onDeepLink(initial);
    } catch (e) {
      debugPrint('deep link bind failed: $e');
    }
  }

  /// 秘書の `open` 命令: 指定された画面を開く(開けなければ [ActionError])。
  /// 開いている画面はすべて閉じて、ライブラリから開き直す。
  Future<void> _openForSecretary(Map<String, dynamic> args) async {
    if (!mounted) throw ActionError('ライブラリ画面が開いていません');
    final nav = Navigator.of(context);
    final target = args['target'];
    switch (target) {
      case 'library':
        nav.popUntil((route) => route.isFirst);
      case 'note':
        final doc =
            context.read<StudyRepository>().documentById('${args['note']}');
        if (doc == null) throw ActionError('ノートが見つかりません');
        if (doc.trashed) throw ActionError('このノートはゴミ箱に入っています');
        nav.popUntil((route) => route.isFirst);
        final page = args['pageIndex'];
        unawaited(nav.push(MaterialPageRoute(
            builder: (_) => DocumentScreen(
                doc: doc, initialPageIndex: page is int ? page : null))));
      case 'flashcards':
        nav.popUntil((route) => route.isFirst);
        unawaited(_openFlashcards());
      case 'deck':
        nav.popUntil((route) => route.isFirst);
        unawaited(nav.push(MaterialPageRoute(
            builder: (_) => DeckScreen(deckId: '${args['deck']}'))));
      case 'agenda':
        nav.popUntil((route) => route.isFirst);
        unawaited(_openAgenda(date: args['date'] as String?));
      case 'goals':
        nav.popUntil((route) => route.isFirst);
        unawaited(_openGoals());
      case 'assignments':
        nav.popUntil((route) => route.isFirst);
        unawaited(_openAssignments());
      case 'secretary':
        nav.popUntil((route) => route.isFirst);
        _secretaryOpen = false;
        unawaited(_openSecretary());
      case 'search':
        nav.popUntil((route) => route.isFirst);
        _openSearch();
      default:
        throw ActionError('知らない画面です: $target');
    }
  }

  void _onDeepLink(Uri uri) {
    if (!mounted || !isSecretaryLink(uri) || _secretaryOpen) return;
    unawaited(_openSecretary());
  }

  bool _morningPrompting = false;

  /// 朝はじめて開いたとき、今朝の学校連絡の音声を流すか聞く(複数ウィンドウでは最初のウィンドウだけ)。
  Future<void> _offerMorningAudio(StudyRepository repo) async {
    final api = repo.homeSync.api;
    if (api == null || !AppWindows.isHost || _morningPrompting) return;
    _morningPrompting = true;
    try {
      final audio = MorningAudio.instance;
      await audio.refresh(api);
      if (!mounted || !audio.shouldPrompt()) return;
      // ほかの画面(ノートなど)を開いているときは、ホームに戻ってきたときに出す。
      if (ModalRoute.of(context)?.isCurrent != true) return;
      await showMorningAudioPrompt(context, api);
    } catch (e) {
      debugPrint('morning audio prompt failed: $e');
    } finally {
      _morningPrompting = false;
    }
  }

  void _openMorningAudio() => showMorningAudioSheet(
      context, context.read<StudyRepository>().homeSync.api);

  /// 予定の画面を開く。[focusBlock] を渡すとその時間帯まで送る(空ならいま・次の時間帯)。
  Future<void> _openAgenda(
          {String? date, String? focusBlock, bool rebuildOnOpen = false}) =>
      Navigator.push(
        context,
        MaterialPageRoute(
            builder: (_) => AgendaScreen(
                initialDate: date,
                focusBlock: focusBlock,
                rebuildOnOpen: rebuildOnOpen)),
      );

  /// 予定の通知の目印「agenda:日付:時間帯ID」から、その時間帯を開く。
  void _openAgendaFromPayload(String payload) {
    final parts = payload.split(':');
    _openAgenda(
        date: parts.length > 1 && parts[1].isNotEmpty ? parts[1] : null,
        focusBlock: parts.length > 2 ? parts.sublist(2).join(':') : '');
  }

  /// ウィジェットに出す「次にやること」(予定が無ければnull)。
  IosAgendaSnapshot? _agendaSnapshot() {
    final today = AgendaService.today;
    final agenda = AgendaService.instance.agendaFor(today);
    if (agenda == null || agenda.items.isEmpty) return null;
    final left = _agendaLeft();
    final next = left.isEmpty ? null : left.first;
    var slot = '', time = '';
    if (next != null) {
      for (final b in agenda.blocks) {
        if (b.items.contains(next)) {
          slot = b.slot;
          time = b.start;
        }
      }
    }
    return IosAgendaSnapshot(
      slot: slot,
      subject: next?.subject ?? '',
      task: next?.task ?? '',
      time: time,
      done: agenda.items.length - left.length,
      total: agenda.items.length,
    );
  }

  /// 今日の予定の、残りの項目。
  List<AgendaItem> _agendaLeft() {
    final today = AgendaService.today;
    final agenda = AgendaService.instance.agendaFor(today);
    if (agenda == null) return const [];
    return [
      for (final i in agenda.items)
        if (!AgendaService.instance.isChecked(today, i.id)) i,
    ];
  }

  Future<void> _openGoals() => Navigator.push(
        context,
        MaterialPageRoute(builder: (_) => const GoalsScreen()),
      );

  Future<void> _openSapuri() => Navigator.push(
        context,
        MaterialPageRoute(builder: (_) => const SapuriScreen()),
      );

  Future<void> _openFlashcards() => Navigator.push(
        context,
        MaterialPageRoute(builder: (_) => const FlashcardsScreen()),
      );

  int _cardsDue() {
    final store = FlashcardStore.instance;
    return store.decks.fold(0, (sum, d) => sum + store.statsOf(d.id).due);
  }

  Future<void> _openAssignments() => Navigator.push(
        context,
        MaterialPageRoute(builder: (_) => const AssignmentsScreen()),
      );

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed || !mounted) return;
    // Share Extension は共有元の種類やOS状態によってアプリを
    // 起動しない。nativeの再取得通知に加え、前面復帰時も
    // App Groupのpendingを確認して取りこぼしを防ぐ。
    unawaited(context.read<IosIntegrationService>().refreshPending());
    // オフラインや旧版のStorage未作成で保留になった写真同期も、
    // アプリへ戻ったタイミングで再開する。
    unawaited(context.read<StudyRepository>().repairImageSync());
    // 予定・秘書の声かけは、同期(repairImageSync の syncNow)で届くので、読みに行かない。
    // 同期の対象でない課題と、朝の音声の案内だけ読む。
    unawaited(_refreshOnResume());
  }

  Future<void> _refreshOnResume() async {
    final repo = context.read<StudyRepository>();
    await Future.wait([
      AssignmentService.instance.refresh(repo),
      _offerMorningAudio(repo),
    ]);
  }

  void _bindIosIntegration() {
    if (!mounted) return;
    final integration = context.read<IosIntegrationService>();
    _sharedItemsSubscription = integration.sharedItems.listen(
      (items) => _enqueueIntegration(() => _importSharedItems(items)),
      onError: (Object error, StackTrace stackTrace) {
        debugPrint('Shared inbox stream failed: $error\n$stackTrace');
      },
    );
    _quickActionSubscription = integration.quickActions.listen(
      _receiveQuickAction,
      onError: (Object error, StackTrace stackTrace) {
        debugPrint('Quick action stream failed: $error\n$stackTrace');
      },
    );
    // handler登録より前にcold startの通知が来ても、App Groupの
    // pendingを再取得することで取りこぼさない。
    unawaited(integration.refreshPending());
  }

  void _receiveQuickAction(IosQuickAction action) {
    final receivedAt = DateTime.now();
    if (_lastQuickAction == action &&
        _lastQuickActionAt != null &&
        receivedAt.difference(_lastQuickActionAt!) <
            const Duration(seconds: 2)) {
      return;
    }
    // 実行開始時刻ではなく通知の到着時刻で判定する。
    // scanや白紙生成に2秒以上かかっても、待ちqueue中の重複を
    // 2回目の操作として実行しない。
    _lastQuickAction = action;
    _lastQuickActionAt = receivedAt;
    _enqueueIntegration(() => _handleQuickAction(action));
  }

  void _enqueueIntegration(Future<void> Function() operation) {
    _integrationQueue = _integrationQueue.then((_) async {
      if (!mounted) return;
      try {
        await operation();
      } catch (error, stackTrace) {
        debugPrint('iOS integration operation failed: $error\n$stackTrace');
        if (mounted) _showMessage('処理を完了できませんでした: $error');
      }
    });
  }

  Future<void> _returnToLibraryRoot() async {
    if (!mounted) return;
    final navigator = Navigator.of(context);
    final wasCoveredByAnotherRoute = ModalRoute.of(context)?.isCurrent != true;
    navigator.popUntil((route) => route.isFirst);
    // 編集画面のdisposeが保留中の手書き保存をqueueしてから
    // 共有データを追加し、古いページ構成での上書きを防ぐ。
    if (wasCoveredByAnotherRoute) {
      await Future<void>.delayed(const Duration(milliseconds: 450));
    }
    if (mounted) {
      await context.read<StudyRepository>().waitForPendingDocumentWrites();
    }
  }

  Future<void> _importSharedItems(List<SharedInboxItem> items) async {
    if (items.isEmpty || !mounted) return;
    await _returnToLibraryRoot();
    if (!mounted) return;

    final integration = context.read<IosIntegrationService>();
    final importer = context.read<SharedContentImportService>();
    final lib = context.read<LibraryProvider>();
    final batches = <String, List<SharedInboxItem>>{};
    for (final item in items) {
      final key = [
        item.batchId,
        item.destinationDocumentId ?? '',
        item.destinationTitle ?? '',
      ].join('\u0000');
      batches.putIfAbsent(key, () => []).add(item);
    }

    // Goodnotes と同じく、共有から新しいノートを1冊だけ作ったときはそのノートを開く。
    final created = <StudyDocument>[];
    for (final batch in batches.values) {
      if (!mounted) return;
      final destinationId = batch.first.destinationDocumentId;
      StudyDocument? destination;
      if (destinationId != null) {
        for (final document in lib.documents) {
          if (document.id == destinationId) {
            destination = document;
            break;
          }
        }
      }

      SharedContentImportResult result;
      try {
        result = await importer.importBatch(batch, destination: destination);
      } catch (error, stackTrace) {
        integration.releaseSharedItems(batch.map((item) => item.id));
        debugPrint('Could not save shared batch: $error\n$stackTrace');
        if (mounted) _showMessage('共有された内容を保存できませんでした');
        continue;
      }

      if (result.completedItemIds.isNotEmpty) {
        try {
          // ノート保存が成功したIDだけnative受信箱から削除する。
          await integration.completeSharedItems(result.completedItemIds);
        } catch (error, stackTrace) {
          // in-flightのままにし、同じ起動中の再取得でページが
          // 二重に追加されないようにする。
          debugPrint('Could not complete shared items: $error\n$stackTrace');
        }
      }
      if (result.failures.isNotEmpty) {
        integration.releaseSharedItems(
          result.failures.map((failure) => failure.item.id),
        );
      }
      if (!mounted) return;
      _showSharedImportResult(result);
      final document = result.document;
      if (document != null &&
          result.createdNewDocument &&
          result.addedPageCount > 0) {
        created.add(document);
      }
    }
    // 開いたノートを閉じるまで待つと、次の共有・ショートカットの処理が止まるので待たない。
    if (created.length == 1 && mounted) unawaited(_openDocument(created.single));
  }

  void _showSharedImportResult(SharedContentImportResult result) {
    final document = result.document;
    final messages = <String>[];
    if (document != null && result.addedPageCount > 0) {
      messages.add(result.createdNewDocument
          ? '「${document.title}」を作成しました（${result.addedPageCount}ページ）'
          : '「${document.title}」に${result.addedPageCount}ページ追加しました');
    }
    if (result.failures.isNotEmpty) {
      final first = result.failures.first.message;
      final suffix =
          result.failures.length > 1 ? '（他${result.failures.length - 1}件）' : '';
      messages.add('$first$suffix');
    }
    if (messages.isNotEmpty) _showMessage(messages.join('\n'));
  }

  Future<void> _handleQuickAction(IosQuickAction action) async {
    await _returnToLibraryRoot();
    if (!mounted) return;

    final lib = context.read<LibraryProvider>();
    switch (action) {
      case IosQuickAction.lastNote:
        // cold start時はHiveの初回yieldまでごく短時間待つ。
        for (var attempt = 0; lib.loading && attempt < 20; attempt++) {
          await Future<void>.delayed(const Duration(milliseconds: 50));
          if (!mounted) return;
        }
        if (lib.documents.isEmpty) {
          _showMessage('まだノートがありません');
          return;
        }
        await _openDocument(lib.documents.first);
      case IosQuickAction.blank:
        final images = await _import.blankPage();
        if (!mounted) return;
        final created = await lib.createDocument(
          title: _quickNoteTitle('ノート'),
          subject: '',
          images: images,
        );
        if (created != null && mounted) await _openDocument(created);
      case IosQuickAction.agenda:
        // ウィジェットの「次にやること」から: いま・次の時間帯まで送る。
        await _openAgenda(focusBlock: '');
      case IosQuickAction.goals:
        await _openGoals();
      case IosQuickAction.morningAudio:
        // ショートカットから: すぐ今朝の分を流す(まだ今日の分がなければ、いちばん新しい日)。
        final api = context.read<StudyRepository>().homeSync.api;
        if (api != null) await MorningAudio.instance.refresh(api);
        if (!mounted) return;
        await showMorningAudioSheet(context, api);
      case IosQuickAction.scan:
        if (!_import.scannerAvailable) {
          _showMessage('この端末では書類スキャンを使えません');
          return;
        }
        final images = await _import.fromScanner();
        if (images.isEmpty || !mounted) return;
        final created = await _createWithProgress(
          lib,
          title: _quickNoteTitle('スキャン'),
          subject: '',
          images: images,
        );
        if (created != null && mounted) await _openDocument(created);
    }
  }

  String _quickNoteTitle(String prefix) {
    final now = DateTime.now();
    // 同じ題名が重ならないよう「(2)」を付ける。
    return context
        .read<LibraryProvider>()
        .uniqueTitle('$prefix ${now.month}/${now.day}');
  }

  /// 今開いているフォルダ(ホームやフォルダ以外なら '')。
  String get _currentFolder =>
      _page == _LibraryPage.folder && _folder.isNotEmpty ? _folder : '';

  /// 「+」ボタンの下に出す、メニュー(Apple のポップオーバーと同じ)。
  Future<void> _showNewMenu(Offset at) async {
    await showItemContextMenu(
      context,
      globalPosition: at,
      items: [
        ContextMenuItem(
          label: 'ノート',
          icon: CupertinoIcons.doc_text,
          onTap: _createNoteWithForm,
        ),
        ContextMenuItem(
          label: 'クイックノート',
          icon: CupertinoIcons.bolt,
          onTap: _createQuickNote,
        ),
        ContextMenuItem(
          label: 'フォルダ',
          icon: CupertinoIcons.folder_badge_plus,
          onTap: () => _createFolder(_currentFolder),
        ),
        ContextMenuItem(
          label: 'フリーボード',
          icon: CupertinoIcons.square_grid_3x2,
          onTap: _createFreeboard,
        ),
        if (_import.scannerAvailable)
          ContextMenuItem(
            label: 'スキャン',
            icon: CupertinoIcons.doc_text_viewfinder,
            onTap: _scanToNote,
          ),
        ContextMenuItem(
          label: '読み込む(PDF・画像)',
          icon: CupertinoIcons.arrow_down_doc,
          dividerBefore: true,
          onTap: _addDocument,
        ),
      ],
    );
  }

  /// 題名・紙・大きさ・フォルダを1枚のフォームで決めて作り、すぐ開く。
  Future<void> _createNoteWithForm() async {
    final lib = context.read<LibraryProvider>();
    final now = DateTime.now();
    final folders = FolderStore.instance.allFolders(lib.documents).toList()
      ..sort();
    final spec = await showNewNoteForm(
      context,
      initialTitle: lib.uniqueTitle('ノート ${now.month}/${now.day}'),
      folders: folders,
      initialFolder: _currentFolder,
    );
    if (spec == null || !mounted) return;
    final (w, h) = spec.paper.pixels(landscape: spec.landscape);
    final page = await _import.notebookPageBytes(spec.template,
        width: w, height: h);
    final doc = await lib.createDocument(
      title: spec.title,
      subject: '',
      group: spec.folder,
      images: [page],
    );
    if (doc != null && mounted) await _openDocument(doc);
  }

  /// 既定の白紙で、今のフォルダへすぐ作って開く。
  Future<void> _createQuickNote() async {
    final lib = context.read<LibraryProvider>();
    final images = await _import.blankPage();
    if (!mounted) return;
    final doc = await lib.createDocument(
      title: _quickNoteTitle('ノート'),
      subject: '',
      group: _currentFolder,
      images: images,
    );
    if (doc != null && mounted) await _openDocument(doc);
  }

  Future<void> _scanToNote() async {
    final lib = context.read<LibraryProvider>();
    final images = await _import.fromScanner();
    if (images.isEmpty || !mounted) return;
    final created = await _createWithProgress(
      lib,
      title: _quickNoteTitle('スキャン'),
      subject: '',
      group: _currentFolder,
      images: images,
    );
    if (created != null && mounted) await _openDocument(created);
  }

  void _showMessage(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  StreamSubscription<String>? _notificationTaps;

  /// 予定の通知を押したら、今日の予定を開く。
  void _bindNotificationTaps() {
    final NotificationService notifications;
    try {
      notifications = context.read<NotificationService>();
    } on ProviderNotFoundException {
      return;
    }
    _notificationTaps = notifications.taps.listen((payload) {
      if (payload.startsWith('agenda') && mounted) {
        _openAgendaFromPayload(payload);
      }
    });
    final launch = notifications.launchPayload;
    if (launch != null && launch.startsWith('agenda')) {
      notifications.launchPayload = null;
      _openAgendaFromPayload(launch);
    }
  }

  /// 予定やチェックが変わったら、ウィジェットに出す「次にやること」を更新する。
  void _onAgendaChanged() {
    if (mounted) setState(() {});
  }

  /// 目標・カードが変わったら、ウィジェットだけ書き直す(ライブラリ全体は作り直さない)。
  /// ダッシュボードは自分で聞いている。
  void _onStudyChanged() {
    final docs = _snapshotDocs;
    if (!mounted || docs == null) return;
    _scheduleWidgetSnapshot(docs);
  }

  List<StudyDocument>? _snapshotDocs;

  // ウィジェット用の合計ページ数・最終更新(ノートが変わったときだけ数え直す)。
  List<StudyDocument>? _totalsDocs;
  int _totalsRevision = -1;
  int _totalPages = 0;
  DateTime _totalsUpdatedAt =
      DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);

  @override
  void dispose() {
    _searchFocus.dispose();
    AgendaService.instance.removeListener(_onAgendaChanged);
    StudyGoals.instance.removeListener(_onStudyChanged);
    FolderStore.instance.removeListener(_onFoldersChanged);
    FlashcardStore.instance.removeListener(_onStudyChanged);
    unawaited(_notificationTaps?.cancel());
    unawaited(_deepLinks?.cancel());
    if (SecretaryActions.openHandler == _openForSecretary) {
      SecretaryActions.openHandler = null;
    }
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_sharedItemsSubscription?.cancel());
    unawaited(_quickActionSubscription?.cancel());
    unawaited(_windowSubscription?.cancel());
    unawaited(_parkedSubscription?.cancel());
    super.dispose();
  }

  /// iPadの「新しいウインドウで開く」で開いたウィンドウは、そのノートから始める。
  void _bindWindowRequests() {
    _windowSubscription =
        AppWindows.openDocumentRequests.listen(_openDocumentById);
    _parkedSubscription = AppWindows.parked.listen((_) {
      if (mounted) Navigator.of(context).popUntil((route) => route.isFirst);
    });
    final initial = AppWindows.initialDocument;
    AppWindows.initialDocument = null;
    if (initial != null) _openDocumentById(initial);
  }

  StreamSubscription<String>? _windowSubscription;
  StreamSubscription<void>? _parkedSubscription;

  void _openDocumentById(String id) {
    if (!mounted) return;
    final doc = context.read<StudyRepository>().documentById(id);
    // ゴミ箱のノートは開かない(新しいウインドウの最初のノートとしても)。
    if (doc == null || doc.trashed) return;
    Navigator.of(context).popUntil((route) => route.isFirst);
    unawaited(_openDocument(doc));
  }

  Future<void> _openDocument(StudyDocument doc) async {
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => DocumentScreen(doc: doc)),
    );
  }

  Future<(String, String, String)?> _askMeta(
      {String? initialTitle, String? initialSubject, String? initialGroup}) {
    final lib = context.read<LibraryProvider>();
    final existingGroups = [
      ...lib.groupNames,
      for (final f
          in FolderStore.instance.allFolders(lib.documents).toList()..sort())
        if (!lib.groupNames.contains(f)) f,
    ];
    return showDialog<(String, String, String)>(
      context: context,
      builder: (_) => _MetaDialog(
        initialTitle: initialTitle,
        initialSubject: initialSubject,
        initialGroup: initialGroup,
        existingGroups: existingGroups,
      ),
    );
  }

  /// 他の端末から送られたzipを読み込んで、新しいプリントとして復元する。
  Future<void> _importZip() async {
    final messenger = ScaffoldMessenger.of(context);
    final repo = context.read<StudyRepository>();
    try {
      final doc = await RawImportService().importZip(repo);
      if (doc == null || !mounted) return; // キャンセル
      messenger.showSnackBar(SnackBar(content: Text('「${doc.title}」を読み込みました')));
      await _openDocument(doc);
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text('読み込みに失敗しました: $e')));
    }
  }

  /// 無限フリーボードのノートを作る(白紙1枚。書くほど上下左右に広がる)。
  Future<void> _createFreeboard() async {
    final now = DateTime.now();
    final meta = await _askMeta(
      initialTitle: context
          .read<LibraryProvider>()
          .uniqueTitle('フリーボード ${now.month}/${now.day}'),
      initialGroup:
          _page == _LibraryPage.folder && _folder.isNotEmpty ? _folder : null,
    );
    if (meta == null || !mounted) return;
    final lib = context.read<LibraryProvider>();
    final repo = context.read<StudyRepository>();
    // 横長の白紙を「元のページ」にして、まわりに少し広がった状態から始める。
    final blank = await _import.notebookPageBytes(
      const NotebookPageTemplate(style: NotebookPageStyle.blank),
      width: 2400,
      height: 1600,
    );
    final doc = await lib.createDocument(
      title: meta.$1,
      subject: meta.$2,
      group: meta.$3,
      images: [blank],
    );
    if (doc == null || !mounted) return;
    final page = doc.pages.first
      ..infiniteBoard = true
      ..freeboardExpansion = 0;
    page.boardLeft = page.boardRight = page.imageWidth * 0.5;
    page.boardTop = page.boardBottom = page.imageWidth * 0.5;
    await repo.save(doc);
    if (mounted) await _openDocument(doc);
  }

  Future<void> _addDocument() async {
    final images = await pickImages(
      context,
      _import,
      onZipImport: _importZip,
      onFreeboard: _createFreeboard,
      sheetTitle: '新しいノート',
    );
    if (images.isEmpty || !mounted) return;
    final meta = await _askMeta(
        initialGroup: _page == _LibraryPage.folder && _folder.isNotEmpty
            ? _folder
            : null);
    if (meta == null || !mounted) return;
    final lib = context.read<LibraryProvider>();
    final doc = await _createWithProgress(
      lib,
      title: meta.$1,
      subject: meta.$2,
      group: meta.$3,
      images: images,
    );
    if (doc != null && mounted) {
      await _openDocument(doc);
    }
  }

  /// ノートを作る。上の進み具合の札に「何ページ保存したか」と「キャンセル」を出す。
  /// キャンセルしたら、途中までのノートは残さず null を返す。
  Future<StudyDocument?> _createWithProgress(
    LibraryProvider lib, {
    required String title,
    required String subject,
    String group = '',
    required List<Uint8List> images,
  }) async {
    final total = images.length;
    final doc = await ActivityCenter.instance.run(
      total > 1 ? 'ノートを作成中($totalページ)' : 'ノートを作成中',
      (task) {
        if (total > 1) task.enableCancel();
        return lib.createDocument(
          title: title,
          subject: subject,
          group: group,
          images: images,
          releaseImages: true,
          cancelled: () => task.cancelled,
          onProgress: (done, all) => task.update(
            label: '$done / $allページ保存しました',
            progress: done / all,
          ),
        );
      },
    );
    if (doc == null && mounted) _showMessage('キャンセルしました(ノートは作成していません)');
    return doc;
  }

  /// ウィジェットの中心の画面上の位置(ボタンからメニューを出すときの基準)。
  Offset _centerOf(BuildContext c) {
    final box = c.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return Offset.zero;
    return box.localToGlobal(box.size.center(Offset.zero));
  }

  /// ノートの長押し/右クリックのメニュー(Apple のコンテキストメニューと同じ)。
  Future<void> _showDocMenu(StudyDocument doc, Offset at) async {
    final lib = context.read<LibraryProvider>();
    final repo = context.read<StudyRepository>();
    await showItemContextMenu(
      context,
      globalPosition: at,
      items: [
        ContextMenuItem(
          label: '開く',
          icon: CupertinoIcons.doc_text,
          onTap: () => _openDocument(doc),
        ),
        if (AppWindows.supported)
          ContextMenuItem(
            label: '新しいウインドウで開く',
            icon: CupertinoIcons.square_on_square,
            onTap: () async {
              try {
                await AppWindows.openWindow(documentId: doc.id);
              } catch (e) {
                _showMessage('新しいウインドウを開けませんでした: $e');
              }
            },
          ),
        ContextMenuItem(
          label: '名前を変更',
          icon: CupertinoIcons.pencil,
          onTap: () async {
            final meta = await _askMeta(
                initialTitle: doc.title,
                initialSubject: doc.subject,
                initialGroup: doc.group);
            if (meta != null) {
              await lib.rename(doc,
                  title: meta.$1, subject: meta.$2, group: meta.$3);
            }
          },
        ),
        ContextMenuItem(
          label: doc.favorite ? 'お気に入りから外す' : 'お気に入りに追加',
          icon: doc.favorite ? CupertinoIcons.star_slash : CupertinoIcons.star,
          onTap: () => lib.setFavorite(doc, !doc.favorite),
        ),
        ContextMenuItem(
          label: '複製',
          icon: CupertinoIcons.doc_on_doc,
          onTap: () async {
            final copy = await lib.duplicate(doc);
            if (copy != null && mounted) {
              _message('「${copy.title}」を作りました');
            }
          },
        ),
        ContextMenuItem(
          label: 'フォルダに移動',
          icon: CupertinoIcons.folder,
          onTap: () async {
            final target = await _pickFolder(
                title: '「${doc.title}」の移動先', current: doc.group);
            if (target != null) await _moveDocWithUndo(lib, doc, target);
          },
        ),
        if (doc.pages.isNotEmpty)
          ContextMenuItem(
            label: 'PDFで書き出し',
            icon: CupertinoIcons.share,
            onTap: () => shareDocumentPdf(
              doc,
              repo,
              onError: (e) {
                if (mounted) _message('PDFの作成に失敗しました: $e');
              },
            ),
          ),
        ContextMenuItem(
          label: doc.syncEnabled ? 'この端末だけに保存' : '他の端末とも同期する',
          icon: doc.syncEnabled
              ? CupertinoIcons.cloud_download
              : CupertinoIcons.cloud,
          onTap: () => lib.setSyncEnabled(doc, !doc.syncEnabled),
        ),
        ContextMenuItem(
          label: 'ゴミ箱に入れる',
          icon: CupertinoIcons.trash,
          destructive: true,
          dividerBefore: true,
          onTap: () => _trashDocument(doc),
        ),
      ],
    );
  }

  /// ノートをフォルダへ移し、「元に戻す」付きのスナックバーを出す。
  Future<void> _moveDocWithUndo(
      LibraryProvider lib, StudyDocument doc, String target) async {
    final before = doc.group;
    if (before == target) return;
    await lib.moveToFolder(doc, target);
    if (!mounted) return;
    showUndoSnackBar(
      context,
      target.isEmpty
          ? '「${doc.title}」をフォルダの外に出しました'
          : '「${doc.title}」を「${FolderStore.nameOf(target)}」に移しました',
      () => lib.moveToFolder(doc, before),
    );
  }

  Future<void> _openNotificationSettings() async {
    final notifications = context.read<NotificationService>();
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (_) => NotificationSettingsSheet(service: notifications),
    );
  }

  Future<void> _openThemeSettings() async {
    final theme = context.read<ThemeService>();
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (_) => ThemeSettingsSheet(service: theme),
    );
  }

  void _openDashboard() {
    Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => const WeakPointDashboardScreen()),
    );
  }

  void _openSearch() {
    Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => const SearchScreen()),
    );
  }

  Future<void> _openMoreMenu() async {
    final action = await showModalBottomSheet<String>(
      context: context,
      builder: (sheetContext) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 2, 8, 8),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    'その他',
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                ),
              ),
              ListTile(
                leading: const Icon(CupertinoIcons.chart_bar_alt_fill),
                title: const Text('弱点ダッシュボード'),
                trailing: const Icon(CupertinoIcons.chevron_forward, size: 18),
                onTap: () => Navigator.pop(sheetContext, 'dashboard'),
              ),
              ListTile(
                leading: const Icon(CupertinoIcons.bell),
                title: const Text('通知'),
                trailing: const Icon(CupertinoIcons.chevron_forward, size: 18),
                onTap: () => Navigator.pop(sheetContext, 'notifications'),
              ),
              ListTile(
                leading: const Icon(CupertinoIcons.circle_lefthalf_fill),
                title: const Text('外観モード'),
                trailing: const Icon(CupertinoIcons.chevron_forward, size: 18),
                onTap: () => Navigator.pop(sheetContext, 'theme'),
              ),
              ListenableBuilder(
                listenable: SecretaryDock.instance,
                builder: (context, _) => SwitchListTile(
                  key: const ValueKey('secretary-dock-switch'),
                  secondary: const Icon(CupertinoIcons.chat_bubble_text),
                  title: const Text('秘書を表示'),
                  subtitle: const Text('右下の秘書ボタンを、すべての画面に出す'),
                  value: SecretaryDock.instance.enabled,
                  onChanged: (v) => SecretaryDock.instance.enabled = v,
                ),
              ),
              ListTile(
                leading: const Icon(CupertinoIcons.desktopcomputer),
                title: const Text('自宅サーバー・同期'),
                trailing: const Icon(CupertinoIcons.chevron_forward, size: 18),
                onTap: () => Navigator.pop(sheetContext, 'homeServer'),
              ),
              ListTile(
                leading: const Icon(CupertinoIcons.arrow_down_circle),
                title: const Text('ノートを前もって保存'),
                subtitle: Text(PrefetchSettings.load().label),
                trailing: const Icon(CupertinoIcons.chevron_forward, size: 18),
                onTap: () => Navigator.pop(sheetContext, 'prefetch'),
              ),
            ],
          ),
        ),
      ),
    );
    if (!mounted || action == null) return;
    switch (action) {
      case 'dashboard':
        _openDashboard();
      case 'notifications':
        await _openNotificationSettings();
      case 'theme':
        await _openThemeSettings();
      case 'homeServer':
        await HomeServerSheet.show(context);
      case 'prefetch':
        await PrefetchSettingsSheet.show(context);
    }
  }

  /// 全プリントを横断して、忘却曲線ベースで復習期限が来ている付箋を集める
  /// (「今日の復習」用)。期限切れが古い(=一番放置されている)順に出題する。
  List<QuizTarget> _dueTargets(List<StudyDocument> docs) {
    // 期限は時刻で変わるので、ノートが変わったときと、分が変わったときだけ数え直す。
    final now = DateTime.now();
    final rev = context.read<LibraryProvider>().revision;
    final minute = now.millisecondsSinceEpoch ~/ 60000;
    final cached = _dueCache;
    if (cached != null &&
        identical(_dueCacheDocs, docs) &&
        _dueCacheRevision == rev &&
        _dueCacheMinute == minute) {
      return cached;
    }
    final result = _computeDueTargets(docs, now);
    _dueCache = result;
    _dueCacheDocs = docs;
    _dueCacheRevision = rev;
    _dueCacheMinute = minute;
    return result;
  }

  List<QuizTarget>? _dueCache;
  List<StudyDocument>? _dueCacheDocs;
  int _dueCacheRevision = -1;
  int _dueCacheMinute = -1;

  List<QuizTarget> _computeDueTargets(List<StudyDocument> docs, DateTime now) {
    final targets = <QuizTarget>[];
    for (final doc in docs) {
      for (final page in doc.pages) {
        for (final s in page.stickers) {
          if (isDue(s, now)) targets.add(QuizTarget(doc, page, s));
        }
      }
    }
    targets.sort((a, b) {
      final ad = a.sticker.nextReviewAt;
      final bd = b.sticker.nextReviewAt;
      if (ad == null && bd == null) {
        return b.sticker.wrongCount.compareTo(a.sticker.wrongCount);
      }
      if (ad == null) return -1;
      if (bd == null) return 1;
      return ad.compareTo(bd);
    });
    return targets.length > 30 ? targets.sublist(0, 30) : targets;
  }

  /// 今日の分がないときに表示する、次の復習予定(最も近いnextReviewAt)。
  (DateTime, int)? _nextReviewInfo(List<StudyDocument> docs) {
    DateTime? earliest;
    for (final doc in docs) {
      for (final page in doc.pages) {
        for (final s in page.stickers) {
          final due = s.nextReviewAt;
          if (due == null) continue;
          if (earliest == null || due.isBefore(earliest)) earliest = due;
        }
      }
    }
    if (earliest == null) return null;
    final day = DateTime(earliest.year, earliest.month, earliest.day);
    var count = 0;
    for (final doc in docs) {
      for (final page in doc.pages) {
        for (final s in page.stickers) {
          final due = s.nextReviewAt;
          if (due == null) continue;
          final d = DateTime(due.year, due.month, due.day);
          if (d == day) count++;
        }
      }
    }
    return (earliest, count);
  }

  /// ウィジェットの「復習」: ホームの「暗記マーカー」と「カード」の今日の復習の合計
  /// (アプリの表示と同じ数え方。暗記マーカーは今日の分を済ませたら0)。
  int _reviewCountForWidget(List<StudyDocument> docs) {
    final markers = context.read<ReviewDoneService>().todayReviewDone
        ? 0
        : _dueTargets(docs).length;
    return markers + _cardsDue();
  }

  void _scheduleWidgetSnapshot(List<StudyDocument> documents) {
    _snapshotDocs = documents;
    final integration = context.read<IosIntegrationService>();
    if (!integration.isAvailable) return;
    final rev = context.read<LibraryProvider>().revision;
    if (!identical(_totalsDocs, documents) || _totalsRevision != rev) {
      var pages = 0;
      var latest = DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
      for (final document in documents) {
        pages += document.pages.length;
        if (document.updatedAt.isAfter(latest)) latest = document.updatedAt;
      }
      _totalPages = pages;
      _totalsUpdatedAt = latest;
      _totalsDocs = documents;
      _totalsRevision = rev;
    }
    final totalPages = _totalPages;
    final updatedAt = _totalsUpdatedAt;
    final lastNote = documents.isEmpty ? null : documents.first;
    final goal = StudyGoals.instance.main;
    final snapshot = IosWidgetSnapshot(
      agenda: _agendaSnapshot(),
      goal: goal == null
          ? null
          : IosGoalSnapshot(title: goal.title, date: goal.date),
      totalNotes: documents.length,
      totalPages: totalPages,
      dueReviews: _reviewCountForWidget(documents),
      lastNoteId: lastNote?.id,
      lastNoteTitle: lastNote?.title,
      updatedAt: updatedAt,
      recentNotes: [
        for (final document in documents.take(8))
          IosRecentNoteSnapshot(
            id: document.id,
            title: document.title,
            subject: document.subject,
          ),
      ],
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(integration.updateWidgetSnapshot(snapshot));
    });
  }

  Future<void> _startTodayReview(List<QuizTarget> targets) async {
    final repo = context.read<StudyRepository>();
    final reviewDone = context.read<ReviewDoneService>();
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => QuizScreen(
          targets: targets,
          progressKey: QuizProgress.keyForToday(DateTime.now()),
          onAnswer: (t, grade) =>
              repo.recordStickerAnswer(t.doc, t.page, t.sticker, grade),
          // 最後まで答えたときだけ「今日の復習」を済みにする(途中で閉じたら、続きからできる)。
          onFinished: reviewDone.markReviewDone,
        ),
      ),
    );
  }

  Future<void> _generateGroupQuiz(
      String group, List<StudyDocument> docsInGroup) async {
    if (_generatingGroup != null) return;
    final messenger = ScaffoldMessenger.of(context);
    final lib = context.read<LibraryProvider>();
    final repo = context.read<StudyRepository>();
    final previousBatches =
        lib.groupQuizBatches.where((b) => b.group == group).toList();
    setState(() => _generatingGroup = group);

    GroupQuizBatch? batch;
    Object? error;
    try {
      batch = await ClaudeService().generateQuizForGroup(
          group, docsInGroup, repo,
          previousBatches: previousBatches);
    } catch (e) {
      error = e;
    }
    if (!mounted) return;
    setState(() => _generatingGroup = null);

    if (error != null) {
      messenger.showSnackBar(SnackBar(content: Text('AI生成に失敗しました: $error')));
      return;
    }
    if (batch == null || batch.items.isEmpty) {
      messenger
          .showSnackBar(const SnackBar(content: Text('生成できる苦手ポイントがありません')));
      return;
    }

    await lib.addGroupQuizBatch(batch);
    final saved = batch;
    messenger.showSnackBar(
      SnackBar(
        content: const Text('AIがフォルダの類似問題を作成し、保存しました'),
        duration: const Duration(seconds: 6),
        action: SnackBarAction(
          label: '見る',
          onPressed: () {
            if (!mounted) return;
            _openGroupBatch(saved);
          },
        ),
      ),
    );
  }

  Future<void> _openGroupBatch(GroupQuizBatch batch) {
    final lib = context.read<LibraryProvider>();
    return openAiStudy(
      context,
      items: batch.items,
      onAnswer: (item, correct) =>
          _recordGroupAnswer(lib, batch, item, correct),
    );
  }

  void _recordGroupAnswer(LibraryProvider lib, GroupQuizBatch batch,
      AiQuizItem item, bool correct) {
    if (correct) {
      item.correctCount++;
    } else {
      item.wrongCount++;
    }
    item.lastWrong = !correct;
    item.lastReviewedAt = DateTime.now();
    lib.addGroupQuizBatch(batch);
  }

  /// 文字を打っている最中か(Delete・⌘A などをノートの操作に取らないため)。
  bool _typingInTextField() {
    final focus = FocusManager.instance.primaryFocus;
    return focus?.context?.findAncestorWidgetOfExactType<EditableText>() !=
        null;
  }

  /// キーボードショートカット: ⌘N 新規、⌘F 検索、⌘A すべて選択(選択中)、
  /// Esc 選択をやめる、Delete / ⌘⌫ ゴミ箱へ。
  Map<ShortcutActivator, VoidCallback> _shortcutBindings() {
    void selectAll() {
      if (!_selecting || _typingInTextField()) return;
      final visible = _visibleDocs(context.read<LibraryProvider>());
      setState(() => _selected.addAll(visible.map((d) => d.id)));
    }

    void esc() {
      if (_selecting) _endSelecting();
    }

    void deleteSelected() {
      if (!_selecting || _selected.isEmpty || _typingInTextField()) return;
      final lib = context.read<LibraryProvider>();
      if (_page == _LibraryPage.trash) {
        _deleteSelected(lib);
      } else {
        _trashSelected(lib);
      }
    }

    void newNote() {
      if (_page != _LibraryPage.trash) _createNoteWithForm();
    }

    void search() => _searchFocus.requestFocus();
    return {
      const SingleActivator(LogicalKeyboardKey.keyN, meta: true): newNote,
      const SingleActivator(LogicalKeyboardKey.keyN, control: true): newNote,
      const SingleActivator(LogicalKeyboardKey.keyF, meta: true): search,
      const SingleActivator(LogicalKeyboardKey.keyF, control: true): search,
      const SingleActivator(LogicalKeyboardKey.keyA, meta: true): selectAll,
      const SingleActivator(LogicalKeyboardKey.keyA, control: true): selectAll,
      const SingleActivator(LogicalKeyboardKey.escape): esc,
      const SingleActivator(LogicalKeyboardKey.delete): deleteSelected,
      const SingleActivator(LogicalKeyboardKey.backspace): deleteSelected,
      const SingleActivator(LogicalKeyboardKey.backspace, meta: true):
          deleteSelected,
    };
  }

  /// いちばん上(「すべて」)にいて、選択中でもないか。そうでなければ「戻る」は一つ上へ行く。
  bool get _atTop =>
      !_selecting &&
      _libraryQuery.isEmpty &&
      _page == _LibraryPage.folder &&
      _folder.isEmpty;

  /// 戻るジェスチャー・戻るキー: 選択をやめる → 一つ上のフォルダへ → 「すべて」へ。
  void _goUp() {
    if (_selecting) {
      _endSelecting();
    } else if (_page == _LibraryPage.folder && _folder.isNotEmpty) {
      setState(() => _folder = FolderStore.parentOf(_folder));
    } else {
      _select(_LibraryPage.folder);
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: _atTop,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _goUp();
      },
      child: CallbackShortcuts(
        bindings: _shortcutBindings(),
        child: Focus(autofocus: true, child: _buildLibrary(context)),
      ),
    );
  }

  Widget _buildLibrary(BuildContext context) {
    final lib = context.watch<LibraryProvider>();
    final repo = context.read<StudyRepository>();
    final width = MediaQuery.sizeOf(context).width;
    final compact = width < 600;
    // iPad・Macでは左にサイドメニューを常に出す(ボタンで隠せる)。iPhoneは引き出し。
    final wide = width >= 700;
    final showSidebar = wide && _sidebarOpen;
    final todayTargets = _dueTargets(lib.documents);
    _scheduleWidgetSnapshot(lib.documents);
    final query = _libraryQuery.trim().toLowerCase();
    final visibleDocuments = query.isEmpty
        ? lib.documents
        : lib.documents.where((doc) => noteMatchesQuery(doc, query)).toList();
    final atHome = _page == _LibraryPage.folder && _folder.isEmpty;
    final title = switch (_page) {
      _LibraryPage.unfiled => '未分類',
      _LibraryPage.favorites => 'お気に入り',
      _LibraryPage.trash => 'ゴミ箱',
      _LibraryPage.folder =>
        _folder.isEmpty ? 'ノート' : FolderStore.nameOf(_folder),
    };

    final scaffold = Scaffold(
      drawer: wide
          ? null
          : Drawer(
              width: 300,
              child: SafeArea(
                child: _sidebar(context, lib, inDrawer: true),
              ),
            ),
      appBar: AppBar(
        toolbarHeight: compact ? 58 : 70,
        automaticallyImplyLeading: false,
        leadingWidth: _selecting ? 96 : null,
        leading: _selecting
            ? TextButton(
                onPressed: _endSelecting,
                child: const Text('キャンセル'),
              )
            : showSidebar
                ? null
                : Builder(
                    builder: (context) => IconButton(
                      tooltip: 'サイドメニュー',
                      icon: const Icon(CupertinoIcons.sidebar_left),
                      onPressed: () => wide
                          ? setState(() => _sidebarOpen = true)
                          : Scaffold.of(context).openDrawer(),
                    ),
                  ),
        title: Text(
          _selecting
              ? (_selected.isEmpty && _selectedFolders.isEmpty
                  ? '選択'
                  : '${_selected.length + _selectedFolders.length}件を選択')
              : title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: (compact
                  ? Theme.of(context).textTheme.headlineSmall
                  : Theme.of(context).textTheme.headlineMedium)
              ?.copyWith(
            fontWeight: FontWeight.w700,
            letterSpacing: -0.8,
          ),
        ),
        centerTitle: false,
        actions: _selecting
            ? [
                TextButton(
                  onPressed: () {
                    final visible = _visibleDocs(lib);
                    setState(() {
                      if (visible.every((d) => _selected.contains(d.id))) {
                        _selected.clear();
                      } else {
                        _selected.addAll(visible.map((d) => d.id));
                      }
                    });
                  },
                  child: Text(
                      _visibleDocs(lib).every((d) => _selected.contains(d.id))
                          ? 'すべて解除'
                          : 'すべて選択'),
                ),
                const SizedBox(width: 8),
              ]
            : [
                // iOS 26 のツールバーのように、近くのボタンは1つのガラスにまとめる。
                GlassCapsule(
                  children: [
                    _sortButton(),
                    GlassIconButton(
                      icon: CupertinoIcons.checkmark_circle,
                      tooltip: '選択',
                      onPressed: () => setState(() {
                        _selecting = true;
                        _selected.clear();
                        _selectedFolders.clear();
                      }),
                    ),
                    if (!showSidebar)
                      AnimatedBuilder(
                        animation: SecretaryService.instance,
                        builder: (context, _) => GlassIconButton(
                          icon: CupertinoIcons.chat_bubble_text,
                          tooltip: '秘書',
                          badge: SecretaryService.instance.badgeCount,
                          onPressed: _openSecretary,
                        ),
                      ),
                    // サイドメニューに「問題」があるときは、ここには出さない(重複)。
                    if (!compact && !showSidebar)
                      AnimatedBuilder(
                        animation: AssignmentService.instance,
                        builder: (context, _) => GlassIconButton(
                          icon: CupertinoIcons.doc_checkmark,
                          tooltip: '問題',
                          badge: AssignmentService.instance.todoCount,
                          onPressed: _openAssignments,
                        ),
                      ),
                    if (_page != _LibraryPage.trash && !compact)
                      GlassIconButton(
                        icon: CupertinoIcons.folder_badge_plus,
                        tooltip: '新しいフォルダ',
                        onPressed: () => _createFolder(
                            _page == _LibraryPage.folder ? _folder : ''),
                      ),
                    if (!showSidebar)
                      GlassIconButton(
                        icon: CupertinoIcons.ellipsis,
                        tooltip: 'その他',
                        onPressed: _openMoreMenu,
                      ),
                  ],
                ),
                // iPhoneも、Apple純正アプリのように右上に新規作成ボタンを置く(ノートに重ならない)。
                if (_page != _LibraryPage.trash &&
                    (!compact || lib.documents.isNotEmpty)) ...[
                  const SizedBox(width: 8),
                  Builder(
                    builder: (buttonContext) => _NewNoteButton(
                        key: const ValueKey('compose-button'),
                        onPressed: () =>
                            _showNewMenu(_centerOf(buttonContext))),
                  ),
                ],
                const SizedBox(width: 14),
              ],
      ),
      bottomNavigationBar:
          _selecting ? SecretaryLift(child: _selectionBar(context, lib)) : null,
      body: SafeArea(
        top: false,
        bottom: false,
        child: Column(
          children: [
            _librarySearchBar(context, compact: compact),
            Expanded(
              child: AnimatedBuilder(
                animation: FolderStore.instance,
                builder: (context, _) {
                  if (lib.loading) {
                    return const Center(child: CircularProgressIndicator());
                  }
                  if (query.isNotEmpty) {
                    return visibleDocuments.isEmpty
                        ? _emptySearchState(context)
                        : _groupedList(context, repo, lib, visibleDocuments,
                            compact: compact);
                  }
                  switch (_page) {
                    case _LibraryPage.trash:
                      return _trashView(context, repo, lib, compact: compact);
                    case _LibraryPage.unfiled:
                      return _unfiledView(context, repo, lib, compact: compact);
                    case _LibraryPage.favorites:
                      return _favoritesView(context, repo, lib,
                          compact: compact);
                    case _LibraryPage.folder:
                      if (atHome &&
                          lib.documents.isEmpty &&
                          FolderStore.instance.allFolders(const []).isEmpty) {
                        return _emptyState(context);
                      }
                      return _folderView(context, repo, lib,
                          compact: compact,
                          header: atHome
                              ? Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    BriefCard(
                                      onOpen: _openAgenda,
                                      onRebuild: () =>
                                          _openAgenda(rebuildOnOpen: true),
                                    ),
                                    _todayDashboard(context, todayTargets,
                                        compact: compact),
                                  ],
                                )
                              : null);
                  }
                },
              ),
            ),
          ],
        ),
      ),
    );
    if (!showSidebar) return scaffold;
    // サイドメニューは、風景の上に浮かぶガラスのパネルにする。
    return Row(
      children: [
        SafeArea(
          right: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 12, 0, 12),
            child: SizedBox(
              width: 252,
              child: GlassSurface(
                radius: AppleDesign.radiusXl,
                liquid: true,
                shadows: AppleDesign.shadowCard(context),
                child: Material(
                  type: MaterialType.transparency,
                  child: _sidebar(context, lib, inDrawer: false),
                ),
              ),
            ),
          ),
        ),
        Expanded(child: scaffold),
      ],
    );
  }

  // ---- サイドメニュー ----

  void _select(_LibraryPage page, {String folder = '', bool inDrawer = false}) {
    setState(() {
      _page = page;
      _folder = folder;
      _selecting = false;
      _selected.clear();
      _selectedFolders.clear();
      // 開いたフォルダの親は、サイドメニューでも開いておく。
      var p = FolderStore.parentOf(folder);
      while (p.isNotEmpty) {
        _expandedFolders.add(p);
        p = FolderStore.parentOf(p);
      }
    });
    if (inDrawer) Navigator.maybePop(context);
  }

  Widget _sidebar(BuildContext context, LibraryProvider lib,
      {required bool inDrawer}) {
    final theme = Theme.of(context);
    final unfiled = _memo(lib, 'unfiledCount',
        () => lib.documents.where((d) => d.group.isEmpty).length);
    return AnimatedBuilder(
      animation:
          Listenable.merge([FolderStore.instance, AssignmentService.instance]),
      builder: (context, _) {
        final roots = _childFolders(lib, '');
        return ListView(
          padding: const EdgeInsets.fromLTRB(10, 8, 10, 24),
          children: [
            Row(
              children: [
                const SizedBox(width: 10),
                Expanded(
                  child: Text('プリントノート',
                      style: theme.textTheme.titleMedium
                          ?.copyWith(fontWeight: FontWeight.w700)),
                ),
                IconButton(
                  tooltip: '設定・その他',
                  icon: const Icon(CupertinoIcons.gear),
                  onPressed: _openMoreMenu,
                ),
                IconButton(
                  tooltip: inDrawer ? '閉じる' : 'サイドメニューを隠す',
                  icon: const Icon(CupertinoIcons.sidebar_left),
                  onPressed: inDrawer
                      ? () => Navigator.maybePop(context)
                      : () => setState(() => _sidebarOpen = false),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 2),
              child: Text('学習',
                  style: theme.textTheme.labelMedium?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                      fontWeight: FontWeight.w600)),
            ),
            AnimatedBuilder(
              animation: AgendaService.instance,
              builder: (context, _) => _sidebarRow(
                context,
                icon: CupertinoIcons.calendar_today,
                label: '今日の予定',
                count: _agendaLeft().length,
                highlightCount: true,
                selected: false,
                onTap: () {
                  if (inDrawer) Navigator.maybePop(context);
                  _openAgenda();
                },
              ),
            ),
            AnimatedBuilder(
              animation: SecretaryService.instance,
              builder: (context, _) => _sidebarRow(
                context,
                icon: CupertinoIcons.chat_bubble_text,
                label: '秘書',
                count: SecretaryService.instance.badgeCount,
                highlightCount: true,
                selected: false,
                onTap: () {
                  if (inDrawer) Navigator.maybePop(context);
                  _openSecretary();
                },
              ),
            ),
            _sidebarRow(
              context,
              icon: CupertinoIcons.doc_checkmark,
              label: '問題',
              count: AssignmentService.instance.todoCount,
              highlightCount: true,
              selected: false,
              onTap: () {
                if (inDrawer) Navigator.maybePop(context);
                _openAssignments();
              },
            ),
            AnimatedBuilder(
              animation: FlashcardStore.instance,
              builder: (context, _) => _sidebarRow(
                context,
                icon: CupertinoIcons.rectangle_stack,
                label: 'カード',
                count: _cardsDue(),
                highlightCount: true,
                selected: false,
                onTap: () {
                  if (inDrawer) Navigator.maybePop(context);
                  _openFlashcards();
                },
              ),
            ),
            _sidebarRow(
              context,
              icon: CupertinoIcons.calendar,
              label: '受講予定表',
              count: 0,
              selected: false,
              onTap: () {
                if (inDrawer) Navigator.maybePop(context);
                _openSapuri();
              },
            ),
            _sidebarRow(
              context,
              icon: CupertinoIcons.headphones,
              label: '今朝の音声',
              count: 0,
              selected: false,
              onTap: () {
                if (inDrawer) Navigator.maybePop(context);
                _openMorningAudio();
              },
            ),
            const SizedBox(height: 6),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 2),
              child: Text('ライブラリ',
                  style: theme.textTheme.labelMedium?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                      fontWeight: FontWeight.w600)),
            ),
            _sidebarRow(
              context,
              icon: CupertinoIcons.square_grid_2x2,
              label: 'すべて',
              count: lib.documents.length,
              selected: _page == _LibraryPage.folder && _folder.isEmpty,
              onTap: () => _select(_LibraryPage.folder, inDrawer: inDrawer),
            ),
            AnimatedBuilder(
              animation: FolderStore.instance,
              builder: (context, _) => _sidebarRow(
                context,
                icon: CupertinoIcons.star,
                label: 'お気に入り',
                count: lib.favorites.length +
                    FolderStore.instance.favoritePaths.length,
                selected: _page == _LibraryPage.favorites,
                onTap: () =>
                    _select(_LibraryPage.favorites, inDrawer: inDrawer),
              ),
            ),
            _sidebarRow(
              context,
              icon: CupertinoIcons.tray,
              label: '未分類',
              count: unfiled,
              selected: _page == _LibraryPage.unfiled,
              onTap: () => _select(_LibraryPage.unfiled, inDrawer: inDrawer),
              onDrop: (doc) => _moveDocWithUndo(lib, doc, ''),
            ),
            _sidebarRow(
              context,
              icon: CupertinoIcons.trash,
              label: 'ゴミ箱',
              count: lib.trash.length,
              selected: _page == _LibraryPage.trash,
              onTap: () => _select(_LibraryPage.trash, inDrawer: inDrawer),
              onDrop: (doc) => _trashDocument(doc),
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                const SizedBox(width: 12),
                Expanded(
                  child: Text('フォルダ',
                      style: theme.textTheme.labelMedium?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                          fontWeight: FontWeight.w600)),
                ),
                IconButton(
                  tooltip: '新しいフォルダ',
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(CupertinoIcons.plus, size: 18),
                  onPressed: () async {
                    final created = await _createFolder('');
                    if (created != null) {
                      _select(_LibraryPage.folder, folder: created);
                    }
                  },
                ),
                IconButton(
                  tooltip: _foldersExpanded ? 'たたむ' : 'ひろげる',
                  visualDensity: VisualDensity.compact,
                  icon: AnimatedRotation(
                    turns: _foldersExpanded ? 0.25 : 0,
                    duration: Motion.medium,
                    curve: Motion.standard,
                    child: const Icon(CupertinoIcons.chevron_right, size: 15),
                  ),
                  onPressed: () =>
                      setState(() => _foldersExpanded = !_foldersExpanded),
                ),
              ],
            ),
            AnimatedSize(
              duration: Motion.medium,
              curve: Motion.standard,
              alignment: Alignment.topCenter,
              child: Column(
                children: [
                  if (_foldersExpanded)
                    for (final path in roots)
                      ..._sidebarFolder(context, lib, path, 0,
                          inDrawer: inDrawer),
                  if (_foldersExpanded && roots.isEmpty)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                      child:
                          Text('＋でフォルダを作れます', style: theme.textTheme.bodySmall),
                    ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  List<Widget> _sidebarFolder(
      BuildContext context, LibraryProvider lib, String path, int depth,
      {required bool inDrawer}) {
    final children = FolderStore.instance.childrenOf(path, lib.documents);
    final expanded = _expandedFolders.contains(path);
    final selected = _page == _LibraryPage.folder && _folder == path;
    final count = _memo(
        lib,
        'count:$path',
        () => lib.documents
            .where((d) => FolderStore.isWithin(d.group, path))
            .length);
    return [
      _sidebarRow(
        context,
        icon: selected ? CupertinoIcons.folder_fill : CupertinoIcons.folder,
        iconColor: FolderStore.instance.colorOf(path) == 0
            ? null
            : Color(FolderStore.instance.colorOf(path)),
        label: FolderStore.nameOf(path),
        count: count,
        indent: 14.0 * (depth + 1),
        selected: selected,
        onTap: () {
          if (children.isNotEmpty) setState(() => _expandedFolders.add(path));
          _select(_LibraryPage.folder, folder: path, inDrawer: inDrawer);
        },
        onMenu: (at) => _showFolderMenu(path, at),
        onDrop: (doc) => _moveDocWithUndo(lib, doc, path),
        trailing: children.isEmpty
            ? null
            : IconButton(
                visualDensity: VisualDensity.compact,
                tooltip: expanded ? 'たたむ' : 'ひろげる',
                icon: Icon(
                  expanded
                      ? CupertinoIcons.chevron_down
                      : CupertinoIcons.chevron_right,
                  size: 16,
                ),
                onPressed: () => setState(() => expanded
                    ? _expandedFolders.remove(path)
                    : _expandedFolders.add(path)),
              ),
      ),
      if (expanded)
        for (final child in children)
          ..._sidebarFolder(context, lib, child, depth + 1, inDrawer: inDrawer),
    ];
  }

  /// サイドメニューの1行。[onDrop] があれば、ノートをドラッグして入れられる。
  Widget _sidebarRow(
    BuildContext context, {
    required IconData icon,
    required String label,
    required int count,
    required bool selected,
    required VoidCallback onTap,
    void Function(Offset at)? onMenu,
    void Function(StudyDocument doc)? onDrop,
    Widget? trailing,
    Color? iconColor,
    double indent = 0,
    bool highlightCount = false,
  }) {
    final theme = Theme.of(context);
    final tint = theme.colorScheme.primary;
    Widget row(bool dropping) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 0.5),
          child: _SidebarRowSurface(
            selected: selected,
            dropping: dropping,
            onTap: onTap,
            onMenu: onMenu,
            child: SizedBox(
              height: 44,
              child: Row(
                children: [
                  SizedBox(width: 10 + indent),
                  Icon(icon,
                      size: 17,
                      color: selected
                          ? tint
                          : iconColor ?? AppleDesign.secondaryLabel(context)),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: AppleDesign.label(context),
                          fontWeight:
                              selected ? FontWeight.w600 : FontWeight.w400,
                        )),
                  ),
                  if (count > 0)
                    Text('$count',
                        style: theme.textTheme.labelMedium?.copyWith(
                          color: highlightCount
                              ? tint
                              : AppleDesign.tertiaryLabel(context),
                          fontWeight: highlightCount
                              ? FontWeight.w600
                              : FontWeight.w500,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        )),
                  if (trailing != null) trailing else const SizedBox(width: 12),
                ],
              ),
            ),
          ),
        );
    if (onDrop == null) return row(false);
    return DragTarget<StudyDocument>(
      onWillAcceptWithDetails: (_) => true,
      onAcceptWithDetails: (d) => onDrop(d.data),
      builder: (context, candidates, _) => row(candidates.isNotEmpty),
    );
  }

  // ---- 複数選択・並び替え ----

  /// 選択中: 押すと選ぶ/外す。右上に丸いチェックを出す。
  Widget _selectableCard(StudyDocument doc, Widget body) {
    final selected = _selected.contains(doc.id);
    return GestureDetector(
      key: ValueKey('select-${doc.id}'),
      behavior: HitTestBehavior.opaque,
      onTap: () => _toggleSelect(doc),
      child: Stack(
        fit: StackFit.expand,
        children: [
          AbsorbPointer(
            child: AnimatedScale(
              scale: selected ? 0.94 : 1,
              duration: Motion.medium,
              curve: Motion.settle,
              child: body,
            ),
          ),
          Positioned(
            top: 8,
            right: 8,
            child: DecoratedBox(
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: selected ? null : Colors.white.withValues(alpha: 0.9),
                boxShadow: const [
                  BoxShadow(color: Color(0x26000000), blurRadius: 6),
                ],
              ),
              child: CheckCircle(checked: selected, size: 24),
            ),
          ),
        ],
      ),
    );
  }

  /// 今の画面に出ているノート(すべて選択に使う)。
  List<StudyDocument> _visibleDocs(LibraryProvider lib) {
    final query = _libraryQuery.trim().toLowerCase();
    if (query.isNotEmpty) {
      return lib.documents.where((doc) => noteMatchesQuery(doc, query)).toList();
    }
    return switch (_page) {
      _LibraryPage.trash => lib.trash,
      _LibraryPage.favorites => lib.favorites,
      _LibraryPage.unfiled => [
          for (final d in lib.documents)
            if (d.group.isEmpty) d
        ],
      _LibraryPage.folder => [
          for (final d in lib.documents)
            if (d.group == _folder) d
        ],
    };
  }

  List<StudyDocument> _selectedDocs(LibraryProvider lib) => [
        for (final d in [...lib.documents, ...lib.trash])
          if (_selected.contains(d.id)) d,
      ];

  /// 選択中に画面の下に出す操作。狭い画面では横にスクロールでき、はみ出さない。
  Widget _selectionBar(BuildContext context, LibraryProvider lib) {
    final count = _selected.length + _selectedFolders.length;
    final enabled = count > 0;
    final hasDocs = _selected.isNotEmpty;
    final inTrash = _page == _LibraryPage.trash;
    final red = AppleDesign.red;
    ({
      IconData icon,
      String label,
      VoidCallback onPressed,
      Color? color,
      Key? key
    }) action(IconData icon, String label, VoidCallback onPressed,
            {Color? color, Key? key}) =>
        (
          icon: icon,
          label: label,
          onPressed: onPressed,
          color: color,
          key: key
        );

    final actions = inTrash
        ? [
            action(CupertinoIcons.arrow_uturn_left, '元に戻す',
                () => _restoreSelected(lib)),
            action(Icons.delete_forever_outlined, '完全に削除',
                () => _deleteSelected(lib),
                color: red),
          ]
        : [
            action(CupertinoIcons.folder, 'フォルダに移動', () => _moveSelected(lib)),
            action(CupertinoIcons.star, 'お気に入り', () => _favoriteSelected(lib),
                key: const ValueKey('select-favorite')),
            if (hasDocs)
              action(CupertinoIcons.doc_on_doc, '複製',
                  () => _duplicateSelected(lib),
                  key: const ValueKey('select-duplicate')),
            if (hasDocs)
              action(CupertinoIcons.share, '書き出し', () => _exportSelected(lib),
                  key: const ValueKey('select-export')),
            if (hasDocs)
              action(Icons.delete_outline, 'ゴミ箱に入れる', () => _trashSelected(lib),
                  color: red),
          ];
    return Material(
      elevation: 8,
      color: Theme.of(context).colorScheme.surfaceContainer,
      child: SafeArea(
        top: false,
        child: LayoutBuilder(builder: (context, c) {
          // 幅が足りなければ文字を隠してアイコンだけにする(Apple のツールバーと同じ)。
          final narrow = c.maxWidth < 120.0 + actions.length * 128;
          return Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            child: Row(
              children: [
                if (!narrow)
                  Padding(
                    padding: const EdgeInsets.only(left: 4, right: 8),
                    child: Text('$count件を選択中',
                        style: Theme.of(context).textTheme.titleSmall),
                  ),
                Expanded(
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    reverse: true,
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        for (final a in actions)
                          narrow
                              ? Tooltip(
                                  message: a.label,
                                  child: IconButton(
                                    key: a.key,
                                    onPressed: enabled ? a.onPressed : null,
                                    color: a.color,
                                    constraints: const BoxConstraints(
                                        minWidth: 44, minHeight: 44),
                                    icon: Icon(a.icon),
                                  ),
                                )
                              : TextButton.icon(
                                  key: a.key,
                                  onPressed: enabled ? a.onPressed : null,
                                  style: TextButton.styleFrom(
                                    foregroundColor: a.color,
                                    minimumSize: const Size(44, 44),
                                  ),
                                  icon: Icon(a.icon),
                                  label: Text(a.label),
                                ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          );
        }),
      ),
    );
  }

  /// 選んだノート・フォルダのお気に入りを、まとめて付ける(全部付いていれば外す)。
  Future<void> _favoriteSelected(LibraryProvider lib) async {
    final docs = _selectedDocs(lib);
    final allOn = docs.every((d) => d.favorite) &&
        _selectedFolders.every(FolderStore.instance.isFavorite);
    for (final d in docs) {
      await lib.setFavorite(d, !allOn);
    }
    for (final f in _selectedFolders) {
      FolderStore.instance.setFavorite(f, !allOn);
    }
    final n = docs.length + _selectedFolders.length;
    if (!mounted) return;
    _endSelecting();
    _message(allOn ? '$n件をお気に入りから外しました' : '$n件をお気に入りに追加しました');
  }

  Future<void> _duplicateSelected(LibraryProvider lib) async {
    final docs = _selectedDocs(lib);
    final copies = await ActivityCenter.instance.run('複製しています', (task) async {
      final out = <StudyDocument>[];
      for (final d in docs) {
        final c = await lib.duplicate(d);
        if (c != null) out.add(c);
        task.update(progress: out.length / docs.length);
      }
      return out;
    });
    if (!mounted) return;
    _endSelecting();
    _message('${copies.length}冊を複製しました');
  }

  Future<void> _exportSelected(LibraryProvider lib) async {
    final docs = _selectedDocs(lib);
    final repo = context.read<StudyRepository>();
    // iPadの共有シートは出す位置が要る。選択バー(画面の下の中央)のあたりから出す。
    final size = MediaQuery.sizeOf(context);
    final origin = Rect.fromCenter(
        center: Offset(size.width / 2, size.height - 40), width: 44, height: 44);
    _endSelecting();
    await ActivityCenter.instance.run('PDFを書き出しています', (task) {
      task.enableCancel();
      task.update(progress: 0);
      return shareDocumentsPdf(docs, repo,
          origin: origin,
          isCancelled: () => task.cancelled,
          onProgress: (f) => task.update(progress: f),
          onError: (e) => _message('書き出しに失敗しました: $e'));
    });
  }

  Future<void> _moveSelected(LibraryProvider lib) async {
    final docs = _selectedDocs(lib);
    final folders = _selectedFolders.toList();
    final target = await _pickFolder(
        title: '${docs.length + folders.length}件の移動先',
        current:
            docs.length == 1 && folders.isEmpty ? docs.single.group : '\u0000');
    if (target == null) return;
    final before = {for (final d in docs) d: d.group};
    for (final doc in docs) {
      await lib.moveToFolder(doc, target);
    }
    final undos = <Future<void> Function()>[];
    for (final f in folders) {
      if (!_canMoveFolderInto(f, target)) continue;
      final moved = await lib.moveFolder(
          f, FolderStore.join(target, FolderStore.nameOf(f)));
      undos.add(moved.undo);
    }
    if (!mounted) return;
    _endSelecting();
    final n = docs.length + undos.length;
    showUndoSnackBar(
      context,
      target.isEmpty
          ? '$n件をフォルダの外に出しました'
          : '$n件を「${FolderStore.nameOf(target)}」に移しました',
      () async {
        for (final u in undos.reversed) {
          await u();
        }
        for (final e in before.entries) {
          await lib.moveToFolder(e.key, e.value);
        }
      },
    );
  }

  Future<void> _trashSelected(LibraryProvider lib) async {
    final docs = _selectedDocs(lib);
    for (final doc in docs) {
      await lib.moveToTrash(doc);
    }
    if (!mounted) return;
    _endSelecting();
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text('${docs.length}冊をゴミ箱に入れました'),
        action: SnackBarAction(
          label: '元に戻す',
          onPressed: () async {
            for (final doc in docs) {
              await lib.restore(doc);
            }
          },
        ),
      ));
  }

  Future<void> _restoreSelected(LibraryProvider lib) async {
    final docs = _selectedDocs(lib);
    for (final doc in docs) {
      await lib.restore(doc);
    }
    if (!mounted) return;
    _endSelecting();
    _message('${docs.length}冊を元に戻しました');
  }

  Future<void> _deleteSelected(LibraryProvider lib) async {
    final docs = _selectedDocs(lib);
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('完全に削除'),
        content: Text('${docs.length}冊を完全に削除しますか?\nこの操作は元に戻せません。'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('キャンセル')),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            style: FilledButton.styleFrom(backgroundColor: Colors.red),
            child: const Text('削除'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    for (final doc in docs) {
      await lib.delete(doc);
    }
    if (mounted) _endSelecting();
  }

  void _message(String text) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  Widget _sortButton() => PopupMenuButton<_LibrarySort>(
        tooltip: '並び替え',
        padding: EdgeInsets.zero,
        style: IconButton.styleFrom(
            minimumSize: const Size(38, 38), fixedSize: const Size(38, 38)),
        icon: Icon(CupertinoIcons.arrow_up_arrow_down,
            size: 18, color: AppleDesign.label(context)),
        onSelected: _setSort,
        itemBuilder: (context) => [
          for (final sort in _LibrarySort.values)
            CheckedPopupMenuItem(
              value: sort,
              checked: sort == _sort,
              child: Text(sort.label),
            ),
        ],
      );

  // ---- 未分類・ゴミ箱 ----

  Widget _docGrid(
    BuildContext context,
    List<StudyDocument> docs,
    Widget Function(StudyDocument doc) card, {
    required bool compact,
  }) {
    final pad = compact ? 12.0 : 16.0;
    return SliverPadding(
      padding: EdgeInsets.fromLTRB(pad, compact ? 8 : 12, pad, 8),
      sliver: SliverGrid(
        gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
          maxCrossAxisExtent: compact ? 190 : 230,
          mainAxisSpacing: compact ? 10 : 14,
          crossAxisSpacing: compact ? 10 : 14,
          childAspectRatio: compact ? 0.74 : 0.76,
        ),
        delegate: SliverChildBuilderDelegate(
          (context, i) => card(docs[i]),
          childCount: docs.length,
        ),
      ),
    );
  }

  Widget _emptyMessage(BuildContext context, String text) => Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Text(
            text,
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant),
          ),
        ),
      );

  Widget _unfiledView(
      BuildContext context, StudyRepository repo, LibraryProvider lib,
      {required bool compact}) {
    final docs = _memo(
        lib,
        'unfiledDocs',
        () => _sorted([
              for (final d in lib.documents)
                if (d.group.isEmpty) d
            ]));
    if (docs.isEmpty) {
      return _emptyMessage(context, 'フォルダに入っていないノートはありません。');
    }
    return CustomScrollView(
      slivers: [
        _docGrid(
            context, docs, (d) => _docCard(context, repo, d, compact: compact),
            compact: compact),
        SliverToBoxAdapter(
            child: SizedBox(
                height:
                    compact ? 24 + MediaQuery.paddingOf(context).bottom : 24)),
      ],
    );
  }

  /// お気に入り: 星を付けたフォルダ(押すと開く)と、星を付けたノート。
  Widget _favoritesView(
      BuildContext context, StudyRepository repo, LibraryProvider lib,
      {required bool compact}) {
    final docs = _sorted(lib.favorites);
    return AnimatedBuilder(
      animation: FolderStore.instance,
      builder: (context, _) {
        final folders = [
          for (final f in FolderStore.instance.favoritePaths)
            if (FolderStore.instance.allFolders(lib.documents).contains(f)) f
        ];
        if (docs.isEmpty && folders.isEmpty) {
          return _emptyMessage(context,
              'お気に入りはまだありません。\nノートやフォルダのメニュー(長押し・右クリック)から「お気に入りに追加」できます。');
        }
        final pad = compact ? 12.0 : 16.0;
        return CustomScrollView(
          slivers: [
            if (folders.isNotEmpty)
              SliverPadding(
                padding: EdgeInsets.fromLTRB(pad, 4, pad, 8),
                sliver: SliverToBoxAdapter(
                  child: Wrap(
                    key: const ValueKey('favorite-folders'),
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final path in folders)
                        GestureDetector(
                          onSecondaryTapDown: (d) =>
                              _showFolderMenu(path, d.globalPosition),
                          onLongPressStart: (d) =>
                              _showFolderMenu(path, d.globalPosition),
                          child: ActionChip(
                            avatar: const Icon(CupertinoIcons.folder_fill,
                                size: 18),
                            label: Text(path),
                            onPressed: () =>
                                _select(_LibraryPage.folder, folder: path),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            if (docs.isNotEmpty)
              _docGrid(context, docs,
                  (d) => _docCard(context, repo, d, compact: compact),
                  compact: compact),
            SliverToBoxAdapter(
                child: SizedBox(
                    height: compact
                        ? 24 + MediaQuery.paddingOf(context).bottom
                        : 24)),
          ],
        );
      },
    );
  }

  Future<void> _trashDocument(StudyDocument doc) async {
    final lib = context.read<LibraryProvider>();
    final messenger = ScaffoldMessenger.of(context);
    await lib.moveToTrash(doc);
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text('「${doc.title}」をゴミ箱に入れました'),
        action:
            SnackBarAction(label: '元に戻す', onPressed: () => lib.restore(doc)),
      ));
  }

  Widget _trashView(
      BuildContext context, StudyRepository repo, LibraryProvider lib,
      {required bool compact}) {
    final theme = Theme.of(context);
    final docs = lib.trash;
    if (docs.isEmpty) {
      return _emptyMessage(context,
          'ゴミ箱は空です。\n削除したノートはここに入り、${LibraryProvider.trashDays}日たつと自動で消えます。');
    }
    final pad = compact ? 12.0 : 16.0;
    return CustomScrollView(
      slivers: [
        SliverPadding(
          padding: EdgeInsets.fromLTRB(pad, 4, pad, 0),
          sliver: SliverToBoxAdapter(
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    '押すと元に戻せます。${LibraryProvider.trashDays}日たつと自動で完全に消えます。',
                    style: theme.textTheme.bodySmall
                        ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                  ),
                ),
                TextButton(
                  onPressed: () => _confirmEmptyTrash(lib),
                  style: TextButton.styleFrom(
                      foregroundColor: AppleDesign.red),
                  child: const Text('ゴミ箱を空にする'),
                ),
              ],
            ),
          ),
        ),
        _docGrid(context, docs,
            (d) => _trashCard(context, repo, lib, d, compact: compact),
            compact: compact),
        SliverToBoxAdapter(
            child: SizedBox(
                height:
                    compact ? 24 + MediaQuery.paddingOf(context).bottom : 24)),
      ],
    );
  }

  Widget _trashCard(BuildContext context, StudyRepository repo,
      LibraryProvider lib, StudyDocument doc,
      {required bool compact}) {
    final left = LibraryProvider.trashDays -
        DateTime.now().difference(doc.trashedAt!).inDays;
    if (_selecting) {
      return _selectableCard(
        doc,
        Opacity(
          opacity: 0.75,
          child: _docCardBody(context, repo, doc, compact: compact),
        ),
      );
    }
    return SecondaryClickRegion(
      onMenu: (at) => _showTrashMenu(lib, doc, at),
      child: GestureDetector(
        onTapUp: (d) => _showTrashMenu(lib, doc, d.globalPosition),
        onLongPressStart: (d) => _showTrashMenu(lib, doc, d.globalPosition),
        child: Stack(
          fit: StackFit.expand,
          children: [
            AbsorbPointer(
              child: Opacity(
                opacity: 0.75,
                child: _docCardBody(context, repo, doc, compact: compact),
              ),
            ),
            Positioned(
              top: 8,
              right: 8,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.6),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text('あと${left.clamp(0, LibraryProvider.trashDays)}日',
                    style: const TextStyle(color: Colors.white, fontSize: 12)),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// ゴミ箱のカードのメニュー(タップ・長押し・右クリック)。完全に削除だけは確認する。
  Future<void> _showTrashMenu(
      LibraryProvider lib, StudyDocument doc, Offset at) async {
    await showItemContextMenu(
      context,
      globalPosition: at,
      items: [
        ContextMenuItem(
          label: '元に戻す',
          icon: CupertinoIcons.arrow_uturn_left,
          onTap: () => lib.restore(doc),
        ),
        ContextMenuItem(
          label: '完全に削除',
          icon: CupertinoIcons.trash,
          destructive: true,
          dividerBefore: true,
          onTap: () async {
            final ok = await showDialog<bool>(
              context: context,
              builder: (dialogContext) => AlertDialog(
                title: const Text('完全に削除'),
                content: Text('「${doc.title}」を完全に削除しますか?\nこの操作は元に戻せません。'),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(dialogContext, false),
                      child: const Text('キャンセル')),
                  FilledButton(
                    onPressed: () => Navigator.pop(dialogContext, true),
                    style: FilledButton.styleFrom(backgroundColor: Colors.red),
                    child: const Text('削除'),
                  ),
                ],
              ),
            );
            if (ok == true) await lib.delete(doc);
          },
        ),
      ],
    );
  }

  Future<void> _confirmEmptyTrash(LibraryProvider lib) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('ゴミ箱を空にする'),
        content: Text('ゴミ箱の${lib.trash.length}冊を完全に削除しますか?\nこの操作は元に戻せません。'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('キャンセル')),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            style: FilledButton.styleFrom(backgroundColor: Colors.red),
            child: const Text('空にする'),
          ),
        ],
      ),
    );
    if (ok == true) await lib.emptyTrash();
  }

  Widget _librarySearchBar(BuildContext context, {required bool compact}) {
    return Padding(
      padding: compact
          ? const EdgeInsets.fromLTRB(12, 0, 8, 4)
          : const EdgeInsets.fromLTRB(16, 2, 12, 4),
      child: Row(
        children: [
          Expanded(
            child: CupertinoSearchTextField(
              focusNode: _searchFocus,
              decoration: BoxDecoration(
                color: AppleDesign.isDark(context)
                    ? Colors.white.withValues(alpha: 0.07)
                    : Colors.white.withValues(alpha: 0.55),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: AppleDesign.glassEdge(context)),
              ),
              placeholder: compact ? 'ノートを検索' : 'タイトル・教科・フォルダを検索',
              onChanged: (value) => setState(() => _libraryQuery = value),
            ),
          ),
          const SizedBox(width: 4),
          IconButton(
            tooltip: '本文・手書きも検索',
            icon: Icon(CupertinoIcons.doc_text_search,
                size: 20, color: AppleDesign.secondaryLabel(context)),
            onPressed: _openSearch,
          ),
        ],
      ),
    );
  }

  // ---- 今日のまとめ ----

  /// ライブラリのいちばん上の「今日」。数字の帯(予定・連続日数・復習・カード・問題)と、
  /// 次にやる予定の数行を、1枚の面にまとめる。
  Widget _todayDashboard(BuildContext context, List<QuizTarget> targets,
      {required bool compact}) {
    return AnimatedBuilder(
      animation: Listenable.merge([
        AgendaService.instance,
        AssignmentService.instance,
        FlashcardStore.instance,
        StudyGoals.instance,
      ]),
      builder: (context, _) {
        final theme = Theme.of(context);
        final reviewDone = context.watch<ReviewDoneService>();
        final today = AgendaService.today;
        final agenda = AgendaService.instance.agendaFor(today);
        final items = agenda?.items ?? const <AgendaItem>[];
        final left = _agendaLeft();
        final leftMinutes = left.fold(0, (s, i) => s + i.minutes);
        final nextReview = targets.isEmpty
            ? _nextReviewInfo(context.read<LibraryProvider>().documents)
            : null;
        final problems = AssignmentService.instance.todoCount;
        final reviewCount = reviewDone.todayReviewDone ? 0 : targets.length;
        String startOf(AgendaItem item) {
          for (final b in agenda?.blocks ?? const <AgendaBlock>[]) {
            if (b.items.contains(item)) return b.start;
          }
          return '';
        }

        final now = DateTime.now();
        const weekdays = ['月', '火', '水', '木', '金', '土', '日'];
        // 900pt より狭いと4つ横に並べると窓からはみ出すので、2x2 にする。
        final narrowStrip = compact || MediaQuery.sizeOf(context).width < 1100;
        final dense = narrowStrip;
        final metrics = <Widget>[
          _DashMetric(
            key: const ValueKey('dash-agenda'),
            dense: dense,
            label: '今日の予定',
            value: items.isEmpty ? '–' : '${items.length - left.length}',
            unit: items.isEmpty ? '' : '/${items.length}',
            detail: items.isEmpty
                ? 'まだありません'
                : left.isEmpty
                    ? 'すべて完了'
                    : '残り $leftMinutes分',
            progress: items.isEmpty
                ? null
                : (items.length - left.length) / items.length,
            onTap: _openAgenda,
          ),
          _DashMetric(
            key: const ValueKey('dash-review'),
            dense: dense,
            label: '暗記マーカー',
            value: '$reviewCount',
            unit: '問',
            detail: reviewDone.todayReviewDone && targets.isNotEmpty
                ? '今日は完了'
                : nextReview != null
                    ? '次は ${nextReview.$1.month}/${nextReview.$1.day}'
                    : targets.isEmpty
                        ? '復習なし'
                        : '今日の復習',
            onTap: reviewCount == 0 ? null : () => _startTodayReview(targets),
          ),
          _DashMetric(
            key: const ValueKey('dash-cards'),
            dense: dense,
            label: 'カード',
            value: '${_cardsDue()}',
            unit: '枚',
            detail: '今日の復習',
            onTap: _openFlashcards,
          ),
          _DashMetric(
            key: const ValueKey('dash-problems'),
            dense: dense,
            label: '問題',
            value: '$problems',
            unit: '件',
            detail: problems == 0 ? '未提出なし' : '解いて提出',
            onTap: _openAssignments,
          ),
        ];
        final perRow = narrowStrip ? 2 : metrics.length;
        final rows = <List<Widget>>[
          for (var i = 0; i < metrics.length; i += perRow)
            metrics.sublist(i, (i + perRow).clamp(0, metrics.length)),
        ];
        final hair = AppleDesign.hairline(context);
        final upcoming = left.take(narrowStrip ? 2 : 3).toList();

        final progressCard = _GoalCard(
          goal: StudyGoals.instance.main,
          onGoal: _openGoals,
        );
        final todayPanel = AppSurface(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 8, 10),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Text('今日', style: theme.textTheme.titleMedium),
                    const SizedBox(width: 8),
                    Text(
                        '${now.month}月${now.day}日(${weekdays[now.weekday - 1]})',
                        style: theme.textTheme.bodySmall),
                    const Spacer(),
                    _DashLink(label: '予定を開く', onTap: _openAgenda),
                  ],
                ),
              ),
              Divider(height: 1, thickness: 1, color: hair),
              for (var r = 0; r < rows.length; r++) ...[
                if (r > 0) Divider(height: 1, thickness: 1, color: hair),
                IntrinsicHeight(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (var i = 0; i < rows[r].length; i++) ...[
                        if (i > 0)
                          VerticalDivider(width: 1, thickness: 1, color: hair),
                        Expanded(child: rows[r][i]),
                      ],
                    ],
                  ),
                ),
              ],
              if (agenda != null && upcoming.isNotEmpty) ...[
                Divider(height: 1, thickness: 1, color: hair),
                for (var i = 0; i < upcoming.length; i++) ...[
                  if (i > 0)
                    Padding(
                      padding: const EdgeInsets.only(left: 48),
                      child: Divider(height: 1, thickness: 1, color: hair),
                    ),
                  _DashAgendaRow(
                    key: ValueKey('dash-item-${upcoming[i].id}'),
                    item: upcoming[i],
                    time: startOf(upcoming[i]),
                    compact: compact,
                    onCheck: () =>
                        AgendaService.instance.toggle(today, upcoming[i].id),
                    onTap: _openAgenda,
                  ),
                ],
              ],
            ],
          ),
        );
        if (compact) {
          return Entrance(
            id: 'dash',
            offset: 6,
            child: _phoneHome(
              context,
              theme: theme,
              hair: hair,
              items: items,
              left: left,
              leftMinutes: leftMinutes,
              metrics: metrics.sublist(1),
              startOf: startOf,
              progressCard: progressCard,
              dateLabel:
                  '${now.month}月${now.day}日(${weekdays[now.weekday - 1]})',
            ),
          );
        }
        return Entrance(
          id: 'dash',
          offset: 6,
          // 中身の幅が足りないとき(サイドメニューが出ている700pt台)は、縦に積む。
          child: LayoutBuilder(
            builder: (context, box) => box.maxWidth < 760
                ? Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      todayPanel,
                      const SizedBox(height: 12),
                      progressCard,
                    ],
                  )
                : IntrinsicHeight(
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Expanded(child: todayPanel),
                        const SizedBox(width: 12),
                        SizedBox(width: 280, child: progressCard),
                      ],
                    ),
                  ),
          ),
        );
      },
    );
  }

  Widget _emptyState(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurfaceVariant;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 78,
              height: 78,
              decoration: BoxDecoration(
                color: theme.colorScheme.primary.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(22),
              ),
              child: Icon(
                CupertinoIcons.doc_on_doc,
                size: 38,
                color: theme.colorScheme.primary,
              ),
            ),
            const SizedBox(height: 22),
            Text('最初のノートを作成', style: theme.textTheme.titleLarge),
            const SizedBox(height: 8),
            Text(
              'プリントやPDFを取り込むか、白紙・罫線入りのページから始められます。',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(color: muted),
            ),
            const SizedBox(height: 20),
            FilledButton.icon(
              onPressed: _createNoteWithForm,
              icon: const Icon(CupertinoIcons.add),
              label: const Text('新しいノート'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _emptySearchState(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            CupertinoIcons.search,
            size: 44,
            color: theme.colorScheme.onSurfaceVariant,
          ),
          const SizedBox(height: 14),
          Text('一致するノートがありません', style: theme.textTheme.titleMedium),
          const SizedBox(height: 6),
          Text(
            '別のキーワードを試してください',
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }

  /// グループ(doc.group)ごとにセクション分けして一覧表示する。
  /// 未分類("")は常に最後のセクションにする。
  // ---- フォルダ ----

  /// フォルダの中(いちばん上ならライブラリ全体)。フォルダ、ノートの順に並べる。
  /// iPhoneのホーム上部。上から「今日のタスク」→「復習(カード・暗記マーカー・問題)」→週の記録。
  /// このあとにフォルダとノートが続く。
  Widget _phoneHome(
    BuildContext context, {
    required ThemeData theme,
    required Color hair,
    required List<AgendaItem> items,
    required List<AgendaItem> left,
    required int leftMinutes,
    required List<Widget> metrics,
    required String Function(AgendaItem) startOf,
    required Widget progressCard,
    required String dateLabel,
  }) {
    final today = AgendaService.today;
    final done = items.length - left.length;
    final upcoming = left.take(3).toList();
    // カード・暗記マーカー・問題の順。
    final cards = [metrics[1], metrics[0], metrics[2]];
    final summary = items.isEmpty
        ? '今日の予定はまだありません'
        : left.isEmpty
            ? 'すべて完了しました'
            : '$done/${items.length}完了・残り$leftMinutes分';
    final tasks = AppSurface(
      key: const ValueKey('dash-agenda'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: _openAgenda,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 8, 10),
              child: Row(
                children: [
                  Flexible(
                    child: Text('今日のタスク',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleMedium),
                  ),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(dateLabel,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall),
                  ),
                  const Spacer(),
                  Icon(CupertinoIcons.chevron_right,
                      size: 14, color: AppleDesign.tertiaryLabel(context)),
                  const SizedBox(width: 6),
                ],
              ),
            ),
          ),
          if (items.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
              child: ThinProgress(value: done / items.length, height: 3),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
            child: Text(summary,
                style: theme.textTheme.labelMedium
                    ?.copyWith(color: AppleDesign.secondaryLabel(context))),
          ),
          for (var i = 0; i < upcoming.length; i++) ...[
            Divider(height: 1, thickness: 1, color: hair),
            _DashAgendaRow(
              key: ValueKey('dash-item-${upcoming[i].id}'),
              item: upcoming[i],
              time: startOf(upcoming[i]),
              compact: true,
              onCheck: () =>
                  AgendaService.instance.toggle(today, upcoming[i].id),
              onTap: _openAgenda,
            ),
          ],
        ],
      ),
    );
    final review = AppSurface(
      key: const ValueKey('dash-review-row'),
      child: IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (var i = 0; i < cards.length; i++) ...[
              if (i > 0) VerticalDivider(width: 1, thickness: 1, color: hair),
              Expanded(child: cards[i]),
            ],
          ],
        ),
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        tasks,
        const SectionLabel('復習', padding: EdgeInsets.fromLTRB(4, 14, 4, 8)),
        review,
        const SizedBox(height: 12),
        progressCard,
      ],
    );
  }

  Widget _folderView(
    BuildContext context,
    StudyRepository repo,
    LibraryProvider lib, {
    required bool compact,
    Widget? header,
  }) {
    // 消された・名前が変わったフォルダを開いたままにしない。
    if (_folder.isNotEmpty &&
        !_allFolders(lib).contains(_folder)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() => _folder = '');
      });
    }
    final folders = _childFolders(lib, _folder);
    final folderPath = _folder;
    final docs = _memo(
        lib,
        'folderDocs:$folderPath',
        () => _sorted([
              for (final d in lib.documents)
                // 「すべて」(いちばん上)は、フォルダの中のノートも含めた全部。
                if (folderPath.isEmpty || d.group == folderPath) d
            ]));
    final theme = Theme.of(context);
    final pad = compact ? 12.0 : 16.0;
    final batches = _memo(
        lib,
        'batches:$folderPath',
        () =>
            lib.groupQuizBatches.where((b) => b.group == folderPath).toList());
    Widget label(String text) => SectionLabel(text,
        padding: EdgeInsets.fromLTRB(4, compact ? 14 : 20, 4, 10));
    return CustomScrollView(
      slivers: [
        if (header != null)
          SliverPadding(
            padding: EdgeInsets.fromLTRB(pad, compact ? 6 : 8, pad, 4),
            sliver: SliverToBoxAdapter(child: header),
          ),
        if (_folder.isNotEmpty)
          SliverPadding(
            padding: EdgeInsets.fromLTRB(pad - 4, compact ? 4 : 8, pad, 0),
            sliver: SliverToBoxAdapter(child: _folderHeader(context, lib)),
          ),
        if (batches.isNotEmpty)
          SliverPadding(
            padding: EdgeInsets.fromLTRB(pad, 4, pad, 0),
            sliver: SliverToBoxAdapter(
              child: SizedBox(
                height: 32,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  children: [
                    for (final batch in batches)
                      Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: ActionChip(
                          avatar:
                              const Icon(CupertinoIcons.list_bullet, size: 14),
                          label: Text('AI問題 ${batch.items.length}問'),
                          onPressed: () => _openGroupBatch(batch),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        if (folders.isNotEmpty) ...[
          SliverPadding(
            padding: EdgeInsets.symmetric(horizontal: pad),
            sliver: SliverToBoxAdapter(child: label('フォルダ')),
          ),
          SliverPadding(
            padding: EdgeInsets.fromLTRB(pad, 0, pad, 4),
            sliver: SliverGrid(
              gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: compact ? 190 : 240,
                mainAxisSpacing: compact ? 10 : 12,
                crossAxisSpacing: compact ? 10 : 12,
                mainAxisExtent: compact ? 62 : 68,
              ),
              delegate: SliverChildBuilderDelegate(
                (context, i) => Entrance(
                    id: 'folder-${folders[i]}',
                    index: i,
                    child: _folderCard(context, lib, folders[i])),
                childCount: folders.length,
              ),
            ),
          ),
        ],
        if (docs.isNotEmpty) ...[
          if (folders.isNotEmpty)
            SliverPadding(
              padding: EdgeInsets.symmetric(horizontal: pad),
              sliver: SliverToBoxAdapter(child: label('ノート')),
            ),
          SliverPadding(
            padding: EdgeInsets.fromLTRB(
                pad, folders.isEmpty ? (compact ? 8 : 12) : 0, pad, 8),
            sliver: SliverGrid(
              gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: compact ? 190 : 210,
                mainAxisSpacing: compact ? 18 : 24,
                crossAxisSpacing: compact ? 14 : 20,
                childAspectRatio: compact ? 0.66 : 0.68,
              ),
              delegate: SliverChildBuilderDelegate(
                (context, i) => Entrance(
                    id: 'doc-${docs[i].id}',
                    index: i + folders.length,
                    child: _docCard(context, repo, docs[i], compact: compact)),
                childCount: docs.length,
              ),
            ),
          ),
        ],
        if (folders.isEmpty && docs.isEmpty)
          SliverFillRemaining(
            hasScrollBody: false,
            child: Center(
              child: Padding(
                padding: const EdgeInsets.all(32),
                child: Text(
                  'このフォルダは空です。\nノートを長押ししてフォルダへドラッグするか、\nノートのメニューの「フォルダに移動」で入れられます。',
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodyMedium
                      ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                ),
              ),
            ),
          ),
        SliverToBoxAdapter(
            child: SizedBox(
                height:
                    compact ? 24 + MediaQuery.paddingOf(context).bottom : 24)),
      ],
    );
  }

  /// フォルダの中にいるときの上の行: 戻る(ここへドラッグすると一つ上へ出す)・場所・操作。
  Widget _folderHeader(BuildContext context, LibraryProvider lib) {
    final theme = Theme.of(context);
    final parent = FolderStore.parentOf(_folder);
    final inside = [
      for (final d in lib.documents)
        if (FolderStore.isWithin(d.group, _folder)) d,
    ];
    return Row(
      children: [
        DragTarget<StudyDocument>(
          onWillAcceptWithDetails: (d) => d.data.group != parent,
          onAcceptWithDetails: (d) => _moveDocWithUndo(lib, d.data, parent),
          builder: (context, candidates, _) => AnimatedContainer(
            duration: const Duration(milliseconds: 150),
            decoration: BoxDecoration(
              color: candidates.isNotEmpty
                  ? theme.colorScheme.primary.withValues(alpha: 0.14)
                  : null,
              borderRadius: BorderRadius.circular(12),
            ),
            child: TextButton.icon(
              onPressed: () => setState(() => _folder = parent),
              icon: const Icon(CupertinoIcons.chevron_left, size: 18),
              label: Text(parent.isEmpty ? 'すべて' : FolderStore.nameOf(parent)),
            ),
          ),
        ),
        const SizedBox(width: 4),
        // 場所は1行のパンくず(いまのフォルダ名は上のタイトルにあるので、ここには上の階層だけ)。
        Expanded(
          child: SingleChildScrollView(
            key: const ValueKey('folder-breadcrumb'),
            scrollDirection: Axis.horizontal,
            reverse: true,
            child: Row(
              children: [
                for (final crumb in _breadcrumbs(parent)) ...[
                  InkWell(
                    onTap: () => setState(() => _folder = crumb),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(minHeight: 44),
                      child: Center(
                        child: Text(
                          crumb.isEmpty ? 'すべて' : FolderStore.nameOf(crumb),
                          style: theme.textTheme.bodyMedium?.copyWith(
                              color: theme.colorScheme.primary),
                        ),
                      ),
                    ),
                  ),
                  Icon(CupertinoIcons.chevron_right,
                      size: 12, color: AppleDesign.tertiaryLabel(context)),
                ],
              ],
            ),
          ),
        ),
        if (_generatingGroup == _folder)
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 12),
            child: SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(strokeWidth: 2)),
          )
        else if (inside.isNotEmpty)
          IconButton(
            tooltip: 'このフォルダの苦手からAI問題を作る',
            icon: const Icon(CupertinoIcons.list_bullet_below_rectangle,
                size: 20),
            onPressed: _generatingGroup != null
                ? null
                : () => _generateGroupQuiz(_folder, inside),
          ),
        Builder(
          builder: (buttonContext) => IconButton(
            tooltip: 'フォルダの操作',
            icon: const Icon(CupertinoIcons.ellipsis_circle),
            onPressed: () => _showFolderMenu(_folder, _centerOf(buttonContext)),
          ),
        ),
      ],
    );
  }

  /// [path] までの道筋(「」=すべて から [path] まで)。
  List<String> _breadcrumbs(String path) {
    final out = <String>[''];
    var acc = '';
    for (final part in path.isEmpty ? const <String>[] : path.split(FolderStore.separator)) {
      acc = FolderStore.join(acc, part);
      out.add(acc);
    }
    return out;
  }

  Color _folderColor(BuildContext context, String path) {
    final c = FolderStore.instance.colorOf(path);
    return c == 0 ? AppleDesign.secondaryLabel(context) : Color(c);
  }

  /// フォルダ1つ。押すと開き、ノートをドラッグして入れられる。長押しで操作。
  Widget _folderCard(BuildContext context, LibraryProvider lib, String path) {
    final theme = Theme.of(context);
    final count = _memo(
        lib,
        'count:$path',
        () => lib.documents
            .where((d) => FolderStore.isWithin(d.group, path))
            .length);
    final sub = _childFolders(lib, path).length;
    final color = _folderColor(context, path);
    final docTarget = DragTarget<StudyDocument>(
      onWillAcceptWithDetails: (d) => d.data.group != path,
      onAcceptWithDetails: (d) => _moveDocWithUndo(lib, d.data, path),
      builder: (context, candidates, _) {
        final hovering = candidates.isNotEmpty;
        return AnimatedScale(
          scale: hovering ? 1.04 : 1,
          duration: Motion.medium,
          curve: Motion.settle,
          child: AnimatedContainer(
            key: ValueKey('folder-card-$path'),
            duration: Motion.medium,
            curve: Motion.standard,
            foregroundDecoration: ShapeDecoration(
              shape: AppleDesign.shape(12,
                  side: hovering
                      ? BorderSide(color: AppleDesign.tint(context), width: 1.5)
                      : BorderSide.none),
            ),
            child: AppSurface(
              radius: 12,
              color: hovering ? AppleDesign.tintSoft(context) : null,
              child: Pressable(
                onTap: _selecting
                    ? () => _toggleSelectFolder(path)
                    : () => _select(_LibraryPage.folder, folder: path),
                pressScale: 0.97,
                hoverScale: 1.0,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: Row(
                    children: [
                      Container(
                        width: 38,
                        height: 38,
                        decoration: ShapeDecoration(
                          color: color.withValues(
                              alpha: AppleDesign.isDark(context) ? 0.24 : 0.12),
                          shape: AppleDesign.shape(11),
                        ),
                        child: Icon(CupertinoIcons.folder_fill,
                            size: 21, color: color),
                      ),
                      const SizedBox(width: 11),
                      Expanded(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(FolderStore.nameOf(path),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.titleSmall),
                            const SizedBox(height: 1),
                            Text(
                              [
                                '$count冊',
                                if (sub > 0) 'フォルダ$sub',
                              ].join(' ・ '),
                              style: theme.textTheme.bodySmall,
                            ),
                          ],
                        ),
                      ),
                      if (_selecting)
                        CheckCircle(
                            checked: _selectedFolders.contains(path), size: 24)
                      else
                        Icon(CupertinoIcons.chevron_right,
                            size: 14,
                            color: AppleDesign.tertiaryLabel(context)),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
    if (_selecting) return docTarget;
    // フォルダもドラッグして、別のフォルダの中へ入れられる。動かさずに離すとメニュー。
    // 右クリックは、押した瞬間にメニュー。
    return SecondaryClickRegion(
      onMenu: (at) => _showFolderMenu(path, at),
      child: DragTarget<String>(
        onWillAcceptWithDetails: (d) => _canMoveFolderInto(d.data, path),
        onAcceptWithDetails: (d) => _moveFolderWithUndo(lib, d.data, path),
        builder: (context, candidates, _) => LayoutBuilder(
          builder: (context, constraints) {
            Offset? origin;
            Offset? down;
            return Listener(
              onPointerDown: (e) => down = e.position,
              child: LongPressDraggable<String>(
                data: path,
                dragAnchorStrategy: childDragAnchorStrategy,
                hapticFeedbackOnStart: true,
                onDragStarted: () {
                  final box = context.findRenderObject() as RenderBox?;
                  origin = box?.localToGlobal(Offset.zero);
                },
                onDraggableCanceled: (_, offset) {
                  final start = origin;
                  if (start != null && (offset - start).distance < 16) {
                    _showFolderMenu(path, down ?? offset);
                  }
                },
                feedback: Material(
                  color: Colors.transparent,
                  child: Opacity(
                    opacity: 0.92,
                    child: SizedBox(
                      width: constraints.maxWidth,
                      height: constraints.maxHeight,
                      child: docTarget,
                    ),
                  ),
                ),
                childWhenDragging: Opacity(opacity: 0.35, child: docTarget),
                child: candidates.isEmpty
                    ? docTarget
                    : DecoratedBox(
                        position: DecorationPosition.foreground,
                        decoration: ShapeDecoration(
                          shape: AppleDesign.shape(12,
                              side: BorderSide(
                                  color: AppleDesign.tint(context),
                                  width: 1.5)),
                        ),
                        child: docTarget,
                      ),
              ),
            );
          },
        ),
      ),
    );
  }

  /// フォルダ [from] を [target] の中へ入れてよいか(自分の中・今の親は不可)。
  bool _canMoveFolderInto(String from, String target) =>
      from != target &&
      !FolderStore.isWithin(target, from) &&
      FolderStore.parentOf(from) != target;

  /// フォルダを別のフォルダの中へ移し、「元に戻す」を出す。
  Future<void> _moveFolderWithUndo(
      LibraryProvider lib, String from, String targetParent) async {
    if (!_canMoveFolderInto(from, targetParent)) return;
    final moved = await lib.moveFolder(
        from, FolderStore.join(targetParent, FolderStore.nameOf(from)));
    final to = moved.to;
    if (!mounted) return;
    if (FolderStore.isWithin(_folder, from)) {
      setState(() => _folder = FolderStore.moved(_folder, from, to));
    }
    showUndoSnackBar(
      context,
      targetParent.isEmpty
          ? '「${FolderStore.nameOf(from)}」をフォルダの外に出しました'
          : '「${FolderStore.nameOf(from)}」を「${FolderStore.nameOf(targetParent)}」に移しました',
      () async {
        await moved.undo();
        if (mounted && FolderStore.isWithin(_folder, to)) {
          setState(() => _folder = FolderStore.moved(_folder, to, from));
        }
      },
    );
  }

  Future<String?> _askFolderName(
      {String title = '新しいフォルダ', String initial = ''}) async {
    final controller = TextEditingController(text: initial);
    final name = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(hintText: 'フォルダの名前'),
          onSubmitted: (v) => Navigator.pop(dialogContext, v),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('キャンセル'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, controller.text),
            child: const Text('OK'),
          ),
        ],
      ),
    );
    WidgetsBinding.instance.addPostFrameCallback((_) => controller.dispose());
    final clean = FolderStore.cleanName(name ?? '');
    return clean.isEmpty ? null : clean;
  }

  Future<String?> _createFolder(String parent) async {
    final name = await _askFolderName(
        title: parent.isEmpty
            ? '新しいフォルダ'
            : '「${FolderStore.nameOf(parent)}」の中に新しいフォルダ');
    if (name == null || !mounted) return null;
    return FolderStore.instance.create(parent, name);
  }

  /// 移動先のフォルダを選ぶ([exclude] とその中は選べない)。
  Future<String?> _pickFolder({
    required String title,
    String current = '',
    String? exclude,
  }) async {
    final lib = context.read<LibraryProvider>();
    final all = FolderStore.instance.allFolders(lib.documents).toList()..sort();
    final choices = [
      for (final f in all)
        if (exclude == null || !FolderStore.isWithin(f, exclude)) f,
    ];
    final picked = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(sheetContext).height * 0.75),
          child: ListView(
            shrinkWrap: true,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                child: Text(title,
                    style: Theme.of(sheetContext).textTheme.titleMedium),
              ),
              ListTile(
                leading: const Icon(CupertinoIcons.tray),
                title: const Text('フォルダなし(いちばん上)'),
                trailing: current.isEmpty ? const Icon(Icons.check) : null,
                onTap: () => Navigator.pop(sheetContext, ''),
              ),
              for (final f in choices)
                ListTile(
                  contentPadding: EdgeInsets.only(
                      left: 16.0 +
                          20 * (f.split(FolderStore.separator).length - 1),
                      right: 16),
                  leading: Icon(CupertinoIcons.folder_fill,
                      color: _folderColor(sheetContext, f)),
                  title: Text(FolderStore.nameOf(f)),
                  trailing: f == current ? const Icon(Icons.check) : null,
                  onTap: () => Navigator.pop(sheetContext, f),
                ),
              ListTile(
                leading: const Icon(CupertinoIcons.folder_badge_plus),
                title: const Text('新しいフォルダを作って移動'),
                onTap: () => Navigator.pop(sheetContext, '\u0000new'),
              ),
              const SizedBox(height: 8),
            ],
          ),
        ),
      ),
    );
    if (picked == '\u0000new') {
      return _createFolder(
          exclude == null ? _folder : FolderStore.parentOf(exclude));
    }
    return picked;
  }

  Future<void> _showFolderMenu(String path, Offset at) async {
    final lib = context.read<LibraryProvider>();
    await showItemContextMenu(
      context,
      globalPosition: at,
      items: [
        ContextMenuItem(
          label: '開く',
          icon: CupertinoIcons.folder_open,
          onTap: () => _select(_LibraryPage.folder, folder: path),
        ),
        ContextMenuItem(
          label:
              FolderStore.instance.isFavorite(path) ? 'お気に入りから外す' : 'お気に入りに追加',
          icon: FolderStore.instance.isFavorite(path)
              ? CupertinoIcons.star_slash
              : CupertinoIcons.star,
          onTap: () => FolderStore.instance
              .setFavorite(path, !FolderStore.instance.isFavorite(path)),
        ),
        ContextMenuItem(
          label: 'この中に新しいフォルダ',
          icon: CupertinoIcons.folder_badge_plus,
          onTap: () async {
            final created = await _createFolder(path);
            if (created != null && mounted) setState(() => _folder = path);
          },
        ),
        ContextMenuItem(
          label: '名前を変更',
          icon: CupertinoIcons.pencil,
          onTap: () async {
            final name = await _askFolderName(
                title: 'フォルダの名前を変更', initial: FolderStore.nameOf(path));
            if (name == null) return;
            final moved = await lib.moveFolder(
                path, FolderStore.join(FolderStore.parentOf(path), name));
            final to = moved.to;
            if (mounted && to != path && FolderStore.isWithin(_folder, path)) {
              setState(() => _folder = FolderStore.moved(_folder, path, to));
            }
            if (mounted && to != path) {
              showUndoSnackBar(
                context,
                '「${FolderStore.nameOf(path)}」を「${FolderStore.nameOf(to)}」に変更しました',
                () async {
                  await moved.undo();
                  if (mounted && FolderStore.isWithin(_folder, to)) {
                    setState(
                        () => _folder = FolderStore.moved(_folder, to, path));
                  }
                },
              );
            }
          },
        ),
        ContextMenuItem(
          label: '色を変える',
          icon: CupertinoIcons.paintbrush,
          onTap: () => _pickFolderColor(path),
        ),
        ContextMenuItem(
          label: '別のフォルダへ移動',
          icon: CupertinoIcons.arrow_turn_down_right,
          onTap: () async {
            final target = await _pickFolder(
                title: '「${FolderStore.nameOf(path)}」の移動先',
                current: FolderStore.parentOf(path),
                exclude: path);
            if (target == null) return;
            await _moveFolderWithUndo(lib, path, target);
          },
        ),
        ContextMenuItem(
          label: 'フォルダを削除',
          icon: CupertinoIcons.trash,
          destructive: true,
          dividerBefore: true,
          onTap: () => _deleteFolderWithUndo(lib, path),
        ),
      ],
    );
  }

  /// 色は小さなシートで選ぶ(ふだんのメニューには出さない)。
  Future<void> _pickFolderColor(String path) async {
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: Wrap(
            spacing: 12,
            runSpacing: 12,
            children: [
              for (final c in FolderStore.colors)
                GestureDetector(
                  onTap: () {
                    FolderStore.instance.setColor(path, c);
                    Navigator.pop(sheetContext);
                  },
                  child: Container(
                    width: 34,
                    height: 34,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: c == 0
                          ? Theme.of(sheetContext).colorScheme.primary
                          : Color(c),
                      border: FolderStore.instance.colorOf(path) == c
                          ? Border.all(
                              color:
                                  Theme.of(sheetContext).colorScheme.onSurface,
                              width: 2.5)
                          : null,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  /// フォルダを消す(確認なし)。中のノートとフォルダは一つ上へ出し、「元に戻す」でそっくり戻せる。
  Future<void> _deleteFolderWithUndo(LibraryProvider lib, String path) async {
    final deleted = await lib.deleteFolder(path);
    if (!mounted) return;
    if (FolderStore.isWithin(_folder, path)) {
      setState(() => _folder = deleted.parent);
    }
    showUndoSnackBar(
        context, '「${FolderStore.nameOf(path)}」を削除しました', deleted.undo);
  }

  Widget _groupedList(
    BuildContext context,
    StudyRepository repo,
    LibraryProvider lib,
    List<StudyDocument> docs, {
    required bool compact,
  }) {
    final grouped = <String, List<StudyDocument>>{};
    for (final d in _sorted(docs)) {
      grouped.putIfAbsent(d.group, () => []).add(d);
    }
    final groupKeys = grouped.keys.where((k) => k.isNotEmpty).toList();
    if (grouped.containsKey('')) groupKeys.add('');
    final theme = Theme.of(context);

    return CustomScrollView(
      slivers: [
        for (final key in groupKeys) ...[
          SliverPadding(
            padding: compact
                ? const EdgeInsets.fromLTRB(12, 10, 12, 2)
                : const EdgeInsets.fromLTRB(16, 16, 16, 4),
            sliver: SliverToBoxAdapter(
              child: Row(
                children: [
                  if (key.isNotEmpty) ...[
                    Icon(Icons.folder_outlined,
                        size: 18, color: theme.colorScheme.onSurfaceVariant),
                    const SizedBox(width: 6),
                  ],
                  Text(
                    key.isEmpty ? '未分類' : key,
                    style: theme.textTheme.titleSmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  if (key.isNotEmpty) ...[
                    const Spacer(),
                    if (_generatingGroup == key)
                      const Padding(
                        padding: EdgeInsets.symmetric(horizontal: 8),
                        child: SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ),
                      )
                    else
                      IconButton(
                        tooltip: 'このフォルダの苦手からAI問題を作る',
                        icon: const Icon(
                            CupertinoIcons.list_bullet_below_rectangle,
                            size: 18),
                        visualDensity: VisualDensity.compact,
                        onPressed: _generatingGroup != null
                            ? null
                            : () => _generateGroupQuiz(key, grouped[key]!),
                      ),
                  ],
                ],
              ),
            ),
          ),
          if (key.isNotEmpty && lib.groupQuizBatches.any((b) => b.group == key))
            SliverPadding(
              padding: EdgeInsets.fromLTRB(
                  compact ? 12 : 16, 0, compact ? 12 : 16, compact ? 2 : 4),
              sliver: SliverToBoxAdapter(
                child: SizedBox(
                  height: 32,
                  child: ListView(
                    scrollDirection: Axis.horizontal,
                    children: [
                      for (final batch
                          in lib.groupQuizBatches.where((b) => b.group == key))
                        Padding(
                          padding: const EdgeInsets.only(right: 8),
                          child: ActionChip(
                            avatar: const Icon(CupertinoIcons.list_bullet,
                                size: 14),
                            label: Text('AI問題 ${batch.items.length}問'),
                            onPressed: () => _openGroupBatch(batch),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          SliverPadding(
            padding:
                EdgeInsets.fromLTRB(compact ? 12 : 16, 0, compact ? 12 : 16, 8),
            sliver: SliverGrid(
              gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: compact ? 190 : 210,
                mainAxisSpacing: compact ? 18 : 24,
                crossAxisSpacing: compact ? 14 : 20,
                childAspectRatio: compact ? 0.66 : 0.68,
              ),
              delegate: SliverChildBuilderDelegate(
                (context, i) => _docCard(
                  context,
                  repo,
                  grouped[key]![i],
                  compact: compact,
                ),
                childCount: grouped[key]!.length,
              ),
            ),
          ),
        ],
        SliverToBoxAdapter(
            child: SizedBox(
                height:
                    compact ? 24 + MediaQuery.paddingOf(context).bottom : 24)),
      ],
    );
  }

  /// 長押しでフォルダへドラッグできるノート。動かさずに離すとメニューを出す。
  Widget _docCard(
    BuildContext context,
    StudyRepository repo,
    StudyDocument doc, {
    required bool compact,
  }) {
    if (_selecting) {
      return _selectableCard(
          doc, _docCardBody(context, repo, doc, compact: compact));
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        final card = _docCardBody(context, repo, doc, compact: compact);
        Offset? origin;
        Offset? down;
        // 右クリックは、押した瞬間にメニュー。長押しして動かすとドラッグ、
        // 動かさずに離すとメニュー(iOS 16 以降と同じ)。
        return SecondaryClickRegion(
          onMenu: (at) => _showDocMenu(doc, at),
          child: Listener(
            onPointerDown: (e) => down = e.position,
            child: LongPressDraggable<StudyDocument>(
              data: doc,
              dragAnchorStrategy: childDragAnchorStrategy,
              hapticFeedbackOnStart: true,
              onDragStarted: () {
                final box = context.findRenderObject() as RenderBox?;
                origin = box?.localToGlobal(Offset.zero);
              },
              onDraggableCanceled: (_, offset) {
                final start = origin;
                if (start != null && (offset - start).distance < 16) {
                  _showDocMenu(doc, down ?? offset);
                }
              },
              feedback: Material(
                color: Colors.transparent,
                child: Transform.scale(
                  scale: 0.9,
                  child: Opacity(
                    opacity: 0.92,
                    child: SizedBox(
                      width: constraints.maxWidth,
                      height: constraints.maxHeight,
                      child: card,
                    ),
                  ),
                ),
              ),
              childWhenDragging: Opacity(opacity: 0.35, child: card),
              child: card,
            ),
          ),
        );
      },
    );
  }

  Widget _docCardBody(
    BuildContext context,
    StudyRepository repo,
    StudyDocument doc, {
    required bool compact,
  }) {
    final theme = Theme.of(context);
    final locked = NoteLock.isLocked(doc.id);
    final placeholder = ColoredBox(
      color: AppleDesign.isDark(context)
          ? AppleDesign.surface2Dark
          : const Color(0xFFF7F7F9),
      child: Center(
        child: Icon(locked ? LucideIcons.lock300 : CupertinoIcons.doc_text,
            size: 34, color: AppleDesign.tertiaryLabel(context)),
      ),
    );
    final meta = [
      if (doc.subject.isNotEmpty) doc.subject,
      _shortDate(doc.updatedAt),
      '${doc.pages.length}ページ',
      if (doc.stickerCount > 0) '付箋${doc.stickerCount}',
    ].join(' ・ ');
    // 紙のような面(影つき)に表紙を出し、題名は下に置く(ファイル・メモの一覧のように)。
    return Column(
      key: ValueKey('document-card-${doc.id}'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: Pressable(
            onTap: () => _openDocument(doc),
            pressScale: 0.965,
            child: DecoratedBox(
              decoration: ShapeDecoration(
                color: Colors.white,
                shape: AppleDesign.shape(14,
                    side: BorderSide(color: AppleDesign.hairline(context))),
                shadows: AppleDesign.shadowCard(context),
              ),
              child: ClipRSuperellipse(
                borderRadius: BorderRadius.circular(14),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    if (locked || doc.pages.isEmpty)
                      placeholder
                    else
                      PageContentThumbnail(
                        key: ValueKey(
                          'document-thumbnail-${doc.id}:'
                          '${doc.pages.first.id}',
                        ),
                        repository: repo,
                        page: doc.pages.first,
                        revision: doc.updatedAt.microsecondsSinceEpoch,
                      ),
                    if (!doc.syncEnabled)
                      Positioned(
                        top: 8,
                        left: 8,
                        child: _glassDot(const Icon(Icons.cloud_off,
                            size: 13, color: Colors.white)),
                      ),
                    if (doc.syncEnabled)
                      Positioned(
                        top: 8,
                        right: 8,
                        // 2分以上送れていない変更があるノートだけに、小さく出す。
                        child: ListenableBuilder(
                          listenable: repo.homeSync,
                          builder: (context, _) =>
                              repo.homeSync.hasLongUnsent(doc.id)
                                  ? Tooltip(
                                      message: 'まだ他の端末に送れていません',
                                      child: _glassDot(const Icon(
                                          Icons.cloud_off,
                                          size: 13,
                                          color: AppleDesign.orange)),
                                    )
                                  : const SizedBox.shrink(),
                        ),
                      ),
                    if (doc.weakCount > 0 || doc.unresolvedQuestionCount > 0)
                      Positioned(
                        left: 8,
                        bottom: 8,
                        child: Wrap(
                          spacing: 5,
                          children: [
                            if (doc.weakCount > 0)
                              _compactStatusBadge(
                                context,
                                CupertinoIcons.exclamationmark_circle_fill,
                                compact
                                    ? '${doc.weakCount}'
                                    : '苦手 ${doc.weakCount}',
                                AppleDesign.red,
                              ),
                            if (doc.unresolvedQuestionCount > 0)
                              _compactStatusBadge(
                                context,
                                CupertinoIcons.question_circle_fill,
                                compact
                                    ? '${doc.unresolvedQuestionCount}'
                                    : '質問 ${doc.unresolvedQuestionCount}',
                                AppleDesign.orange,
                              ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: 9),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      if (doc.favorite)
                        Padding(
                          padding: const EdgeInsets.only(right: 4),
                          child: Icon(CupertinoIcons.star_fill,
                              key: ValueKey('favorite-star-${doc.id}'),
                              size: 13,
                              color: AppleDesign.orange),
                        ),
                      Expanded(
                        child: Text(
                          doc.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleSmall,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 1),
                  Text(
                    meta,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(fontSize: 12),
                  ),
                ],
              ),
            ),
            SizedBox(
              width: 44,
              height: 44,
              child: Builder(
                builder: (buttonContext) => IconButton(
                  tooltip: 'ノートの操作',
                  padding: EdgeInsets.zero,
                  iconSize: 18,
                  style: IconButton.styleFrom(
                    minimumSize: const Size(44, 44),
                    tapTargetSize: MaterialTapTargetSize.padded,
                    backgroundColor: AppleDesign.fill(context),
                    foregroundColor: theme.colorScheme.onSurfaceVariant,
                  ),
                  icon: const Icon(CupertinoIcons.ellipsis),
                  onPressed: () => _showDocMenu(doc, _centerOf(buttonContext)),
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }

  /// 「11/17」(今年でなければ「2025/11/17」)。
  String _shortDate(DateTime at) {
    final now = DateTime.now();
    return at.year == now.year
        ? '${at.month}/${at.day}'
        : '${at.year}/${at.month}/${at.day}';
  }

  Widget _glassDot(Widget child) => Container(
        padding: const EdgeInsets.all(5),
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: 0.45),
          shape: BoxShape.circle,
        ),
        child: child,
      );

  Widget _compactStatusBadge(
    BuildContext context,
    IconData icon,
    String count,
    Color color,
  ) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: ShapeDecoration(
        color: Colors.white.withValues(alpha: 0.94),
        shape: const StadiumBorder(),
        shadows: const [BoxShadow(color: Color(0x1A000000), blurRadius: 4)],
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 12, color: color),
          const SizedBox(width: 3),
          Text(
            count,
            style: Theme.of(context).textTheme.labelSmall?.copyWith(
                  color: color,
                  fontWeight: FontWeight.w700,
                ),
          ),
        ],
      ),
    );
  }
}

/// ライブラリで見ている場所。
enum _LibraryPage { folder, unfiled, favorites, trash }

/// ノートの並び順。
enum _LibrarySort {
  updatedDesc('更新日(新しい順)'),
  updatedAsc('更新日(古い順)'),
  createdDesc('作成日(新しい順)'),
  createdAsc('作成日(古い順)'),
  nameAsc('名前順'),
  nameDesc('名前順(逆)');

  const _LibrarySort(this.label);
  final String label;

  static const _key = 'librarySort';

  static _LibrarySort load() {
    final box = AppBoxes.maybe('settings');
    final name = box?.get(_key);
    return _LibrarySort.values.firstWhere((s) => s.name == name,
        orElse: () => _LibrarySort.updatedDesc);
  }

  void save() {
    if (AppBoxes.isOpen('settings')) {
      unawaited(AppBoxes.box('settings').put(_key, name));
    }
  }

  List<StudyDocument> apply(List<StudyDocument> docs) {
    int byName(StudyDocument a, StudyDocument b) =>
        a.title.toLowerCase().compareTo(b.title.toLowerCase());
    return docs
      ..sort(switch (this) {
        updatedDesc => (a, b) => b.updatedAt.compareTo(a.updatedAt),
        updatedAsc => (a, b) => a.updatedAt.compareTo(b.updatedAt),
        createdDesc => (a, b) => b.createdAt.compareTo(a.createdAt),
        createdAsc => (a, b) => a.createdAt.compareTo(b.createdAt),
        nameAsc => byName,
        nameDesc => (a, b) => byName(b, a),
      });
  }
}

/// 「今日」の数字の帯の1枠(見出し・数字・補足)。押せる枠は、マウスを乗せると地が少し濃くなる。
class _DashMetric extends StatefulWidget {
  const _DashMetric({
    super.key,
    required this.label,
    required this.value,
    this.unit = '',
    this.detail = '',
    this.progress,
    this.onTap,
    this.dense = false,
  });

  final bool dense;
  final String label;
  final String value;
  final String unit;
  final String detail;
  final double? progress;
  final VoidCallback? onTap;

  @override
  State<_DashMetric> createState() => _DashMetricState();
}

class _DashMetricState extends State<_DashMetric> {
  bool _hover = false;
  bool _down = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final interactive = widget.onTap != null;
    final content = Padding(
      padding: widget.dense
          ? const EdgeInsets.fromLTRB(12, 10, 8, 10)
          : const EdgeInsets.fromLTRB(16, 12, 14, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(widget.label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.labelMedium
                  ?.copyWith(color: AppleDesign.secondaryLabel(context))),
          const SizedBox(height: 4),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                AnimatedSwitcher(
                  duration: Motion.of(context, Motion.medium),
                  transitionBuilder: (c, a) =>
                      FadeTransition(opacity: a, child: c),
                  child: Text(
                    widget.value,
                    key: ValueKey(widget.value),
                    style: theme.textTheme.headlineMedium?.copyWith(
                        fontSize: widget.dense ? 20 : 24,
                        height: 1.1,
                        fontWeight: FontWeight.w600,
                        fontFeatures: const [FontFeature.tabularFigures()]),
                  ),
                ),
                if (widget.unit.isNotEmpty) ...[
                  const SizedBox(width: 2),
                  Text(widget.unit,
                      style: theme.textTheme.bodySmall?.copyWith(
                          fontWeight: FontWeight.w500,
                          fontFeatures: const [FontFeature.tabularFigures()])),
                ],
              ],
            ),
          ),
          const SizedBox(height: 6),
          if (widget.progress != null) ...[
            ThinProgress(value: widget.progress!, height: 3),
            const SizedBox(height: 6),
          ],
          Text(widget.detail,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.labelSmall
                  ?.copyWith(color: AppleDesign.tertiaryLabel(context))),
        ],
      ),
    );
    if (!interactive) return content;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        onTapDown: (_) => setState(() => _down = true),
        onTapUp: (_) => setState(() => _down = false),
        onTapCancel: () => setState(() => _down = false),
        child: AnimatedContainer(
          duration: Motion.of(context, Motion.fast),
          color:
              _down || _hover ? AppleDesign.hover(context) : Colors.transparent,
          child: AnimatedOpacity(
            duration: Motion.of(context, Motion.fast),
            opacity: _down ? 0.7 : 1,
            child: content,
          ),
        ),
      ),
    );
  }
}

/// 「今日」の次にやる予定の1行(チェック・時刻・教科・内容・分数)。
class _DashAgendaRow extends StatefulWidget {
  const _DashAgendaRow({
    super.key,
    required this.item,
    required this.time,
    required this.compact,
    required this.onCheck,
    required this.onTap,
  });

  final AgendaItem item;
  final String time;
  final bool compact;
  final VoidCallback onCheck;
  final VoidCallback onTap;

  @override
  State<_DashAgendaRow> createState() => _DashAgendaRowState();
}

class _DashAgendaRowState extends State<_DashAgendaRow> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final item = widget.item;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: Motion.of(context, Motion.fast),
          color: _hover ? AppleDesign.hover(context) : Colors.transparent,
          padding: const EdgeInsets.fromLTRB(6, 2, 16, 2),
          child: Row(
            children: [
              CheckCircle(
                checked: false,
                size: 18,
                onChanged: (_) => widget.onCheck(),
              ),
              SizedBox(
                width: 46,
                child: Text(widget.time,
                    style: theme.textTheme.labelMedium?.copyWith(
                        color: AppleDesign.secondaryLabel(context),
                        fontFeatures: const [FontFeature.tabularFigures()])),
              ),
              if (item.subject.isNotEmpty && !widget.compact) ...[
                TagPill(item.subject),
                const SizedBox(width: 10),
              ],
              Expanded(
                child: Text(item.task,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodyMedium),
              ),
              if (item.minutes > 0) ...[
                const SizedBox(width: 10),
                Text('${item.minutes}分',
                    style: theme.textTheme.labelMedium?.copyWith(
                        color: AppleDesign.secondaryLabel(context),
                        fontFeatures: const [FontFeature.tabularFigures()])),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// 面の右上などに置く、控えめな文字のリンク(青い文字と小さな矢印)。
class _DashLink extends StatelessWidget {
  const _DashLink({required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final tint = AppleDesign.tint(context);
    return Pressable(
      onTap: onTap,
      pressScale: 1.0,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(label,
                style: Theme.of(context)
                    .textTheme
                    .labelMedium
                    ?.copyWith(color: tint, fontWeight: FontWeight.w600)),
            const SizedBox(width: 2),
            Icon(CupertinoIcons.chevron_right, size: 11, color: tint),
          ],
        ),
      ),
    );
  }
}

/// サイドメニューの行の地。選んだ行は灰色の地、マウスを乗せると薄い灰色。
class _SidebarRowSurface extends StatefulWidget {
  const _SidebarRowSurface({
    required this.selected,
    required this.dropping,
    required this.onTap,
    required this.child,
    this.onMenu,
  });

  final bool selected;
  final bool dropping;
  final VoidCallback onTap;
  final void Function(Offset at)? onMenu;
  final Widget child;

  @override
  State<_SidebarRowSurface> createState() => _SidebarRowSurfaceState();
}

class _SidebarRowSurfaceState extends State<_SidebarRowSurface> {
  bool _hover = false;
  bool _down = false;

  @override
  Widget build(BuildContext context) {
    final tint = AppleDesign.tint(context);
    final color = widget.dropping
        ? AppleDesign.tintSoft(context)
        : widget.selected
            ? AppleDesign.fill(context)
            : _down || _hover
                ? AppleDesign.hover(context).withValues(alpha: 0.7)
                : Colors.transparent;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        onLongPressStart: widget.onMenu == null
            ? null
            : (d) => widget.onMenu!(d.globalPosition),
        onSecondaryTapUp: widget.onMenu == null
            ? null
            : (d) => widget.onMenu!(d.globalPosition),
        onTapDown: (_) => setState(() => _down = true),
        onTapUp: (_) => setState(() => _down = false),
        onTapCancel: () => setState(() => _down = false),
        child: AnimatedContainer(
          duration: Motion.of(context, Motion.fast),
          curve: Motion.standard,
          decoration: ShapeDecoration(
            color: color,
            shape: AppleDesign.shape(8,
                side: widget.dropping
                    ? BorderSide(color: tint, width: 1.5)
                    : BorderSide.none),
          ),
          child: widget.child,
        ),
      ),
    );
  }
}

/// 新しいノートのボタン。強調の青を敷いたガラス(iOS 26 の目立たせたいボタン)。
/// iPhone では右下に浮かぶ丸いボタン([large])。
class _NewNoteButton extends StatelessWidget {
  const _NewNoteButton({
    super.key,
    required this.onPressed,
  });

  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final size = 38.0;
    return Tooltip(
      message: '新しいノート',
      // 長押しのしくみを外す(起動直後の同期中に画面が詰まると、1回目のタップが長押しに吸われる)。
      triggerMode: TooltipTriggerMode.manual,
      child: Pressable(
        onTap: onPressed,
        pressScale: 0.9,
        child: SizedBox.square(
          dimension: size,
          child: DecoratedBox(
            decoration: ShapeDecoration(
              color: AppleDesign.tint(context),
              shape: const CircleBorder(),
              shadows: AppleDesign.shadowGlass(context),
            ),
            child: Icon(CupertinoIcons.square_pencil,
                size: 18, color: Colors.white),
          ),
        ),
      ),
    );
  }
}

/// 目標の日までの日数(目標の画面への入口)。
class _GoalCard extends StatelessWidget {
  const _GoalCard({required this.goal, required this.onGoal});

  final StudyGoal? goal;
  final VoidCallback onGoal;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final g = goal;
    return AppSurface(
      onTap: onGoal,
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      child: Row(
        children: [
          Text('目標', style: theme.textTheme.titleMedium),
          const Spacer(),
          Pressable(
            key: const ValueKey('dash-goal'),
            onTap: onGoal,
            child: TagPill(
              g == null
                  ? '目標の日'
                  : g.daysLeft() == 0
                      ? '${g.title} 当日'
                      : '${g.title}まで ${g.daysLeft()}日',
              icon: CupertinoIcons.flag,
            ),
          ),
        ],
      ),
    );
  }
}
