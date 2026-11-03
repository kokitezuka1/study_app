import 'dart:io';

import 'package:path_provider/path_provider.dart';

/// 計測用(--dart-define=PERF_LOG=true のときだけ)。Documents/perf.log に追記する。
class PerfLog {
  static const enabled = bool.fromEnvironment('PERF_LOG');
  static File? _file;

  static Future<void> start() async {
    if (!enabled) return;
    final dir = await getApplicationDocumentsDirectory();
    _file = File('${dir.path}/perf.log');
    add('--- start ${DateTime.now()}');
  }

  static void add(String line) {
    if (!enabled) return;
    final t = DateTime.now();
    _file?.writeAsStringSync('${t.minute}:${t.second}.${t.millisecond} $line\n',
        mode: FileMode.append, flush: true);
  }
}
