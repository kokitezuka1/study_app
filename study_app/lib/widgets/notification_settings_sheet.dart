import 'package:flutter/material.dart';

import '../data/notification_service.dart';

/// 「今日の復習」リマインダー通知のON/OFF・時刻を設定するシート。
class NotificationSettingsSheet extends StatefulWidget {
  const NotificationSettingsSheet({super.key, required this.service});

  final NotificationService service;

  @override
  State<NotificationSettingsSheet> createState() =>
      _NotificationSettingsSheetState();
}

class _NotificationSettingsSheetState
    extends State<NotificationSettingsSheet> {
  late bool _enabled;
  late TimeOfDay _time;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _enabled = widget.service.enabled;
    _time = TimeOfDay(hour: widget.service.hour, minute: widget.service.minute);
  }

  Future<void> _pickTime() async {
    final picked = await showTimePicker(context: context, initialTime: _time);
    if (picked != null) setState(() => _time = picked);
  }

  Future<void> _save() async {
    setState(() => _saving = true);
    final ok = await widget.service.updateSettings(
      enabled: _enabled,
      hour: _time.hour,
      minute: _time.minute,
    );
    if (!mounted) return;
    setState(() => _saving = false);
    if (!ok) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('通知の権限が許可されていません。システム設定を確認してください')),
      );
      setState(() => _enabled = false);
      return;
    }
    Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('復習リマインダー通知', style: theme.textTheme.titleLarge),
            const SizedBox(height: 8),
            Text(
              '毎日決まった時間に「今日の復習」をお知らせします。',
              style: theme.textTheme.bodyMedium
                  ?.copyWith(color: theme.colorScheme.outline),
            ),
            const SizedBox(height: 16),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('通知を有効にする'),
              value: _enabled,
              onChanged: (v) => setState(() => _enabled = v),
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              enabled: _enabled,
              leading: const Icon(Icons.schedule),
              title: const Text('通知する時刻'),
              trailing: Text(
                _time.format(context),
                style: theme.textTheme.titleMedium,
              ),
              onTap: _enabled ? _pickTime : null,
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('キャンセル'),
                ),
                const Spacer(),
                FilledButton(
                  onPressed: _saving ? null : _save,
                  child: _saving
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Text('保存'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
