part of 'secretary_actions.dart';

/// 戻すための控え。触るものの記述(`{t: 'doc', id: ...}` など)から、今の中身を取り([captureState])、
/// その中身に戻す([applyState])。`restore_snapshot` は戻す前の中身を新しい控えに取るので、戻したことも戻せる。
///
/// 記述の種類(`t`):
/// - `doc` ノートの欄(題名・教科・フォルダ・ゴミ箱・めくり方)。まだ無かったノートは、戻すとゴミ箱へ入れる。
/// - `page` ページ1枚(無かったページは、戻すと外す。あったページは、無ければ元の位置に入れ直す)
/// - `pageOrder` ページの並び / `pageFields` ページの背景の欄
/// - `item` ページの中の部品1つ(`list` が textNotes / stickers)
/// - `outline` アウトライン全体 / `toc` 自動の目次(章の一覧と作り方の記録)/ `vocabItem` 単語帳の1項目
/// - `folderTree` フォルダ(と下)の保存 / `deckIndex` 束の目次の1行 / `deckPart` 束の1部分 / `card` カード1枚
/// - `progress` カードの覚え具合 / `testRange` テスト範囲
/// - `setting` 設定1つ / `goal` 目標1つ / `agendaItem` 予定の項目の印(付いている・隠している)
/// - `sapuriSelfReport` スタサプ講義の自己申告の印
/// - `kv` 家のサーバーとやりとりする小さなデータ1件(無かったものは、戻すと消す)
extension SecretarySnapshots on SecretaryActions {
  static const _docFieldNames = [
    'title',
    'subject',
    'group',
    'trashed',
    'pageTurn',
    'favorite',
    'rtl',
  ];

  Map<String, dynamic> _jsonCopy(Object? v) =>
      (jsonDecode(jsonEncode(v)) as Map).cast<String, dynamic>();

  StudyPage? _pageOf(StudyDocument doc, Object? id) {
    for (final p in doc.pages) {
      if (p.id == id) return p;
    }
    return null;
  }

  List<dynamic> _itemList(StudyPage page, String list) => switch (list) {
        'textNotes' => page.textNotes,
        'stickers' => page.stickers,
        _ => throw ActionError('知らない部品の種類: $list'),
      };

  Map<String, dynamic> _itemJson(Object item) => switch (item) {
        TextNote n => _jsonCopy(n.toJson()),
        Sticker s => _jsonCopy(s.toJson()),
        _ => throw ActionError('知らない部品です'),
      };

  String _itemId(Object item) => switch (item) {
        TextNote n => n.id,
        Sticker s => s.id,
        _ => '',
      };

  Object _itemFromJson(String list, Map<String, dynamic> json) =>
      list == 'textNotes' ? TextNote.fromJson(json) : Sticker.fromJson(json);

  // ---- 今の中身を取る ----

  Future<Map<String, dynamic>> captureState(Map<String, dynamic> d) async {
    final t = d['t'];
    switch (t) {
      case 'doc':
        {
          final doc = repo.documentById('${d['id']}');
          if (doc == null) return {...d, 'exists': false};
          final all = doc.toJson();
          final fields =
              (d['fields'] as List?)?.cast<String>() ?? _docFieldNames;
          return {
            ...d,
            'exists': true,
            'values': {for (final f in fields) f: all[f]},
          };
        }
      case 'page':
        {
          final doc = repo.documentById('${d['note']}');
          final i = doc?.pages.indexWhere((p) => p.id == d['id']) ?? -1;
          if (doc == null || i < 0) return {...d, 'exists': false};
          return {
            ...d,
            'exists': true,
            'index': i,
            'json': _jsonCopy(doc.pages[i].toJson()),
          };
        }
      case 'pageOrder':
        {
          final doc = repo.documentById('${d['note']}');
          return {
            ...d,
            'ids': [for (final p in doc?.pages ?? const <StudyPage>[]) p.id],
          };
        }
      case 'pageFields':
        {
          final doc = repo.documentById('${d['note']}');
          final p = doc == null ? null : _pageOf(doc, d['page']);
          if (p == null) return {...d, 'exists': false};
          return {
            ...d,
            'exists': true,
            'img': p.imageKey,
            'original': p.originalImageKey,
            'template': p.backgroundTemplateStyle,
            'spacing': p.backgroundSpacingMm,
          };
        }
      case 'item':
        {
          final doc = repo.documentById('${d['note']}');
          final p = doc == null ? null : _pageOf(doc, d['page']);
          final list = '${d['list']}';
          if (p == null) return {...d, 'exists': false};
          final items = _itemList(p, list);
          final i = items.indexWhere((e) => _itemId(e as Object) == d['id']);
          if (i < 0) return {...d, 'exists': false};
          return {
            ...d,
            'exists': true,
            'index': i,
            'json': _itemJson(items[i] as Object),
          };
        }
      case 'outline':
        {
          final doc = repo.documentById('${d['note']}');
          return {
            ...d,
            'exists': doc != null,
            'list': [
              for (final o in doc?.outline ?? const <OutlineEntry>[])
                o.toJson(),
            ],
          };
        }
      case 'toc':
        {
          final doc = repo.documentById('${d['note']}');
          return {
            ...d,
            'exists': doc != null,
            'list': [for (final t in doc?.toc ?? const <TocEntry>[]) t.toJson()],
            'meta': doc?.tocMeta,
          };
        }
      case 'vocabItem':
        {
          final doc = repo.documentById('${d['note']}');
          final i = doc?.vocabulary.indexWhere((v) => v.id == d['id']) ?? -1;
          if (doc == null || i < 0) return {...d, 'exists': false};
          return {
            ...d,
            'exists': true,
            'index': i,
            'json': _jsonCopy(doc.vocabulary[i].toJson()),
          };
        }
      case 'pagesAdded':
        {
          final doc = repo.documentById('${d['note']}');
          final cmd = '${d['prefix']}';
          final pages = <Map<String, dynamic>>[];
          final ids = <String>{};
          if (doc != null) {
            for (var i = 0; i < doc.pages.length; i++) {
              if (_isPdfPageOf(cmd, doc.pages[i].id)) {
                ids.add(doc.pages[i].id);
                pages.add({'index': i, 'json': _jsonCopy(doc.pages[i].toJson())});
              }
            }
          }
          final based = (doc?.tocMeta?['basedOn'] as Map?) ?? const {};
          return {
            ...d,
            'pages': pages,
            'toc': [
              for (final t in doc?.toc ?? const <TocEntry>[])
                if (ids.contains(t.pageId)) _jsonCopy(t.toJson()),
            ],
            'based': {
              for (final e in based.entries)
                if (ids.contains(e.key)) '${e.key}': e.value,
            },
          };
        }
      case 'folderTree':
        return {
          ...d,
          'tree': FolderStore.instance.treeOf('${d['path']}'),
          'favs': FolderStore.instance.favoritesWithin('${d['path']}').toList(),
        };
      case 'deckIndex':
        {
          final index =
              await FlashcardStore.instance.deckIndexJson(backend);
          final entry = index['${d['id']}'];
          return {
            ...d,
            'exists': entry is Map,
            if (entry is Map) 'entry': _jsonCopy(entry),
          };
        }
      case 'deckPart':
        {
          final json = await FlashcardStore.instance
              .deckPartJson(backend, '${d['deck']}', '${d['part']}');
          return {
            ...d,
            'exists': json != null,
            if (json != null) 'json': _jsonCopy(json),
          };
        }
      case 'card':
        {
          final found = await _findCard('${d['deck']}', '${d['id']}');
          if (found == null) return {...d, 'exists': false};
          return {
            ...d,
            'exists': true,
            'part': found.part,
            'index': found.index,
            'json': _jsonCopy(found.card),
          };
        }
      case 'progress':
        {
          final store = FlashcardStore.instance;
          final deck = '${d['deck']}';
          final ids = d['id'] is String
              ? ['${d['id']}']
              : [for (final c in store.cardsOf(deck)) c.id];
          return {
            ...d,
            'all': {
              for (final id in ids)
                id: store.stateOf(deck, id).isNew
                    ? null
                    : store.stateOf(deck, id).toJson(),
            },
          };
        }
      case 'testRange':
        {
          final range = FlashcardStore.instance.rawTestRange('${d['deck']}');
          return {
            ...d,
            'exists': range != null,
            if (range != null) 'json': _jsonCopy(range.toJson()),
          };
        }
      case 'setting':
        {
          final def = settingDefs()['${d['key']}'];
          if (def == null) throw ActionError('知らない設定です: ${d['key']}');
          return {...d, 'value': def.read()};
        }
      case 'goal':
        {
          final g = StudyGoals.instance.goals
              .where((g) => g.id == d['id'])
              .toList();
          return {
            ...d,
            'exists': g.isNotEmpty,
            if (g.isNotEmpty) 'json': g.first.toMap(),
          };
        }
      case 'agendaItem':
        {
          final svc = AgendaService.instance;
          final date = '${d['date']}';
          final id = '${d['item']}';
          return {
            ...d,
            'checked': svc.isChecked(date, id),
            'hidden': svc.isHidden(date, id),
          };
        }
      case 'kv':
        {
          final v = await backend.readKv('${d['key']}');
          return {
            ...d,
            'exists': v != null,
            if (v != null) 'json': _jsonCopy(v),
          };
        }
      case 'sapuriSelfReport':
        return {
          ...d,
          'on': SapuriService.instance
              .isSelfReported('${d['course']}', (d['lecture'] as num).toInt()),
        };
    }
    throw ActionError('知らない控えの種類: $t');
  }

  // ---- 控えの中身に戻す ----

  Future<void> applyState(Map<String, dynamic> p) async {
    final t = p['t'];
    final exists = p['exists'] == true;
    switch (t) {
      case 'doc':
        {
          final id = '${p['id']}';
          if (repo.documentById(id) == null) return;
          if (!exists) {
            // 秘書が作ったノート: 消さずに、ゴミ箱へ入れる。
            await repo.editDocument(id, (d) {
              d.trashedAt ??= clock();
            });
            return;
          }
          final v = (p['values'] as Map).cast<String, dynamic>();
          await repo.editDocument(id, (d) {
            if (v.containsKey('title') && v['title'] is String) {
              d.title = v['title'] as String;
            }
            if (v.containsKey('subject')) d.subject = '${v['subject'] ?? ''}';
            if (v.containsKey('group')) d.group = '${v['group'] ?? ''}';
            if (v.containsKey('trashed')) {
              d.trashedAt = v['trashed'] is String
                  ? DateTime.tryParse(v['trashed'] as String)
                  : null;
            }
            if (v.containsKey('pageTurn')) {
              d.pageTurn = PageTurnMode.fromName(v['pageTurn']);
            }
            if (v.containsKey('favorite')) d.favorite = v['favorite'] == true;
            if (v.containsKey('rtl')) d.rightToLeft = v['rtl'] == true;
          });
        }
      case 'page':
        {
          final id = '${p['id']}';
          await repo.editDocument('${p['note']}', (d) {
            final i = d.pages.indexWhere((x) => x.id == id);
            if (!exists) {
              if (i >= 0 && d.pages.length > 1) d.pages.removeAt(i);
            } else if (i < 0) {
              final at = ((p['index'] as num?)?.toInt() ?? d.pages.length)
                  .clamp(0, d.pages.length);
              d.pages.insert(at,
                  StudyPage.fromJson((p['json'] as Map).cast<String, dynamic>()));
            }
          });
        }
      case 'pageOrder':
        {
          final ids = [for (final i in p['ids'] as List) '$i'];
          await repo.editDocument('${p['note']}', (d) {
            final byId = {for (final x in d.pages) x.id: x};
            final ordered = <StudyPage>[
              for (final id in ids)
                if (byId.containsKey(id)) byId.remove(id)!,
              ...byId.values,
            ];
            d.pages
              ..clear()
              ..addAll(ordered);
          });
        }
      case 'pageFields':
        {
          if (!exists) return;
          await repo.editDocument('${p['note']}', (d) {
            final page = _pageOf(d, p['page']);
            if (page == null) return;
            page.imageKey = '${p['img']}';
            page.originalImageKey = p['original'] as String?;
            page.backgroundTemplateStyle = p['template'] as String?;
            page.backgroundSpacingMm = (p['spacing'] as num?)?.toDouble() ?? 8;
          });
        }
      case 'item':
        {
          final list = '${p['list']}';
          await repo.editDocument('${p['note']}', (d) {
            final page = _pageOf(d, p['page']);
            if (page == null) return;
            final items = _itemList(page, list);
            final i = items.indexWhere((e) => _itemId(e as Object) == p['id']);
            if (!exists) {
              if (i >= 0) items.removeAt(i);
              return;
            }
            final item =
                _itemFromJson(list, (p['json'] as Map).cast<String, dynamic>());
            if (i >= 0) {
              items[i] = item;
            } else {
              final at = ((p['index'] as num?)?.toInt() ?? items.length)
                  .clamp(0, items.length);
              items.insert(at, item);
            }
          });
        }
      case 'outline':
        {
          await repo.editDocument('${p['note']}', (d) {
            d.outline
              ..clear()
              ..addAll([
                for (final o in p['list'] as List)
                  if (o is Map) OutlineEntry.fromJson(o.cast<String, dynamic>()),
              ]);
          });
        }
      case 'toc':
        {
          await repo.editDocument('${p['note']}', (d) {
            d.toc
              ..clear()
              ..addAll([
                for (final t in p['list'] as List)
                  if (t is Map) TocEntry.fromJson(t.cast<String, dynamic>()),
              ]);
            d.tocMeta = p['meta'] is Map
                ? (p['meta'] as Map).cast<String, dynamic>()
                : null;
          });
        }
      case 'vocabItem':
        {
          await repo.editDocument('${p['note']}', (d) {
            final i = d.vocabulary.indexWhere((v) => v.id == p['id']);
            if (!exists) {
              if (i >= 0) d.vocabulary.removeAt(i);
              return;
            }
            final v = VocabularyEntry.fromJson(
                (p['json'] as Map).cast<String, dynamic>());
            if (i >= 0) {
              d.vocabulary[i] = v;
            } else {
              final at = ((p['index'] as num?)?.toInt() ?? d.vocabulary.length)
                  .clamp(0, d.vocabulary.length);
              d.vocabulary.insert(at, v);
            }
          });
        }
      case 'pagesAdded':
        {
          final cmd = '${p['prefix']}';
          final keep = <String, Map<String, dynamic>>{
            for (final e in (p['pages'] as List? ?? const []))
              if (e is Map)
                '${(e['json'] as Map)['id']}': e.cast<String, dynamic>(),
          };
          final keepToc = <Map<String, dynamic>>[
            for (final t in (p['toc'] as List? ?? const []))
              if (t is Map) t.cast<String, dynamic>(),
          ];
          final based = (p['based'] as Map?)?.cast<String, dynamic>() ?? const {};
          await repo.editDocument('${p['note']}', (d) {
            // 足したページのうち、控えに無いものだけを外す(ほかのページ・書き込みには触らない)。
            final removed = <String>{};
            d.pages.removeWhere((x) {
              if (_isPdfPageOf(cmd, x.id) && !keep.containsKey(x.id)) {
                removed.add(x.id);
                return true;
              }
              return false;
            });
            // 控えにあって今は無いページ(戻したことを戻す)は、元の位置に入れ直す。
            final present = {for (final x in d.pages) x.id};
            final missing = keep.entries
                .where((e) => !present.contains(e.key))
                .toList()
              ..sort((a, b) => ((a.value['index'] as num?) ?? 0)
                  .compareTo((b.value['index'] as num?) ?? 0));
            for (final e in missing) {
              final at = ((e.value['index'] as num?)?.toInt() ?? d.pages.length)
                  .clamp(0, d.pages.length);
              d.pages.insert(
                  at,
                  StudyPage.fromJson(
                      (e.value['json'] as Map).cast<String, dynamic>()));
            }
            d.toc.removeWhere((t) => removed.contains(t.pageId));
            final haveToc = {for (final t in d.toc) t.id};
            for (final t in keepToc) {
              if (!haveToc.contains(t['id'])) d.toc.add(TocEntry.fromJson(t));
            }
            final meta = d.tocMeta;
            final basedNow = meta?['basedOn'];
            if (meta != null && basedNow is Map) {
              final next = Map<String, dynamic>.of(basedNow.cast<String, dynamic>())
                ..removeWhere((k, _) => removed.contains(k));
              next.addAll(based);
              d.tocMeta = next.isEmpty && d.toc.isEmpty
                  ? null
                  : {...meta, 'basedOn': next};
            } else if (based.isNotEmpty) {
              d.tocMeta = {...?meta, 'basedOn': Map<String, dynamic>.of(based)};
            }
          });
        }
      case 'folderTree':
        {
          final tree = (p['tree'] as Map?) ?? const {};
          FolderStore.instance.replaceTree('${p['path']}', {
            for (final e in tree.entries) '${e.key}': (e.value as num).toInt(),
          });
          if (p['favs'] is List) {
            FolderStore.instance.replaceFavorites('${p['path']}',
                {for (final f in p['favs'] as List) '$f'});
          }
        }
      case 'deckIndex':
        {
          final store = FlashcardStore.instance;
          final index = await store.deckIndexJson(backend);
          if (exists) {
            index['${p['id']}'] = (p['entry'] as Map).cast<String, dynamic>();
          } else {
            index.remove('${p['id']}');
          }
          await store.writeDeckIndex(backend, index);
        }
      case 'deckPart':
        {
          await FlashcardStore.instance.writeDeckPart(
              backend,
              '${p['deck']}',
              '${p['part']}',
              exists ? (p['json'] as Map).cast<String, dynamic>() : null);
        }
      case 'card':
        {
          final deck = '${p['deck']}';
          final id = '${p['id']}';
          if (!exists) {
            await _removeCard(deck, id, missingOk: true);
          } else {
            await _putCard(deck, '${p['part']}',
                (p['json'] as Map).cast<String, dynamic>(),
                index: (p['index'] as num?)?.toInt());
          }
        }
      case 'progress':
        {
          final all = (p['all'] as Map?) ?? const {};
          await FlashcardStore.instance.restoreProgressBulk('${p['deck']}', {
            for (final e in all.entries)
              '${e.key}': e.value is Map
                  ? CardProgress.fromJson(e.value as Map)
                  : const CardProgress(),
          });
        }
      case 'testRange':
        {
          await FlashcardStore.instance.setTestRange(
              '${p['deck']}',
              exists
                  ? TestRange.fromJson('${p['deck']}', p['json'])
                  : null);
        }
      case 'setting':
        {
          final def = settingDefs()['${p['key']}'];
          if (def == null) return;
          await def.write(p['value']);
        }
      case 'goal':
        {
          final store = StudyGoals.instance;
          final id = '${p['id']}';
          if (exists) {
            store.restore(StudyGoal.fromMap(
                (p['json'] as Map).cast<String, dynamic>()));
          } else {
            store.remove(id);
          }
        }
      case 'kv':
        await backend.writeKv('${p['key']}',
            exists ? (p['json'] as Map).cast<String, dynamic>() : null);
      case 'agendaItem':
        {
          final svc = AgendaService.instance;
          svc.setChecked('${p['date']}', '${p['item']}', p['checked'] == true);
          svc.setHidden('${p['date']}', '${p['item']}', p['hidden'] == true);
        }
      case 'sapuriSelfReport':
        SapuriService.instance.setSelfReported('${p['course']}',
            (p['lecture'] as num).toInt(), p['on'] == true);
      default:
        throw ActionError('知らない控えの種類: $t');
    }
  }

  // ---- カードの読み書き(どの束でも) ----

  /// カードを束の部分から探す(束の目次の parts を順に)。
  Future<({String part, int index, Map<String, dynamic> card})?> _findCard(
      String deck, String id) async {
    final store = FlashcardStore.instance;
    final index = await store.deckIndexJson(backend);
    final entry = index[deck];
    if (entry is! Map) return null;
    final parts = entry['parts'];
    if (parts is! Map) return null;
    for (final part in parts.keys) {
      final json = await store.deckPartJson(backend, deck, '$part');
      final cards = json?['cards'];
      if (cards is! List) continue;
      for (var i = 0; i < cards.length; i++) {
        final c = cards[i];
        if (c is Map && '${c['id']}' == id) {
          return (part: '$part', index: i, card: c.cast<String, dynamic>());
        }
      }
    }
    return null;
  }

  /// カードを入れる(同じ id があればその場で置き換え、無ければ [index] の位置へ)。
  Future<void> _putCard(String deck, String part, Map<String, dynamic> card,
      {int? index}) async {
    final store = FlashcardStore.instance;
    final deckIndex = await store.deckIndexJson(backend);
    final entry = deckIndex[deck];
    if (entry is! Map) throw ActionError('束が見つかりません: $deck');
    final id = '${card['id']}';
    // すでにどこかの部分にあれば、そこで置き換える。
    final found = await _findCard(deck, id);
    final target = found?.part ?? part;
    final json = await store.deckPartJson(backend, deck, target) ?? {};
    final cards = [
      for (final c in json['cards'] is List ? json['cards'] as List : const [])
        if (c is Map) c.cast<String, dynamic>(),
    ];
    final i = cards.indexWhere((c) => '${c['id']}' == id);
    if (i >= 0) {
      cards[i] = card;
    } else {
      cards.insert((index ?? cards.length).clamp(0, cards.length), card);
    }
    await _writeCards(deck, target, deckIndex, cards);
  }

  /// カードを外す(無ければ [missingOk] のとき何もしない)。
  Future<void> _removeCard(String deck, String id, {bool missingOk = false}) async {
    final found = await _findCard(deck, id);
    if (found == null) {
      if (missingOk) return;
      throw ActionError('カードが見つかりません: $id');
    }
    final store = FlashcardStore.instance;
    final deckIndex = await store.deckIndexJson(backend);
    final json = await store.deckPartJson(backend, deck, found.part) ?? {};
    final cards = [
      for (final c in json['cards'] is List ? json['cards'] as List : const [])
        if (c is Map && '${c['id']}' != id) c.cast<String, dynamic>(),
    ];
    await _writeCards(deck, found.part, deckIndex, cards);
  }

  Future<void> _writeCards(String deck, String part,
      Map<String, dynamic> deckIndex, List<Map<String, dynamic>> cards) async {
    final store = FlashcardStore.instance;
    final entry =
        Map<String, dynamic>.of((deckIndex[deck] as Map).cast<String, dynamic>());
    final parts = Map<String, dynamic>.of(entry['parts'] is Map
        ? (entry['parts'] as Map).cast<String, dynamic>()
        : <String, dynamic>{});
    final old = parts[part] is Map
        ? (parts[part] as Map).cast<String, dynamic>()
        : <String, dynamic>{
            'from': 0,
            'to': 0,
            'by': 'part',
            'label': 'ノートのAI・秘書で追加',
          };
    parts[part] = {
      ...old,
      'count': cards.length,
      if (old['by'] == 'part' || old['by'] == null) 'to': cards.length - 1,
    };
    entry['parts'] = parts;
    entry['count'] = [
      for (final v in parts.values)
        if (v is Map) (v['count'] as num?)?.toInt() ?? 0,
    ].fold<int>(0, (a, b) => a + b);
    entry['updated'] = clock().toIso8601String();
    deckIndex[deck] = entry;
    await store.writeDeckPart(backend, deck, part, {'cards': cards});
    await store.writeDeckIndex(backend, deckIndex);
  }
}
