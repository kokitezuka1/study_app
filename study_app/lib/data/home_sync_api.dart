import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'home_server.dart';

/// 自宅サーバーのPocketBase(同期用)への読み書き。
///
/// アカウントは使わず、合言葉のヘッダー(X-Printnote-Key)で保護している。
/// 行のIDはノートIDやページIDから決めるので、同じものは常に同じ行になる。
class HomeSyncApi {
  HomeSyncApi(this.client, this.key);

  final HomeServerClient client;
  final String key;

  Map<String, String> get _headers => {'X-Printnote-Key': key};

  /// PocketBaseの行ID(英小文字と数字15文字)。
  static String recordId(String name) =>
      sha1.convert(utf8.encode(name)).toString().substring(0, 15);

  Future<HomeResponse> _call(
    String method,
    String path, {
    Map<String, Object?>? json,
    List<int>? body,
    ContentType? contentType,
    Duration timeout = const Duration(seconds: 60),
  }) =>
      client.request(
        method,
        path,
        headers: _headers,
        body: json != null ? utf8.encode(jsonEncode(json)) : body,
        contentType: json != null ? ContentType.json : contentType,
        timeout: timeout,
        bearer: false,
      );

  static HomeServerException _error(String what, HomeResponse r) =>
      HomeServerException(
          '$what に失敗しました(${r.statusCode}): '
          '${r.json['message'] ?? r.json['error'] ?? ''}',
          statusCode: r.statusCode);

  Future<Map<String, dynamic>?> get(String collection, String id) async {
    final r = await _call('GET', '/api/collections/$collection/records/$id');
    if (r.statusCode == 404) return null;
    if (!r.ok) throw _error('読み込み', r);
    return r.json;
  }

  /// 行を書き込む(なければ作る)。
  Future<void> upsert(
      String collection, String id, Map<String, Object?> data) async {
    final path = '/api/collections/$collection/records';
    final patched = await _call('PATCH', '$path/$id', json: data);
    if (patched.ok) return;
    if (patched.statusCode != 404) throw _error('書き込み', patched);
    final created = await _call('POST', path, json: {'id': id, ...data});
    if (created.ok) return;
    // 同時に作られていたら、もう一度更新する。
    final retry = await _call('PATCH', '$path/$id', json: data);
    if (!retry.ok) throw _error('書き込み', created);
  }

  Future<void> delete(String collection, String id) async {
    final r = await _call('DELETE', '/api/collections/$collection/records/$id');
    if (!r.ok && r.statusCode != 404) throw _error('削除', r);
  }

  /// [since](更新時刻)・[sinceId] より後の行を、古い順に[perPage]件ずつ[onBatch]へ渡す。
  /// 位置(ページ番号)ではなく「更新時刻と id の組」で続きを取るので、途中で行が増えても
  /// 取りこぼさない。[onBatch]が終わるたびに呼び出し側が位置を保存できる。
  Future<void> pullSince(
    String collection, {
    String since = '',
    String sinceId = '',
    int perPage = 200,
    required Future<void> Function(List<Map<String, dynamic>> batch) onBatch,
  }) async {
    var cursor = since, cursorId = sinceId;
    while (true) {
      final String filter;
      if (cursor.isEmpty) {
        filter = '';
      } else if (cursorId.isEmpty) {
        filter = 'updated > "$cursor"';
      } else {
        filter =
            '(updated > "$cursor" || (updated = "$cursor" && id > "$cursorId"))';
      }
      final query = [
        'page=1',
        'perPage=$perPage',
        'sort=updated,id',
        'skipTotal=1',
        if (filter.isNotEmpty) 'filter=${Uri.encodeQueryComponent(filter)}',
      ].join('&');
      final r = await _call(
          'GET', '/api/collections/$collection/records?$query',
          timeout: const Duration(minutes: 3));
      if (!r.ok) throw _error('一覧の取得', r);
      final batch = (r.json['items'] as List? ?? const [])
          .whereType<Map>()
          .map((e) => e.cast<String, dynamic>())
          .toList();
      if (batch.isEmpty) return;
      await onBatch(batch);
      cursor = batch.last['updated'] as String? ?? cursor;
      cursorId = batch.last['id'] as String? ?? '';
      if (batch.length < perPage) return;
    }
  }

  /// コレクションの全行の id(画像の置き場の確認など、中身が要らないとき)。
  Future<Set<String>> listIds(String collection) async {
    final ids = <String>{};
    for (var page = 1;; page++) {
      final r = await _call(
          'GET',
          '/api/collections/$collection/records?page=$page&perPage=500'
              '&sort=id&skipTotal=1&fields=id');
      if (!r.ok) throw _error('一覧の取得', r);
      final items = (r.json['items'] as List? ?? const []).whereType<Map>();
      var n = 0;
      for (final e in items) {
        ids.add('${e['id']}');
        n++;
      }
      if (n < 500) return ids;
    }
  }

  /// 条件に合う行(最大[limit]件)。
  Future<List<Map<String, dynamic>>> list(
    String collection, {
    String filter = '',
    String sort = '-updated',
    int limit = 200,
  }) async {
    final query = [
      'perPage=$limit',
      'sort=${Uri.encodeQueryComponent(sort)}',
      'skipTotal=1',
      if (filter.isNotEmpty) 'filter=${Uri.encodeQueryComponent(filter)}',
    ].join('&');
    final r = await _call('GET', '/api/collections/$collection/records?$query');
    if (!r.ok) throw _error('一覧の取得', r);
    return (r.json['items'] as List? ?? const [])
        .whereType<Map>()
        .map((e) => e.cast<String, dynamic>())
        .toList();
  }

  /// 既にある行の一部の列だけを書き換える。
  Future<Map<String, dynamic>> patch(
      String collection, String id, Map<String, Object?> data) async {
    final r = await _call('PATCH', '/api/collections/$collection/records/$id',
        json: data);
    if (!r.ok) throw _error('書き込み', r);
    return r.json;
  }

  /// 画像などのファイルを置く。すでにあれば何もしない。
  Future<void> uploadBlob(String blobKey, Uint8List bytes) async {
    final id = recordId('b:$blobKey');
    if (await get('blobs', id) != null) return;
    final boundary = 'printnote${Random().nextInt(1 << 32)}';
    final body = BytesBuilder(copy: false);
    void field(String name, String value) {
      body.add(utf8.encode('--$boundary\r\n'
          'Content-Disposition: form-data; name="$name"\r\n\r\n$value\r\n'));
    }

    field('id', id);
    field('key', blobKey);
    body.add(utf8.encode('--$boundary\r\n'
        'Content-Disposition: form-data; name="file"; filename="$id.bin"\r\n'
        'Content-Type: application/octet-stream\r\n\r\n'));
    body.add(bytes);
    body.add(utf8.encode('\r\n--$boundary--\r\n'));
    final r = await _call(
      'POST',
      '/api/collections/blobs/records',
      body: body.takeBytes(),
      contentType: ContentType('multipart', 'form-data',
          parameters: {'boundary': boundary}),
      // 録音など大きなファイルは、遅い回線(VPN)でも送り切れるよう長く待つ。
      timeout: Duration(seconds: 180 + bytes.length ~/ (64 * 1024)),
    );
    if (r.ok) return;
    if (await get('blobs', id) != null) return;
    throw _error('ファイルの送信', r);
  }

  Future<Uint8List?> downloadBlob(String blobKey) async {
    final id = recordId('b:$blobKey');
    final record = await get('blobs', id);
    final file = record?['file'];
    if (file is! String || file.isEmpty) return null;
    final r = await _call('GET', '/api/files/blobs/$id/$file',
        timeout: const Duration(minutes: 15));
    if (!r.ok) throw _error('ファイルの取得', r);
    return r.bytes;
  }

  /// ファイルの取り出し口(`/api/files/blobs/<id>/<file>`)を、まとめて調べる(1回に80個まで)。
  /// サーバーに無いキーは結果に入らない。
  Future<Map<String, String>> blobFilePaths(List<String> blobKeys) async {
    final result = <String, String>{};
    for (var start = 0; start < blobKeys.length; start += 80) {
      final chunk = blobKeys.sublist(start, min(start + 80, blobKeys.length));
      final byId = {for (final k in chunk) recordId('b:$k'): k};
      final filter = '(${byId.keys.map((id) => "id='$id'").join('||')})';
      final r = await _call(
          'GET',
          '/api/collections/blobs/records?perPage=${byId.length}'
              '&skipTotal=1&fields=id,file'
              '&filter=${Uri.encodeQueryComponent(filter)}');
      if (!r.ok) throw _error('ファイルの一覧', r);
      final items = r.json['items'];
      if (items is! List) continue;
      for (final item in items) {
        if (item is! Map) continue;
        final id = item['id'];
        final file = item['file'];
        final key = byId[id];
        if (key == null || file is! String || file.isEmpty) continue;
        result[key] = '/api/files/blobs/$id/$file';
      }
    }
    return result;
  }

  /// サーバーのアドレスと、合言葉のヘッダー(裏でのダウンロードに渡す)。
  String get baseUrl => client.preferredBase;
  Map<String, String> get headers => _headers;

  Future<void> deleteBlob(String blobKey) =>
      delete('blobs', recordId('b:$blobKey'));
}

/// キーの順番や数値の書き方の違いに左右されない、JSONの指紋。
/// 内容の指紋(変わったかどうかの比較用)。キーの並び順と 1.0 / 1 の書き方の違いには影響されない。
///
/// 以前は文字列にしてSHA-1を取っていたため、点の多いページで1ページ数十ms、
/// 10ページで200ms以上かかり、保存・同期のたびに画面が止まっていた。
/// いまは値をそのまま64bitの値に混ぜるので、数ms。形式は `f1:` で始まる(旧形式は40桁)。
String jsonFingerprint(Object? value) {
  final hasher = _FingerprintHasher();
  hasher.add(value);
  return hasher.result();
}

class _FingerprintHasher {
  static const _mul = 0x1F3D5B79; // 奇数(32bitに収まる定数で、64bitの積を安定させる)
  static const _tagMap = 1, _tagList = 2, _tagInt = 3, _tagDouble = 4;
  static const _tagString = 5, _tagBool = 6, _tagNull = 7, _tagOther = 8;

  int _a = 0x2545F491;
  int _b = 0x4F6CDD1D;
  final ByteData _bytes = ByteData(8);

  void _step(int v) {
    _a = ((_a ^ v) * _mul + 0x9E3779B9) & 0xFFFFFFFFFFFFFFFF;
    _a ^= _a >>> 29;
    _b = ((_b + v) * 0x2C1B3C6D ^ (_b >>> 17)) & 0xFFFFFFFFFFFFFFFF;
  }

  void add(Object? value) {
    if (value is Map) {
      _step(_tagMap);
      final keys = value.keys.map((k) => k.toString()).toList()..sort();
      _step(keys.length);
      for (final k in keys) {
        _addString(k);
        add(value[k]);
      }
    } else if (value is List) {
      _step(_tagList);
      _step(value.length);
      for (var i = 0; i < value.length; i++) {
        add(value[i]);
      }
    } else if (value is int) {
      _step(_tagInt);
      _step(value);
    } else if (value is double) {
      if (value == value.truncateToDouble() && value.abs() < 1e15) {
        // 1.0 と 1 は同じ値として扱う。
        _step(_tagInt);
        _step(value.toInt());
      } else {
        _step(_tagDouble);
        _bytes.setFloat64(0, value);
        _step(_bytes.getInt64(0));
      }
    } else if (value is String) {
      _step(_tagString);
      _addString(value);
    } else if (value is bool) {
      _step(_tagBool);
      _step(value ? 1 : 0);
    } else if (value == null) {
      _step(_tagNull);
    } else {
      _step(_tagOther);
      _addString(value.toString());
    }
  }

  void _addString(String s) {
    _step(s.length);
    for (var i = 0; i < s.length; i++) {
      _step(s.codeUnitAt(i));
    }
  }

  String result() {
    String hex(int v) =>
        (v & 0xFFFFFFFF).toRadixString(16).padLeft(8, '0') +
        ((v >>> 32) & 0xFFFFFFFF).toRadixString(16).padLeft(8, '0');
    return 'f1:${hex(_a)}${hex(_b)}';
  }
}

String legacyJsonFingerprint(Object? value) {
  final out = StringBuffer();
  _writeCanonical(value, out);
  return sha1.convert(utf8.encode(out.toString())).toString();
}

/// 旧形式(SHA-1・40桁)の指紋。端末に保存済みの旧形式の指紋と比べるためだけに残す。
/// 点の多いページでは1ページ数十msかかるので、普段は使わない。
void _writeCanonical(Object? value, StringBuffer out) {
  if (value is Map) {
    final keys = value.keys.map((k) => k.toString()).toList()..sort();
    out.write('{');
    var first = true;
    for (final k in keys) {
      if (!first) out.write(',');
      first = false;
      out.write(jsonEncode(k));
      out.write(':');
      _writeCanonical(value[k], out);
    }
    out.write('}');
    return;
  }
  if (value is List) {
    out.write('[');
    for (var i = 0; i < value.length; i++) {
      if (i > 0) out.write(',');
      _writeCanonical(value[i], out);
    }
    out.write(']');
    return;
  }
  if (value is int) {
    out.write(value);
    return;
  }
  if (value is double) {
    if (value == value.truncateToDouble() && value.abs() < 1e15) {
      out.write(value.toInt());
      return;
    }
    if (value.isFinite) {
      // jsonEncode は有限の数を toString と同じ形で書く。
      out.write(value);
      return;
    }
  }
  out.write(jsonEncode(value));
}
