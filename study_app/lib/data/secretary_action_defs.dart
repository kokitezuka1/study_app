part of 'secretary_actions.dart';

// ---- 引数の読み取り ----

String? _s(Map<String, dynamic> a, String k) {
  final v = a[k];
  return v is String ? v : null;
}

int? _i(Map<String, dynamic> a, String k) {
  final v = a[k];
  return v is num ? v.toInt() : null;
}

double? _d(Map<String, dynamic> a, String k) {
  final v = a[k];
  return v is num ? v.toDouble() : null;
}

bool? _b(Map<String, dynamic> a, String k) {
  final v = a[k];
  return v is bool ? v : null;
}

Map<String, dynamic> _spec(String type, String description,
        {bool required = false, List<String>? values}) =>
    {
      'type': type,
      'description': description,
      if (required) 'required': true,
      if (values != null) 'enum': values,
    };

const _noteArg = '対象のノートの id(notes_list で調べる)';
const _pageArg = 'ページの id、または1から数えたページ番号';

double _r2(num v) => (v * 100).round() / 100;

List<double> _rectJson(Rect r) =>
    [_r2(r.left), _r2(r.top), _r2(r.width), _r2(r.height)];

/// ページの指定(id か 1 からの番号)。省略なら先頭のページ。
StudyPage _resolvePage(StudyDocument doc, Object? ref) {
  if (doc.pages.isEmpty) throw ActionError('ページがありません');
  if (ref == null) return doc.pages.first;
  if (ref is String) {
    for (final p in doc.pages) {
      if (p.id == ref) return p;
    }
  }
  final n = ref is num ? ref.toInt() : int.tryParse('$ref');
  if (n != null && n >= 1 && n <= doc.pages.length) return doc.pages[n - 1];
  throw ActionError('ページが見つかりません: $ref(1〜${doc.pages.length} の番号か、ページの id)');
}

const _papers = [
  'blank',
  'horizontalLines',
  'verticalLines',
  'grid',
  'dotGrid',
];

NotebookPageTemplate _template(Map<String, dynamic> a) {
  final style = notebookPageStyleFromName(_s(a, 'paper')) ??
      NotebookPageStyle.blank;
  final spacing = (_d(a, 'spacingMm') ?? 8).clamp(4.0, 20.0).toDouble();
  return NotebookPageTemplate(style: style, spacingMm: spacing);
}

String _cleanFolder(String? raw) {
  if (raw == null) return '';
  return raw
      .split(FolderStore.separator)
      .map(FolderStore.cleanName)
      .where((s) => s.isNotEmpty)
      .join(FolderStore.separator);
}

String _clip(String s, int max) =>
    s.length <= max ? s : '${s.substring(0, max)}…';

/// 文字の量から、テキストボックスの高さのめやすを出す(全角の1文字の幅を文字の大きさとする)。
double _textHeight(String text, double width, double fontSize) {
  final perLine = (width / fontSize).floor().clamp(1, 100000);
  var lines = 0;
  for (final line in text.split('\n')) {
    lines += (line.length / perLine).ceil().clamp(1, 100000);
  }
  return lines * fontSize * 1.45 + fontSize * 0.8;
}

// ---- 設定の許可リスト ----

/// 秘書が変えてよい設定1つ(キー・型・読み書き)。型を確かめてから書く。
class SettingDef {
  const SettingDef({
    required this.key,
    required this.description,
    required this.type,
    required this.read,
    required this.write,
    this.values,
    this.validate,
    this.snapshotKey,
  });

  final String key;
  final String description;

  /// string / boolean / array / object
  final String type;
  final List<String>? values;
  final Object? Function() read;

  /// null を渡すと既定に戻す。
  final Future<void> Function(Object? value) write;

  /// 値の型・範囲を確かめる(だめなら理由)。
  final String? Function(Object? value)? validate;

  /// 控えを取る設定のキー(別の設定をまとめて書き換えるとき。省略なら自分)。
  final String? snapshotKey;

  Map<String, dynamic> toJson() => {
        'key': key,
        'type': type,
        'description': description,
        if (values != null) 'values': values,
      };
}

Object? _jsonSafe(Object? v) => v == null ? null : jsonDecode(jsonEncode(v));

dynamic _settingsGet(String key) => AppBoxes.maybe('settings')?.get(key);

Future<void> _settingsPut(String key, Object? value) async {
  final box = AppBoxes.maybe('settings');
  if (box == null) throw ActionError('設定を保存できません(この端末の設定がまだ開いていません)');
  if (value == null) {
    await box.delete(key);
  } else {
    await box.put(key, value);
  }
}

SettingDef _stringEnum(String key, String description, List<String> values,
        {String? fallback}) =>
    SettingDef(
      key: key,
      description: description,
      type: 'string',
      values: values,
      read: () => _settingsGet(key) as String? ?? fallback,
      write: (v) => _settingsPut(key, v),
      validate: (v) => v is String && values.contains(v)
          ? null
          : '${values.join(' / ')} のどれかにしてください',
    );

SettingDef _writingFlag(String flag, String description) => SettingDef(
      key: 'writing.$flag',
      description: description,
      type: 'boolean',
      read: () {
        final m = _settingsGet('writingSettings');
        return m is Map ? m[flag] : null;
      },
      write: (v) async {
        final m = _settingsGet('writingSettings');
        final next = <String, dynamic>{
          if (m is Map)
            for (final e in m.entries)
              if (e.key is String) e.key as String: e.value,
        };
        if (v == null) {
          next.remove(flag);
        } else {
          next[flag] = v;
        }
        await _settingsPut('writingSettings', next.isEmpty ? null : next);
      },
      validate: (v) => v is bool ? null : 'true か false にしてください',
    );

String? _validateColorInt(Object? v) =>
    v is int && v >= 0 && v <= 0xFFFFFFFF ? null : '色は 0xAARRGGBB の整数にしてください';

const _penKindNames = ['pen', 'fountainPen', 'pencil', 'marker'];

Map<String, SettingDef>? _defsCache;

/// 設定の許可リスト(ここに無いキーは変えられない)。
/// 自宅サーバーの接続設定・合言葉・同期のオン/オフは入れない。
Map<String, SettingDef> settingDefs() => _defsCache ??= () {
      final defs = <SettingDef>[
        SettingDef(
          key: 'theme',
          description: 'アプリの見た目(ライト / ダーク / 端末に合わせる)',
          type: 'string',
          values: const ['light', 'dark', 'system'],
          read: () =>
              SecretaryActions.themeService?.themeMode.name ??
              (AppBoxes.maybe('app_meta')?.get('theme_mode') as String?) ??
              'system',
          write: (v) async {
            final name = (v as String?) ?? 'system';
            final svc = SecretaryActions.themeService;
            if (svc != null) {
              svc.setThemeMode(ThemeMode.values.firstWhere(
                  (m) => m.name == name,
                  orElse: () => ThemeMode.system));
            } else {
              await AppBoxes.maybe('app_meta')?.put('theme_mode', name);
            }
          },
          validate: (v) => const ['light', 'dark', 'system'].contains(v)
              ? null
              : 'light / dark / system のどれかにしてください',
        ),
        _stringEnum('pageTurnDefault', '新しく開くノートのページのめくり方',
            [for (final m in PageTurnMode.values) m.name]),
        _stringEnum('librarySort', 'ライブラリのノートの並び順', const [
          'updatedDesc',
          'updatedAsc',
          'createdDesc',
          'createdAsc',
          'nameAsc',
          'nameDesc',
        ]),
        _stringEnum('documentLanguage', '手書きの文字認識に使う言語',
            const ['ja', 'en', 'zh', 'ko'],
            fallback: 'ja'),
        _stringEnum('rulerUnit', '定規の単位', const ['metric', 'inch']),
        SettingDef(
          key: 'palmRejection',
          description: '手のひらの誤操作防止(Apple Pencil を使うとき、指では書かない)',
          type: 'boolean',
          read: () =>
              SecretaryActions.pencilInput?.palmRejectionEnabled ??
              (AppBoxes.maybe('settings')
                      ?.get('palmRejectionEnabled', defaultValue: true) !=
                  false),
          write: (v) async {
            final on = v != false;
            final svc = SecretaryActions.pencilInput;
            if (svc != null) svc.setPalmRejectionEnabled(on);
            await _settingsPut('palmRejectionEnabled', on);
          },
          validate: (v) => v is bool ? null : 'true か false にしてください',
        ),
        _writingFlag('highlightNormal', '蛍光ペンを重ねても濃くしない'),
        _writingFlag('nightContent', 'ダークモードでページも暗く表示する'),
        _writingFlag('freeCanvas', 'ページの外まで自由に動かせる'),
        _writingFlag('railLeft', 'ペンケースを左側に置く'),
        _writingFlag('lassoRect', '投げ縄を四角にする(falseなら自由線)'),
        _writingFlag('lassoStrokes', '投げ縄で手書きを選ぶ'),
        _writingFlag('lassoImages', '投げ縄で画像を選ぶ'),
        _writingFlag('lassoTexts', '投げ縄でテキストを選ぶ'),
        _writingFlag('circleToLasso', '丸を書いて長押しすると中を選ぶ'),
        _writingFlag('scribbleToErase', 'ぐしゃぐしゃ書くとその下の線を消す'),
        _writingFlag('gesture2Undo', '2本指タップで元に戻す'),
        _writingFlag('gesture3Redo', '3本指タップでやり直す'),
        _writingFlag('gestureSwipePage', 'スワイプでページをめくる'),
        _writingFlag('tabsVisible', 'ノートのタブを表示する'),
        SettingDef(
          key: 'toolbarLayout',
          description: 'ノートのツールバーのボタン(表示する順)',
          type: 'array',
          values: [for (final i in ToolbarItem.values) i.name],
          read: () => [for (final i in ToolbarLayout.load()) i.name],
          write: (v) => _settingsPut('toolbarLayout', v),
          validate: (v) {
            final names = {for (final i in ToolbarItem.values) i.name};
            if (v is! List || v.any((e) => e is! String || !names.contains(e))) {
              return 'ボタン名の配列(${names.join(', ')})にしてください';
            }
            if (v.toSet().length != v.length) return '同じボタンを2回入れないでください';
            return null;
          },
        ),
        SettingDef(
          key: 'textDefaults',
          description: '新しいテキストボックスの既定の書式 {color, points(18がふつう), bold, italic, underline, align(0左/1中/2右), boxStyle(0なし/1背景/2枠), boxColor}',
          type: 'object',
          read: () {
            final d = TextDefaults.decode(_settingsGet('textDefaults') as String?);
            return d == null
                ? null
                : {
                    'color': d.color,
                    'points': d.points,
                    'bold': d.bold,
                    'italic': d.italic,
                    'underline': d.underline,
                    'align': d.align,
                    'boxStyle': d.boxStyle,
                    'boxColor': d.boxColor,
                  };
          },
          write: (v) async {
            if (v == null) return _settingsPut('textDefaults', null);
            final m = (v as Map).cast<String, dynamic>();
            final cur =
                TextDefaults.decode(_settingsGet('textDefaults') as String?);
            final d = TextDefaults(
              color: (m['color'] as num?)?.toInt() ??
                  cur?.color ??
                  penColors.first,
              points: (m['points'] as num?)?.toDouble() ?? cur?.points ?? 18,
              bold: m['bold'] as bool? ?? cur?.bold ?? false,
              italic: m['italic'] as bool? ?? cur?.italic ?? false,
              underline: m['underline'] as bool? ?? cur?.underline ?? false,
              align: (m['align'] as num?)?.toInt() ?? cur?.align ?? 0,
              boxStyle: (m['boxStyle'] as num?)?.toInt() ?? cur?.boxStyle ?? 0,
              boxColor: (m['boxColor'] as num?)?.toInt() ??
                  cur?.boxColor ??
                  0xFFFFF59D,
            );
            await _settingsPut('textDefaults', d.encode());
          },
          validate: (v) {
            if (v is! Map) return '書式のオブジェクトにしてください';
            for (final k in ['color', 'boxColor']) {
              if (v.containsKey(k) && _validateColorInt(v[k]) != null) {
                return '$k は色(整数)にしてください';
              }
            }
            final pt = v['points'];
            if (v.containsKey('points') && (pt is! num || pt < 6 || pt > 200)) {
              return 'points は 6〜200 の数にしてください';
            }
            for (final k in ['bold', 'italic', 'underline']) {
              if (v.containsKey(k) && v[k] is! bool) return '$k は true / false にしてください';
            }
            final al = v['align'];
            if (v.containsKey('align') && (al is! int || al < 0 || al > 2)) {
              return 'align は 0・1・2 のどれかにしてください';
            }
            final bs = v['boxStyle'];
            if (v.containsKey('boxStyle') && (bs is! int || bs < 0 || bs > 2)) {
              return 'boxStyle は 0・1・2 のどれかにしてください';
            }
            return null;
          },
        ),
        SettingDef(
          key: 'penStyles',
          description: 'ペンの書き味 {pen|fountainPen|pencil|marker: {kind(ball/fountain/brush/pencil/highlighter), sensitivity, sharpness, stabilization, opacity(0〜1), pattern(solid/dashed/dotted), holdToShape}}。指定した道具だけ変える',
          type: 'object',
          read: () => _jsonSafe(_settingsGet('penStyles')),
          write: (v) async {
            if (v == null) return _settingsPut('penStyles', null);
            final cur = _settingsGet('penStyles');
            final next = <String, dynamic>{
              if (cur is Map)
                for (final e in cur.entries)
                  if (e.key is String) e.key as String: e.value,
            };
            for (final e in (v as Map).entries) {
              final j = (e.value as Map);
              final tool = '${e.key}';
              final fallback = switch (tool) {
                'fountainPen' => PenKind.fountain,
                'pencil' => PenKind.pencil,
                'marker' => PenKind.highlighter,
                _ => PenKind.ball,
              };
              final old = next[tool];
              next[tool] = PenStyle.fromJson(
                      {if (old is Map) ...old, ...j}, fallback)
                  .toJson();
            }
            await _settingsPut('penStyles', next);
          },
          validate: (v) {
            if (v is! Map) return '道具ごとのオブジェクトにしてください';
            for (final e in v.entries) {
              if (!_penKindNames.contains(e.key)) {
                return '道具は ${_penKindNames.join(' / ')} のどれかです';
              }
              final j = e.value;
              if (j is! Map) return '${e.key} の中身はオブジェクトにしてください';
              if (j.containsKey('kind') &&
                  !PenKind.values.any((k) => k.name == j['kind'])) {
                return 'kind は ${PenKind.values.map((k) => k.name).join(' / ')} のどれかです';
              }
              if (j.containsKey('pattern') &&
                  !InkPattern.values.any((k) => k.name == j['pattern'])) {
                return 'pattern は ${InkPattern.values.map((k) => k.name).join(' / ')} のどれかです';
              }
              for (final k in ['sensitivity', 'sharpness', 'stabilization', 'opacity']) {
                final n = j[k];
                if (j.containsKey(k) && (n is! num || n < 0 || n > 1)) {
                  return '$k は 0〜1 の数にしてください';
                }
              }
              if (j.containsKey('holdToShape') && j['holdToShape'] is! bool) {
                return 'holdToShape は true / false にしてください';
              }
            }
            return null;
          },
        ),
        SettingDef(
          key: 'penCase',
          description: 'ペンケース(スロットの配列。各 {id, type, color, size, stability, tip, sensitivity, opacity, pattern})。nullで標準に戻す',
          type: 'array',
          read: () => _jsonSafe(_settingsGet('penCase')),
          write: (v) async {
            if (v == null) return _settingsPut('penCase', null);
            await _settingsPut('penCase', [
              for (final j in v as List) PenSlot.fromJson(j as Map).toJson(),
            ]);
          },
          validate: (v) {
            if (v is! List || v.isEmpty) return 'スロットの配列にしてください';
            final types = {for (final t in PenType.values) t.name};
            for (final j in v) {
              if (j is! Map || !types.contains(j['type'])) {
                return 'type は ${types.join(' / ')} のどれかにしてください';
              }
              if (j.containsKey('color') && _validateColorInt(j['color']) != null) {
                return 'color は色(整数)にしてください';
              }
            }
            return null;
          },
        ),
        SettingDef(
          key: 'penColor',
          description: 'ペンケースの1本の色を変える {slot: スロットの id または種類名(ball など), color: 0xAARRGGBB}',
          type: 'object',
          snapshotKey: 'penCase',
          read: () => [
            for (final s in PenStyleStore.loadPenCase())
              {'id': s.id, 'type': s.type.name, 'color': s.color},
          ],
          write: (v) async {
            final m = (v as Map).cast<String, dynamic>();
            final slot = '${m['slot']}';
            final slots = PenStyleStore.loadPenCase();
            var hit = false;
            final next = [
              for (final s in slots)
                if (!hit && (s.id == slot || s.type.name == slot))
                  () {
                    hit = true;
                    return s.copyWith(color: (m['color'] as num).toInt());
                  }()
                else
                  s,
            ];
            if (!hit) throw ActionError('ペンが見つかりません: $slot');
            await _settingsPut('penCase', [for (final s in next) s.toJson()]);
          },
          validate: (v) {
            if (v is! Map || v['slot'] is! String) return 'slot と color を指定してください';
            return _validateColorInt(v['color']);
          },
        ),
        SettingDef(
          key: 'penCustomColors',
          description: 'カラーピッカーで追加した色(0xAARRGGBB の整数の配列)',
          type: 'array',
          read: () => _jsonSafe(_settingsGet('penCustomColors')),
          write: (v) => _settingsPut('penCustomColors', v),
          validate: (v) => v is List && v.every((c) => _validateColorInt(c) == null)
              ? null
              : '色(整数)の配列にしてください',
        ),
      ];
      return {for (final d in defs) d.key: d};
    }();

// ---- 命令の登録表 ----

List<SecretaryAppAction> buildSecretaryActions() {
  SecretaryAppAction note(
    String name,
    String description,
    Map<String, Map<String, dynamic>> args,
    ActionHandler handler,
  ) =>
      SecretaryAppAction(
          name: name, description: description, args: args, handler: handler);

  SecretaryAppAction read(
    String name,
    String description,
    Map<String, Map<String, dynamic>> args,
    ActionHandler handler, {
    bool needsDevice = false,
  }) =>
      SecretaryAppAction(
          name: name,
          description: description,
          args: args,
          handler: handler,
          readOnly: true,
          needsDevice: needsDevice);

  Future<StudyDocument> docOf(ActionContext c, Map<String, dynamic> a) async =>
      c.doc(_s(a, 'note'));

  ActionPlan docFieldPlan(ActionContext c, StudyDocument doc, List<String> fields,
          void Function(StudyDocument d) edit, String summary) =>
      ActionPlan(
        capture: [
          {'t': 'doc', 'id': doc.id, 'fields': fields},
        ],
        run: () async {
          await c.repo.editDocument(doc.id, edit);
          return ActionOutcome(summary);
        },
      );

  final list = <SecretaryAppAction>[
    // ================= 読むだけ =================
    read('notes_list', 'ノートの一覧(題・フォルダ・教科・更新日・ページ数)。フォルダや語で絞れる', {
      'folder': _spec('string', 'このフォルダ(とその下)のノートだけ'),
      'subject': _spec('string', 'この教科のノートだけ'),
      'query': _spec('string', '題にこの語を含むノートだけ'),
      'trashed': _spec('boolean', 'trueならゴミ箱のノート(既定はゴミ箱以外)'),
      'limit': _spec('integer', '最大件数(既定100、最大500)'),
    }, (c, a) async {
      final folder = _cleanFolder(_s(a, 'folder'));
      final subject = _s(a, 'subject');
      final query = (_s(a, 'query') ?? '').toLowerCase();
      final trashed = _b(a, 'trashed') ?? false;
      final limit = (_i(a, 'limit') ?? 100).clamp(1, 500);
      final rows = <Map<String, dynamic>>[];
      for (final id in c.repo.localDocumentIds()) {
        final j = c.repo.localDocumentJson(id);
        if (j == null) continue;
        if ((j['trashed'] is String) != trashed) continue;
        final group = '${j['group'] ?? ''}';
        if (folder.isNotEmpty && !FolderStore.isWithin(group, folder)) continue;
        if (subject != null && '${j['subject'] ?? ''}' != subject) continue;
        final title = '${j['title'] ?? ''}';
        if (query.isNotEmpty && !title.toLowerCase().contains(query)) continue;
        rows.add({
          'id': id,
          'title': title,
          'folder': group,
          'subject': '${j['subject'] ?? ''}',
          'updated': '${j['updated'] ?? ''}',
          'created': '${j['created'] ?? ''}',
          'pages': (j['pages'] as List?)?.length ?? 0,
          if (trashed) 'trashed': '${j['trashed']}',
        });
      }
      rows.sort((x, y) => '${y['updated']}'.compareTo('${x['updated']}'));
      final out = rows.take(limit).toList();
      return ActionPlan.read(() => ActionOutcome(
          'ノート ${out.length} 件(全 ${rows.length} 件)',
          data: {'notes': out, 'total': rows.length}));
    }),
    read('note_read', 'ノート1冊の中身(各ページの文字=テキストボックス・手書きの読み取り・抽出文字・付箋・アウトライン)', {
      'note': _spec('string', _noteArg, required: true),
      'maxChars': _spec('integer', '1つの文章の最大文字数(既定4000)'),
    }, (c, a) async {
      final doc = await docOf(c, a);
      final max = (_i(a, 'maxChars') ?? 4000).clamp(100, 100000);
      final pages = [
        for (var i = 0; i < doc.pages.length; i++)
          {
            'index': i + 1,
            'id': doc.pages[i].id,
            'template': doc.pages[i].backgroundTemplateStyle,
            'size': [doc.pages[i].imageWidth, doc.pages[i].imageHeight],
            'texts': [
              for (final t in doc.pages[i].textNotes)
                {
                  'id': t.id,
                  'text': _clip(t.text, max),
                  'rect': _rectJson(t.rect),
                  'fontSize': _r2(t.fontSize),
                },
            ],
            if ((doc.pages[i].handwrittenText ?? '').isNotEmpty)
              'handwritten': _clip(doc.pages[i].handwrittenText!, max),
            if ((doc.pages[i].extractedText ?? '').isNotEmpty)
              'extracted': _clip(doc.pages[i].extractedText!, max),
            'stickers': [
              for (final s in doc.pages[i].stickers)
                {'id': s.id, 'label': s.label, 'rect': _rectJson(s.rect)},
            ],
            'strokes': doc.pages[i].strokes.length,
            'images': doc.pages[i].imageNotes.length,
          },
      ];
      return ActionPlan.read(() => ActionOutcome('「${doc.title}」(${doc.pages.length} ページ)を読みました', data: {
            'id': doc.id,
            'title': doc.title,
            'subject': doc.subject,
            'folder': doc.group,
            'trashed': doc.trashed,
            'updated': doc.updatedAt.toIso8601String(),
            'pages': pages,
            'outline': [for (final o in doc.outline) o.toJson()],
            'vocabularyCount': doc.vocabulary.length,
          }));
    }),
    read('folders_list', 'フォルダの一覧(道筋・色・中のノートの数)', {}, (c, a) async {
      final counts = <String, int>{};
      final all = FolderStore.instance.allFolders(const []).toSet();
      for (final id in c.repo.localDocumentIds()) {
        final j = c.repo.localDocumentJson(id);
        if (j == null || j['trashed'] is String) continue;
        var g = '${j['group'] ?? ''}';
        if (g.isEmpty) continue;
        counts[g] = (counts[g] ?? 0) + 1;
        while (g.isNotEmpty && all.add(g)) {
          g = FolderStore.parentOf(g);
        }
      }
      final folders = [
        for (final f in all.toList()..sort())
          {
            'path': f,
            'color': FolderStore.instance.colorOf(f),
            'notes': counts[f] ?? 0,
          },
      ];
      return ActionPlan.read(() =>
          ActionOutcome('フォルダ ${folders.length} 件', data: {'folders': folders}));
    }),
    read('decks_list', '単語カードの束の一覧(題・教科・枚数・今日の復習・覚えた数)', {}, (c, a) async {
      final store = FlashcardStore.instance;
      await store.load();
      final decks = [
        for (final d in store.decks)
          {
            'id': d.id,
            'title': d.title,
            'subject': d.subject,
            'style': d.style,
            'count': d.count,
            ...(() {
              final s = store.statsOf(d.id);
              return {
                'due': s.due,
                'learned': s.learned,
                'weak': s.weak,
                'fresh': s.fresh,
              };
            })(),
          },
      ];
      return ActionPlan.read(
          () => ActionOutcome('束 ${decks.length} 件', data: {'decks': decks}));
    }),
    read('deck_read', '束のカードと進み具合の要約', {
      'deck': _spec('string', '束の id(decks_list で調べる)', required: true),
      'offset': _spec('integer', '何枚目から(既定0)'),
      'limit': _spec('integer', '最大枚数(既定100、最大500)'),
    }, (c, a) async {
      final store = FlashcardStore.instance;
      await store.load();
      final id = _s(a, 'deck')!;
      final info = store.deck(id);
      if (info == null) throw ActionError('束が見つかりません: $id');
      final cards = store.cardsOf(id);
      final offset = (_i(a, 'offset') ?? 0).clamp(0, cards.length);
      final limit = (_i(a, 'limit') ?? 100).clamp(1, 500);
      final now = c.now;
      final out = [
        for (final card in cards.skip(offset).take(limit))
          {
            'id': card.id,
            'no': card.no,
            'kind': card.kind,
            'front': _clip(card.front, 400),
            'answer': _clip(card.answer, 400),
            ...(() {
              final s = store.stateOf(id, card.id);
              return {
                'reps': s.reps,
                'lapses': s.lapses,
                'learned': s.learned,
                'due': store.isDueCard(id, card, now),
              };
            })(),
          },
      ];
      final stats = store.statsOf(id, now: now);
      return ActionPlan.read(() => ActionOutcome('「${info.title}」のカード ${out.length} 枚', data: {
            'deck': id,
            'title': info.title,
            'total': cards.length,
            'cards': out,
            'stats': {
              'learned': stats.learned,
              'due': stats.due,
              'weak': stats.weak,
              'fresh': stats.fresh,
            },
          }));
    }),
    read('agenda_read', '1日の学習の予定(項目・チェック済みか・隠してあるか)', {
      'date': _spec('string', '日付 YYYY-MM-DD(既定は今日)'),
    }, (c, a) async {
      final date = _s(a, 'date') ?? AgendaService.dateKey(c.now);
      _checkDate(date);
      final svc = AgendaService.instance;
      final agenda = svc.fullAgendaFor(date);
      if (agenda == null) {
        return ActionPlan.read(() => ActionOutcome('$date の予定はまだありません', data: {'date': date, 'blocks': []}));
      }
      return ActionPlan.read(() => ActionOutcome('$date の予定', data: {
            'date': date,
            'summary': agenda.summary,
            'blocks': [
              for (final b in agenda.blocks)
                {
                  'id': b.id,
                  'slot': b.slot,
                  'kind': b.kind,
                  'time': b.timeText,
                  'items': [
                    for (final i in b.items)
                      {
                        'id': i.id,
                        'subject': i.subject,
                        'task': i.task,
                        'minutes': i.minutes,
                        'checked': svc.isChecked(date, i.id),
                        'hidden': svc.isHidden(date, i.id),
                      },
                  ],
                },
            ],
          }));
    }),
    read('sapuri_read', 'スタサプの受講予定表(講座×週の講義と、スタサプで確認済みの状態・自己申告)。URLは含まない', {
      'week': _spec('string', '週の月曜 YYYY-MM-DD(既定は今週)'),
    }, (c, a) async {
      final week = _s(a, 'week');
      if (week != null) _checkDate(week);
      final svc = SapuriService.instance;
      final s = svc.schedule;
      if (s == null) {
        return ActionPlan.read(() => ActionOutcome('受講予定表はまだありません', data: {'weeks': []}));
      }
      final key = week ?? SapuriSchedule.mondayKey(c.now);
      final w = s.weeks.where((w) => w.start == key).toList();
      if (w.isEmpty) throw ActionError('$key の週は受講予定表にありません');
      return ActionPlan.read(() => ActionOutcome('$key の週の受講予定', data: {
            'updated': s.updated,
            'week': w.first.start,
            'label': w.first.label,
            'note': w.first.note,
            'courses': [
              for (final course in s.courses)
                if (w.first.cell(course.key).lectures.isNotEmpty)
                  {
                    'course': course.key,
                    'label': course.label,
                    'lectures': [
                      for (final n in w.first.cell(course.key).lectures)
                        {
                          'n': n,
                          'name': course.lecture(n)?.name ?? '',
                          'verifiedStatus': w.first.cell(course.key).statusOf(n).name,
                          'selfReported': svc.isSelfReported(course.key, n),
                        },
                    ],
                  },
            ],
          }));
    }),
    read('goals_list', '目標の日(試験日など)の一覧', {}, (c, a) async {
      final goals = [
        for (final g in StudyGoals.instance.goals)
          {...g.toMap(), 'daysLeft': g.daysLeft(c.now)},
      ];
      return ActionPlan.read(
          () => ActionOutcome('目標 ${goals.length} 件', data: {'goals': goals}));
    }),
    read('vocab_list', 'ノートの単語帳(ノートを指定しなければ、単語のあるノートすべて)', {
      'note': _spec('string', _noteArg),
    }, (c, a) async {
      final out = <Map<String, dynamic>>[];
      void add(StudyDocument d) {
        for (final v in d.vocabulary) {
          out.add({
            'note': d.id,
            'noteTitle': d.title,
            'id': v.id,
            'word': v.word,
            'meaning': v.meaning,
            'reading': v.reading,
            'example': v.example,
          });
        }
      }

      final id = _s(a, 'note');
      if (id != null) {
        add(c.doc(id));
      } else {
        for (final nid in c.repo.localDocumentIds()) {
          final j = c.repo.localDocumentJson(nid);
          if (j == null || (j['vocabulary'] as List? ?? const []).isEmpty) continue;
          final d = c.repo.documentById(nid);
          if (d != null && !d.trashed) add(d);
        }
      }
      return ActionPlan.read(
          () => ActionOutcome('単語 ${out.length} 件', data: {'vocabulary': out}));
    }),
    read('settings_read', '変えてよい設定の一覧と今の値(この端末のもの)', {
      'keys': _spec('array', '調べる設定のキー(省略なら全部)'),
    }, (c, a) async {
      final defs = settingDefs();
      final keys = a['keys'] is List
          ? [for (final k in a['keys'] as List) '$k']
          : defs.keys.toList();
      for (final k in keys) {
        if (!defs.containsKey(k)) throw ActionError('知らない設定です: $k');
      }
      return ActionPlan.read(() => ActionOutcome('設定 ${keys.length} 件', data: {
            'settings': {
              for (final k in keys) k: {...defs[k]!.toJson(), 'value': defs[k]!.read()},
            },
          }));
    }, needsDevice: true),
    read('prefetch_status', '「ノートを前もって保存」の様子(この端末の設定・手元に保存した量・残りの画像の数・文字起こしの済み/残りのページ数)', {}, (c, a) async {
      final status = await c.repo.prefetchStatus();
      return ActionPlan.read(() => ActionOutcome(
          '前もって保存: ${status['modeLabel']}・手元 ${status['localSize']}・'
          '残りの画像 ${status['imagesRemaining']} 枚・'
          '文字起こし 済み ${status['ocrPagesDone']} / 残り ${status['ocrPagesRemaining']} ページ',
          data: status));
    }, needsDevice: true),
    read('devices_list', '端末の一覧(前面にあるか・最後に動いた時刻。画面を開く命令の宛先選びに使う)', {}, (c, a) async {
      final rows = await c.backend.listKv(SecretaryActions.presencePrefix);
      final devices = [
        for (final r in rows)
          {
            'device': (r['key'] as String)
                .substring(SecretaryActions.presencePrefix.length),
            ...(r['data'] as Map).cast<String, dynamic>(),
          },
      ];
      return ActionPlan.read(
          () => ActionOutcome('端末 ${devices.length} 台', data: {'devices': devices}));
    }),

    // ================= ノート =================
    note('note_create', 'ノートを新しく作る(白紙1ページ。題・フォルダ・教科・用紙を指定)', {
      'title': _spec('string', 'ノートの題', required: true),
      'folder': _spec('string', 'フォルダの道筋(英語/単語 のように。省略なら未分類)'),
      'subject': _spec('string', '教科'),
      'paper': _spec('string', '用紙', values: _papers),
      'spacingMm': _spec('number', '罫線・方眼の間隔(mm、4〜20)'),
    }, (c, a) async {
      final title = _s(a, 'title')!.trim();
      if (title.isEmpty) throw ActionError('題が空です');
      final id = c.newId();
      final pageId = c.newId();
      final folder = _cleanFolder(_s(a, 'folder'));
      final subject = (_s(a, 'subject') ?? '').trim();
      final template = _template(a);
      return ActionPlan(
        capture: [
          {'t': 'doc', 'id': id},
        ],
        run: () async {
          if (c.repo.documentById(id) != null) {
            return ActionOutcome('「$title」はすでに作ってあります', data: {'id': id, 'page': pageId});
          }
          final page = await c.svc.makePage(pageId, template);
          final now = c.now;
          final doc = StudyDocument(
            id: id,
            title: title,
            subject: subject,
            group: folder,
            createdAt: now,
            updatedAt: now,
            pages: [page],
          );
          await c.repo.save(doc);
          return ActionOutcome('ノート「$title」を作りました', data: {'id': id, 'page': pageId});
        },
      );
    }),
    note('note_rename', 'ノートの題を変える', {
      'note': _spec('string', _noteArg, required: true),
      'title': _spec('string', '新しい題', required: true),
    }, (c, a) async {
      final doc = await docOf(c, a);
      final title = _s(a, 'title')!.trim();
      if (title.isEmpty) throw ActionError('題が空です');
      return docFieldPlan(c, doc, ['title'], (d) => d.title = title,
          '「${doc.title}」を「$title」に改名しました');
    }),
    note('note_move', 'ノートをフォルダへ移す(空なら未分類へ)', {
      'note': _spec('string', _noteArg, required: true),
      'folder': _spec('string', '移す先のフォルダの道筋(空文字で未分類)'),
    }, (c, a) async {
      final doc = await docOf(c, a);
      final folder = _cleanFolder(_s(a, 'folder'));
      return docFieldPlan(c, doc, ['group'], (d) => d.group = folder,
          '「${doc.title}」を${folder.isEmpty ? '未分類' : '「$folder」'}へ移しました');
    }),
    note('note_set_subject', 'ノートの教科を変える', {
      'note': _spec('string', _noteArg, required: true),
      'subject': _spec('string', '教科(空文字で教科なし)'),
    }, (c, a) async {
      final doc = await docOf(c, a);
      final subject = (_s(a, 'subject') ?? '').trim();
      return docFieldPlan(c, doc, ['subject'], (d) => d.subject = subject,
          '「${doc.title}」の教科を「$subject」にしました');
    }),
    note('note_duplicate', 'ノートを複製する(「◯◯のコピー」。画像も別に持つ)', {
      'note': _spec('string', _noteArg, required: true),
    }, (c, a) async {
      final doc = await docOf(c, a);
      final newNote = c.newId();
      return ActionPlan(
        capture: [
          {'t': 'doc', 'id': newNote},
        ],
        run: () async {
          if (c.repo.documentById(newNote) != null) {
            return ActionOutcome('すでに複製してあります', data: {'id': newNote});
          }
          var json = jsonEncode(doc.toJson());
          var n = 0;
          for (final key in referencedImageKeys(doc).toSet()) {
            final bytes = await c.repo.ensureImageBytes(key);
            if (bytes == null) continue;
            final newKey = '$newNote-i${++n}';
            await c.repo.saveImageWithKey(newKey, bytes, sync: doc.syncEnabled);
            json = json.replaceAll('"$key"', '"$newKey"');
          }
          final map = jsonDecode(json) as Map<String, dynamic>;
          map['id'] = newNote;
          map['title'] = '${doc.title}のコピー';
          map.remove('trashed');
          final now = c.now.toIso8601String();
          map['created'] = now;
          map['updated'] = now;
          await c.repo.save(StudyDocument.fromJson(map));
          return ActionOutcome('「${doc.title}」を複製しました', data: {'id': newNote});
        },
      );
    }),
    note('note_favorite', 'ノートをお気に入りに入れる/外す(ライブラリの「お気に入り」に出る)', {
      'note': _spec('string', _noteArg, required: true),
      'favorite': _spec('boolean', 'trueで入れる・falseで外す', required: true),
    }, (c, a) async {
      final doc = await docOf(c, a);
      final favorite = _b(a, 'favorite');
      if (favorite == null) throw ActionError('favorite は true / false にしてください');
      return docFieldPlan(c, doc, ['favorite'], (d) => d.favorite = favorite,
          favorite
              ? '「${doc.title}」をお気に入りに入れました'
              : '「${doc.title}」をお気に入りから外しました');
    }),
    note('note_set_binding',
        'ノートのとじ方を変える(右とじ=国語の教科書のように右から左へめくる)', {
      'note': _spec('string', _noteArg, required: true),
      'rightToLeft': _spec('boolean', 'trueで右とじ・falseで左とじ', required: true),
    }, (c, a) async {
      final doc = await docOf(c, a);
      final rtl = _b(a, 'rightToLeft');
      if (rtl == null) throw ActionError('rightToLeft は true / false にしてください');
      return docFieldPlan(c, doc, ['rtl'], (d) => d.rightToLeft = rtl,
          rtl ? '「${doc.title}」を右とじにしました' : '「${doc.title}」を左とじにしました');
    }),
    note('note_trash', 'ノートをゴミ箱へ入れる(30日は戻せる。完全な削除はしない)', {
      'note': _spec('string', _noteArg, required: true),
    }, (c, a) async {
      final doc = await docOf(c, a);
      final at = c.now;
      return docFieldPlan(c, doc, ['trashed'], (d) => d.trashedAt ??= at,
          '「${doc.title}」をゴミ箱へ入れました');
    }),
    note('note_restore', 'ゴミ箱のノートを元に戻す', {
      'note': _spec('string', _noteArg, required: true),
    }, (c, a) async {
      final doc = await docOf(c, a);
      return docFieldPlan(c, doc, ['trashed'], (d) => d.trashedAt = null,
          '「${doc.title}」をゴミ箱から戻しました');
    }),

    // ================= ページ =================
    note('page_add', 'ノートにページを足す(位置・用紙を指定。省略は最後に白紙)', {
      'note': _spec('string', _noteArg, required: true),
      'at': _spec('integer', '何ページ目に入れるか(1から。省略は最後)'),
      'paper': _spec('string', '用紙', values: _papers),
      'spacingMm': _spec('number', '罫線・方眼の間隔(mm、4〜20)'),
    }, (c, a) async {
      final doc = await docOf(c, a);
      final pageId = c.newId();
      final template = _template(a);
      final at = ((_i(a, 'at') ?? doc.pages.length + 1) - 1)
          .clamp(0, doc.pages.length);
      final ref = doc.pages.isEmpty ? null : doc.pages.last;
      return ActionPlan(
        capture: [
          {'t': 'page', 'note': doc.id, 'id': pageId},
        ],
        run: () async {
          if (c.repo.documentById(doc.id)!.pages.any((p) => p.id == pageId)) {
            return ActionOutcome('すでに追加してあります', data: {'page': pageId});
          }
          final page = await c.svc.makePage(pageId, template,
              width: ref?.imageWidth ?? 1600, height: ref?.imageHeight ?? 2100);
          await c.repo.editDocument(doc.id, (d) {
            d.pages.insert(at.clamp(0, d.pages.length), page);
          });
          return ActionOutcome('「${doc.title}」に ${at + 1} ページ目を足しました',
              data: {'page': pageId, 'index': at + 1});
        },
      );
    }),
    note('page_duplicate', 'ページを複製して直後に入れる(書き込み・付箋ごと。画像も別に持つ。控えがあるので戻せる)', {
      'note': _spec('string', _noteArg, required: true),
      'page': _spec('any', _pageArg, required: true),
    }, (c, a) async {
      final doc = await docOf(c, a);
      final source = _resolvePage(doc, a['page']);
      final copyId = c.newId();
      final imageKey = '${c.cmdId}-dup';
      return ActionPlan(
        capture: [
          {'t': 'page', 'note': doc.id, 'id': copyId},
        ],
        run: () async {
          if (c.repo.documentById(doc.id)!.pages.any((p) => p.id == copyId)) {
            return ActionOutcome('すでに複製してあります', data: {'page': copyId});
          }
          final bytes = await c.repo.ensureImageBytes(source.imageKey);
          if (bytes == null) throw ActionError('ページの画像を読めません');
          await c.repo.saveImageWithKey(imageKey, bytes, sync: doc.syncEnabled);
          Object? fresh(Object? v) {
            if (v is Map) {
              return {
                for (final e in v.entries)
                  '${e.key}': e.key == 'id' ? c.newId() : fresh(e.value),
              };
            }
            if (v is List) return [for (final x in v) fresh(x)];
            return v;
          }

          final json = (fresh(jsonDecode(jsonEncode(source.toJson()))) as Map)
              .cast<String, dynamic>();
          json['id'] = copyId;
          json['img'] = imageKey;
          final copy = StudyPage.fromJson(json)..originalImageKey = null;
          await c.repo.editDocument(doc.id, (d) {
            final i = d.pages.indexWhere((p) => p.id == source.id);
            d.pages.insert(i < 0 ? d.pages.length : i + 1, copy);
          });
          return ActionOutcome(
              '「${doc.title}」の ${doc.pages.indexOf(source) + 1} ページ目を複製しました',
              data: {'page': copyId});
        },
      );
    }),
    note('page_delete', 'ページを消す(控えがあるので戻せる。最後の1ページは消せない)', {
      'note': _spec('string', _noteArg, required: true),
      'page': _spec('any', _pageArg, required: true),
    }, (c, a) async {
      final doc = await docOf(c, a);
      final page = _resolvePage(doc, a['page']);
      if (doc.pages.length <= 1) throw ActionError('最後の1ページは消せません');
      return ActionPlan(
        capture: [
          {'t': 'page', 'note': doc.id, 'id': page.id},
        ],
        run: () async {
          await c.repo.editDocument(doc.id, (d) {
            final i = d.pages.indexWhere((p) => p.id == page.id);
            if (i >= 0 && d.pages.length > 1) d.pages.removeAt(i);
          });
          return ActionOutcome('「${doc.title}」の ${doc.pages.indexOf(page) + 1} ページ目を消しました');
        },
      );
    }),
    note('page_move', 'ページを並べ替える(別の位置へ)', {
      'note': _spec('string', _noteArg, required: true),
      'page': _spec('any', _pageArg, required: true),
      'to': _spec('integer', '何ページ目にするか(1から)', required: true),
    }, (c, a) async {
      final doc = await docOf(c, a);
      final page = _resolvePage(doc, a['page']);
      final to = _i(a, 'to')!;
      if (to < 1 || to > doc.pages.length) {
        throw ActionError('to は 1〜${doc.pages.length} にしてください');
      }
      return ActionPlan(
        capture: [
          {'t': 'pageOrder', 'note': doc.id},
        ],
        run: () async {
          await c.repo.editDocument(doc.id, (d) {
            final i = d.pages.indexWhere((p) => p.id == page.id);
            if (i < 0) return;
            final p = d.pages.removeAt(i);
            d.pages.insert((to - 1).clamp(0, d.pages.length), p);
          });
          return ActionOutcome('ページを $to ページ目へ動かしました');
        },
      );
    }),
    note('page_set_template', 'ページの用紙(白紙・横罫・縦罫・方眼・ドット方眼)を変える。もとの背景は残る', {
      'note': _spec('string', _noteArg, required: true),
      'page': _spec('any', _pageArg),
      'paper': _spec('string', '用紙', values: _papers, required: true),
      'spacingMm': _spec('number', '罫線・方眼の間隔(mm、4〜20)'),
    }, (c, a) async {
      final doc = await docOf(c, a);
      final page = _resolvePage(doc, a['page']);
      final template = _template(a);
      final key = '${c.cmdId}-bg';
      return ActionPlan(
        capture: [
          {'t': 'pageFields', 'note': doc.id, 'page': page.id},
        ],
        run: () async {
          final newKey = await c.svc.makeBackgroundImage(key, template,
              width: page.imageWidth, height: page.imageHeight);
          await c.repo.editDocument(doc.id, (d) {
            final p = d.pages.where((x) => x.id == page.id).firstOrNull;
            if (p == null) return;
            if (p.imageKey != newKey) p.originalImageKey ??= p.imageKey;
            p.imageKey = newKey;
            p.backgroundTemplateStyle = template.style.name;
            p.backgroundSpacingMm = template.spacingMm;
          });
          return ActionOutcome('ページの用紙を「${template.style.label}」にしました');
        },
      );
    }),

    // ================= 中身 =================
    note('text_add', 'ページにテキストボックスを足す(位置は割合 0〜1。省略は既存の文字の下)', {
      'note': _spec('string', _noteArg, required: true),
      'page': _spec('any', _pageArg),
      'text': _spec('string', '文字', required: true),
      'x': _spec('number', '左端(ページ幅に対する割合、既定0.08)'),
      'y': _spec('number', '上端(ページの高さに対する割合、省略は既存の文字の下)'),
      'width': _spec('number', '幅(ページ幅に対する割合、既定0.84)'),
      'size': _spec('number', '文字の大きさ(ポイント、18がふつう)'),
      'color': _spec('integer', '文字の色 0xAARRGGBB'),
    }, (c, a) async {
      final doc = await docOf(c, a);
      final page = _resolvePage(doc, a['page']);
      final text = _s(a, 'text')!;
      if (text.trim().isEmpty) throw ActionError('文字が空です');
      final size = _d(a, 'size') ?? 18;
      if (size < 6 || size > 200) throw ActionError('size は 6〜200 にしてください');
      final color = _i(a, 'color') ?? penColors.first;
      final id = c.newId();
      final w = page.imageWidth, h = page.imageHeight;
      final fs = w * 0.028 * size / 18;
      final width = ((_d(a, 'width') ?? 0.84).clamp(0.05, 1.0)) * w;
      final left = ((_d(a, 'x') ?? 0.08).clamp(0.0, 0.95)) * w;
      final bottoms = [for (final t in page.textNotes) t.rect.bottom];
      var top = _d(a, 'y') != null
          ? _d(a, 'y')!.clamp(0.0, 0.98) * h
          : (bottoms.isEmpty
              ? 0.08 * h
              : bottoms.reduce((x, y) => x > y ? x : y) + 0.02 * h);
      final height = _textHeight(text, width, fs);
      if (top + height > h) top = (h - height).clamp(0.0, h);
      final rect = Rect.fromLTWH(left, top, width, height);
      return ActionPlan(
        capture: [
          {'t': 'item', 'note': doc.id, 'page': page.id, 'list': 'textNotes', 'id': id},
        ],
        run: () async {
          await c.repo.editDocument(doc.id, (d) {
            final p = _resolvePage(d, page.id);
            if (p.textNotes.any((t) => t.id == id)) return;
            p.textNotes.add(TextNote(
              id: id,
              rect: rect,
              text: text,
              color: color,
              fontSize: fs,
              editedAt: c.now.millisecondsSinceEpoch,
            ));
          });
          return ActionOutcome('テキストボックスを足しました', data: {'id': id, 'page': page.id});
        },
      );
    }),
    note('text_edit', 'テキストボックスの文字・位置・大きさ・色を直す(指定した項目だけ変える)', {
      'note': _spec('string', _noteArg, required: true),
      'id': _spec('string', 'テキストボックスの id(note_read で調べる)', required: true),
      'page': _spec('any', '$_pageArg(省略なら id から探す)'),
      'text': _spec('string', '新しい文字'),
      'x': _spec('number', '左端(割合)'),
      'y': _spec('number', '上端(割合)'),
      'width': _spec('number', '幅(割合)'),
      'size': _spec('number', '文字の大きさ(ポイント、18がふつう)'),
      'color': _spec('integer', '文字の色 0xAARRGGBB'),
      'bold': _spec('boolean', '太字'),
    }, (c, a) async {
      final doc = await docOf(c, a);
      final (page, note0) = _findText(doc, _s(a, 'id')!, a['page']);
      final text = _s(a, 'text');
      if (text != null && text.trim().isEmpty) throw ActionError('文字が空です');
      final size = _d(a, 'size');
      if (size != null && (size < 6 || size > 200)) {
        throw ActionError('size は 6〜200 にしてください');
      }
      return ActionPlan(
        capture: [
          {'t': 'item', 'note': doc.id, 'page': page.id, 'list': 'textNotes', 'id': note0.id},
        ],
        run: () async {
          await c.repo.editDocument(doc.id, (d) {
            final p = _resolvePage(d, page.id);
            final t = p.textNotes.where((x) => x.id == note0.id).firstOrNull;
            if (t == null) throw ActionError('テキストボックスが見つかりません: ${note0.id}');
            final w = p.imageWidth, h = p.imageHeight;
            if (size != null) t.fontSize = w * 0.028 * size / 18;
            if (text != null) t.text = text;
            if (_i(a, 'color') != null) t.color = _i(a, 'color')!;
            if (_b(a, 'bold') != null) t.bold = _b(a, 'bold')!;
            var r = t.rect;
            if (_d(a, 'x') != null) r = Rect.fromLTWH(_d(a, 'x')!.clamp(0.0, 0.95) * w, r.top, r.width, r.height);
            if (_d(a, 'width') != null) r = Rect.fromLTWH(r.left, r.top, _d(a, 'width')!.clamp(0.05, 1.0) * w, r.height);
            if (_d(a, 'y') != null) r = Rect.fromLTWH(r.left, _d(a, 'y')!.clamp(0.0, 0.98) * h, r.width, r.height);
            if (text != null || size != null || _d(a, 'width') != null) {
              r = Rect.fromLTWH(r.left, r.top, r.width,
                  _textHeight(t.text, r.width, t.fontSize));
            }
            t.rect = r;
            // 新しく直した方の文字を残すための時刻(2台で同じ箱を直したとき)。
            t.editedAt = c.now.millisecondsSinceEpoch;
          });
          return ActionOutcome('テキストボックスを直しました');
        },
      );
    }),
    note('text_delete', 'テキストボックスを消す(控えがあるので戻せる)', {
      'note': _spec('string', _noteArg, required: true),
      'id': _spec('string', 'テキストボックスの id', required: true),
      'page': _spec('any', '$_pageArg(省略なら id から探す)'),
    }, (c, a) async {
      final doc = await docOf(c, a);
      final (page, t) = _findText(doc, _s(a, 'id')!, a['page']);
      return ActionPlan(
        capture: [
          {'t': 'item', 'note': doc.id, 'page': page.id, 'list': 'textNotes', 'id': t.id},
        ],
        run: () async {
          await c.repo.editDocument(doc.id, (d) {
            _resolvePage(d, page.id).textNotes.removeWhere((x) => x.id == t.id);
          });
          return ActionOutcome('テキストボックスを消しました');
        },
      );
    }),
    note('outline_add', 'アウトライン(目次)に、ページへのしおりを足す', {
      'note': _spec('string', _noteArg, required: true),
      'page': _spec('any', _pageArg, required: true),
      'title': _spec('string', '見出し', required: true),
    }, (c, a) async {
      final doc = await docOf(c, a);
      final page = _resolvePage(doc, a['page']);
      final title = _s(a, 'title')!.trim();
      if (title.isEmpty) throw ActionError('見出しが空です');
      final id = c.newId();
      return ActionPlan(
        capture: [
          {'t': 'outline', 'note': doc.id},
        ],
        run: () async {
          await c.repo.editDocument(doc.id, (d) {
            if (d.outline.any((o) => o.id == id)) return;
            d.outline.add(OutlineEntry(id: id, pageId: page.id, title: title));
          });
          return ActionOutcome('アウトラインに「$title」を足しました', data: {'id': id});
        },
      );
    }),
    note('outline_rename', 'アウトラインの見出しを変える', {
      'note': _spec('string', _noteArg, required: true),
      'id': _spec('string', 'アウトライン項目の id', required: true),
      'title': _spec('string', '新しい見出し', required: true),
    }, (c, a) async {
      final doc = await docOf(c, a);
      final id = _s(a, 'id')!;
      if (!doc.outline.any((o) => o.id == id)) {
        throw ActionError('アウトラインの項目が見つかりません: $id');
      }
      final title = _s(a, 'title')!.trim();
      if (title.isEmpty) throw ActionError('見出しが空です');
      return ActionPlan(
        capture: [
          {'t': 'outline', 'note': doc.id},
        ],
        run: () async {
          await c.repo.editDocument(doc.id, (d) {
            for (final o in d.outline) {
              if (o.id == id) o.title = title;
            }
          });
          return ActionOutcome('見出しを「$title」にしました');
        },
      );
    }),
    note('outline_delete', 'アウトラインの項目を消す(控えがあるので戻せる)', {
      'note': _spec('string', _noteArg, required: true),
      'id': _spec('string', 'アウトライン項目の id', required: true),
    }, (c, a) async {
      final doc = await docOf(c, a);
      final id = _s(a, 'id')!;
      if (!doc.outline.any((o) => o.id == id)) {
        throw ActionError('アウトラインの項目が見つかりません: $id');
      }
      return ActionPlan(
        capture: [
          {'t': 'outline', 'note': doc.id},
        ],
        run: () async {
          await c.repo.editDocument(doc.id, (d) {
            d.outline.removeWhere((o) => o.id == id);
          });
          return ActionOutcome('アウトラインの項目を消しました');
        },
      );
    }),
    read('toc_read', 'ノートの自動の目次(章の題・水準・ページ・要約・範囲・作り方)', {
      'note': _spec('string', _noteArg, required: true),
    }, (c, a) async {
      final doc = await docOf(c, a);
      final entries = TocNav.sorted(doc.toc, doc.pages);
      final order = {for (var i = 0; i < doc.pages.length; i++) doc.pages[i].id: i};
      final rows = [
        for (final e in entries)
          () {
            final r = TocNav.range(e, doc.toc, doc.pages);
            return {
              'id': e.id,
              'title': e.title,
              'level': e.level,
              'page': order[e.pageId]! + 1,
              'pageId': e.pageId,
              'to': r.end + 1,
              if (e.summary.isNotEmpty) 'summary': e.summary,
              'source': e.source,
            };
          }(),
      ];
      return ActionPlan.read(() => ActionOutcome(
          '「${doc.title}」の目次 ${rows.length} 項目', data: {
            'note': doc.id,
            'title': doc.title,
            'pages': doc.pages.length,
            'analyzedPages': doc.tocBasedOn.length,
            'generatedAt': doc.tocMeta?['at'],
            'toc': rows,
          }));
    }),
    note('toc_generate', 'ノートの目次を作り直す(本人が直した章・PDFのしおりは残る。AIが使えなければ見出しだけで作る。控えがあるので戻せる)', {
      'note': _spec('string', _noteArg, required: true),
      'regenerate': _spec('boolean', '全ページを調べ直す(既定 true)。false なら増えたページだけ足す'),
    }, (c, a) async {
      final doc = await docOf(c, a);
      final regenerate = _b(a, 'regenerate') ?? true;
      if (TocService.inputsOf(doc).isEmpty) {
        throw ActionError('文字のあるページがありません(ノートを開いて、ページの文字の読み取りが済んでから)');
      }
      return ActionPlan(
        capture: [
          {'t': 'toc', 'note': doc.id},
        ],
        run: () async {
          final result = await TocService(c.repo,
                  ask: SecretaryActions.tocAsk ??
                      ((p) => ClaudeService().generateToc(p)))
              .build(doc.id, regenerate: regenerate);
          return ActionOutcome(
            '目次を作りました(${result.entries.length} 項目、'
            '${result.usedAi ? 'AIでまとめました' : '見出しだけで作りました'})',
            data: {
              'count': result.entries.length,
              'usedAi': result.usedAi,
              'analyzedPages': result.analyzedPages,
              if (result.error != null) 'aiError': result.error,
            },
          );
        },
      );
    }),
    note('toc_rename', '目次の章の題を変える(本人が直した章になり、作り直しでも残る)', {
      'note': _spec('string', _noteArg, required: true),
      'id': _spec('string', '目次の項目の id(toc_read で調べる)', required: true),
      'title': _spec('string', '新しい題', required: true),
    }, (c, a) async {
      final doc = await docOf(c, a);
      final id = _s(a, 'id')!;
      if (!doc.toc.any((t) => t.id == id)) {
        throw ActionError('目次の項目が見つかりません: $id');
      }
      final title = _s(a, 'title')!.trim();
      if (title.isEmpty) throw ActionError('題が空です');
      return ActionPlan(
        capture: [
          {'t': 'toc', 'note': doc.id},
        ],
        run: () async {
          await c.repo.editDocument(doc.id, (d) {
            for (final t in d.toc) {
              if (t.id == id) {
                t.title = title;
                t.source = TocEntry.sourceUser;
              }
            }
          });
          return ActionOutcome('章の題を「$title」にしました');
        },
      );
    }),
    note('sticker_add', 'ページに暗記付箋(隠して覚える四角)を足す。位置は割合 0〜1', {
      'note': _spec('string', _noteArg, required: true),
      'page': _spec('any', _pageArg),
      'x': _spec('number', '左端(割合、既定0.1)'),
      'y': _spec('number', '上端(割合、既定0.1)'),
      'width': _spec('number', '幅(割合、既定0.3)'),
      'height': _spec('number', '高さ(割合、既定0.04)'),
      'label': _spec('string', '付箋の名前(覚える語など)'),
      'color': _spec('integer', '色 0xAARRGGBB(省略は付箋の色の順番)'),
    }, (c, a) async {
      final doc = await docOf(c, a);
      final page = _resolvePage(doc, a['page']);
      final id = c.newId();
      final w = page.imageWidth, h = page.imageHeight;
      final x = (_d(a, 'x') ?? 0.1).clamp(0.0, 0.98);
      final y = (_d(a, 'y') ?? 0.1).clamp(0.0, 0.98);
      final sw = (_d(a, 'width') ?? 0.3).clamp(0.01, 1.0);
      final sh = (_d(a, 'height') ?? 0.04).clamp(0.005, 1.0);
      final rect = Rect.fromLTWH(x * w, y * h, sw * w, sh * h);
      final label = _s(a, 'label') ?? '';
      return ActionPlan(
        capture: [
          {'t': 'item', 'note': doc.id, 'page': page.id, 'list': 'stickers', 'id': id},
        ],
        run: () async {
          await c.repo.editDocument(doc.id, (d) {
            final p = _resolvePage(d, page.id);
            if (p.stickers.any((s) => s.id == id)) return;
            p.stickers.add(Sticker(
              id: id,
              rect: rect,
              color: _i(a, 'color') ??
                  stickerColors[p.stickers.length % stickerColors.length],
              label: label,
            ));
          });
          return ActionOutcome('暗記付箋を足しました', data: {'id': id, 'page': page.id});
        },
      );
    }),

    // ================= フォルダ =================
    note('folder_create', 'フォルダを作る', {
      'name': _spec('string', 'フォルダの名前', required: true),
      'parent': _spec('string', '親のフォルダの道筋(省略は一番上)'),
    }, (c, a) async {
      final name = FolderStore.cleanName(_s(a, 'name')!);
      if (name.isEmpty) throw ActionError('名前が空です');
      final path = FolderStore.join(_cleanFolder(_s(a, 'parent')), name);
      return ActionPlan(
        capture: [
          {'t': 'folderTree', 'path': path},
        ],
        run: () async {
          FolderStore.instance.create(_cleanFolder(_s(a, 'parent')), name);
          return ActionOutcome('フォルダ「$path」を作りました', data: {'path': path});
        },
      );
    }),
    note('folder_rename', 'フォルダの名前を変える・別のフォルダの中へ移す(中のノートも一緒に)', {
      'path': _spec('string', '今のフォルダの道筋', required: true),
      'to': _spec('string', '新しい道筋(英語/単語 のように。名前だけ変えるなら name でもよい)'),
      'name': _spec('string', '新しい名前(同じ親の中で)'),
    }, (c, a) async {
      final from = _cleanFolder(_s(a, 'path'));
      if (from.isEmpty) throw ActionError('フォルダの道筋が空です');
      final String to;
      if (_s(a, 'to') != null) {
        to = _cleanFolder(_s(a, 'to'));
      } else if (_s(a, 'name') != null) {
        to = FolderStore.join(FolderStore.parentOf(from),
            FolderStore.cleanName(_s(a, 'name')!));
      } else {
        throw ActionError('to か name を指定してください');
      }
      if (to.isEmpty) throw ActionError('新しい名前が空です');
      if (!FolderStore.instance.allFolders(_docsIn(c, from)).contains(from)) {
        throw ActionError('フォルダが見つかりません: $from');
      }
      if (from == to) throw ActionError('名前が変わっていません');
      if (FolderStore.isWithin(to, from)) {
        throw ActionError('自分の中へは移せません');
      }
      final affected = _noteIdsIn(c, from);
      return ActionPlan(
        capture: [
          {'t': 'folderTree', 'path': from},
          {'t': 'folderTree', 'path': to},
          for (final id in affected)
            {'t': 'doc', 'id': id, 'fields': ['group']},
        ],
        run: () async {
          FolderStore.instance.rename(from, to);
          for (final id in affected) {
            await c.repo.editDocument(id, (d) {
              if (FolderStore.isWithin(d.group, from)) {
                d.group = FolderStore.moved(d.group, from, to);
              }
            });
          }
          return ActionOutcome('フォルダ「$from」を「$to」にしました(ノート ${affected.length} 冊)');
        },
      );
    }),
    note('folder_color', 'フォルダの色を変える(0なら色なし)', {
      'path': _spec('string', 'フォルダの道筋', required: true),
      'color': _spec('integer', '色 0xAARRGGBB(候補: ${FolderStore.colors.map((x) => '0x${x.toRadixString(16).toUpperCase()}').join(', ')})', required: true),
    }, (c, a) async {
      final path = _cleanFolder(_s(a, 'path'));
      final color = _i(a, 'color')!;
      if (color < 0 || color > 0xFFFFFFFF) throw ActionError('色は 0xAARRGGBB にしてください');
      if (!FolderStore.instance.allFolders(_docsIn(c, path)).contains(path)) {
        throw ActionError('フォルダが見つかりません: $path');
      }
      return ActionPlan(
        capture: [
          {'t': 'folderTree', 'path': path},
        ],
        run: () async {
          FolderStore.instance.setColor(path, color);
          return ActionOutcome('フォルダ「$path」の色を変えました');
        },
      );
    }),
    note('folder_favorite', 'フォルダをお気に入りに入れる/外す', {
      'path': _spec('string', 'フォルダの道筋', required: true),
      'favorite': _spec('boolean', 'trueで入れる・falseで外す', required: true),
    }, (c, a) async {
      final path = _cleanFolder(_s(a, 'path'));
      final favorite = _b(a, 'favorite');
      if (favorite == null) throw ActionError('favorite は true / false にしてください');
      if (path.isEmpty ||
          !FolderStore.instance.allFolders(_docsIn(c, path)).contains(path)) {
        throw ActionError('フォルダが見つかりません: $path');
      }
      return ActionPlan(
        capture: [
          {'t': 'folderTree', 'path': path},
        ],
        run: () async {
          FolderStore.instance.setFavorite(path, favorite);
          return ActionOutcome(favorite
              ? 'フォルダ「$path」をお気に入りに入れました'
              : 'フォルダ「$path」をお気に入りから外しました');
        },
      );
    }),
    note('folder_delete', 'フォルダを消す(中のノートは親のフォルダへ出る。控えがあるので戻せる)', {
      'path': _spec('string', 'フォルダの道筋', required: true),
    }, (c, a) async {
      final path = _cleanFolder(_s(a, 'path'));
      if (path.isEmpty) throw ActionError('フォルダの道筋が空です');
      if (!FolderStore.instance.allFolders(_docsIn(c, path)).contains(path)) {
        throw ActionError('フォルダが見つかりません: $path');
      }
      final parent = FolderStore.parentOf(path);
      final affected = _noteIdsIn(c, path);
      return ActionPlan(
        capture: [
          {'t': 'folderTree', 'path': path},
          for (final id in affected)
            {'t': 'doc', 'id': id, 'fields': ['group']},
        ],
        run: () async {
          FolderStore.instance.remove(path);
          for (final id in affected) {
            await c.repo.editDocument(id, (d) {
              if (FolderStore.isWithin(d.group, path)) d.group = parent;
            });
          }
          return ActionOutcome('フォルダ「$path」を消しました(ノート ${affected.length} 冊は${parent.isEmpty ? '未分類' : '「$parent」'}へ)');
        },
      );
    }),

    // ================= 単語カード =================
    note('deck_create', '単語カードの束を新しく作る(カードは card_add で足す)', {
      'title': _spec('string', '束の名前', required: true),
      'subject': _spec('string', '教科'),
    }, (c, a) async {
      final title = _s(a, 'title')!.trim();
      if (title.isEmpty) throw ActionError('名前が空です');
      final id = c.newId();
      final subject = (_s(a, 'subject') ?? '').trim();
      return ActionPlan(
        capture: [
          {'t': 'deckIndex', 'id': id},
          {'t': 'deckPart', 'deck': id, 'part': 'main'},
        ],
        run: () async {
          final store = FlashcardStore.instance;
          final index = await store.deckIndexJson(c.backend);
          if (index[id] is Map) {
            return ActionOutcome('すでに作ってあります', data: {'id': id});
          }
          index[id] = {
            'title': title,
            'subject': subject,
            'style': 'qa',
            'source': 'secretary',
            'fingerprint': '',
            'count': 0,
            'parts': <String, dynamic>{},
            'updated': c.now.toIso8601String(),
          };
          await store.writeDeckIndex(c.backend, index);
          return ActionOutcome('束「$title」を作りました', data: {'id': id});
        },
      );
    }),
    note('deck_rename', '束の名前を変える(どの束でも)', {
      'deck': _spec('string', '束の id', required: true),
      'title': _spec('string', '新しい名前', required: true),
    }, (c, a) async {
      final id = _s(a, 'deck')!;
      final title = _s(a, 'title')!.trim();
      if (title.isEmpty) throw ActionError('名前が空です');
      final store = FlashcardStore.instance;
      final index = await store.deckIndexJson(c.backend);
      if (index[id] is! Map) throw ActionError('束が見つかりません: $id');
      return ActionPlan(
        capture: [
          {'t': 'deckIndex', 'id': id},
        ],
        run: () async {
          final idx = await store.deckIndexJson(c.backend);
          idx[id] = {...(idx[id] as Map).cast<String, dynamic>(), 'title': title};
          await store.writeDeckIndex(c.backend, idx);
          return ActionOutcome('束の名前を「$title」にしました');
        },
      );
    }),
    note('card_add', '束にカードを1枚足す(表=問い、裏=答え)', {
      'deck': _spec('string', '束の id', required: true),
      'front': _spec('string', '表(問い・単語)', required: true),
      'answer': _spec('string', '裏(答え・意味)', required: true),
      'point': _spec('string', 'ひとことメモ'),
      'kind': _spec('string', '種類', values: ['word', 'qa', 'choice']),
      'choices': _spec('array', '選択肢(kind=choice のとき)'),
    }, (c, a) async {
      final deck = _s(a, 'deck')!;
      final draft = ChatCardDraft.fromJson({
        'front': a['front'],
        'back': a['answer'],
        'point': a['point'],
        'kind': a['kind'],
        'choices': a['choices'],
      });
      if (draft == null) throw ActionError('表と裏(答え)が必要です');
      final store = FlashcardStore.instance;
      final index = await store.deckIndexJson(c.backend);
      if (index[deck] is! Map) throw ActionError('束が見つかりません: $deck');
      final cardId = '$deck:${c.newId()}';
      return ActionPlan(
        capture: [
          {'t': 'card', 'deck': deck, 'id': cardId},
          {'t': 'deckIndex', 'id': deck},
        ],
        run: () async {
          if (await c.svc._findCard(deck, cardId) != null) {
            return ActionOutcome('すでに足してあります', data: {'id': cardId});
          }
          final part = await store.deckPartJson(c.backend, deck, 'main') ?? {};
          var serial = 0;
          for (final x in part['cards'] is List ? part['cards'] as List : const []) {
            final n = x is Map ? int.tryParse('${x['no']}') ?? 0 : 0;
            if (n > serial) serial = n;
          }
          await c.svc._putCard(deck, 'main', {
            'id': cardId,
            'no': '${serial + 1}',
            'page': 0,
            'section': '',
            'kind': draft.kind,
            'front': draft.front,
            'choices': draft.choices,
            'answer': draft.back,
            'point': draft.point,
            'ja': '',
            'dueFrom': AgendaService.dateKey(c.now),
          });
          return ActionOutcome('カードを足しました', data: {'id': cardId});
        },
      );
    }),
    note('card_edit', 'カードの表・裏・メモを直す(どの束のカードでも。指定した項目だけ)', {
      'deck': _spec('string', '束の id', required: true),
      'id': _spec('string', 'カードの id(deck_read で調べる)', required: true),
      'front': _spec('string', '新しい表'),
      'answer': _spec('string', '新しい裏'),
      'point': _spec('string', '新しいメモ'),
      'ja': _spec('string', '日本語訳'),
    }, (c, a) async {
      final deck = _s(a, 'deck')!;
      final id = _s(a, 'id')!;
      final found = await c.svc._findCard(deck, id);
      if (found == null) throw ActionError('カードが見つかりません: $id');
      for (final k in ['front', 'answer']) {
        if (a[k] is String && (a[k] as String).trim().isEmpty) {
          throw ActionError('$k が空です');
        }
      }
      return ActionPlan(
        capture: [
          {'t': 'card', 'deck': deck, 'id': id},
          {'t': 'deckIndex', 'id': deck},
        ],
        run: () async {
          final card = Map<String, dynamic>.of(found.card);
          for (final k in ['front', 'answer', 'point', 'ja']) {
            if (a[k] is String) card[k] = (a[k] as String).trim();
          }
          await c.svc._putCard(deck, found.part, card);
          return ActionOutcome('カードを直しました');
        },
      );
    }),
    note('card_delete', 'カードを束から外す(どの束でも。控えがあるので戻せる)', {
      'deck': _spec('string', '束の id', required: true),
      'id': _spec('string', 'カードの id', required: true),
    }, (c, a) async {
      final deck = _s(a, 'deck')!;
      final id = _s(a, 'id')!;
      if (await c.svc._findCard(deck, id) == null) {
        throw ActionError('カードが見つかりません: $id');
      }
      return ActionPlan(
        capture: [
          {'t': 'card', 'deck': deck, 'id': id},
          {'t': 'progress', 'deck': deck, 'id': id},
          {'t': 'deckIndex', 'id': deck},
        ],
        run: () async {
          await c.svc._removeCard(deck, id);
          return ActionOutcome('カードを外しました');
        },
      );
    }),
    note('card_reset', 'カードの進み具合を最初に戻す(idを省くと、その束のすべてのカード)', {
      'deck': _spec('string', '束の id', required: true),
      'id': _spec('string', 'カードの id(省略で束ぜんぶ)'),
    }, (c, a) async {
      final deck = _s(a, 'deck')!;
      final store = FlashcardStore.instance;
      await store.load();
      if (store.deck(deck) == null) throw ActionError('束が見つかりません: $deck');
      final id = _s(a, 'id');
      if (id != null && !store.cardsOf(deck).any((x) => x.id == id)) {
        throw ActionError('カードが見つかりません: $id');
      }
      return ActionPlan(
        capture: [
          {'t': 'progress', 'deck': deck, if (id != null) 'id': id},
        ],
        run: () async {
          final ids = id != null
              ? [id]
              : [for (final x in store.cardsOf(deck)) x.id];
          await store.restoreProgressBulk(
              deck, {for (final x in ids) x: const CardProgress()});
          return ActionOutcome('進み具合を戻しました(${ids.length} 枚)');
        },
      );
    }),
    note('test_range_set', '束の「次のテストの範囲」を決める(clear=trueで消す)', {
      'deck': _spec('string', '束の id', required: true),
      'by': _spec('string', '範囲の数え方', values: ['no', 'page']),
      'from': _spec('integer', '始まり'),
      'to': _spec('integer', '終わり'),
      'date': _spec('string', 'テストの日 YYYY-MM-DD(過ぎたら使わない)'),
      'label': _spec('string', 'ひとこと(「小テスト」など)'),
      'clear': _spec('boolean', 'trueなら範囲を消す'),
    }, (c, a) async {
      final deck = _s(a, 'deck')!;
      final store = FlashcardStore.instance;
      await store.load();
      if (store.deck(deck) == null) throw ActionError('束が見つかりません: $deck');
      final clear = _b(a, 'clear') ?? false;
      TestRange? range;
      if (!clear) {
        final from = _i(a, 'from'), to = _i(a, 'to');
        if (from == null || to == null) throw ActionError('from と to が必要です');
        if (from > to) throw ActionError('from は to 以下にしてください');
        final date = _s(a, 'date');
        if (date != null) _checkDate(date);
        range = TestRange(
          deck: deck,
          by: _s(a, 'by') == 'page' ? 'page' : 'no',
          from: from,
          to: to,
          label: _s(a, 'label') ?? '',
          date: date == null ? null : DateTime.parse(date),
        );
      }
      return ActionPlan(
        capture: [
          {'t': 'testRange', 'deck': deck},
        ],
        run: () async {
          await store.setTestRange(deck, range);
          return ActionOutcome(range == null ? 'テスト範囲を消しました' : 'テスト範囲を ${range.rangeLabel} にしました');
        },
      );
    }),

    // ================= 予定 =================
    ..._agendaActions(note),
    ..._pdfActions(note),
    note('sapuri_self_report', 'スタサプの講義を自己申告で「受講した」にする/外す(表の色=確認済みの状態は変わらない)', {
      'course': _spec('string', '講座のキー(sapuri_read で調べる)', required: true),
      'lecture': _spec('integer', '講義の番号', required: true),
      'done': _spec('boolean', '受講した(true)か外す(false)', required: true),
    }, (c, a) async {
      final course = _s(a, 'course')!;
      final n = _i(a, 'lecture');
      final done = _b(a, 'done');
      if (n == null || done == null) throw ActionError('lecture(数)と done(真偽)を指定してください');
      final svc = SapuriService.instance;
      final co = svc.schedule?.course(course);
      if (co == null) throw ActionError('講座が見つかりません: $course');
      if (co.lecture(n) == null &&
          !(svc.schedule?.weeks.any((w) => w.cell(course).lectures.contains(n)) ?? false)) {
        throw ActionError('講義が見つかりません: $course の $n');
      }
      return ActionPlan(
        capture: [
          {'t': 'sapuriSelfReport', 'course': course, 'lecture': n},
        ],
        run: () async {
          svc.setSelfReported(course, n, done);
          return ActionOutcome('${co.displayLabel} 第$n講を自己申告で${done ? '「受講した」に' : '外し'}しました');
        },
      );
    }),

    // ================= 目標 =================
    note('goal_add', '目標の日(試験日など)を足す', {
      'title': _spec('string', '目標の名前', required: true),
      'date': _spec('string', '日付 YYYY-MM-DD', required: true),
      'pinned': _spec('boolean', 'ウィジェットに出す'),
    }, (c, a) async {
      final title = _s(a, 'title')!.trim();
      if (title.isEmpty) throw ActionError('名前が空です');
      final date = _checkDate(_s(a, 'date')!);
      final id = c.newId();
      return ActionPlan(
        capture: [
          {'t': 'goal', 'id': id},
          ..._pinnedGoalCaptures(_b(a, 'pinned') == true, id),
        ],
        run: () async {
          final store = StudyGoals.instance;
          if (store.goals.any((g) => g.id == id)) {
            return ActionOutcome('すでに足してあります', data: {'id': id});
          }
          if (_b(a, 'pinned') == true) _unpinOthers(id);
          store.restore(StudyGoal(
              id: id, title: title, date: date, pinned: _b(a, 'pinned') == true));
          return ActionOutcome('目標「$title」を足しました', data: {'id': id});
        },
      );
    }),
    note('goal_edit', '目標の名前・日付・ウィジェット表示を直す(指定した項目だけ)', {
      'id': _spec('string', '目標の id(goals_list で調べる)', required: true),
      'title': _spec('string', '新しい名前'),
      'date': _spec('string', '新しい日付 YYYY-MM-DD'),
      'pinned': _spec('boolean', 'ウィジェットに出す'),
    }, (c, a) async {
      final id = _s(a, 'id')!;
      final goal = StudyGoals.instance.goals.where((g) => g.id == id).firstOrNull;
      if (goal == null) throw ActionError('目標が見つかりません: $id');
      final title = _s(a, 'title')?.trim();
      if (title != null && title.isEmpty) throw ActionError('名前が空です');
      final date = _s(a, 'date') == null ? null : _checkDate(_s(a, 'date')!);
      return ActionPlan(
        capture: [
          {'t': 'goal', 'id': id},
          ..._pinnedGoalCaptures(_b(a, 'pinned') == true, id),
        ],
        run: () async {
          if (_b(a, 'pinned') == true) _unpinOthers(id);
          StudyGoals.instance.update(
              goal.copyWith(title: title, date: date, pinned: _b(a, 'pinned')));
          return ActionOutcome('目標「${title ?? goal.title}」を直しました');
        },
      );
    }),
    note('goal_delete', '目標を消す(控えがあるので戻せる)', {
      'id': _spec('string', '目標の id', required: true),
    }, (c, a) async {
      final id = _s(a, 'id')!;
      final goal = StudyGoals.instance.goals.where((g) => g.id == id).firstOrNull;
      if (goal == null) throw ActionError('目標が見つかりません: $id');
      return ActionPlan(
        capture: [
          {'t': 'goal', 'id': id},
        ],
        run: () async {
          StudyGoals.instance.remove(id);
          return ActionOutcome('目標「${goal.title}」を消しました');
        },
      );
    }),

    // ================= 英語の演習 =================
    note('english_add', '英語の演習に問題を1題足す(家のサーバーが取り込む。now=true なら次の見回りですぐ出す)', {
      'type': _spec('string', '問題の型(free=自由英作文 / ja2en=和文英訳 / en2ja=英文和訳)',
          required: true, values: ['free', 'ja2en', 'en2ja']),
      'prompt': _spec('string', '問題文(free は英語の指示文、ja2en は日本語の文、en2ja は英文)',
          required: true),
      'words': _spec('integer', 'free の目標の語数'),
      'points': _spec('array', '採点のポイント(文字列の配列。アプリには出さない)'),
      'model': _spec('string', '模範解答(採点後まで出さない)'),
      'note': _spec('string', '出典(例: 2023 阪大外国語 第4問)'),
      'now': _spec('boolean', 'true なら、この1題だけの問題をすぐ出す'),
    }, (c, a) async {
      final prompt = _s(a, 'prompt')!.trim();
      if (prompt.isEmpty) throw ActionError('問題文が空です');
      final id = c.newId();
      final key = 'englishDrill:add:$id';
      final points = [
        for (final p in a['points'] is List ? a['points'] as List : const [])
          if (p is String && p.trim().isNotEmpty) p.trim(),
      ];
      final words = _i(a, 'words');
      final model = _s(a, 'model')?.trim() ?? '';
      final src = _s(a, 'note')?.trim() ?? '';
      final data = <String, dynamic>{
        'type': _s(a, 'type'),
        'prompt': prompt,
        if (words != null && words > 0) 'words': words,
        if (points.isNotEmpty) 'points': points,
        if (model.isNotEmpty) 'model': model,
        'source': 'secretary',
        if (src.isNotEmpty) 'note': src,
        'now': _b(a, 'now') == true,
        'at': c.now.millisecondsSinceEpoch,
      };
      return ActionPlan(
        capture: [
          {'t': 'kv', 'key': key},
        ],
        run: () async {
          await c.backend.writeKv(key, data);
          return ActionOutcome('英語の演習に問題を足しました', data: {'id': id});
        },
      );
    }),

    // ================= 単語リスト(ノートの単語帳) =================
    note('vocab_add', 'ノートの単語帳に単語を足す', {
      'note': _spec('string', _noteArg, required: true),
      'word': _spec('string', '単語', required: true),
      'meaning': _spec('string', '意味'),
      'reading': _spec('string', '読み'),
      'example': _spec('string', '例文'),
      'page': _spec('any', '$_pageArg(出てきたページ)'),
    }, (c, a) async {
      final doc = await docOf(c, a);
      final word = _s(a, 'word')!.trim();
      if (word.isEmpty) throw ActionError('単語が空です');
      final pageId = a['page'] == null ? null : _resolvePage(doc, a['page']).id;
      final id = c.newId();
      return ActionPlan(
        capture: [
          {'t': 'vocabItem', 'note': doc.id, 'id': id},
        ],
        run: () async {
          await c.repo.editDocument(doc.id, (d) {
            if (d.vocabulary.any((v) => v.id == id)) return;
            d.vocabulary.add(VocabularyEntry(
              id: id,
              word: word,
              meaning: (_s(a, 'meaning') ?? '').trim(),
              reading: (_s(a, 'reading') ?? '').trim(),
              example: (_s(a, 'example') ?? '').trim(),
              pageId: pageId,
              createdAt: c.now,
            ));
          });
          return ActionOutcome('単語「$word」を足しました', data: {'id': id});
        },
      );
    }),
    note('vocab_delete', 'ノートの単語帳から単語を外す(控えがあるので戻せる)', {
      'note': _spec('string', _noteArg, required: true),
      'id': _spec('string', '単語の id(vocab_list で調べる)', required: true),
    }, (c, a) async {
      final doc = await docOf(c, a);
      final id = _s(a, 'id')!;
      if (!doc.vocabulary.any((v) => v.id == id)) {
        throw ActionError('単語が見つかりません: $id');
      }
      return ActionPlan(
        capture: [
          {'t': 'vocabItem', 'note': doc.id, 'id': id},
        ],
        run: () async {
          await c.repo.editDocument(doc.id, (d) {
            d.vocabulary.removeWhere((v) => v.id == id);
          });
          return ActionOutcome('単語を外しました');
        },
      );
    }),

    // ================= 設定・画面・戻す =================
    SecretaryAppAction(
      name: 'setting_set',
      description: '許可リストの設定を1つ変える(キーと値の型は settings_read で調べる。この端末の設定。nullで既定に戻す)',
      needsDevice: true,
      args: {
        'key': _spec('string', '設定のキー(settings_read にある)', required: true),
        'value': _spec('any', '新しい値(型は設定ごと。nullで既定)'),
      },
      handler: (c, a) async {
        final key = _s(a, 'key')!;
        final def = settingDefs()[key];
        if (def == null) {
          throw ActionError('変えてはいけない(または知らない)設定です: $key');
        }
        final value = a['value'];
        if (value != null) {
          final error = def.validate?.call(value);
          if (error != null) throw ActionError('設定「$key」: $error');
        } else if (def.snapshotKey != null) {
          throw ActionError('設定「$key」は null にできません');
        }
        return ActionPlan(
          capture: [
            {'t': 'setting', 'key': def.snapshotKey ?? key},
          ],
          run: () async {
            await def.write(value);
            return ActionOutcome('設定「$key」を変えました');
          },
        );
      },
    ),
    SecretaryAppAction(
      name: 'open',
      description: '指定した端末の画面を開く(ノートとページ・単語カード・束・予定・目標・秘書タブなど。前面にある端末を選ぶ)',
      readOnly: true,
      needsDevice: true,
      args: {
        'target': _spec('string', '開く画面',
            required: true,
            values: [
              'library',
              'note',
              'flashcards',
              'deck',
              'agenda',
              'goals',
              'assignments',
              'secretary',
              'search',
            ]),
        'note': _spec('string', 'target=note のノートの id'),
        'page': _spec('any', 'target=note のとき、開くページ(番号か id)'),
        'deck': _spec('string', 'target=deck の束の id'),
        'date': _spec('string', 'target=agenda の日付 YYYY-MM-DD'),
      },
      handler: (c, a) async {
        final target = _s(a, 'target')!;
        final args = <String, dynamic>{'target': target};
        if (target == 'note') {
          final doc = await docOf(c, a);
          if (doc.trashed) throw ActionError('ゴミ箱のノートは開けません');
          args['note'] = doc.id;
          if (a['page'] != null) {
            args['pageIndex'] = doc.pages.indexOf(_resolvePage(doc, a['page']));
          }
        } else if (target == 'deck') {
          final store = FlashcardStore.instance;
          await store.load();
          final id = _s(a, 'deck');
          if (id == null || store.deck(id) == null) {
            throw ActionError('束が見つかりません: $id');
          }
          args['deck'] = id;
        } else if (target == 'agenda' && _s(a, 'date') != null) {
          args['date'] = _checkDate(_s(a, 'date')!).toString().substring(0, 10);
        }
        return ActionPlan(
          run: () async {
            final open = SecretaryActions.openHandler;
            if (open == null) throw ActionError('この端末は画面を開ける状態ではありません');
            await open(args);
            return ActionOutcome('画面を開きました($target)');
          },
        );
      },
    ),
    SecretaryAppAction(
      name: 'restore_snapshot',
      description: '控え(snapshot)の内容に戻す。書く命令の結果の inverse に付いている。戻したことも、さらに戻せる',
      args: {
        'token': _spec('string', '控えの token(命令の id)', required: true),
      },
      handler: (c, a) async {
        final token = _s(a, 'token')!;
        final snap = await c.svc.readSnapshot(token);
        if (snap == null) throw ActionError('控えが見つかりません: $token');
        final parts = [
          for (final p in snap['parts'] as List? ?? const [])
            if (p is Map) p.cast<String, dynamic>(),
        ];
        return ActionPlan(
          capture: [
            for (final p in parts)
              if (p['_d'] is Map) (p['_d'] as Map).cast<String, dynamic>(),
          ],
          run: () async {
            // 束の目次は、カードの出し入れで書き換わるので、最後に元へ戻す。
            final ordered = [
              ...parts.where((p) => p['t'] != 'deckIndex'),
              ...parts.where((p) => p['t'] == 'deckIndex'),
            ];
            for (final p in ordered) {
              await c.svc.applyState(p);
            }
            return ActionOutcome('控え($token)の内容に戻しました(${parts.length} 件)');
          },
        );
      },
    ),
  ];
  return list;
}

// ---- 予定の命令 ----

List<SecretaryAppAction> _agendaActions(
  SecretaryAppAction Function(String, String, Map<String, Map<String, dynamic>>,
          ActionHandler)
      note,
) {
  SecretaryAppAction one(String name, String description,
      void Function(AgendaService svc, String date, String item) apply,
      {required bool mustExist}) {
    return note(name, description, {
      'item': _spec('string', '予定の項目の id(agenda_read で調べる)', required: true),
      'date': _spec('string', '日付 YYYY-MM-DD(既定は今日)'),
    }, (c, a) async {
      final date = _s(a, 'date') ?? AgendaService.dateKey(c.now);
      _checkDate(date);
      final item = _s(a, 'item')!;
      final svc = AgendaService.instance;
      if (mustExist) {
        final agenda = svc.fullAgendaFor(date);
        if (agenda == null) throw ActionError('$date の予定がありません');
        if (!agenda.items.any((i) => i.id == item)) {
          throw ActionError('予定の項目が見つかりません: $item');
        }
      }
      return ActionPlan(
        capture: [
          {'t': 'agendaItem', 'date': date, 'item': item},
        ],
        run: () async {
          apply(svc, date, item);
          return ActionOutcome('$date の予定「$item」: $description');
        },
      );
    });
  }

  return [
    one('agenda_check', '予定の項目を「できた」にする(すでにそうなら何もしない)',
        (s, d, i) => s.setChecked(d, i, true),
        mustExist: true),
    one('agenda_uncheck', '予定の項目の「できた」を外す',
        (s, d, i) => s.setChecked(d, i, false),
        mustExist: false),
    one('agenda_hide', '予定の項目を隠す(サーバーの予定は消えない)',
        (s, d, i) => s.setHidden(d, i, true),
        mustExist: true),
    one('agenda_unhide', '隠した予定の項目を戻す',
        (s, d, i) => s.setHidden(d, i, false),
        mustExist: false),
  ];
}

DateTime _checkDate(String s) {
  final m = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$').firstMatch(s);
  final d = m == null
      ? null
      : DateTime(int.parse(m[1]!), int.parse(m[2]!), int.parse(m[3]!));
  if (d == null || AgendaService.dateKey(d) != s) {
    throw ActionError('日付は YYYY-MM-DD の形にしてください: $s');
  }
  return d;
}

/// テキストボックスを探す([page] があればそのページの中から)。
(StudyPage, TextNote) _findText(StudyDocument doc, String id, Object? pageRef) {
  final pages = pageRef == null ? doc.pages : [_resolvePage(doc, pageRef)];
  for (final p in pages) {
    for (final t in p.textNotes) {
      if (t.id == id) return (p, t);
    }
  }
  throw ActionError('テキストボックスが見つかりません: $id');
}

/// フォルダ [path] の中にいるノートの id(ゴミ箱も含む)。
List<String> _noteIdsIn(ActionContext c, String path) => [
      for (final id in c.repo.localDocumentIds())
        if (FolderStore.isWithin(
            '${c.repo.localDocumentJson(id)?['group'] ?? ''}', path))
          id,
    ];

/// フォルダの存在を確かめるための、ノートのフォルダ(だけを持つ最小のノート)。
List<StudyDocument> _docsIn(ActionContext c, String path) {
  final groups = <String>{};
  for (final id in c.repo.localDocumentIds()) {
    final g = '${c.repo.localDocumentJson(id)?['group'] ?? ''}';
    if (g.isNotEmpty) groups.add(g);
  }
  final now = c.now;
  return [
    for (final g in groups)
      StudyDocument(id: 'g', title: '', subject: '', createdAt: now, updatedAt: now, group: g),
  ];
}

List<Map<String, dynamic>> _pinnedGoalCaptures(bool pinning, String except) => [
      if (pinning)
        for (final g in StudyGoals.instance.goals)
          if (g.pinned && g.id != except) {'t': 'goal', 'id': g.id},
    ];

void _unpinOthers(String except) {
  for (final g in StudyGoals.instance.goals) {
    if (g.pinned && g.id != except) {
      StudyGoals.instance.update(g.copyWith(pinned: false));
    }
  }
}
