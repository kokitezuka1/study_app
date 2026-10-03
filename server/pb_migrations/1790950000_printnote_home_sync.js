/// <reference path="../pb_data/types.d.ts" />

// プリントノートのデバイス間同期(アカウントなし、合言葉ヘッダーで保護)。
// ノートの情報・ページ・画像・その他(グループ問題など)を別々の行に持ち、
// 変更のあったページだけを送受信できるようにする。
// __PRINTNOTE_SYNC_KEY__ は設置時にサーバー上で生成した合言葉に置き換える。
migrate(
  (app) => {
    const key = "__PRINTNOTE_SYNC_KEY__";
    const rule = `@request.headers.x_printnote_key = "${key}"`;

    const make = (name, fields, indexes) => {
      app.save(
        new Collection({
          type: "base",
          name,
          listRule: rule,
          viewRule: rule,
          createRule: rule,
          updateRule: rule,
          deleteRule: rule,
          fields: [
            ...fields,
            { name: "created", type: "autodate", onCreate: true, onUpdate: false },
            { name: "updated", type: "autodate", onCreate: true, onUpdate: true },
          ],
          indexes,
        }),
      );
    };

    const text = (name, required = false) => ({ name, type: "text", required, max: 200 });
    const json = (name, mb) => ({ name, type: "json", maxSize: mb * 1024 * 1024 });
    const common = [
      { name: "edited", type: "number" },
      { name: "deleted", type: "bool" },
      text("device"),
    ];

    make("notes", [text("note_id", true), json("meta", 20), ...common], [
      "CREATE UNIQUE INDEX idx_notes_note ON notes (note_id)",
      "CREATE INDEX idx_notes_updated ON notes (updated)",
    ]);
    make("pages", [text("note_id", true), text("page_id", true), json("data", 40), ...common], [
      "CREATE UNIQUE INDEX idx_pages_page ON pages (page_id)",
      "CREATE INDEX idx_pages_updated ON pages (updated)",
    ]);
    make("blobs", [text("key", true), { name: "file", type: "file", maxSelect: 1, maxSize: 60 * 1024 * 1024 }], [
      "CREATE UNIQUE INDEX idx_blobs_key ON blobs (key)",
    ]);
    make("kv", [text("key", true), json("data", 10), ...common], [
      "CREATE UNIQUE INDEX idx_kv_key ON kv (key)",
      "CREATE INDEX idx_kv_updated ON kv (updated)",
    ]);

    // 毎日3:00に自動バックアップし、7世代残す。
    const settings = app.settings();
    settings.backups.cron = "0 3 * * *";
    settings.backups.cronMaxKeep = 7;
    app.save(settings);
  },
  (app) => {
    for (const name of ["kv", "blobs", "pages", "notes"]) {
      try {
        app.delete(app.findCollectionByNameOrId(name));
      } catch (_) {}
    }
  },
);
