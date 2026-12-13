Be the Change! (開文社) の書き起こし。学校で使う市販教材なので公開リポジトリには平文で置かない。
- btc_vocab.tsv 列: no<TAB>unit<TAB>page<TAB>section<TAB>word<TAB>meaning_ja<TAB>definition_en<TAB>example<TAB>source
  section: vocab=VOCABULARY CHECK / note=動画スクリプトまたはREADINGのNOTES（sourceに区別あり）
  meaning_ja は教科書のNOTESの訳がある場合はそれ、無い場合はDuetが付けた訳。definition_en は教科書の英語の定義。
  example は教科書の動画スクリプトか本文から、その語が出る文。
- btc_passages.md: 各Unitの動画スクリプト（空所は（①　）のまま）、READING本文（段落ごと、ページ番号付き）＋Duetの和訳、NOTES、設問と要約（空所）。
- 収録: Unit 1〜12（p.10〜107）。Review I〜IIIは対象外。単語239語。
- 気づいた点: p.90 の脚注「1 hectare = 1,000m²」は教科書の表記のまま（正しくは10,000m²）。Unit 3のREADING(p.30)、Unit 6とUnit 12の動画スクリプト(p.54, p.104)にはNOTES欄なし。動画の空所に入る語（例: U11の strategy/blind/sighted）は例文なし。
- deck_btc.js: btc_vocab.tsv を学びのたねの単語カード形式（window.CARD_DECKS、速単の deck_sokutan.js と同じ形）に変換したもの。Unitごとのparts、各カードにページ番号。ローカルのみ、未投入。
