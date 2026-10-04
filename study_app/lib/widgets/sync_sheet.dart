import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../data/sync_identity.dart';
import 'apple_design.dart';

/// 端末連携シート。
/// この端末のコードを表示し、別端末のコードを入力して同期先を切り替える。
/// 連携が成立したら Navigator に true を返す。
class SyncSheet extends StatefulWidget {
  const SyncSheet({super.key, required this.sync});

  final SyncIdentity sync;

  @override
  State<SyncSheet> createState() => _SyncSheetState();
}

class _SyncSheetState extends State<SyncSheet> {
  final _codeCtrl = TextEditingController();
  String? _error;
  bool _busy = false;

  @override
  void dispose() {
    _codeCtrl.dispose();
    super.dispose();
  }

  Future<void> _link() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    final ok = await widget.sync.linkTo(_codeCtrl.text);
    if (!mounted) return;
    if (ok) {
      Navigator.pop(context, true);
    } else {
      setState(() {
        _busy = false;
        _error = 'コードが正しくありません';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final keyboardInset = MediaQuery.viewInsetsOf(context).bottom;
    return SafeArea(
      top: false,
      child: AnimatedPadding(
        duration: Motion.fast,
        curve: Motion.enter,
        padding: EdgeInsets.only(bottom: keyboardInset),
        child: SingleChildScrollView(
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          padding: const EdgeInsets.fromLTRB(20, 20, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('端末を連携', style: theme.textTheme.titleLarge),
              const SizedBox(height: 4),
              Text(
                'このコードを別の端末で入力すると、同じプリントを共有できます。パスワードは不要です。',
                style: theme.textTheme.bodyMedium
                    ?.copyWith(color: theme.colorScheme.outline),
              ),
              const SizedBox(height: 20),
              Text('この端末のコード', style: theme.textTheme.labelLarge),
              const SizedBox(height: 6),
              Container(
                width: double.infinity,
                padding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                decoration: BoxDecoration(
                  color: theme.colorScheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: SelectableText(
                        widget.sync.displayCode,
                        style: theme.textTheme.titleMedium?.copyWith(
                          letterSpacing: 1.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: 'コピー',
                      icon: const Icon(Icons.copy),
                      onPressed: () {
                        Clipboard.setData(ClipboardData(text: widget.sync.id));
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(content: Text('コードをコピーしました')),
                        );
                      },
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 24),
              Text('別の端末のコードを入力', style: theme.textTheme.labelLarge),
              const SizedBox(height: 6),
              TextField(
                controller: _codeCtrl,
                autocorrect: false,
                enableSuggestions: false,
                textCapitalization: TextCapitalization.characters,
                decoration: InputDecoration(
                  hintText: 'XXXX-XXXX-XXXX-XXXX-XXXX',
                  border: const OutlineInputBorder(),
                  errorText: _error,
                ),
                onSubmitted: (_) => _busy ? null : _link(),
              ),
              const SizedBox(height: 8),
              Text(
                '※ 連携すると、この端末の表示は連携先のデータに切り替わります。',
                style: theme.textTheme.bodySmall
                    ?.copyWith(color: theme.colorScheme.outline),
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  TextButton(
                    onPressed:
                        _busy ? null : () => Navigator.pop(context, false),
                    child: const Text('閉じる'),
                  ),
                  const Spacer(),
                  FilledButton(
                    onPressed: _busy ? null : _link,
                    child: _busy
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Text('このコードに連携'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
