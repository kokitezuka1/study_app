import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

import 'home_server_secrets.dart';
import 'app_boxes.dart';

/// 自宅サーバーへの接続設定(端末ごとに保存する)。
@immutable
class HomeServerConfig {
  const HomeServerConfig({
    this.baseUrl = '',
    this.aiToken = '',
    this.rootCertificatePem = '',
  });

  /// 例: https://10.10.0.4:3212
  final String baseUrl;

  /// AI中継(ai-bridge)の合言葉。
  final String aiToken;

  /// Caddy の内部ルート証明書(root.crt)。端末に証明書を入れていない場合だけ使う。
  final String rootCertificatePem;

  bool get hasAi => baseUrl.isNotEmpty && aiToken.isNotEmpty;

  HomeServerConfig copyWith({
    String? baseUrl,
    String? aiToken,
    String? rootCertificatePem,
  }) =>
      HomeServerConfig(
        baseUrl: baseUrl ?? this.baseUrl,
        aiToken: aiToken ?? this.aiToken,
        rootCertificatePem: rootCertificatePem ?? this.rootCertificatePem,
      );

  Map<String, Object> toJson() => {
        'baseUrl': baseUrl,
        'aiToken': aiToken,
        'rootCertificatePem': rootCertificatePem,
      };

  factory HomeServerConfig.fromJson(Map<Object?, Object?> json) =>
      HomeServerConfig(
        baseUrl: json['baseUrl'] as String? ?? '',
        aiToken: json['aiToken'] as String? ?? '',
        rootCertificatePem: json['rootCertificatePem'] as String? ?? '',
      );

  static const _boxName = 'settings';
  static const _key = 'homeServer';

  /// 保存した設定。未入力の項目は、ビルド時に組み込んだ自宅サーバーの値を使う。
  static HomeServerConfig load() {
    final saved =
        AppBoxes.isOpen(_boxName) ? AppBoxes.box(_boxName).get(_key) : null;
    final config = saved is Map
        ? HomeServerConfig.fromJson(saved)
        : const HomeServerConfig();
    return config.copyWith(
      baseUrl: config.baseUrl.isEmpty ? homeServerDefaultUrl : null,
      aiToken: config.aiToken.isEmpty ? homeServerDefaultAiToken : null,
    );
  }

  Future<void> save() async {
    if (!AppBoxes.isOpen(_boxName)) return;
    await AppBoxes.box(_boxName).put(_key, toJson());
  }
}

class HomeServerException implements Exception {
  HomeServerException(this.message, {this.statusCode});

  final String message;
  final int? statusCode;

  @override
  String toString() => message;
}

/// 自宅サーバーへJSONで問い合わせる。自己署名(Caddyの内部CA)の証明書は、
/// 端末に入れたルート証明書か、設定に貼り付けたPEMで検証する。
class HomeServerClient {
  HomeServerClient(this.config);

  final HomeServerConfig config;

  HttpClient _client() {
    final context = SecurityContext(withTrustedRoots: true);
    // 自宅サーバー(Caddyの内部CA)のルート証明書は、アプリに組み込んである。
    final pems = {
      homeServerRootCertificate.trim(),
      config.rootCertificatePem.trim(),
    }..remove('');
    for (final pem in pems) {
      try {
        context.setTrustedCertificatesBytes(utf8.encode(pem));
      } on TlsException catch (error) {
        throw HomeServerException('ルート証明書を読み込めません: ${error.message}');
      }
    }
    return HttpClient(context: context)
      ..connectionTimeout = const Duration(seconds: 5);
  }

  /// 自宅サーバーのアドレスは2つ(家のLANとWireGuard)。設定したURLが
  /// つながらなければ、もう一方を試す。最後につながったURLを先に使う。
  static String? _lastWorkingBase;

  List<String> _bases() {
    String clean(String url) => url.trim().replaceAll(RegExp(r'/+$'), '');
    final configured = clean(config.baseUrl);
    if (configured.isEmpty) throw HomeServerException('サーバーのURLが未設定です');
    final known = [for (final url in homeServerUrls) clean(url)];
    final bases = <String>[configured];
    if (known.contains(configured)) {
      final last = _lastWorkingBase;
      if (last != null && known.contains(last)) bases.insert(0, last);
      bases.addAll(known);
    }
    return bases.toSet().toList();
  }

  /// いま使うサーバーのアドレス(最後につながったものを先に)。裏でのダウンロード用。
  String get preferredBase => _bases().first;

  /// サーバーの証明書を確かめるルート証明書(PEM)。裏でのダウンロード用。
  List<String> get rootCertificatePems => ({
        homeServerRootCertificate.trim(),
        config.rootCertificatePem.trim(),
      }..remove(''))
          .toList();

  Future<Map<String, dynamic>> getJson(
    String path, {
    Duration timeout = const Duration(seconds: 15),
  }) =>
      _send('GET', path, null, timeout);

  Future<Map<String, dynamic>> postJson(
    String path,
    Map<String, Object?> body, {
    Duration timeout = const Duration(seconds: 60),
  }) =>
      _send('POST', path, body, timeout);

  Future<Map<String, dynamic>> _send(
    String method,
    String path,
    Map<String, Object?>? body,
    Duration timeout,
  ) async {
    final response = await request(
      method,
      path,
      body: body == null ? null : utf8.encode(jsonEncode(body)),
      contentType: body == null ? null : ContentType.json,
      timeout: timeout,
    );
    final json = response.json;
    if (response.statusCode >= 400) {
      throw HomeServerException(
        _describe(response.statusCode, json['error']?.toString()),
        statusCode: response.statusCode,
      );
    }
    return json;
  }

  /// 汎用の問い合わせ。4xx/5xxでも例外にせず、そのまま返す
  /// (つながらない・証明書・時間切れのときだけ [HomeServerException])。
  Future<HomeResponse> request(
    String method,
    String path, {
    Map<String, String> headers = const {},
    List<int>? body,
    ContentType? contentType,
    Duration timeout = const Duration(seconds: 30),
    bool bearer = true,
  }) async {
    final bases = _bases();
    for (var i = 0; i < bases.length; i++) {
      try {
        final response = await _requestTo(bases[i], method, path,
            headers: headers,
            body: body,
            contentType: contentType,
            timeout: timeout,
            bearer: bearer);
        _lastWorkingBase = bases[i];
        return response;
      } on _Unreachable catch (error) {
        if (i == bases.length - 1) {
          throw HomeServerException('サーバーにつながりません(${error.message})。'
              '自宅のWi-FiかWireGuardに接続しているか確認してください');
        }
      }
    }
    throw HomeServerException('サーバーのURLが未設定です');
  }

  /// Server-Sent Events を受け取る POST(AIの回答を書かれていく途中から受け取る)。
  /// 届いた `data:` の JSON ごとに [onEvent] を呼ぶ。サーバーがストリームでなく
  /// JSON で答えたとき(409 など)は、その状態コードと中身を返す。
  Future<HomeResponse> postStream(
    String path,
    Map<String, Object?> body, {
    required void Function(Map<String, dynamic> event) onEvent,
    Duration timeout = const Duration(minutes: 5),
  }) async {
    final bases = _bases();
    final bytes = utf8.encode(jsonEncode(body));
    for (var i = 0; i < bases.length; i++) {
      final client = _client();
      try {
        final request = await client
            .openUrl('POST', Uri.parse('${bases[i]}$path'))
            .timeout(const Duration(seconds: 6), onTimeout: () {
          throw _Unreachable('${bases[i]} に接続できません');
        });
        if (config.aiToken.isNotEmpty) {
          request.headers.set(HttpHeaders.authorizationHeader,
              'Bearer ${config.aiToken.trim()}');
        }
        request.headers.contentType = ContentType.json;
        request.headers.set(HttpHeaders.acceptHeader, 'text/event-stream');
        request.contentLength = bytes.length;
        request.add(bytes);
        final response = await request.close().timeout(timeout);
        _lastWorkingBase = bases[i];
        final type = response.headers.contentType?.mimeType ?? '';
        if (type != 'text/event-stream') {
          final builder = BytesBuilder(copy: false);
          await response.forEach(builder.add).timeout(timeout);
          return HomeResponse(response.statusCode, builder.takeBytes());
        }
        await response
            .cast<List<int>>()
            .transform(utf8.decoder)
            .transform(const LineSplitter())
            .timeout(timeout)
            .forEach((line) {
          if (!line.startsWith('data:')) return;
          try {
            final event = jsonDecode(line.substring(5).trim());
            if (event is Map) onEvent(event.cast<String, dynamic>());
          } on FormatException {
            // 途中で切れた行は飛ばす。
          }
        });
        return HomeResponse(response.statusCode, Uint8List(0));
      } on HandshakeException {
        throw HomeServerException(
            'サーバーの証明書を確認できません。ルート証明書を端末に入れるか、設定に貼り付けてください');
      } on _Unreachable catch (error) {
        if (i == bases.length - 1) {
          throw HomeServerException('サーバーにつながりません(${error.message})。'
              '自宅のWi-FiかWireGuardに接続しているか確認してください');
        }
      } on SocketException catch (error) {
        if (i == bases.length - 1) {
          throw HomeServerException('サーバーにつながりません(${error.message})');
        }
      } on TimeoutException {
        throw HomeServerException('サーバーの応答がありませんでした');
      } finally {
        client.close(force: true);
      }
    }
    throw HomeServerException('サーバーのURLが未設定です');
  }

  Future<HomeResponse> _requestTo(
    String base,
    String method,
    String path, {
    required Map<String, String> headers,
    required List<int>? body,
    required ContentType? contentType,
    required Duration timeout,
    required bool bearer,
  }) async {
    final client = _client();
    try {
      final request = await client
          .openUrl(method, Uri.parse('$base$path'))
          .timeout(const Duration(seconds: 6), onTimeout: () {
        throw _Unreachable('$base に接続できません');
      });
      if (bearer && config.aiToken.isNotEmpty) {
        request.headers.set(
            HttpHeaders.authorizationHeader, 'Bearer ${config.aiToken.trim()}');
      }
      headers.forEach(request.headers.set);
      if (body != null) {
        if (contentType != null) request.headers.contentType = contentType;
        request.contentLength = body.length;
        request.add(body);
      }
      final response = await request.close().timeout(timeout);
      final builder = BytesBuilder(copy: false);
      await response.forEach(builder.add).timeout(timeout);
      return HomeResponse(response.statusCode, builder.takeBytes());
    } on HandshakeException {
      throw HomeServerException('サーバーの証明書を確認できません。ルート証明書を端末に入れるか、設定に貼り付けてください');
    } on SocketException catch (error) {
      throw _Unreachable(error.message);
    } on HttpException catch (error) {
      throw _Unreachable(error.message);
    } on TimeoutException {
      throw HomeServerException('サーバーの応答がありませんでした');
    } finally {
      client.close(force: true);
    }
  }

  static String _describe(int status, String? error) => switch (status) {
        401 => '合言葉が違います',
        503 => 'サーバーが別の提案を処理中です。少し待ってからもう一度試してください',
        504 => 'Claudeの応答が時間内に返りませんでした',
        _ => 'サーバーエラー($status)${error == null ? '' : ': $error'}',
      };
}

/// [HomeServerClient.request] の結果。
class HomeResponse {
  HomeResponse(this.statusCode, this.bytes);

  final int statusCode;
  final Uint8List bytes;

  bool get ok => statusCode >= 200 && statusCode < 300;

  Map<String, dynamic> get json {
    try {
      final decoded = jsonDecode(utf8.decode(bytes));
      return decoded is Map
          ? decoded.cast<String, dynamic>()
          : {'data': decoded};
    } on Object {
      return {'error': utf8.decode(bytes, allowMalformed: true)};
    }
  }
}

/// 接続そのものができなかった(別のアドレスを試す価値がある)。
class _Unreachable implements Exception {
  _Unreachable(this.message);

  final String message;
}
