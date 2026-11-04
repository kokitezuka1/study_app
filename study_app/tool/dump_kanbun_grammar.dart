// 使い捨て: kanbun_grammar.dart の全項目を JSON にして標準出力へ。
//   dart run tool/dump_kanbun_grammar.dart > /tmp/kanbun.json
import 'dart:convert';
import '../lib/data/kanbun_grammar.dart';

void main() {
  final out = [
    for (final e in KanbunGrammar.entries)
      {
        'category': e.category,
        'title': e.title,
        'tables': [
          for (final t in e.tables)
            {'caption': t.caption, 'header': t.header, 'rows': t.rows}
        ],
        'notes': e.notes,
      }
  ];
  print(const JsonEncoder.withIndent(' ').convert(out));
}
