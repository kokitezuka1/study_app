import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:provider/provider.dart';

import '../data/agenda_service.dart';
import '../data/assignment_service.dart';
import '../data/claude_service.dart';
import '../data/folder_store.dart';
import '../data/notebook_template.dart';
import '../data/note_lock.dart';
import '../data/import_service.dart';
import '../data/ios_integration_service.dart';
import '../data/notification_service.dart';
import '../data/raw_import_service.dart';
import '../data/repository.dart';
import '../data/shared_content_import_service.dart';
import '../data/srs.dart';
import '../data/streak_service.dart';
import '../data/sync_identity.dart';
import '../data/theme_service.dart';
import '../models/models.dart';
import '../state/library_provider.dart';
import '../widgets/ai_study_sheet.dart';
import '../widgets/import_sheet.dart';
import '../widgets/loading_dialog.dart';
import '../widgets/notification_settings_sheet.dart';
import '../widgets/page_content_thumbnail.dart';
import '../widgets/streak_banner.dart';
import '../widgets/theme_settings_sheet.dart';
import '../widgets/sync_sheet.dart';
import '../widgets/home_server_sheet.dart';
import 'agenda_screen.dart';
import 'assignments_screen.dart';
import 'document_screen.dart';
import 'quiz_screen.dart';
import 'search_screen.dart';
import 'weak_point_dashboard_screen.dart';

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

  /// ノートの並び順(端末に覚えておく)。
  _LibrarySort _sort = _LibrarySort.load();

  List<StudyDocument> _sorted(Iterable<StudyDocument> docs) =>
      _sort.apply(docs.toList());

  void _setSort(_LibrarySort sort) {
    setState(() => _sort = sort);
    sort.save();
  }

  void _toggleSelect(StudyDocument doc) => setState(() {
        if (!_selected.remove(doc.id)) _selected.add(doc.id);
      });

  void _endSelecting() => setState(() {
        _selecting = false;
        _selected.clear();
      });

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    AgendaService.instance.addListener(_onAgendaChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _bindIosIntegration();
      _bindNotificationTaps();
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
    ]);
  }

  Future<void> _openAgenda() => Navigator.push(
        context,
        MaterialPageRoute(builder: (_) => const AgendaScreen()),
      );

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

  /// トップの「今日の予定」カード(次にやること・進み具合)。
  Widget _agendaCard(BuildContext context, {required bool compact}) {
    return AnimatedBuilder(
      animation: AgendaService.instance,
      builder: (context, _) {
        final agenda = AgendaService.instance.agendaFor(AgendaService.today);
        if (agenda == null) return const SizedBox.shrink();
        final theme = Theme.of(context);
        final left = _agendaLeft();
        final total = agenda.items.length;
        final next = left.isEmpty ? null : left.first;
        String slotOf(AgendaItem item) {
          for (final b in agenda.blocks) {
            if (b.items.contains(item)) return b.slot;
          }
          return '';
        }

        return Card(
          margin: compact
              ? const EdgeInsets.fromLTRB(12, 2, 12, 2)
              : const EdgeInsets.fromLTRB(16, 4, 16, 4),
          color: theme.colorScheme.tertiaryContainer,
          child: ListTile(
            dense: compact,
            contentPadding:
                compact ? const EdgeInsets.symmetric(horizontal: 12) : null,
            leading: Icon(CupertinoIcons.calendar_today,
                color: theme.colorScheme.tertiary),
            title: Text(
                next == null
                    ? '今日の予定はすべて完了'
                    : '次: ${next.subject.isEmpty ? '' : '${next.subject} '}${next.task}',
                maxLines: compact ? 1 : 2,
                overflow: TextOverflow.ellipsis),
            subtitle: Text('${total - left.length}/$total 完了'
                '${next == null ? '' : ' ・ ${slotOf(next)}'}'),
            trailing: const Icon(Icons.chevron_right),
            onTap: _openAgenda,
          ),
        );
      },
    );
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
    unawaited(_refreshAssignments());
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
    }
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
        await _openAgenda();
      case IosQuickAction.scan:
        if (!_import.scannerAvailable) {
          _showMessage('この端末では書類スキャンを使えません');
          return;
        }
        final images = await _import.fromScanner();
        if (images.isEmpty || !mounted) return;
        final created = await withLoadingDialog(
          context,
          images.length > 1
              ? 'スキャンを保存中（${images.length}ページ）...'
              : 'スキャンを保存中...',
          () => lib.createDocument(
            title: _quickNoteTitle('スキャン'),
            subject: '',
            images: images,
          ),
        );
        if (created != null && mounted) await _openDocument(created);
    }
  }

  String _quickNoteTitle(String prefix) {
    final now = DateTime.now();
    return '$prefix ${now.month}/${now.day}';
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
      if (payload == 'agenda' && mounted) _openAgenda();
    });
    if (notifications.launchPayload == 'agenda') {
      notifications.launchPayload = null;
      _openAgenda();
    }
  }

  /// 予定やチェックが変わったら、ウィジェットに出す「次にやること」を更新する。
  void _onAgendaChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    AgendaService.instance.removeListener(_onAgendaChanged);
    unawaited(_notificationTaps?.cancel());
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_sharedItemsSubscription?.cancel());
    unawaited(_quickActionSubscription?.cancel());
    super.dispose();
  }

  Future<void> _openDocument(StudyDocument doc) async {
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => DocumentScreen(doc: doc)),
    );
  }

  Future<void> _openSyncSheet() async {
    final sync = context.read<SyncIdentity>();
    final repo = context.read<StudyRepository>();
    final lib = context.read<LibraryProvider>();
    final linked = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      builder: (_) => SyncSheet(sync: sync),
    );
    // 別端末のコードに連携したら、読み書き先を切り替えて購読し直す。
    if (linked == true && mounted) {
      repo.setSyncId(sync.id);
      lib.reload();
    }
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
      initialTitle: 'フリーボード ${now.month}/${now.day}',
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
    final doc = await withLoadingDialog(
      context,
      images.length > 1 ? 'ノートを作成中(${images.length}ページ)...' : 'ノートを作成中...',
      () => lib.createDocument(
        title: meta.$1,
        subject: meta.$2,
        group: meta.$3,
        images: images,
      ),
    );
    if (doc != null && mounted) {
      await _openDocument(doc);
    }
  }

  Future<void> _showDocMenu(StudyDocument doc) async {
    final lib = context.read<LibraryProvider>();
    final action = await showModalBottomSheet<int>(
      context: context,
      builder: (sheetContext) => SafeArea(
        child: StatefulBuilder(
          builder: (sheetContext, setSheetState) => Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SwitchListTile(
                secondary: Icon(doc.syncEnabled
                    ? Icons.cloud_outlined
                    : Icons.cloud_off_outlined),
                title: const Text('クラウド同期'),
                subtitle: Text(doc.syncEnabled ? '他の端末とも同期する' : 'この端末にのみ保存する'),
                value: doc.syncEnabled,
                onChanged: (v) {
                  setSheetState(() => doc.syncEnabled = v);
                  lib.setSyncEnabled(doc, v);
                },
              ),
              ListTile(
                leading: const Icon(Icons.drive_file_rename_outline),
                title: const Text('名前・フォルダを編集'),
                onTap: () => Navigator.pop(sheetContext, 0),
              ),
              ListTile(
                leading: const Icon(CupertinoIcons.folder),
                title: const Text('フォルダに移動'),
                subtitle:
                    Text(doc.group.isEmpty ? 'いまはフォルダなし' : 'いまは「${doc.group}」'),
                onTap: () => Navigator.pop(sheetContext, 2),
              ),
              ListTile(
                leading: Icon(Icons.delete_outline, color: Colors.red.shade700),
                title: Text('ゴミ箱に入れる',
                    style: TextStyle(color: Colors.red.shade700)),
                onTap: () => Navigator.pop(sheetContext, 1),
              ),
              const SizedBox(height: 8),
            ],
          ),
        ),
      ),
    );
    if (action == null || !mounted) return;

    if (action == 0) {
      final meta = await _askMeta(
          initialTitle: doc.title,
          initialSubject: doc.subject,
          initialGroup: doc.group);
      if (meta != null) {
        await lib.rename(doc, title: meta.$1, subject: meta.$2, group: meta.$3);
      }
    } else if (action == 2) {
      final target =
          await _pickFolder(title: '「${doc.title}」の移動先', current: doc.group);
      if (target != null) await lib.moveToFolder(doc, target);
    } else if (action == 1) {
      await _trashDocument(doc);
    }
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
              ListTile(
                leading: const Icon(CupertinoIcons.desktopcomputer),
                title: const Text('自宅サーバー・同期'),
                trailing: const Icon(CupertinoIcons.chevron_forward, size: 18),
                onTap: () => Navigator.pop(sheetContext, 'homeServer'),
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
      case 'sync':
        await _openSyncSheet();
      case 'homeServer':
        await HomeServerSheet.show(context);
    }
  }

  /// 全プリントを横断して、忘却曲線ベースで復習期限が来ている付箋を集める
  /// (「今日の復習」用)。期限切れが古い(=一番放置されている)順に出題する。
  List<QuizTarget> _dueTargets(List<StudyDocument> docs) {
    final now = DateTime.now();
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

  int _dueReviewCount(List<StudyDocument> docs) {
    final now = DateTime.now();
    var count = 0;
    for (final document in docs) {
      for (final page in document.pages) {
        for (final sticker in page.stickers) {
          if (isDue(sticker, now)) count++;
        }
      }
    }
    return count;
  }

  void _scheduleWidgetSnapshot(
    List<StudyDocument> documents,
    int streakDays,
  ) {
    final integration = context.read<IosIntegrationService>();
    if (!integration.isAvailable) return;
    var totalPages = 0;
    DateTime updatedAt = DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
    for (final document in documents) {
      totalPages += document.pages.length;
      if (document.updatedAt.isAfter(updatedAt)) {
        updatedAt = document.updatedAt;
      }
    }
    final lastNote = documents.isEmpty ? null : documents.first;
    final snapshot = IosWidgetSnapshot(
      agenda: _agendaSnapshot(),
      totalNotes: documents.length,
      totalPages: totalPages,
      dueReviews: _dueReviewCount(documents),
      streakDays: streakDays,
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
    final streak = context.read<StreakService>();
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => QuizScreen(
          targets: targets,
          onAnswer: (t, grade) =>
              repo.recordStickerAnswer(t.doc, t.page, t.sticker, grade),
        ),
      ),
    );
    if (mounted) streak.markReviewDone();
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

  @override
  Widget build(BuildContext context) {
    final lib = context.watch<LibraryProvider>();
    final streak = context.watch<StreakService>();
    final repo = context.read<StudyRepository>();
    final width = MediaQuery.sizeOf(context).width;
    final compact = width < 600;
    // iPad・Macでは左にサイドメニューを常に出す(ボタンで隠せる)。iPhoneは引き出し。
    final wide = width >= 900;
    final showSidebar = wide && _sidebarOpen;
    final todayTargets = _dueTargets(lib.documents);
    _scheduleWidgetSnapshot(lib.documents, streak.current);
    final query = _libraryQuery.trim().toLowerCase();
    final visibleDocuments = query.isEmpty
        ? lib.documents
        : lib.documents.where((doc) {
            return doc.title.toLowerCase().contains(query) ||
                doc.subject.toLowerCase().contains(query) ||
                doc.group.toLowerCase().contains(query);
          }).toList();
    final atHome = _page == _LibraryPage.folder && _folder.isEmpty;
    final title = switch (_page) {
      _LibraryPage.unfiled => '未分類',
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
              ? (_selected.isEmpty ? '選択' : '${_selected.length}冊を選択')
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
                _sortButton(),
                IconButton(
                  tooltip: '選択',
                  icon: const Icon(CupertinoIcons.checkmark_circle),
                  onPressed: () => setState(() {
                    _selecting = true;
                    _selected.clear();
                  }),
                ),
                AnimatedBuilder(
                  animation: AssignmentService.instance,
                  builder: (context, _) {
                    final count = AssignmentService.instance.todoCount;
                    return IconButton(
                      tooltip: '問題',
                      icon: Badge(
                        isLabelVisible: count > 0,
                        label: Text('$count'),
                        child: const Icon(CupertinoIcons.doc_checkmark),
                      ),
                      onPressed: _openAssignments,
                    );
                  },
                ),
                if (_page != _LibraryPage.trash) ...[
                  IconButton(
                    tooltip: '新しいフォルダ',
                    icon: const Icon(CupertinoIcons.folder_badge_plus),
                    onPressed: () => _createFolder(
                        _page == _LibraryPage.folder ? _folder : ''),
                  ),
                  if (!compact)
                    IconButton(
                      tooltip: '新しいノート',
                      icon: const Icon(CupertinoIcons.square_pencil),
                      onPressed: _addDocument,
                    ),
                ],
                if (!showSidebar)
                  IconButton(
                    tooltip: 'その他',
                    icon: const Icon(CupertinoIcons.ellipsis_circle),
                    onPressed: _openMoreMenu,
                  ),
                const SizedBox(width: 4),
              ],
      ),
      bottomNavigationBar: _selecting ? _selectionBar(context, lib) : null,
      floatingActionButton: !_selecting &&
              compact &&
              lib.documents.isNotEmpty &&
              _page != _LibraryPage.trash
          ? FloatingActionButton(
              tooltip: '新しいノート',
              onPressed: _addDocument,
              child: const Icon(CupertinoIcons.square_pencil),
            )
          : null,
      body: Column(
        children: [
          _librarySearchBar(context, compact: compact),
          if (query.isEmpty && atHome) ...[
            StreakBanner(compact: compact),
            _agendaCard(context, compact: compact),
            _assignmentsCard(context, compact: compact),
            _todayReviewCard(context, todayTargets, compact: compact),
          ],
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
                  case _LibraryPage.folder:
                    if (atHome &&
                        lib.documents.isEmpty &&
                        FolderStore.instance.allFolders(const []).isEmpty) {
                      return _emptyState(context);
                    }
                    return _folderView(context, repo, lib, compact: compact);
                }
              },
            ),
          ),
        ],
      ),
    );
    if (!showSidebar) return scaffold;
    return Row(
      children: [
        SizedBox(
          width: 292,
          child: Material(
            color: Theme.of(context).colorScheme.surfaceContainerLow,
            child: SafeArea(
              right: false,
              child: _sidebar(context, lib, inDrawer: false),
            ),
          ),
        ),
        VerticalDivider(
          width: 1,
          thickness: 0.5,
          color: Theme.of(context).colorScheme.outlineVariant,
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
    final unfiled = lib.documents.where((d) => d.group.isEmpty).length;
    return AnimatedBuilder(
      animation:
          Listenable.merge([FolderStore.instance, AssignmentService.instance]),
      builder: (context, _) {
        final roots = FolderStore.instance.childrenOf('', lib.documents);
        return ListView(
          padding: const EdgeInsets.fromLTRB(10, 6, 10, 24),
          children: [
            Row(
              children: [
                const SizedBox(width: 8),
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
            _sidebarRow(
              context,
              icon: CupertinoIcons.square_grid_2x2,
              label: 'すべて',
              count: lib.documents.length,
              selected: _page == _LibraryPage.folder && _folder.isEmpty,
              onTap: () => _select(_LibraryPage.folder, inDrawer: inDrawer),
            ),
            _sidebarRow(
              context,
              icon: CupertinoIcons.tray,
              label: '未分類',
              count: unfiled,
              selected: _page == _LibraryPage.unfiled,
              onTap: () => _select(_LibraryPage.unfiled, inDrawer: inDrawer),
              onDrop: (doc) => lib.moveToFolder(doc, ''),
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
            _sidebarRow(
              context,
              icon: CupertinoIcons.trash,
              label: 'ゴミ箱',
              count: lib.trash.length,
              selected: _page == _LibraryPage.trash,
              onTap: () => _select(_LibraryPage.trash, inDrawer: inDrawer),
              onDrop: (doc) => _trashDocument(doc),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child:
                  Divider(height: 1, color: theme.colorScheme.outlineVariant),
            ),
            Row(
              children: [
                const SizedBox(width: 12),
                Icon(CupertinoIcons.folder,
                    size: 20, color: theme.colorScheme.onSurfaceVariant),
                const SizedBox(width: 12),
                Expanded(
                  child: Text('フォルダ',
                      style: theme.textTheme.titleSmall
                          ?.copyWith(fontWeight: FontWeight.w600)),
                ),
                IconButton(
                  tooltip: '新しいフォルダ',
                  icon: const Icon(CupertinoIcons.folder_badge_plus, size: 20),
                  onPressed: () async {
                    final created = await _createFolder('');
                    if (created != null) {
                      _select(_LibraryPage.folder, folder: created);
                    }
                  },
                ),
                IconButton(
                  tooltip: _foldersExpanded ? 'たたむ' : 'ひろげる',
                  icon: Icon(
                    _foldersExpanded
                        ? CupertinoIcons.chevron_down
                        : CupertinoIcons.chevron_right,
                    size: 18,
                  ),
                  onPressed: () =>
                      setState(() => _foldersExpanded = !_foldersExpanded),
                ),
              ],
            ),
            if (_foldersExpanded)
              for (final path in roots)
                ..._sidebarFolder(context, lib, path, 0, inDrawer: inDrawer),
            if (_foldersExpanded && roots.isEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                child: Text('＋でフォルダを作れます',
                    style: theme.textTheme.bodySmall
                        ?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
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
    final count =
        lib.documents.where((d) => FolderStore.isWithin(d.group, path)).length;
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
        onLongPress: () => _showFolderMenu(path),
        onDrop: (doc) => lib.moveToFolder(doc, path),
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
    VoidCallback? onLongPress,
    void Function(StudyDocument doc)? onDrop,
    Widget? trailing,
    Color? iconColor,
    double indent = 0,
    bool highlightCount = false,
  }) {
    final theme = Theme.of(context);
    final tint = theme.colorScheme.primary;
    Widget row(bool hovering) => AnimatedContainer(
          duration: const Duration(milliseconds: 150),
          margin: const EdgeInsets.symmetric(vertical: 1),
          decoration: BoxDecoration(
            color: hovering
                ? tint.withValues(alpha: 0.22)
                : selected
                    ? tint.withValues(alpha: 0.14)
                    : null,
            borderRadius: BorderRadius.circular(12),
            border: selected
                ? Border.all(color: tint.withValues(alpha: 0.35))
                : null,
          ),
          child: InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: onTap,
            onLongPress: onLongPress,
            child: SizedBox(
              height: 46,
              child: Row(
                children: [
                  SizedBox(width: 12 + indent),
                  Icon(icon,
                      size: 21,
                      color: selected
                          ? tint
                          : iconColor ?? theme.colorScheme.onSurfaceVariant),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyLarge?.copyWith(
                        color: selected ? tint : null,
                        fontWeight: selected ? FontWeight.w600 : null,
                      ),
                    ),
                  ),
                  if (count > 0)
                    highlightCount
                        ? Badge(label: Text('$count'))
                        : Text('$count',
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: selected
                                  ? tint
                                  : theme.colorScheme.onSurfaceVariant,
                            )),
                  if (trailing != null) trailing else const SizedBox(width: 14),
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
    final tint = Theme.of(context).colorScheme.primary;
    return GestureDetector(
      key: ValueKey('select-${doc.id}'),
      behavior: HitTestBehavior.opaque,
      onTap: () => _toggleSelect(doc),
      child: Stack(
        fit: StackFit.expand,
        children: [
          AbsorbPointer(
            child: AnimatedScale(
              scale: selected ? 0.95 : 1,
              duration: const Duration(milliseconds: 140),
              child: body,
            ),
          ),
          if (selected)
            Positioned.fill(
              child: IgnorePointer(
                child: Container(
                  margin: const EdgeInsets.all(4),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: tint, width: 2.5),
                  ),
                ),
              ),
            ),
          Positioned(
            top: 10,
            right: 10,
            child: Container(
              width: 26,
              height: 26,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: selected ? tint : Colors.white.withValues(alpha: 0.85),
                border: Border.all(
                    color: selected ? tint : Colors.black26, width: 1.5),
              ),
              child: selected
                  ? const Icon(Icons.check, size: 18, color: Colors.white)
                  : null,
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
      return lib.documents
          .where((doc) =>
              doc.title.toLowerCase().contains(query) ||
              doc.subject.toLowerCase().contains(query) ||
              doc.group.toLowerCase().contains(query))
          .toList();
    }
    return switch (_page) {
      _LibraryPage.trash => lib.trash,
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

  /// 選択中に画面の下に出す操作。
  Widget _selectionBar(BuildContext context, LibraryProvider lib) {
    final count = _selected.length;
    final enabled = count > 0;
    final inTrash = _page == _LibraryPage.trash;
    final red = Colors.red.shade700;
    return Material(
      elevation: 8,
      color: Theme.of(context).colorScheme.surfaceContainer,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          child: Row(
            children: [
              Text('$count冊を選択中',
                  style: Theme.of(context).textTheme.titleSmall),
              const Spacer(),
              if (inTrash) ...[
                TextButton.icon(
                  onPressed: enabled ? () => _restoreSelected(lib) : null,
                  icon: const Icon(CupertinoIcons.arrow_uturn_left),
                  label: const Text('元に戻す'),
                ),
                TextButton.icon(
                  onPressed: enabled ? () => _deleteSelected(lib) : null,
                  style: TextButton.styleFrom(foregroundColor: red),
                  icon: const Icon(Icons.delete_forever_outlined),
                  label: const Text('完全に削除'),
                ),
              ] else ...[
                TextButton.icon(
                  onPressed: enabled ? () => _moveSelected(lib) : null,
                  icon: const Icon(CupertinoIcons.folder),
                  label: const Text('フォルダに移動'),
                ),
                TextButton.icon(
                  onPressed: enabled ? () => _trashSelected(lib) : null,
                  style: TextButton.styleFrom(foregroundColor: red),
                  icon: const Icon(Icons.delete_outline),
                  label: const Text('ゴミ箱に入れる'),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _moveSelected(LibraryProvider lib) async {
    final docs = _selectedDocs(lib);
    final target = await _pickFolder(
        title: '${docs.length}冊の移動先',
        current: docs.length == 1 ? docs.single.group : '\u0000');
    if (target == null) return;
    for (final doc in docs) {
      await lib.moveToFolder(doc, target);
    }
    if (!mounted) return;
    _endSelecting();
    _message(target.isEmpty
        ? '${docs.length}冊をフォルダの外に出しました'
        : '${docs.length}冊を「${FolderStore.nameOf(target)}」に移しました');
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
        icon: const Icon(CupertinoIcons.arrow_up_arrow_down),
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
    final docs = _sorted([
      for (final d in lib.documents)
        if (d.group.isEmpty) d
    ]);
    if (docs.isEmpty) {
      return _emptyMessage(context, 'フォルダに入っていないノートはありません。');
    }
    return CustomScrollView(
      slivers: [
        _docGrid(
            context, docs, (d) => _docCard(context, repo, d, compact: compact),
            compact: compact),
        SliverToBoxAdapter(child: SizedBox(height: compact ? 88 : 24)),
      ],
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
                      foregroundColor: Colors.red.shade700),
                  child: const Text('ゴミ箱を空にする'),
                ),
              ],
            ),
          ),
        ),
        _docGrid(context, docs,
            (d) => _trashCard(context, repo, lib, d, compact: compact),
            compact: compact),
        SliverToBoxAdapter(child: SizedBox(height: compact ? 88 : 24)),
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
    return GestureDetector(
      onTap: () => _showTrashMenu(lib, doc),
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
    );
  }

  Future<void> _showTrashMenu(LibraryProvider lib, StudyDocument doc) async {
    final action = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Text(doc.title,
                  style: Theme.of(sheetContext).textTheme.titleMedium),
            ),
            ListTile(
              leading: const Icon(CupertinoIcons.arrow_uturn_left),
              title: const Text('元に戻す'),
              subtitle:
                  Text(doc.group.isEmpty ? '未分類に戻ります' : '「${doc.group}」に戻ります'),
              onTap: () => Navigator.pop(sheetContext, 'restore'),
            ),
            ListTile(
              leading: Icon(Icons.delete_forever_outlined,
                  color: Colors.red.shade700),
              title:
                  Text('完全に削除', style: TextStyle(color: Colors.red.shade700)),
              onTap: () => Navigator.pop(sheetContext, 'delete'),
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (!mounted) return;
    if (action == 'restore') {
      await lib.restore(doc);
    } else if (action == 'delete') {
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
    }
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
    final theme = Theme.of(context);
    return Padding(
      padding: compact
          ? const EdgeInsets.fromLTRB(12, 0, 8, 4)
          : const EdgeInsets.fromLTRB(16, 2, 12, 4),
      child: Row(
        children: [
          Expanded(
            child: CupertinoSearchTextField(
              placeholder: compact ? 'ノートを検索' : 'タイトル・教科・フォルダを検索',
              backgroundColor: theme.colorScheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(11),
              onChanged: (value) => setState(() => _libraryQuery = value),
            ),
          ),
          const SizedBox(width: 4),
          IconButton(
            tooltip: '本文・手書きも検索',
            icon: const Icon(CupertinoIcons.doc_text_search),
            onPressed: _openSearch,
          ),
        ],
      ),
    );
  }

  /// 今日までにやる「問題」があるときだけ出すカード。
  Widget _assignmentsCard(BuildContext context, {required bool compact}) {
    return AnimatedBuilder(
      animation: AssignmentService.instance,
      builder: (context, _) {
        final count = AssignmentService.instance.todoCount;
        if (count == 0) return const SizedBox.shrink();
        final theme = Theme.of(context);
        return Card(
          margin: compact
              ? const EdgeInsets.fromLTRB(12, 2, 12, 2)
              : const EdgeInsets.fromLTRB(16, 4, 16, 4),
          color: theme.colorScheme.primaryContainer,
          child: ListTile(
            dense: compact,
            minTileHeight: compact ? 46 : null,
            contentPadding:
                compact ? const EdgeInsets.symmetric(horizontal: 12) : null,
            leading: Icon(CupertinoIcons.doc_checkmark,
                size: compact ? 22 : null, color: theme.colorScheme.primary),
            title: Text(compact ? '今日の問題 · $count件' : '今日の問題 ($count件)'),
            subtitle: compact ? null : const Text('家のサーバーが作った問題を、手書きで解いて提出します'),
            trailing: const Icon(Icons.chevron_right),
            onTap: _openAssignments,
          ),
        );
      },
    );
  }

  Widget _todayReviewCard(
    BuildContext context,
    List<QuizTarget> targets, {
    required bool compact,
  }) {
    final theme = Theme.of(context);
    if (targets.isEmpty) {
      // 今日の分がなければ、次の復習予定だけ控えめに表示する。
      final next = _nextReviewInfo(context.read<LibraryProvider>().documents);
      if (next == null) return const SizedBox.shrink();
      final (due, count) = next;
      return Card(
        margin: compact
            ? const EdgeInsets.fromLTRB(12, 2, 12, 2)
            : const EdgeInsets.fromLTRB(16, 4, 16, 4),
        child: ListTile(
          dense: compact,
          minTileHeight: compact ? 46 : null,
          contentPadding:
              compact ? const EdgeInsets.symmetric(horizontal: 12) : null,
          leading: Icon(Icons.event_repeat,
              size: compact ? 21 : null,
              color: theme.colorScheme.onSurfaceVariant),
          title: Text(compact
              ? '次の復習 ${due.month}/${due.day} · $count問'
              : '今日の復習はありません'),
          subtitle:
              compact ? null : Text('次の復習: ${due.month}/${due.day} ($count問)'),
        ),
      );
    }
    final streak = context.watch<StreakService>();
    final done = streak.todayReviewDone;
    return Card(
      margin: compact
          ? const EdgeInsets.fromLTRB(12, 2, 12, 2)
          : const EdgeInsets.fromLTRB(16, 4, 16, 4),
      color: done ? null : theme.colorScheme.secondaryContainer,
      child: ListTile(
        dense: compact,
        minTileHeight: compact ? 46 : null,
        contentPadding:
            compact ? const EdgeInsets.symmetric(horizontal: 12) : null,
        leading: Icon(
          done ? Icons.check_circle : Icons.replay_circle_filled,
          size: compact ? 22 : null,
          color: done ? Colors.green.shade600 : theme.colorScheme.primary,
        ),
        title: Text(done
            ? '今日の復習は完了'
            : compact
                ? '今日の復習 · ${targets.length}問'
                : '今日の復習 (${targets.length}問)'),
        subtitle: compact
            ? null
            : Text(
                done ? 'また明日、間違えた問題をまとめて復習しましょう' : '忘却曲線に合わせて、今日復習すべき付箋を出題します'),
        trailing: done ? null : const Icon(Icons.chevron_right),
        onTap: done ? null : () => _startTodayReview(targets),
      ),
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
              onPressed: _addDocument,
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
  Widget _folderView(
    BuildContext context,
    StudyRepository repo,
    LibraryProvider lib, {
    required bool compact,
  }) {
    final store = FolderStore.instance;
    // 消された・名前が変わったフォルダを開いたままにしない。
    if (_folder.isNotEmpty &&
        !store.allFolders(lib.documents).contains(_folder)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() => _folder = '');
      });
    }
    final folders = store.childrenOf(_folder, lib.documents);
    final docs = _sorted([
      for (final d in lib.documents)
        if (d.group == _folder) d
    ]);
    final theme = Theme.of(context);
    final pad = compact ? 12.0 : 16.0;
    final batches =
        lib.groupQuizBatches.where((b) => b.group == _folder).toList();
    Widget label(String text) => Padding(
          padding: EdgeInsets.fromLTRB(2, compact ? 8 : 12, 0, 6),
          child: Text(text,
              style: theme.textTheme.titleSmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
                fontWeight: FontWeight.w600,
              )),
        );
    return CustomScrollView(
      slivers: [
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
                          avatar: const Icon(Icons.auto_awesome, size: 14),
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
                maxCrossAxisExtent: compact ? 190 : 230,
                mainAxisSpacing: compact ? 10 : 12,
                crossAxisSpacing: compact ? 10 : 14,
                mainAxisExtent: compact ? 64 : 72,
              ),
              delegate: SliverChildBuilderDelegate(
                (context, i) => _folderCard(context, lib, folders[i]),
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
                maxCrossAxisExtent: compact ? 190 : 230,
                mainAxisSpacing: compact ? 10 : 14,
                crossAxisSpacing: compact ? 10 : 14,
                childAspectRatio: compact ? 0.74 : 0.76,
              ),
              delegate: SliverChildBuilderDelegate(
                (context, i) =>
                    _docCard(context, repo, docs[i], compact: compact),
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
        SliverToBoxAdapter(child: SizedBox(height: compact ? 88 : 24)),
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
          onAcceptWithDetails: (d) => lib.moveToFolder(d.data, parent),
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
        Icon(CupertinoIcons.folder_fill,
            size: 20, color: _folderColor(context, _folder)),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            FolderStore.nameOf(_folder),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.titleLarge
                ?.copyWith(fontWeight: FontWeight.w700),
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
            icon: const Icon(Icons.auto_awesome, size: 20),
            onPressed: _generatingGroup != null
                ? null
                : () => _generateGroupQuiz(_folder, inside),
          ),
        IconButton(
          tooltip: 'フォルダの操作',
          icon: const Icon(CupertinoIcons.ellipsis_circle),
          onPressed: () => _showFolderMenu(_folder),
        ),
      ],
    );
  }

  Color _folderColor(BuildContext context, String path) {
    final c = FolderStore.instance.colorOf(path);
    return c == 0 ? Theme.of(context).colorScheme.primary : Color(c);
  }

  /// フォルダ1つ。押すと開き、ノートをドラッグして入れられる。長押しで操作。
  Widget _folderCard(BuildContext context, LibraryProvider lib, String path) {
    final theme = Theme.of(context);
    final count =
        lib.documents.where((d) => FolderStore.isWithin(d.group, path)).length;
    final sub = FolderStore.instance.childrenOf(path, lib.documents).length;
    final color = _folderColor(context, path);
    return DragTarget<StudyDocument>(
      onWillAcceptWithDetails: (d) => d.data.group != path,
      onAcceptWithDetails: (d) {
        lib.moveToFolder(d.data, path);
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(SnackBar(
              content: Text(
                  '「${d.data.title}」を「${FolderStore.nameOf(path)}」に移しました')));
      },
      builder: (context, candidates, _) {
        final hovering = candidates.isNotEmpty;
        return AnimatedScale(
          scale: hovering ? 1.05 : 1,
          duration: const Duration(milliseconds: 150),
          child: Card(
            key: ValueKey('folder-card-$path'),
            elevation: hovering ? 4 : 1,
            shadowColor: Colors.black.withValues(alpha: 0.14),
            color: hovering ? color.withValues(alpha: 0.16) : null,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
              side: BorderSide(
                color: hovering
                    ? color
                    : theme.colorScheme.outlineVariant.withValues(alpha: 0.55),
                width: hovering ? 1.5 : 0.5,
              ),
            ),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: () => _select(_LibraryPage.folder, folder: path),
              onLongPress: () => _showFolderMenu(path),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Row(
                  children: [
                    Icon(CupertinoIcons.folder_fill, size: 30, color: color),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(FolderStore.nameOf(path),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.titleSmall
                                  ?.copyWith(fontWeight: FontWeight.w600)),
                          Text(
                            [
                              '$count冊',
                              if (sub > 0) 'フォルダ$sub',
                            ].join(' ・ '),
                            style: theme.textTheme.bodySmall?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant),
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

  Future<void> _showFolderMenu(String path) async {
    final lib = context.read<LibraryProvider>();
    final action = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Row(
                children: [
                  Icon(CupertinoIcons.folder_fill,
                      color: _folderColor(sheetContext, path)),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(path.replaceAll(FolderStore.separator, ' › '),
                        style: Theme.of(sheetContext).textTheme.titleMedium),
                  ),
                ],
              ),
            ),
            SizedBox(
              height: 44,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 16),
                children: [
                  for (final c in FolderStore.colors)
                    GestureDetector(
                      onTap: () {
                        FolderStore.instance.setColor(path, c);
                        Navigator.pop(sheetContext);
                      },
                      child: Container(
                        width: 30,
                        height: 30,
                        margin:
                            const EdgeInsets.only(right: 10, top: 7, bottom: 7),
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: c == 0
                              ? Theme.of(sheetContext).colorScheme.primary
                              : Color(c),
                          border: FolderStore.instance.colorOf(path) == c
                              ? Border.all(
                                  color: Theme.of(sheetContext)
                                      .colorScheme
                                      .onSurface,
                                  width: 2.5)
                              : null,
                        ),
                      ),
                    ),
                ],
              ),
            ),
            ListTile(
              leading: const Icon(CupertinoIcons.folder_badge_plus),
              title: const Text('この中に新しいフォルダ'),
              onTap: () => Navigator.pop(sheetContext, 'sub'),
            ),
            ListTile(
              leading: const Icon(Icons.drive_file_rename_outline),
              title: const Text('名前を変更'),
              onTap: () => Navigator.pop(sheetContext, 'rename'),
            ),
            ListTile(
              leading: const Icon(CupertinoIcons.arrow_turn_down_right),
              title: const Text('別のフォルダへ移動'),
              onTap: () => Navigator.pop(sheetContext, 'move'),
            ),
            ListTile(
              leading: Icon(Icons.delete_outline, color: Colors.red.shade700),
              title:
                  Text('フォルダを削除', style: TextStyle(color: Colors.red.shade700)),
              subtitle: const Text('中のノートは消さずに、一つ上へ出します'),
              onTap: () => Navigator.pop(sheetContext, 'delete'),
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (action == null || !mounted) return;
    switch (action) {
      case 'sub':
        final created = await _createFolder(path);
        if (created != null && mounted) setState(() => _folder = path);
      case 'rename':
        final name = await _askFolderName(
            title: 'フォルダの名前を変更', initial: FolderStore.nameOf(path));
        if (name == null) return;
        final to = FolderStore.join(FolderStore.parentOf(path), name);
        await lib.moveFolder(path, to);
        if (mounted && FolderStore.isWithin(_folder, path)) {
          setState(() => _folder = FolderStore.moved(_folder, path, to));
        }
      case 'move':
        final target = await _pickFolder(
            title: '「${FolderStore.nameOf(path)}」の移動先',
            current: FolderStore.parentOf(path),
            exclude: path);
        if (target == null) return;
        final to = FolderStore.join(target, FolderStore.nameOf(path));
        await lib.moveFolder(path, to);
        if (mounted && FolderStore.isWithin(_folder, path)) {
          setState(() => _folder = FolderStore.moved(_folder, path, to));
        }
      case 'delete':
        final ok = await showDialog<bool>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: const Text('フォルダを削除'),
            content: Text('「${FolderStore.nameOf(path)}」を削除しますか?\n'
                '中のノートとフォルダの中身は消さずに、一つ上へ出します。'),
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
        // 下のフォルダは、消すフォルダの親へ移してから消す。
        final parent = FolderStore.parentOf(path);
        for (final child
            in FolderStore.instance.childrenOf(path, lib.documents)) {
          await lib.moveFolder(
              child, FolderStore.join(parent, FolderStore.nameOf(child)));
        }
        await lib.removeFolder(path);
        if (mounted && FolderStore.isWithin(_folder, path)) {
          setState(() => _folder = parent);
        }
    }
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
                        icon: const Icon(Icons.auto_awesome, size: 18),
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
                            avatar: const Icon(Icons.auto_awesome, size: 14),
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
                maxCrossAxisExtent: compact ? 190 : 230,
                mainAxisSpacing: compact ? 10 : 14,
                crossAxisSpacing: compact ? 10 : 14,
                childAspectRatio: compact ? 0.74 : 0.76,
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
        SliverToBoxAdapter(child: SizedBox(height: compact ? 88 : 24)),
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
        return LongPressDraggable<StudyDocument>(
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
              _showDocMenu(doc);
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
    return Card(
      key: ValueKey('document-card-${doc.id}'),
      elevation: 1,
      shadowColor: Colors.black.withValues(alpha: 0.14),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(
          color: theme.colorScheme.outlineVariant.withValues(alpha: 0.55),
          width: 0.5,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => _openDocument(doc),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  NoteLock.isLocked(doc.id)
                      // ロックしたノートは、一覧でも中身を見せない。
                      ? Container(
                          color: theme.colorScheme.surfaceContainerHighest,
                          child: Icon(LucideIcons.lock300,
                              size: 36,
                              color: theme.colorScheme.onSurfaceVariant),
                        )
                      : doc.pages.isEmpty
                          ? Container(
                              color: theme.colorScheme.surfaceContainerHighest,
                              child: Icon(Icons.description,
                                  size: 40,
                                  color: theme.colorScheme.onSurfaceVariant),
                            )
                          : PageContentThumbnail(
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
                      top: 6,
                      left: 6,
                      child: Container(
                        padding: const EdgeInsets.all(4),
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.55),
                          shape: BoxShape.circle,
                        ),
                        child: const Icon(Icons.cloud_off,
                            size: 14, color: Colors.white),
                      ),
                    ),
                  if (compact &&
                      (doc.weakCount > 0 || doc.unresolvedQuestionCount > 0))
                    Positioned(
                      left: 7,
                      bottom: 7,
                      child: Wrap(
                        spacing: 5,
                        children: [
                          if (doc.weakCount > 0)
                            _compactStatusBadge(
                              context,
                              Icons.error_outline,
                              '${doc.weakCount}',
                              Colors.red.shade700,
                            ),
                          if (doc.unresolvedQuestionCount > 0)
                            _compactStatusBadge(
                              context,
                              CupertinoIcons.question_circle,
                              '${doc.unresolvedQuestionCount}',
                              Colors.orange.shade800,
                            ),
                        ],
                      ),
                    ),
                  Positioned(
                    top: 4,
                    right: 4,
                    child: IconButton(
                      tooltip: 'ノートの操作',
                      icon: const Icon(CupertinoIcons.ellipsis, size: 18),
                      style: IconButton.styleFrom(
                        minimumSize: const Size(44, 44),
                        backgroundColor: Colors.black.withValues(alpha: 0.46),
                        foregroundColor: Colors.white,
                      ),
                      onPressed: () => _showDocMenu(doc),
                    ),
                  ),
                ],
              ),
            ),
            Padding(
              padding: EdgeInsets.all(compact ? 8 : 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    doc.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleSmall,
                  ),
                  const SizedBox(height: 3),
                  Text(
                    [
                      if (doc.subject.isNotEmpty) doc.subject,
                      '${doc.pages.length}ページ',
                      '付箋${doc.stickerCount}',
                    ].join(' · '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall
                        ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                  ),
                  if (!compact && doc.weakCount > 0) ...[
                    const SizedBox(height: 3),
                    Text(
                      '苦手 ${doc.weakCount}',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: Colors.red.shade700,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                  if (!compact && doc.unresolvedQuestionCount > 0) ...[
                    const SizedBox(height: 3),
                    Text(
                      '未解決の質問 ${doc.unresolvedQuestionCount}',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: Colors.orange.shade800,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _compactStatusBadge(
    BuildContext context,
    IconData icon,
    String count,
    Color color,
  ) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surface.withValues(alpha: 0.92),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 13, color: color),
          const SizedBox(width: 2),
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
enum _LibraryPage { folder, unfiled, trash }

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
    final box =
        Hive.isBoxOpen('settings') ? Hive.box<dynamic>('settings') : null;
    final name = box?.get(_key);
    return _LibrarySort.values.firstWhere((s) => s.name == name,
        orElse: () => _LibrarySort.updatedDesc);
  }

  void save() {
    if (Hive.isBoxOpen('settings')) {
      unawaited(Hive.box<dynamic>('settings').put(_key, name));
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
