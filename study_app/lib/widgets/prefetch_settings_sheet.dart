import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../data/note_prefetch.dart';
import '../data/repository.dart';

/// 「ノートを前もって保存」の設定(この端末だけ)。
/// Wi-Fi のときなどに、ノートのページ画像と文字の配置を先に手元へ入れておく。
class PrefetchSettingsSheet extends StatefulWidget {
  const PrefetchSettingsSheet({super.key});

  static Future<void> show(BuildContext context) => showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        showDragHandle: true,
        builder: (_) => const PrefetchSettingsSheet(),
      );

  @override
  State<PrefetchSettingsSheet> createState() => _PrefetchSettingsSheetState();
}

class _PrefetchSettingsSheetState extends State<PrefetchSettingsSheet> {
  late PrefetchMode _mode = PrefetchSettings.load();
  int? _bytes;
  int? _remaining;
  bool _clearing = false;
  String? _message;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    final repo = context.read<StudyRepository>();
    final bytes = await repo.localBlobBytes();
    final remaining = await repo.prefetchRemaining();
    if (!mounted) return;
    setState(() {
      _bytes = bytes;
      _remaining = remaining;
    });
  }

  void _select(PrefetchMode mode) {
    setState(() => _mode = mode);
    context.read<StudyRepository>().setPrefetchMode(mode);
  }

  Future<void> _clear() async {
    final repo = context.read<StudyRepository>();
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('手元の画像を消しますか?'),
        content: const Text('サーバーにあるものだけを消します(まだ送っていないものは消しません)。'
            '消した画像は、ノートを開くときにまた取ってきます。'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('やめる')),
          TextButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('消す')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _clearing = true);
    final removed = await repo.clearLocalBlobs();
    if (!mounted) return;
    setState(() {
      _clearing = false;
      _message = '$removed 件を消しました(アプリを開き直すまで、前もって保存は止めます)';
    });
    await _refresh();
  }

  @override
  Widget build(BuildContext context) {
    final size = _bytes == null ? '調べています…' : formatBytes(_bytes!);
    return SafeArea(
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(20, 0, 20, 4),
              child: Text('ノートを前もって保存',
                  style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
            ),
            const Padding(
              padding: EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Text('ノートのページ画像を先に手元へ入れておくと、外で開いても待たずに読めます。'
                  'この端末だけの設定です。'),
            ),
            RadioGroup<PrefetchMode>(
              groupValue: _mode,
              onChanged: (m) {
                if (m != null) _select(m);
              },
              child: Column(
                children: [
                  for (final mode in PrefetchMode.values)
                    RadioListTile<PrefetchMode>(
                      key: ValueKey('prefetch-${mode.id}'),
                      value: mode,
                      title: Text(mode.label),
                    ),
                ],
              ),
            ),
            ListTile(
              title: Text('手元に保存した量: $size'),
              subtitle: _remaining == null
                  ? null
                  : Text(_remaining == 0
                      ? 'すべて保存してあります'
                      : 'まだ保存していない画像: $_remaining 枚'),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Align(
                alignment: Alignment.centerLeft,
                child: OutlinedButton(
                  key: const ValueKey('prefetch-clear'),
                  onPressed: _clearing ? null : _clear,
                  child: const Text('手元の画像を消す'),
                ),
              ),
            ),
            if (_message != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
                child: Text(_message!),
              ),
          ],
        ),
      ),
    );
  }
}
