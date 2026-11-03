import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../data/home_server.dart';
import '../data/podcast_service.dart';
import 'apple_design.dart';
import 'glass_controls.dart';

/// 「Podcastを作る」: NotebookLMの音声概要の形式・長さ・範囲を選んで作り始める。
class PodcastSheet extends StatefulWidget {
  const PodcastSheet({
    super.key,
    required this.docId,
    required this.title,
    required this.pageCount,
    required this.currentPage,
    required this.loadPages,
  });

  final String docId;
  final String title;
  final int pageCount;
  final int currentPage;

  /// 対象のページ画像を読み込む(trueなら全ページ、falseなら今のページ)。
  final Future<List<Uint8List>> Function(bool allPages) loadPages;

  static Future<void> show(
    BuildContext context, {
    required String docId,
    required String title,
    required int pageCount,
    required int currentPage,
    required Future<List<Uint8List>> Function(bool allPages) loadPages,
  }) =>
      showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        showDragHandle: true,
        builder: (_) => PodcastSheet(
          docId: docId,
          title: title,
          pageCount: pageCount,
          currentPage: currentPage,
          loadPages: loadPages,
        ),
      );

  @override
  State<PodcastSheet> createState() => _PodcastSheetState();
}

class _PodcastSheetState extends State<PodcastSheet> {
  PodcastFormat _format = PodcastFormat.deepDive;
  PodcastLength _length = PodcastLength.standard;
  bool _allPages = true;
  final _instructions = TextEditingController();
  bool _starting = false;
  String? _error;

  @override
  void dispose() {
    _instructions.dispose();
    super.dispose();
  }

  Future<void> _start() async {
    setState(() {
      _starting = true;
      _error = null;
    });
    try {
      final pages = await widget.loadPages(_allPages);
      if (pages.isEmpty) throw HomeServerException('ページ画像を読み込めませんでした');
      await PodcastService.instance.start(
        docId: widget.docId,
        title: _allPages
            ? '${widget.title}(${_format.label})'
            : '${widget.title} ${widget.currentPage + 1}ページ(${_format.label})',
        pageImages: pages,
        pageIndex: widget.currentPage,
        format: _format,
        length: _length,
        instructions: _instructions.text.trim(),
      );
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    } finally {
      if (mounted) setState(() => _starting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final bottom = MediaQuery.viewInsetsOf(context).bottom;
    return AnimatedBuilder(
      animation: PodcastService.instance,
      builder: (context, _) {
        final jobs = PodcastService.instance.jobsFor(widget.docId).reversed;
        return Padding(
          padding: EdgeInsets.fromLTRB(20, 0, 20, 20 + bottom),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('Podcastを作る',
                    style: AppleDesign.heading(context).copyWith(fontSize: 20)),
                const SizedBox(height: 4),
                Text(
                  'ノートの内容をNotebookLMが2人の会話の音声にします。'
                  'できるまで数分〜十数分かかり、できあがると「録音の一覧」に入ります。',
                  style: AppleDesign.caption(context),
                ),
                const SizedBox(height: 16),
                Text('形式', style: AppleDesign.caption(context)),
                const SizedBox(height: 6),
                GlassSegmented<PodcastFormat>(
                  segments: [
                    for (final f in PodcastFormat.values) (f, f.label)
                  ],
                  selected: _format,
                  onChanged: (f) => setState(() => _format = f),
                ),
                const SizedBox(height: 12),
                Text('長さ', style: AppleDesign.caption(context)),
                const SizedBox(height: 6),
                GlassSegmented<PodcastLength>(
                  segments: [
                    for (final l in PodcastLength.values) (l, l.label)
                  ],
                  selected: _length,
                  onChanged: (l) => setState(() => _length = l),
                ),
                const SizedBox(height: 12),
                Text('範囲', style: AppleDesign.caption(context)),
                const SizedBox(height: 6),
                GlassSegmented<bool>(
                  segments: [
                    (true, 'すべてのページ(${widget.pageCount.clamp(0, 30)})'),
                    (false, '${widget.currentPage + 1}ページだけ'),
                  ],
                  selected: _allPages,
                  onChanged: (v) => setState(() => _allPages = v),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _instructions,
                  maxLines: 2,
                  decoration: const InputDecoration(
                    labelText: '話してほしいこと(任意)',
                    hintText: '例: テスト前の確認として、年号と人物を中心に',
                  ),
                ),
                if (_error != null) ...[
                  const SizedBox(height: 10),
                  Text(_error!, style: const TextStyle(color: Colors.red)),
                ],
                const SizedBox(height: 14),
                FilledButton.icon(
                  onPressed: _starting ? null : _start,
                  icon: _starting
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(LucideIcons.podcast300),
                  label: Text(_starting ? '送っています…' : '作り始める'),
                ),
                if (jobs.isNotEmpty) ...[
                  const SizedBox(height: 18),
                  GlassGroup(title: '作っているPodcast', children: [
                    for (final job in jobs)
                      GlassRow(
                        icon: switch (job.state) {
                          'saved' || 'done' => LucideIcons.circleCheck300,
                          'error' => LucideIcons.circleAlert300,
                          _ => LucideIcons.loaderCircle300,
                        },
                        label: job.title,
                        subtitle: job.state == 'error'
                            ? 'できませんでした: ${job.error ?? ''}'
                            : job.stage,
                      ),
                  ]),
                ],
              ],
            ),
          ),
        );
      },
    );
  }
}
