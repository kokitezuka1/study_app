import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../data/recording_insights.dart';
import '../models/models.dart';
import '../state/document_controller.dart';
import 'apple_design.dart';
import 'glass_controls.dart';
import 'liquid_glass.dart';

/// 上部バーに入りきらない(または並べていない)ボタン。「その他」の先頭に並べる。
class ToolbarOverflowEntry {
  const ToolbarOverflowEntry({
    required this.icon,
    required this.label,
    this.onTap,
    this.selected = false,
  });

  final IconData icon;
  final String label;

  /// 押したときの操作。ポップオーバーの基準には「その他」ボタンの位置を渡す。
  final void Function(Rect anchor)? onTap;
  final bool selected;
}

/// 設定パネルから呼ぶ、ノート画面側の操作。未対応の操作はnullにすると隠れる。
class NoteSettingsActions {
  const NoteSettingsActions({
    required this.export,
    required this.changeTemplate,
    required this.addPage,
    required this.copyPage,
    required this.rotatePage,
    required this.freeboard,
    required this.deletePage,
    required this.pageTurn,
    required this.basicInfo,
    required this.aiAssistantVisible,
    required this.setAiAssistantVisible,
    this.restoreBackground,
    this.takePhoto,
    this.secretaryVisible,
    this.setSecretaryVisible,
    this.vocabulary,
    this.questions,
    this.aiMarkers,
    this.addImage,
    this.lock,
    this.lockLabel = 'ロックを追加',
    this.saveVersion,
    this.restoreVersion,
    this.tabsVisible,
    this.setTabsVisible,
    this.addOutline,
    this.customizeToolbar,
    this.duplicateReading,
    this.duplicateReadingOn = false,
    this.splitScreen,
    this.splitScreenOn = false,
    this.classQuestion,
    this.gestures,
    this.podcast,
    this.toolbarOverflow = const [],
  });

  /// バーに入りきらないボタン(「その他」の先頭に出す)。
  final List<ToolbarOverflowEntry> toolbarOverflow;

  final void Function(Rect anchor) export;
  final VoidCallback changeTemplate;

  /// 押した行の位置を受け取る(ポップオーバーをその行の横に出すため)。
  final void Function(Rect anchor) addPage;
  final VoidCallback copyPage;
  final VoidCallback rotatePage;
  final VoidCallback freeboard;
  final VoidCallback deletePage;
  final void Function(Rect anchor) pageTurn;
  final VoidCallback basicInfo;
  final bool aiAssistantVisible;
  final ValueChanged<bool> setAiAssistantVisible;
  final VoidCallback? restoreBackground;
  final VoidCallback? takePhoto;

  /// 右下の秘書(常駐ボタン)を出すか。
  final bool? secretaryVisible;
  final ValueChanged<bool>? setSecretaryVisible;
  final VoidCallback? vocabulary;
  final VoidCallback? questions;
  final VoidCallback? aiMarkers;
  final VoidCallback? addImage;
  final VoidCallback? lock;
  final String lockLabel;
  final VoidCallback? saveVersion;
  final VoidCallback? restoreVersion;
  final bool? tabsVisible;
  final ValueChanged<bool>? setTabsVisible;
  final VoidCallback? addOutline;
  final VoidCallback? customizeToolbar;

  /// アプリ内スプリットスクリーン(別のノートを右に並べる)。狭い画面ではnull。
  final VoidCallback? splitScreen;
  final bool splitScreenOn;

  /// このページを付けて「授業でわからなかったこと」を記録する(予定の振り返りになる)。
  final VoidCallback? classQuestion;
  final VoidCallback? duplicateReading;
  final bool duplicateReadingOn;
  final VoidCallback? gestures;
  final VoidCallback? podcast;
}

/// 文字認識の言語の選択肢。
const documentLanguages = [
  ('ja', '日本語(日本)'),
  ('en', '英語'),
  ('zh', '中国語(簡体)'),
  ('ko', '韓国語'),
];

enum _SettingsTab { general, canvas, writing, other }

/// 上部ツールバーの「+」から開く、4つのタブの設定パネル
/// (自由ノートと同じ 一般/キャンバス/書き込み/その他 の並び)。
class NoteSettingsPopover extends StatefulWidget {
  const NoteSettingsPopover({
    super.key,
    required this.ctrl,
    required this.actions,
    this.anchor = Rect.zero,
  });

  /// 「その他」ボタンの位置。
  final Rect anchor;

  final DocumentController ctrl;
  final NoteSettingsActions actions;

  static Future<void> show(
    BuildContext context, {
    required Rect anchor,
    required DocumentController ctrl,
    required NoteSettingsActions actions,
  }) =>
      showGlassPopover<void>(
        context: context,
        anchor: anchor,
        side: AxisDirection.down,
        width: 420,
        builder: (_) =>
            NoteSettingsPopover(ctrl: ctrl, actions: actions, anchor: anchor),
      );

  @override
  State<NoteSettingsPopover> createState() => _NoteSettingsPopoverState();
}

class _NoteSettingsPopoverState extends State<NoteSettingsPopover> {
  static _SettingsTab _lastTab = _SettingsTab.general;
  late _SettingsTab _tab = _lastTab;
  late bool _aiAssistant = widget.actions.aiAssistantVisible;
  late bool? _secretary = widget.actions.secretaryVisible;
  late bool? _tabs = widget.actions.tabsVisible;

  DocumentController get ctrl => widget.ctrl;
  NoteSettingsActions get actions => widget.actions;

  /// パネルを閉じてから操作する(シートやダイアログを重ねないため)。
  VoidCallback? _close(VoidCallback? action) => action == null
      ? null
      : () {
          Navigator.pop(context);
          WidgetsBinding.instance.addPostFrameCallback((_) => action());
        };

  /// 押した行の位置を取ってから、パネルを閉じて操作する(行の横にポップオーバーを出す用)。
  VoidCallback _closeAtRow(
      BuildContext rowContext, void Function(Rect) action) {
    return () {
      final rect = globalRectOf(rowContext);
      Navigator.pop(context);
      WidgetsBinding.instance.addPostFrameCallback((_) => action(rect));
    };
  }

  @override
  Widget build(BuildContext context) {
    final maxHeight = MediaQuery.sizeOf(context).height * 0.78;
    return AnimatedBuilder(
      animation: ctrl.shell,
      builder: (context, _) => ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxHeight),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
              child: Row(
                children: [
                  for (final (tab, icon, label) in const [
                    (
                      _SettingsTab.general,
                      LucideIcons.layoutDashboard300,
                      '一般'
                    ),
                    (_SettingsTab.canvas, LucideIcons.frame300, 'キャンバス'),
                    (_SettingsTab.writing, LucideIcons.penLine300, '書き込み'),
                    (_SettingsTab.other, LucideIcons.ellipsis300, 'その他'),
                  ])
                    Expanded(child: _tabButton(tab, icon, label)),
                ],
              ),
            ),
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 6),
                child: AnimatedSwitcher(
                  duration: Motion.medium,
                  child: KeyedSubtree(
                    key: ValueKey(_tab),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: switch (_tab) {
                        _SettingsTab.general => _general(),
                        _SettingsTab.canvas => _canvas(),
                        _SettingsTab.writing => _writing(),
                        _SettingsTab.other => _other(),
                      },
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

  Widget _tabButton(_SettingsTab tab, IconData icon, String label) {
    final selected = tab == _tab;
    final color = selected
        ? AppleDesign.tint(context)
        : AppleDesign.secondaryLabel(context);
    return Pressable(
      onTap: () => setState(() => _tab = _lastTab = tab),
      pressScale: 0.95,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Column(
          children: [
            Icon(icon, size: 24, color: color),
            const SizedBox(height: 4),
            Text(
              label,
              style: TextStyle(
                fontSize: 13,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                letterSpacing: AppleDesign.tracking(13),
                color: color,
              ),
            ),
          ],
        ),
      ),
    );
  }

  List<Widget> _general() => [
        if (actions.toolbarOverflow.isNotEmpty)
          GlassGroup(title: 'ツールバーにないボタン', children: [
            for (final entry in actions.toolbarOverflow)
              GlassRow(
                key: ValueKey('overflow-${entry.label}'),
                icon: entry.icon,
                label: entry.label,
                iconColor: entry.selected ? AppleDesign.tint(context) : null,
                onTap: entry.onTap == null
                    ? null
                    : _close(() => entry.onTap!(widget.anchor)),
              ),
          ]),
        GlassGroup(children: [
          Builder(
            builder: (rowContext) => GlassRow(
              icon: LucideIcons.share300,
              label: 'エクスポート',
              onTap: _closeAtRow(rowContext, actions.export),
            ),
          ),
          if (actions.addOutline != null)
            GlassRow(
              icon: LucideIcons.listPlus300,
              label: 'アウトラインにページを追加',
              onTap: _close(actions.addOutline),
            ),
          GlassRow(
            icon: LucideIcons.layoutTemplate300,
            label: 'テンプレートを変更',
            onTap: _close(actions.changeTemplate),
          ),
        ]),
        GlassGroup(title: '実用ツール', children: [
          if (actions.takePhoto != null)
            GlassRow(
              icon: LucideIcons.camera300,
              label: '写真を撮る',
              onTap: _close(actions.takePhoto),
            ),
          if (actions.podcast != null)
            GlassRow(
              icon: LucideIcons.podcast300,
              label: 'Podcastを作る(NotebookLM)',
              onTap: _close(actions.podcast),
            ),
          GlassRow(
            icon: LucideIcons.captions300,
            label: '録音を自動で文字起こし・要約',
            subtitle: '録音を止めたら、端末で文字にしてClaudeがまとめます',
            toggle: RecordingInsights.instance.auto,
            onToggle: (value) =>
                setState(() => RecordingInsights.instance.auto = value),
          ),
          GlassRow(
            icon: LucideIcons.messageSquareText300,
            label: 'ノート内にAIアシスタントを表示',
            toggle: _aiAssistant,
            onToggle: (value) {
              setState(() => _aiAssistant = value);
              actions.setAiAssistantVisible(value);
            },
          ),
          if (_secretary != null)
            GlassRow(
              icon: LucideIcons.messageCircle300,
              label: '秘書を表示',
              toggle: _secretary,
              onToggle: (value) {
                setState(() => _secretary = value);
                actions.setSecretaryVisible?.call(value);
              },
            ),
        ]),
        GlassGroup(title: '学習', children: [
          if (actions.aiMarkers != null)
            GlassRow(
              icon: LucideIcons.wandSparkles300,
              label: 'AIで暗記マーカーを提案',
              onTap: _close(actions.aiMarkers),
            ),
          if (actions.vocabulary != null)
            GlassRow(
              icon: LucideIcons.bookA300,
              label: '単語帳 (${ctrl.doc.vocabulary.length})',
              onTap: _close(actions.vocabulary),
            ),
          if (actions.questions != null)
            GlassRow(
              icon: LucideIcons.messageCircleQuestion300,
              label: 'あとで質問 (${ctrl.doc.unresolvedQuestionCount})',
              onTap: _close(actions.questions),
            ),
          if (actions.classQuestion != null)
            GlassRow(
              icon: LucideIcons.circleHelp300,
              label: '授業でわからなかったことを記録',
              subtitle: 'このページを付けて、明日の予定で振り返る',
              onTap: _close(actions.classQuestion),
            ),
          GlassRow(
            icon: LucideIcons.eyeOff300,
            label: '解き直しモード',
            subtitle: '自分の書き込みとメモを隠す',
            toggle: ctrl.redoMode,
            onToggle: (_) => ctrl.toggleRedoMode(),
          ),
          GlassRow(
            icon: LucideIcons.flame300,
            label: '苦手ヒートマップ',
            subtitle: '間違えが多い場所を色で表示',
            toggle: ctrl.showWeakHeatmap,
            onToggle:
                ctrl.doc.weakCount > 0 ? (_) => ctrl.toggleWeakHeatmap() : null,
          ),
        ]),
        GlassGroup(title: '閲覧', children: [
          Builder(
              builder: (rowContext) => GlassRow(
                    icon: LucideIcons.galleryVertical300,
                    label: 'ページめくりの方法',
                    value: ctrl.pageTurnMode.label,
                    onTap: _closeAtRow(rowContext, actions.pageTurn),
                  )),
          GlassRow(
            icon: LucideIcons.panelRight300,
            label: 'サイドバーの位置',
            value: ctrl.railOnLeft ? '左側' : '右側',
            onTap: () => ctrl.setWritingFlag('railLeft', !ctrl.railOnLeft),
          ),
          GlassRow(
            icon: LucideIcons.columns2300,
            label: '2ページ表示（見開き）',
            subtitle: 'このノートの2ページを左右に並べて表示',
            toggle: ctrl.spreadView,
            onToggle: (value) => ctrl.setNotePageTurn(
                value ? PageTurnMode.twoPage : PageTurnMode.horizontal),
          ),
          if (actions.splitScreen != null)
            GlassRow(
              icon: LucideIcons.layoutPanelLeft300,
              label: 'アプリ内スプリットスクリーン',
              subtitle: '別のノートを選んで右に並べて開く',
              toggle: actions.splitScreenOn,
              onToggle: (_) => _close(actions.splitScreen)!(),
            ),
          if (actions.duplicateReading != null)
            GlassRow(
              icon: LucideIcons.bookCopy300,
              label: '複製して読む',
              subtitle: '同じノートの別のページを右に並べて開く',
              toggle: actions.duplicateReadingOn,
              onToggle: (_) => _close(actions.duplicateReading)!(),
            ),
          GlassRow(
            icon: LucideIcons.moon300,
            label: 'コンテンツのナイト表示',
            subtitle: '「コンテンツのナイト表示」はダークモードでのみ有効です',
            toggle: ctrl.nightContent,
            onToggle: (value) => ctrl.setWritingFlag('nightContent', value),
          ),
        ]),
        if (actions.customizeToolbar != null)
          GlassGroup(children: [
            GlassRow(
              icon: LucideIcons.slidersHorizontal300,
              label: 'ツールバーのカスタマイズ',
              chevron: true,
              onTap: _close(actions.customizeToolbar),
            ),
          ]),
      ];

  List<Widget> _canvas() => [
        GlassGroup(children: [
          Builder(
            builder: (rowContext) => GlassRow(
              icon: LucideIcons.filePlus2300,
              label: 'ページの追加設定',
              chevron: true,
              onTap: _closeAtRow(rowContext, actions.addPage),
            ),
          ),
          GlassRow(
            icon: LucideIcons.copy300,
            label: 'ページをコピー',
            onTap: _close(actions.copyPage),
          ),
          GlassRow(
            icon: LucideIcons.expand300,
            label: 'ページを展開',
            value: ctrl.currentPage.infiniteBoard
                ? '無限'
                : ctrl.currentPage.freeboardExpansion > 0
                    ? '${(ctrl.currentPage.freeboardExpansion * 100).round()}%'
                    : 'なし',
            onTap: _close(actions.freeboard),
          ),
          GlassRow(
            icon: LucideIcons.rotateCw300,
            label: 'ページを回転',
            onTap: _close(actions.rotatePage),
          ),
          if (actions.addImage != null)
            GlassRow(
              icon: LucideIcons.imagePlus300,
              label: '現在のページに画像を追加',
              onTap: _close(actions.addImage),
            ),
          if (actions.restoreBackground != null)
            GlassRow(
              icon: LucideIcons.undo2300,
              label: '元のページ背景に戻す',
              onTap: _close(actions.restoreBackground),
            ),
        ]),
        GlassGroup(children: [
          GlassRow(
            icon: LucideIcons.trash2300,
            label: 'ページを削除',
            destructive: true,
            onTap:
                ctrl.doc.pages.length > 1 ? _close(actions.deletePage) : null,
          ),
        ]),
      ];

  List<Widget> _writing() => [
        GlassGroup(children: [
          GlassRow(
            icon: LucideIcons.penTool300,
            label: 'Apple Pencilを使用',
            subtitle: 'オンにすると、指では書かずにページを動かします',
            toggle: ctrl.palmRejectionEnabled,
            onToggle: (_) => ctrl.togglePalmRejection(),
          ),
          GlassRow(
            icon: LucideIcons.shapes300,
            label: 'フィッティンググラフ',
            subtitle: '描いて止めると、図形をきれいに整えます',
            toggle: ctrl.shapeCorrectionEnabled,
            onToggle: (_) => ctrl.toggleShapeCorrection(),
          ),
          GlassRow(
            icon: LucideIcons.eraser300,
            label: 'こすって消去',
            subtitle: '線の上を往復してこすると、その線を消します',
            toggle: ctrl.scribbleToErase,
            onToggle: ctrl.setScribbleToErase,
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Icon(LucideIcons.highlighter300,
                        size: 22, color: AppleDesign.label(context)),
                    const SizedBox(width: 16),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text('ハイライトブレンドモード',
                              style: TextStyle(fontSize: 16)),
                          Text('ハイライトを際立たせる効果を選択してください',
                              style: AppleDesign.caption(context)
                                  .copyWith(fontSize: 12)),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                GlassSegmented<bool>(
                  segments: const [(true, '自動(文字を透かす)'), (false, '通常')],
                  selected: ctrl.multiplyHighlights,
                  onChanged: (multiply) =>
                      ctrl.setWritingFlag('highlightNormal', !multiply),
                ),
              ],
            ),
          ),
          PopupMenuButton<String>(
            tooltip: '文書の言語',
            initialValue: ctrl.documentLanguage,
            onSelected: ctrl.setDocumentLanguage,
            itemBuilder: (_) => [
              for (final (code, label) in documentLanguages)
                PopupMenuItem(value: code, child: Text(label)),
            ],
            child: GlassRow(
              icon: LucideIcons.languages300,
              label: '文書の言語',
              subtitle: '文字の読み取り(検索・文字選択)に使います',
              value: documentLanguages
                  .firstWhere((l) => l.$1 == ctrl.documentLanguage,
                      orElse: () => documentLanguages.first)
                  .$2,
            ),
          ),
          GlassRow(
            icon: LucideIcons.ruler300,
            label: '定規の単位',
            value: ctrl.rulerInches ? 'インチ' : 'メートル法',
            onTap: () => ctrl.setRulerInches(!ctrl.rulerInches),
          ),
        ]),
      ];

  List<Widget> _other() => [
        GlassGroup(children: [
          GlassRow(
            icon: LucideIcons.fileText300,
            label: '基本情報',
            onTap: _close(actions.basicInfo),
          ),
          if (actions.lock != null)
            GlassRow(
              icon: LucideIcons.lock300,
              label: actions.lockLabel,
              onTap: _close(actions.lock),
            ),
          if (actions.gestures != null)
            GlassRow(
              icon: LucideIcons.hand300,
              label: 'ジェスチャの設定',
              chevron: true,
              onTap: _close(actions.gestures),
            ),
          if (actions.restoreVersion != null)
            GlassRow(
              icon: LucideIcons.history300,
              label: '履歴バージョンを復元',
              onTap: _close(actions.restoreVersion),
            ),
          if (actions.saveVersion != null)
            GlassRow(
              icon: LucideIcons.circleArrowDown300,
              label: '現在のノートを履歴バージョンに保存',
              onTap: _close(actions.saveVersion),
            ),
          if (_tabs != null)
            GlassRow(
              icon: LucideIcons.bookmark300,
              label: 'タブ',
              toggle: _tabs,
              onToggle: (value) {
                setState(() => _tabs = value);
                actions.setTabsVisible?.call(value);
              },
            ),
          GlassRow(
            icon: LucideIcons.move300,
            label: 'キャンバス自由移動',
            subtitle: 'ページの外まで動かしたり、小さく縮小したりできます',
            toggle: ctrl.freeCanvas,
            onToggle: (value) => ctrl.setWritingFlag('freeCanvas', value),
          ),
        ]),
      ];
}
