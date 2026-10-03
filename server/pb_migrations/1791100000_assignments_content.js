/// <reference path="../pb_data/types.d.ts" />

// 問題ノートの中身を文章(Markdown)でも持てるようにする。
// PDFの代わりに content.problems_markdown / content.answers_markdown を置くと、
// アプリはそれをページにしてノートを作る(学習マネージャーが作る問題など)。
migrate(
  (app) => {
    const c = app.findCollectionByNameOrId("assignments");
    c.fields.add(new JSONField({ name: "content", maxSize: 2 * 1024 * 1024 }));
    app.save(c);
  },
  (app) => {
    const c = app.findCollectionByNameOrId("assignments");
    c.fields.removeByName("content");
    app.save(c);
  },
);
