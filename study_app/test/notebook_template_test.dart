import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:study_app/data/import_service.dart';
import 'package:study_app/data/notebook_template.dart';

void main() {
  test('白紙と指定間隔の横罫ページを生成できる', () async {
    final service = ImportService();
    final blankBytes = (await service.notebookPage(
      const NotebookPageTemplate(style: NotebookPageStyle.blank),
    ))
        .single;
    final ruledBytes = (await service.notebookPage(
      const NotebookPageTemplate(
        style: NotebookPageStyle.horizontalLines,
        spacingMm: 8,
      ),
    ))
        .single;

    final blank = img.decodeImage(blankBytes)!;
    final ruled = img.decodeImage(ruledBytes)!;
    expect((blank.width, blank.height), (1600, 2100));
    expect((ruled.width, ruled.height), (1600, 2100));

    final lineY = (8 * 1600 / 210).round();
    final blankPixel = blank.getPixel(100, lineY);
    final ruledPixel = ruled.getPixel(100, lineY);
    expect(blankPixel.r.toInt(), 255);
    expect(ruledPixel.r.toInt(), lessThan(250));
  });

  test('テンプレート種別の表示名と間隔設定を保持する', () {
    const template = NotebookPageTemplate(
      style: NotebookPageStyle.grid,
      spacingMm: 12,
    );
    expect(template.style.label, '方眼（メッシュ）');
    expect(template.spacingMm, 12);
    expect(template.usesSpacing, isTrue);
  });

  test('既存ページと同じ任意サイズで背景を生成できる', () async {
    final bytes = await ImportService().notebookPageBytes(
      const NotebookPageTemplate(
        style: NotebookPageStyle.verticalLines,
        spacingMm: 10,
      ),
      width: 900,
      height: 1200,
    );
    final page = img.decodeImage(bytes)!;
    expect((page.width, page.height), (900, 1200));
  });
}
