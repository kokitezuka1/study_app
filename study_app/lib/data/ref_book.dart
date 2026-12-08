import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:hive_flutter/hive_flutter.dart';

import '../models/models.dart';
import 'app_boxes.dart';
import 'folder_store.dart';
import 'home_sync_engine.dart';
import 'page_text_layout.dart';
import 'power_saver.dart';

/// 古典のノートかどうか。ノートの名前か、入っているフォルダ(祖先のフォルダも含む)の名前に
/// 「古典」または「古文」が入っていれば古典とみなす。[group] は「国語/古典/単語」のような道筋。
bool isClassicalNote({required String title, required String group}) {
  const words = ['古典', '古文'];
  bool hit(String s) => words.any(s.contains);
  if (hit(title)) return true;
  return group.split(FolderStore.separator).any(hit);
}

/// ページが見開き(本の2ページぶん)かどうか。横長なら見開きとみなす。
bool pageIsSpread(double width, double height) =>
    height > 0 && width / height > 1.1;

/// 文字認識した1行(位置は0〜1、上と左が0)。
class OcrBox {
  const OcrBox(this.text,
      {required this.left,
      required this.top,
      required this.width,
      required this.height});

  final String text;
  final double left;
  final double top;
  final double width;
  final double height;

  double get centerX => left + width / 2;
  double get centerY => top + height / 2;
}

/// 1ページ(PDFの1ページ)から読み取った、印刷のページ番号。
class PageNumbers {
  const PageNumbers({this.left, this.right, this.whole});
  final int? left;
  final int? right;

  /// 見開きでないページの番号。
  final int? whole;
}

final _pageNumberPattern = RegExp(r'^[\s\-–—‐ー・]*(\d{1,4})[\s\-–—‐ー・]*$');

int? _parsePageNumber(String raw) {
  final half = raw.replaceAllMapped(
      RegExp('[０-９]'), (m) => '${m[0]!.codeUnitAt(0) - 0xFF10}');
  final m = _pageNumberPattern.firstMatch(half);
  if (m == null) return null;
  final n = int.parse(m[1]!);
  return n >= 1 ? n : null;
}

/// ページの上下の端に近い、単独の数字を、印刷されたページ番号として拾う。
/// 見開きなら、[split](0〜1)の左右それぞれの半分から1つずつ。
PageNumbers detectPageNumbers(List<OcrBox> boxes,
    {required bool spread, double split = 0.5}) {
  // (番号, 端からの近さ[小さいほど端]) の中で、いちばん端に近いもの。
  int? best(Iterable<OcrBox> list) {
    int? value;
    var bestEdge = 2.0;
    for (final b in list) {
      final n = _parsePageNumber(b.text);
      if (n == null) continue;
      final y = b.centerY;
      final edge = y < 0.5 ? y : 1 - y;
      if (edge > 0.12) continue;
      if (edge < bestEdge) {
        bestEdge = edge;
        value = n;
      }
    }
    return value;
  }

  if (!spread) return PageNumbers(whole: best(boxes));
  return PageNumbers(
    left: best(boxes.where((b) => b.centerX < split)),
    right: best(boxes.where((b) => b.centerX >= split)),
  );
}

/// 本のページが載っているところ: PDFのページ(1から)と、見開きのどちら側か。
@immutable
class RefBookLocation {
  const RefBookLocation(this.pdfPage, this.side);

  static const whole = 0;
  static const left = 1;
  static const right = 2;

  final int pdfPage;

  /// 0=ページ全体、1=見開きの左、2=見開きの右。
  final int side;

  @override
  bool operator ==(Object other) =>
      other is RefBookLocation &&
      other.pdfPage == pdfPage &&
      other.side == side;

  @override
  int get hashCode => Object.hash(pdfPage, side);

  @override
  String toString() => 'p$pdfPage/$side';
}

/// 読む順に並べた、すべての「半ページ」。見開きは左右2つ(右開きの本は右→左)、そうでなければ1つ。
List<RefBookLocation> halfSequence(List<bool> spreads, {bool rtl = false}) => [
      for (var i = 0; i < spreads.length; i++)
        if (spreads[i]) ...[
          if (rtl) ...[
            RefBookLocation(i + 1, RefBookLocation.right),
            RefBookLocation(i + 1, RefBookLocation.left),
          ] else ...[
            RefBookLocation(i + 1, RefBookLocation.left),
            RefBookLocation(i + 1, RefBookLocation.right),
          ],
        ] else
          RefBookLocation(i + 1, RefBookLocation.whole),
    ];

/// 対応表の1行: 本の [bookPage] ページは、PDFの [pdfPage] ページ目の [side]。
@immutable
class RefBookEntry {
  const RefBookEntry(this.bookPage, this.pdfPage, this.side,
      {this.estimated = false, this.manual = false});

  factory RefBookEntry.fromList(List<dynamic> l) => RefBookEntry(
        (l[0] as num).toInt(),
        (l[1] as num).toInt(),
        (l[2] as num).toInt(),
        estimated: ((l[3] as num?)?.toInt() ?? 0) & 1 != 0,
        manual: ((l[3] as num?)?.toInt() ?? 0) & 2 != 0,
      );

  final int bookPage;
  final int pdfPage;
  final int side;

  /// 読み取れなかったので、前後から推定したもの。
  final bool estimated;

  /// 手で直したもの(読み取りより優先する)。
  final bool manual;

  RefBookLocation get location => RefBookLocation(pdfPage, side);

  List<int> toList() =>
      [bookPage, pdfPage, side, (estimated ? 1 : 0) | (manual ? 2 : 0)];
}

/// PDFの1ページを読んだ結果(対応表づくりの入力)。
class PageRead {
  const PageRead(this.pdfPage, this.spread, this.numbers);
  final int pdfPage;
  final bool spread;
  final PageNumbers numbers;
}

/// 読み取った番号から対応表をつくる。
/// - 読めなかった半ページは、前後の読めたページから、1ずつ増やして(減らして)推定する。
/// - 番号が飛んでいるところ(抜けたページ)は、そのまま「なし」にする。
/// - 見開きの左右の番号の大小で、右開きの本か([rtl])も決める。
({List<RefBookEntry> entries, bool rtl}) buildRefBookTable(
    List<PageRead> reads) {
  var ltrVotes = 0, rtlVotes = 0;
  for (final r in reads) {
    final l = r.numbers.left, rr = r.numbers.right;
    if (!r.spread || l == null || rr == null) continue;
    if (l > rr) {
      rtlVotes++;
    } else if (l < rr) {
      ltrVotes++;
    }
  }
  final rtl = rtlVotes > ltrVotes;

  // 半ページを読む順に並べ、読めた番号を入れる。
  final slots = <({RefBookLocation at, int? value})>[];
  for (final r in reads) {
    int? at(int side) => switch (side) {
          RefBookLocation.left => r.numbers.left,
          RefBookLocation.right => r.numbers.right,
          _ => r.numbers.whole,
        };
    final sides = r.spread
        ? (rtl
            ? [RefBookLocation.right, RefBookLocation.left]
            : [RefBookLocation.left, RefBookLocation.right])
        : [RefBookLocation.whole];
    for (final s in sides) {
      slots.add((at: RefBookLocation(r.pdfPage, s), value: at(s)));
    }
  }

  final values = [for (final s in slots) s.value];
  final estimated = List<bool>.filled(slots.length, false);
  var i = 0;
  while (i < slots.length) {
    if (values[i] != null) {
      i++;
      continue;
    }
    var j = i;
    while (j < slots.length && values[j] == null) {
      j++;
    }
    final run = j - i;
    final prev = i > 0 ? values[i - 1] : null;
    final next = j < slots.length ? values[j] : null;
    int? start;
    if (prev != null && next != null) {
      // 間に入る番号の数が、読めなかった半ページの数に足りるときだけ、前から数える。
      if (prev + run < next) start = prev + 1;
    } else if (prev != null) {
      start = prev + 1;
    } else if (next != null && next - run >= 1) {
      start = next - run;
    }
    if (start != null) {
      for (var k = 0; k < run; k++) {
        values[i + k] = start + k;
        estimated[i + k] = true;
      }
    }
    i = j;
  }

  return (
    entries: [
      for (var k = 0; k < slots.length; k++)
        if (values[k] != null)
          RefBookEntry(values[k]!, slots[k].at.pdfPage, slots[k].at.side,
              estimated: estimated[k]),
    ],
    rtl: rtl,
  );
}

/// 予備の対応: 本の [bookPage] ページ = PDFの [pdfPage] ページ目の [side]。
/// 読み取りがうまくいかない本のために、手で1組入れる(以降は、そこから半ページずつ数える)。
@immutable
class RefBookAnchor {
  const RefBookAnchor(this.bookPage, this.pdfPage, [this.side = 0]);

  factory RefBookAnchor.fromMap(Map<dynamic, dynamic> m) => RefBookAnchor(
        (m['book'] as num?)?.toInt() ?? 1,
        (m['pdf'] as num?)?.toInt() ?? 1,
        (m['side'] as num?)?.toInt() ?? 0,
      );

  final int bookPage;
  final int pdfPage;
  final int side;

  Map<String, dynamic> toMap() =>
      {'book': bookPage, 'pdf': pdfPage, if (side != 0) 'side': side};

  @override
  bool operator ==(Object other) =>
      other is RefBookAnchor &&
      other.bookPage == bookPage &&
      other.pdfPage == pdfPage &&
      other.side == side;

  @override
  int get hashCode => Object.hash(bookPage, pdfPage, side);
}

/// 登録した参考書1冊。[noteId] は、PDFを取り込んだノート。
@immutable
class RefBook {
  const RefBook({
    required this.id,
    required this.name,
    required this.noteId,
    this.splitPercent = 50,
    this.rtl = false,
    this.entries = const [],
    this.anchors = const [],
  });

  factory RefBook.fromMap(Map<dynamic, dynamic> m) => RefBook(
        id: m['id'] as String? ?? '',
        name: m['name'] as String? ?? '',
        noteId: m['noteId'] as String? ?? '',
        splitPercent: (m['split'] as num?)?.toDouble() ?? 50,
        rtl: m['rtl'] == true,
        entries: [
          for (final e in (m['entries'] as List? ?? const []))
            if (e is List && e.length >= 3) RefBookEntry.fromList(e),
        ],
        anchors: [
          for (final a in (m['anchors'] as List? ?? const []))
            if (a is Map) RefBookAnchor.fromMap(a),
        ],
      );

  final String id;
  final String name;
  final String noteId;

  /// 見開きの左右を分ける位置(ページの左から何%か)。
  final double splitPercent;

  /// 右開き(縦書き)の本か。見開きでは右のページが先。
  final bool rtl;

  /// ページ番号の読み取りでつくった対応表と、手で直した行。
  final List<RefBookEntry> entries;

  /// 予備の対応(読み取りがうまくいかない本用)。
  final List<RefBookAnchor> anchors;

  double get split => splitPercent / 100;

  bool get hasTable => entries.any((e) => !e.manual);

  RefBook copyWith({
    String? name,
    String? noteId,
    double? splitPercent,
    bool? rtl,
    List<RefBookEntry>? entries,
    List<RefBookAnchor>? anchors,
  }) =>
      RefBook(
        id: id,
        name: name ?? this.name,
        noteId: noteId ?? this.noteId,
        splitPercent: splitPercent ?? this.splitPercent,
        rtl: rtl ?? this.rtl,
        entries: entries ?? this.entries,
        anchors: anchors ?? this.anchors,
      );

  /// 本の [bookPage] ページがある場所。手で直した行、読み取りの対応表、予備の対応の順に使う。
  /// 無ければ null(抜けているページ・PDFにないページ)。[spreads] はPDFの各ページが見開きか。
  RefBookLocation? locate(int bookPage, List<bool> spreads) {
    for (final e in entries) {
      if (e.manual && e.bookPage == bookPage) return _inRange(e.location, spreads);
    }
    final auto = [for (final e in entries) if (!e.manual) e];
    for (final e in auto) {
      if (e.bookPage == bookPage) return _inRange(e.location, spreads);
    }
    if (auto.isNotEmpty) {
      final nums = auto.map((e) => e.bookPage);
      final lo = nums.reduce((a, b) => a < b ? a : b);
      final hi = nums.reduce((a, b) => a > b ? a : b);
      // 表の範囲の中で見つからない=抜けているページ。
      if (bookPage >= lo && bookPage <= hi) return null;
    }
    return _fromAnchors(bookPage, spreads);
  }

  /// 本の [bookPage] ページは、対応表の範囲の中で抜けているページか。
  bool isGap(int bookPage, List<bool> spreads) {
    if (entries.any((e) => e.bookPage == bookPage && e.manual)) return false;
    final auto = [for (final e in entries) if (!e.manual) e];
    if (auto.isEmpty) return false;
    if (auto.any((e) => e.bookPage == bookPage)) return false;
    final nums = auto.map((e) => e.bookPage);
    final lo = nums.reduce((a, b) => a < b ? a : b);
    final hi = nums.reduce((a, b) => a > b ? a : b);
    return bookPage >= lo && bookPage <= hi;
  }

  RefBookLocation? _inRange(RefBookLocation l, List<bool> spreads) =>
      l.pdfPage >= 1 && l.pdfPage <= spreads.length ? l : null;

  RefBookLocation? _fromAnchors(int bookPage, List<bool> spreads) {
    if (anchors.isEmpty) return null;
    final seq = halfSequence(spreads, rtl: rtl);
    final sorted = [...anchors]
      ..sort((a, b) => a.bookPage.compareTo(b.bookPage));
    var use = sorted.first;
    for (final a in sorted) {
      if (a.bookPage <= bookPage) use = a;
    }
    final start = seq.indexWhere((l) =>
        l.pdfPage == use.pdfPage && (use.side == 0 || l.side == use.side));
    if (start < 0) return null;
    final index = start + (bookPage - use.bookPage);
    return index >= 0 && index < seq.length ? seq[index] : null;
  }

  /// [from] から半ページ [delta] 動かした場所(範囲の外は null)。
  RefBookLocation? shifted(
      RefBookLocation from, int delta, List<bool> spreads) {
    final seq = halfSequence(spreads, rtl: rtl);
    final i = seq.indexOf(from);
    if (i < 0) return null;
    final k = i + delta;
    return k >= 0 && k < seq.length ? seq[k] : null;
  }

  /// 本の [bookPage] ページを [at] に直した(手で直した行を置き換える)。
  List<RefBookEntry> withManual(int bookPage, RefBookLocation at) => [
        for (final e in entries)
          if (!(e.manual && e.bookPage == bookPage)) e,
        RefBookEntry(bookPage, at.pdfPage, at.side, manual: true),
      ]..sort((a, b) => a.bookPage.compareTo(b.bookPage));

  Map<String, dynamic> toMap() => {
        'id': id,
        'name': name,
        'noteId': noteId,
        'split': splitPercent,
        if (rtl) 'rtl': true,
        'entries': [for (final e in entries) e.toList()],
        'anchors': [for (final a in anchors) a.toMap()],
      };
}

/// ページ画像の文字認識(Vision)から、行の文字と位置を取り出す。読めない端末・画像は null。
class RefBookOcr {
  RefBookOcr._();

  static const _channel = MethodChannel('study_app/live_text');

  static bool get isAvailable =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.iOS ||
          defaultTargetPlatform == TargetPlatform.macOS);

  static Future<List<OcrBox>?> recognize(Uint8List image) async {
    if (!isAvailable) return null;
    try {
      final raw = await _channel.invokeListMethod<Object?>('recognizeLayout', {
        'image': image,
        'languages': PageTextLayoutService.recognitionLanguages,
        'lite': true,
      });
      return raw == null ? null : parse(raw);
    } on MissingPluginException {
      return null;
    } on PlatformException catch (error) {
      debugPrint('RefBook OCR failed: $error');
      return null;
    }
  }

  @visibleForTesting
  static List<OcrBox> parse(List<Object?> raw) => [
        for (final item in raw)
          if (item is Map &&
              item['text'] is String &&
              item['box'] is List &&
              (item['box'] as List).length >= 4)
            OcrBox(
              item['text'] as String,
              left: ((item['box'] as List)[0] as num).toDouble(),
              top: ((item['box'] as List)[1] as num).toDouble(),
              width: ((item['box'] as List)[2] as num).toDouble(),
              height: ((item['box'] as List)[3] as num).toDouble(),
            ),
      ];
}

/// 見開きの画像から、左か右の半分だけを切り取る(PNG)。[side] が 0(全体)ならそのまま返す。
Future<Uint8List> cropRefBookHalf(Uint8List png,
    {required int side, double split = 0.5}) async {
  if (side == RefBookLocation.whole) return png;
  final codec = await ui.instantiateImageCodec(png);
  final frame = await codec.getNextFrame();
  final image = frame.image;
  try {
    final w = image.width.toDouble();
    final cut = (w * split).roundToDouble();
    final src = side == RefBookLocation.left
        ? ui.Rect.fromLTWH(0, 0, cut, image.height.toDouble())
        : ui.Rect.fromLTWH(cut, 0, w - cut, image.height.toDouble());
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    canvas.drawImageRect(image, src,
        ui.Rect.fromLTWH(0, 0, src.width, src.height), ui.Paint());
    final out = await recorder
        .endRecording()
        .toImage(src.width.round(), src.height.round());
    try {
      final data = await out.toByteData(format: ui.ImageByteFormat.png);
      return data!.buffer.asUint8List();
    } finally {
      out.dispose();
    }
  } finally {
    image.dispose();
  }
}

/// 対応表づくりの進み具合。
class RefBookProgress {
  RefBookProgress(this.total);
  int done = 0;
  final int total;

  /// 電池の節約などで途中で止めたとき true。
  bool paused = false;
  bool failed = false;
}

/// 登録した参考書の一覧。設定の保存場所に置き、kv `refBooks` で家のサーバー経由ですべての端末にそろえる
/// (対応表・手で直した行も同じ値に入る)。最後に使った参考書は、端末ごと(同期しない)。
class RefBooks extends ChangeNotifier {
  RefBooks();

  static final instance = RefBooks();

  static const _key = 'refBooks';
  static const _lastKey = 'refBookLast';

  HomeSyncEngine? _engine;

  /// 設定の保存場所が開いていないとき(テストなど)の置き場。
  Map<String, dynamic>? _memory;
  String? _memoryLast;

  /// 対応表をつくっている本(id)の進み具合。
  final Map<String, RefBookProgress> progress = {};

  static Box<dynamic>? get _box => AppBoxes.maybe('settings');

  Map<String, dynamic>? get _raw {
    final stored = _box?.get(_key);
    if (stored is Map) return Map<String, dynamic>.from(stored);
    return _memory;
  }

  void attach(HomeSyncEngine engine) {
    if (_engine != null) return;
    _engine = engine;
    engine.onKv(_key, (id, value, record) async {
      if (id.isNotEmpty) return;
      final mine = _raw?['updated'] as String? ?? '';
      final theirs = value?['updated'] as String? ?? '';
      if (value != null && theirs.compareTo(mine) <= 0) return;
      final next = value ?? {'books': const [], 'updated': theirs};
      _memory = next;
      await _box?.put(_key, next);
      notifyListeners();
    });
  }

  List<RefBook> get books {
    final list = _raw?['books'];
    return [
      if (list is List)
        for (final b in list)
          if (b is Map) RefBook.fromMap(b),
    ];
  }

  RefBook? byId(String? id) {
    for (final b in books) {
      if (b.id == id) return b;
    }
    return null;
  }

  void _save(List<RefBook> books) {
    final value = {
      'books': [for (final b in books) b.toMap()],
      'updated': DateTime.now().toUtc().toIso8601String(),
    };
    _memory = value;
    unawaited(_box?.put(_key, value));
    unawaited(_engine?.putKv(_key, value));
    notifyListeners();
  }

  /// 同じ id があれば置き換え、なければ末尾に足す。
  void upsert(RefBook book) {
    final current = books;
    final exists = current.any((b) => b.id == book.id);
    _save(exists
        ? [for (final b in current) b.id == book.id ? book : b]
        : [...current, book]);
  }

  void remove(String id) => _save([
        for (final b in books)
          if (b.id != id) b
      ]);

  static String newId() =>
      DateTime.now().microsecondsSinceEpoch.toRadixString(36);

  /// 最後に貼った参考書の id。
  String? get lastUsedId {
    final v = _box?.get(_lastKey);
    return v is String ? v : _memoryLast;
  }

  set lastUsedId(String? id) {
    _memoryLast = id;
    unawaited(id == null ? _box?.delete(_lastKey) : _box?.put(_lastKey, id));
  }

  /// PDFの各ページのページ番号を読み、対応表をつくって保存する(裏で1ページずつ)。
  /// 手で直した行は残す。ペンが触れている間([isBusy])は待ち、電池の節約中は止める。
  Future<void> buildTable(
    RefBook book,
    StudyDocument doc, {
    required Future<Uint8List?> Function(String imageKey) loadImage,
    Future<List<OcrBox>?> Function(Uint8List image)? ocr,
    bool Function()? isBusy,
    Future<bool> Function()? powerDeferred,
    Duration gap = const Duration(milliseconds: 200),
  }) async {
    final running = progress[book.id];
    if (running != null && !running.paused && !running.failed) return;
    final p = progress[book.id] = RefBookProgress(doc.pages.length);
    notifyListeners();
    final read = ocr ?? RefBookOcr.recognize;
    final reads = <PageRead>[];
    try {
      for (var i = 0; i < doc.pages.length; i++) {
        if (await (powerDeferred ?? PowerSaver.instance.shouldDefer)()) {
          p.paused = true;
          notifyListeners();
          return;
        }
        while (isBusy?.call() ?? false) {
          await Future<void>.delayed(const Duration(milliseconds: 300));
        }
        final page = doc.pages[i];
        final spread = pageIsSpread(page.imageWidth, page.imageHeight);
        List<OcrBox>? boxes;
        try {
          final bytes = await loadImage(page.imageKey);
          if (bytes != null) boxes = await read(bytes);
        } catch (e) {
          debugPrint('RefBook page read failed: $e');
        }
        reads.add(PageRead(
            i + 1,
            spread,
            boxes == null
                ? const PageNumbers()
                : detectPageNumbers(boxes, spread: spread, split: book.split)));
        p.done = i + 1;
        notifyListeners();
        await Future<void>.delayed(gap);
      }
      final built = buildRefBookTable(reads);
      // 読んでいる間に直された内容を失わないよう、最新の本に反映する。
      final latest = byId(book.id) ?? book;
      upsert(latest.copyWith(
        rtl: built.rtl,
        entries: [
          for (final e in latest.entries)
            if (e.manual) e,
          ...built.entries,
        ]..sort((a, b) => a.bookPage.compareTo(b.bookPage)),
      ));
      progress.remove(book.id);
      notifyListeners();
    } catch (e) {
      debugPrint('RefBook table failed: $e');
      p.failed = true;
      notifyListeners();
    }
  }
}
