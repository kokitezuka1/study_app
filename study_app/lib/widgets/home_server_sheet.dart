import 'package:flutter/material.dart';

import 'package:provider/provider.dart';

import '../data/home_server.dart';
import '../data/repository.dart';
import '../data/secretary_service.dart';
import 'apple_design.dart';

/// 自宅サーバー(AI中継・同期)の接続設定。
class HomeServerSheet extends StatefulWidget {
  const HomeServerSheet({super.key});

  static Future<bool?> show(BuildContext context) => showModalBottomSheet<bool>(
        context: context,
        isScrollControlled: true,
        showDragHandle: true,
        builder: (_) => const HomeServerSheet(),
      );

  @override
  State<HomeServerSheet> createState() => _HomeServerSheetState();
}

class _HomeServerSheetState extends State<HomeServerSheet> {
  late final HomeServerConfig _initial = HomeServerConfig.load();
  late final _url = TextEditingController(text: _initial.baseUrl);
  late final _token = TextEditingController(text: _initial.aiToken);
  late final _pem = TextEditingController(text: _initial.rootCertificatePem);
  bool _testing = false;
  bool _showToken = false;
  String? _result;
  bool _ok = false;

  @override
  void dispose() {
    _url.dispose();
    _token.dispose();
    _pem.dispose();
    super.dispose();
  }

  HomeServerConfig get _config => HomeServerConfig(
        baseUrl: _url.text.trim(),
        aiToken: _token.text.trim(),
        rootCertificatePem: _pem.text.trim(),
      );

  Future<void> _test() async {
    setState(() {
      _testing = true;
      _result = null;
    });
    try {
      final json = await HomeServerClient(_config).getJson('/ai/health');
      final authorized = json['authorized'] == true;
      if (!mounted) return;
      setState(() {
        _ok = authorized;
        _result = authorized
            ? '接続できました(モデル: ${json['model'] ?? '不明'})'
            : 'サーバーにはつながりましたが、合言葉が違います';
      });
    } on HomeServerException catch (error) {
      if (!mounted) return;
      setState(() {
        _ok = false;
        _result = error.message;
      });
    } catch (error) {
      // 通信の失敗(タイムアウト・証明書・DNSなど)も、画面に出す。
      if (!mounted) return;
      setState(() {
        _ok = false;
        _result = '接続できませんでした: $error';
      });
    } finally {
      if (mounted) setState(() => _testing = false);
    }
  }

  Future<void> _save() async {
    StudyRepository? repo;
    try {
      repo = context.read<StudyRepository>();
    } on ProviderNotFoundException {
      repo = null;
    }
    await _config.save();
    // 再起動を待たず、新しいURL・合言葉で同期と秘書をつなぎ直す。
    try {
      await repo?.homeSync.reconfigure();
      SecretaryService.instance.bindApi(repo?.homeSync.api);
    } catch (_) {}
    if (mounted) Navigator.pop(context, true);
  }

  Widget _syncStatus(BuildContext context) {
    final StudyRepository repo;
    try {
      repo = context.read<StudyRepository>();
    } on ProviderNotFoundException {
      return const SizedBox.shrink();
    }
    final sync = repo.homeSync;
    return AnimatedBuilder(
      animation: sync,
      builder: (context, _) {
        final last = sync.lastSyncAt;
        final pending = sync.pendingPushCount;
        final base = !sync.enabled
            ? '同期は使えません(サーバーの設定がありません)'
            : sync.busy
                ? '同期しています…'
                : sync.lastError ??
                    (last == null
                        ? 'まだ同期していません'
                        : '最終同期 ${last.hour}:${last.minute.toString().padLeft(2, '0')}'
                            ':${last.second.toString().padLeft(2, '0')}');
        // まだ送れていないノートの数(うまく送れないノートがあれば、その数も)。
        final errors = sync.pushErrors.length;
        final status = !sync.enabled || pending == 0
            ? base
            : '$base ・ 未送信 $pending件${errors > 0 ? '(うち送信失敗 $errors件)' : ''}';
        final ok = sync.enabled && sync.lastError == null;
        return Container(
          padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
          decoration: BoxDecoration(
            color: AppleDesign.label(context).withValues(alpha: 0.05),
            borderRadius: BorderRadius.circular(AppleDesign.radius2xl),
            border: Border.all(color: AppleDesign.hairline(context)),
          ),
          child: Row(
            children: [
              Icon(
                ok ? Icons.cloud_done_outlined : Icons.cloud_off_outlined,
                color: ok ? AppleDesign.green : AppleDesign.orange,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('デバイス間の同期',
                        style: TextStyle(fontWeight: FontWeight.w600)),
                    Text(status, style: AppleDesign.caption(context)),
                  ],
                ),
              ),
              TextButton(
                onPressed:
                    sync.enabled && !sync.busy ? () => sync.syncNow() : null,
                child: const Text('今すぐ同期'),
              ),
            ],
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final bottom = MediaQuery.viewInsetsOf(context).bottom;
    return Padding(
      padding: EdgeInsets.fromLTRB(20, 0, 20, 20 + bottom),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('自宅サーバー', style: AppleDesign.heading(context)),
            const SizedBox(height: 4),
            Text(
              'デバイス間の同期とAI(Claude)は、自宅サーバーで動いています。'
              '自宅のWi-FiかWireGuardにつないで使います。',
              style: AppleDesign.caption(context),
            ),
            const SizedBox(height: 16),
            _syncStatus(context),
            const SizedBox(height: 16),
            TextField(
              controller: _url,
              keyboardType: TextInputType.url,
              autocorrect: false,
              decoration: const InputDecoration(
                labelText: 'サーバーのURL',
                hintText: 'https://192.168.11.22:3212',
                helperText: '家のLANとWireGuardは、つながる方を自動で使います',
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _token,
              obscureText: !_showToken,
              autocorrect: false,
              enableSuggestions: false,
              decoration: InputDecoration(
                labelText: 'AIの合言葉',
                helperText:
                    'サーバーの ~/.config/printnote-ai.env の AI_BRIDGE_TOKEN',
                suffixIcon: IconButton(
                  tooltip: _showToken ? '隠す' : '表示',
                  icon: Icon(_showToken
                      ? Icons.visibility_off_outlined
                      : Icons.visibility_outlined),
                  onPressed: () => setState(() => _showToken = !_showToken),
                ),
              ),
            ),
            const SizedBox(height: 12),
            ExpansionTile(
              tilePadding: EdgeInsets.zero,
              title: const Text('ルート証明書(任意)'),
              subtitle: Text(
                '端末に root.crt を入れていない場合だけ、中身を貼り付けます',
                style: AppleDesign.caption(context),
              ),
              children: [
                TextField(
                  controller: _pem,
                  minLines: 3,
                  maxLines: 8,
                  autocorrect: false,
                  style: const TextStyle(fontFamily: 'Menlo', fontSize: 11),
                  decoration: const InputDecoration(
                    hintText: '-----BEGIN CERTIFICATE-----\n…',
                  ),
                ),
              ],
            ),
            if (_result != null) ...[
              const SizedBox(height: 12),
              Row(
                children: [
                  Icon(
                    _ok ? Icons.check_circle : Icons.error_outline,
                    color: _ok ? const Color(0xFF34C759) : Colors.red,
                    size: 18,
                  ),
                  const SizedBox(width: 8),
                  Expanded(child: Text(_result!)),
                ],
              ),
            ],
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: _testing ? null : _test,
                    child: Text(_testing ? '確認中…' : '接続テスト'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: FilledButton(
                    onPressed: _save,
                    child: const Text('保存'),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
