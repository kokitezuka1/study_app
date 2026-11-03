// 学びのたね（古文リーダー）の本文データを、カード作り用の JSON に書き出す（Macで動かす）。
//   node kobun_reader_export.mjs [学びのたねのフォルダ] > kobun-reader.json
// 読むもの: kobun/texts/<id>.js（window.WORK）、assets/spots.js（window.SPOTS）、
//          build.py の ORDER（章段の並び）。出力をサーバーの kobun_reader_deck.py に渡す。
import fs from 'node:fs';
import path from 'node:path';
import vm from 'node:vm';
import os from 'node:os';

const root = path.resolve(process.argv[2] || path.join(os.homedir(), 'Desktop/開発/学びのたね'));
const kit = fs.readFileSync(path.join(root, 'assets/kit.js'), 'utf8');

function load(file, name) {
  const ctx = { window: {} };
  vm.createContext(ctx);
  vm.runInContext(kit + '\n' + fs.readFileSync(file, 'utf8'), ctx);
  return ctx.window[name];
}

const order = (() => {
  const src = fs.readFileSync(path.join(root, 'build.py'), 'utf8');
  const m = src.match(/ORDER\s*=\s*\[([\s\S]*?)\]/);
  return m ? [...m[1].matchAll(/'([^']+)'/g)].map(x => x[1]) : [];
})();

const textsDir = path.join(root, 'kobun/texts');
const ids = fs.readdirSync(textsDir).filter(f => f.endsWith('.js')).map(f => f.slice(0, -3));
ids.sort((a, b) => (order.indexOf(a) + 1 || 999) - (order.indexOf(b) + 1 || 999));
const spots = load(path.join(root, 'assets/spots.js'), 'SPOTS') || {};

const works = ids.map(id => {
  const w = load(path.join(textsDir, id + '.js'), 'WORK');
  return {
    id, work: w.work, title: w.title, chapter: w.chapter || '', author: w.author || '',
    genre: w.genre || '', range: w.range || '', lede: w.lede || '', hint: w.hint || '',
    dan: (w.dan || []).map(d => ({
      n: d.n, y: d.y || '',
      t: (d.t || []).map(x => ({ s: x.s, c: x.c, p: x.p || '', g: x.g || '', m: x.m || '',
        yomi: x.yomi || '', kei: x.kei || '', note: x.note || '', ku: x.ku || '' })),
    })),
    spots: spots[id] || [],
  };
});
process.stdout.write(JSON.stringify({ exported: new Date().toISOString(), works }));
