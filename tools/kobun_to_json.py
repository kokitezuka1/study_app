#!/usr/bin/env python3
"""study_app/lib/data/kobun_grammar.dart と kanbun_grammar.dart の項目を、
Swift 版（native_notes/NotesApp/Kobun/Resources/*.json）に書き出す。

Dart の文法の一部（文字列・リスト・呼び出し・名前付き引数・定数の名前）だけを読む小さな読み手。
Dart 側の項目を直したら、これを実行し直す:
    python3 tools/kobun_to_json.py
"""
import json, os, re, sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DATA = os.path.join(ROOT, 'study_app', 'lib', 'data')
OUT = os.path.join(ROOT, 'native_notes', 'NotesApp', 'Kobun', 'Resources')


def tokenize(src):
    toks, i, n = [], 0, len(src)
    while i < n:
        c = src[i]
        if c.isspace():
            i += 1
        elif src.startswith('//', i):
            j = src.find('\n', i)
            i = n if j < 0 else j
        elif c in '\'"':
            q, j, buf = c, i + 1, []
            while src[j] != q:
                if src[j] == '\\':
                    nxt = src[j + 1]
                    buf.append({'n': '\n', 't': '\t'}.get(nxt, nxt))
                    j += 2
                else:
                    if src[j] == '$':
                        raise SyntaxError('interpolation not supported at %d' % j)
                    buf.append(src[j])
                    j += 1
            s = ''.join(buf)
            if toks and toks[-1][0] == 'str':  # 隣り合う文字列はつなぐ
                toks[-1] = ('str', toks[-1][1] + s)
            else:
                toks.append(('str', s))
            i = j + 1
        elif c.isalpha() or c == '_':
            j = i
            while j < n and (src[j].isalnum() or src[j] == '_'):
                j += 1
            toks.append(('id', src[i:j]))
            i = j
        elif c.isdigit() or (c == '-' and src[i + 1].isdigit()):
            j = i + 1
            while j < n and src[j].isdigit():
                j += 1
            toks.append(('num', int(src[i:j])))
            i = j
        else:  # 記号（使うのは ()[],:<> だけ。後ろの関係ない部分は読まない）
            toks.append(('p', c))
            i += 1
    return toks


class Parser:
    def __init__(self, toks, env, funcs):
        self.t, self.i, self.env, self.funcs = toks, 0, env, funcs

    def peek(self, k=0):
        return self.t[self.i + k] if self.i + k < len(self.t) else ('eof', None)

    def eat(self, kind, val=None):
        tok = self.peek()
        if tok[0] != kind or (val is not None and tok[1] != val):
            raise SyntaxError('expected %s %r, got %r' % (kind, val, tok))
        self.i += 1
        return tok

    def expr(self):
        tok = self.peek()
        if tok[0] == 'str':
            self.i += 1
            return tok[1]
        if tok[0] == 'num':
            self.i += 1
            return tok[1]
        if tok == ('p', '['):
            return self.lst()
        if tok == ('p', '<'):  # <KobunEntry>[ ... ]
            while self.peek() != ('p', '>'):
                self.i += 1
            self.i += 1
            return self.lst()
        if tok[0] == 'id':
            name = tok[1]
            self.i += 1
            if name == 'const':
                return self.expr()
            if self.peek() == ('p', '('):
                args, kwargs = self.args()
                return self.funcs[name](*args, **kwargs)
            return self.env[name]
        raise SyntaxError('bad token %r' % (tok,))

    def lst(self):
        self.eat('p', '[')
        out = []
        while self.peek() != ('p', ']'):
            out.append(self.expr())
            if self.peek() == ('p', ','):
                self.i += 1
        self.eat('p', ']')
        return out

    def args(self):
        self.eat('p', '(')
        args, kwargs = [], {}
        while self.peek() != ('p', ')'):
            if self.peek()[0] == 'id' and self.peek(1) == ('p', ':'):
                key = self.peek()[1]
                self.i += 2
                kwargs[key] = self.expr()
            else:
                args.append(self.expr())
            if self.peek() == ('p', ','):
                self.i += 1
        self.eat('p', ')')
        return args, kwargs


def entry(category, title, keywords, tables, notes=None, previewTable=-1):
    return {'category': category, 'title': title, 'keywords': keywords,
            'tables': tables, 'notes': notes or [], 'previewTable': previewTable}


def KobunEntry(category, title, keywords, tables, notes=None, previewTable=-1):
    return entry(category, title, keywords, tables, notes, previewTable)


def KobunTable(caption, header, rows):
    return {'caption': caption, 'header': header, 'rows': rows}


FORMS_HEADER = ['基本形', '接続', '未然形', '連用形', '終止形', '連体形', '已然形', '命令形', '活用の型']
MEANING_HEADER = ['意味', '訳', '見分け方']


def _aux(title, keywords, connect, kind, forms, meanings, formLabels=(), notes=()):
    rows = []
    for i, f in enumerate(forms):
        cells = f.split('|')
        assert len(cells) == 6, title
        rows.append([title if i == 0 else (formLabels[i] if i < len(formLabels) else ''),
                     connect if i == 0 else '', *cells, kind if i == 0 else ''])
    return entry('助動詞', title, ['助動詞', *keywords],
                 [KobunTable('活用表', FORMS_HEADER, rows),
                  KobunTable('意味と見分け方', MEANING_HEADER, [m.split('|') for m in meanings])],
                 list(notes))


def _k(category, title, keywords, forms, examples=(), notes=(), formCaption='句形と読み'):
    for f in [*forms, *examples]:
        assert len(f.split('|')) == 3, (title, f)
    tables = [KobunTable(formCaption, ['句形', '書き下し', '訳し方'], [f.split('|') for f in forms])]
    if examples:
        tables.append(KobunTable('例文', ['例文(白文)', '書き下し', '訳'], [e.split('|') for e in examples]))
    return entry(category, title, ['漢文', '句形', category, *keywords], tables, list(notes), 0)


def constants(src):
    env = {}
    for m in re.finditer(r"static const (\w+) = ('[^']*'|\[[^\]]*\]);", src):
        env[m.group(1)] = Parser(tokenize(m.group(2)), env, {}).expr()
    return env


def entries_of(path):
    src = open(path, encoding='utf-8').read()
    env = constants(src)
    start = src.index('static final entries = ')
    body = src[start + len('static final entries = '):]
    p = Parser(tokenize(body), env, {'_aux': _aux, '_k': _k, 'KobunEntry': KobunEntry, 'KobunTable': KobunTable})
    return env.get('categories', []), p.expr()


def main():
    os.makedirs(OUT, exist_ok=True)
    for name, out in [('kobun_grammar.dart', 'kobun_grammar.json'), ('kanbun_grammar.dart', 'kanbun_grammar.json')]:
        cats, items = entries_of(os.path.join(DATA, name))
        with open(os.path.join(OUT, out), 'w', encoding='utf-8') as f:
            json.dump({'categories': cats, 'entries': items}, f, ensure_ascii=False, indent=1)
            f.write('\n')
        print(out, len(items), 'entries', cats)


if __name__ == '__main__':
    main()
