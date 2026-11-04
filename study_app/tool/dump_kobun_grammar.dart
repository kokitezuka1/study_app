// 使い捨て: kobun_grammar.dart の助動詞・敬語を JSON にして標準出力へ。
//   dart run tool/dump_kobun_grammar.dart > /tmp/kobun.json
import 'dart:convert';
import '../lib/data/kobun_grammar.dart';

void main() {
  final out = [
    for (final e in KobunGrammar.entries)
      if (e.category == '助動詞' || e.category == '敬語')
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
