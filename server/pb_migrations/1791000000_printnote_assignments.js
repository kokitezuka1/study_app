/// <reference path="../pb_data/types.d.ts" />

// 学習支援(assignments): サーバーが作った問題PDFを、アプリで開いて手書きで解き、
// 提出したページ画像をサーバーが採点する。契約は SERVER.md の 3.1。
//
// 合言葉はこのファイルに書かない。既存の notes コレクションのルールをそのまま使う。
migrate(
  (app) => {
    const notes = app.findCollectionByNameOrId("notes");
    const rule = notes.listRule;

    const text = (name, required = false, max = 200) => ({ name, type: "text", required, max });
    const json = (name, mb) => ({ name, type: "json", maxSize: mb * 1024 * 1024 });

    app.save(
      new Collection({
        type: "base",
        name: "assignments",
        listRule: rule,
        viewRule: rule,
        createRule: rule,
        updateRule: rule,
        deleteRule: rule,
        fields: [
          text("assignment_id", true),
          // quiz_prep(小テスト対策) / daily(今日の問題) / review(復習)
          text("kind"),
          text("subject"),
          text("title", false, 400),
          // 取り組む日・本番の日(YYYY-MM-DD)
          text("for_date"),
          text("due"),
          json("source", 1),
          // new → in_progress → submitted → graded
          text("status"),
          // blobs の key(問題PDF・解答PDF)
          text("problem_key", false, 400),
          text("answer_key", false, 400),
          // アプリが書く: 問題を取り込んだノート、提出したページ画像(blobs の key の配列)
          text("note_id"),
          json("answer_keys", 1),
          text("submitted_at"),
          // サーバーが書く: 採点結果
          json("result", 2),
          { name: "edited", type: "number" },
          { name: "deleted", type: "bool" },
          text("device"),
          { name: "created", type: "autodate", onCreate: true, onUpdate: false },
          { name: "updated", type: "autodate", onCreate: true, onUpdate: true },
        ],
        indexes: [
          "CREATE UNIQUE INDEX idx_assignments_id ON assignments (assignment_id)",
          "CREATE INDEX idx_assignments_status ON assignments (status)",
          "CREATE INDEX idx_assignments_updated ON assignments (updated)",
        ],
      }),
    );
  },
  (app) => {
    try {
      app.delete(app.findCollectionByNameOrId("assignments"));
    } catch (_) {}
  },
);
