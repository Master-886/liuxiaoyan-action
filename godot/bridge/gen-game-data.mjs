import { readFileSync, writeFileSync, mkdirSync, copyFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const root = join(here, '..');
const data = JSON.parse(readFileSync(join(here, 'legacy-data.json'), 'utf8'));

const keys = Object.keys(data);
const lines = [];
lines.push('extends RefCounted');
lines.push('');
lines.push('# 由 bridge/dump-legacy-data.mjs 从 legacy TS 数据表生成，请勿手改。');
lines.push('# 数据以 base64(JSON) 存放，避免 GDScript 字符串转义问题。');
lines.push('const _BLOBS := {');
for (const k of keys) {
  const b64 = Buffer.from(JSON.stringify(data[k]), 'utf8').toString('base64');
  lines.push(`\t"${k}": "${b64}",`);
}
lines.push('}');
lines.push('');
lines.push('static var _cache := {}');
lines.push('');
lines.push('static func blob(key: String) -> Variant:');
lines.push('\tif not _cache.has(key):');
lines.push('\t\tvar text := Marshalls.base64_to_utf8(str(_BLOBS.get(key, "")))');
lines.push('\t\t_cache[key] = JSON.parse_string(text)');
lines.push('\treturn _cache[key]');
lines.push('');
for (const k of keys) {
  const fn = k.toLowerCase();
  lines.push(`static func ${fn}() -> Variant:\n\treturn blob("${k}")\n`);
}
const outPath = join(root, 'scripts', 'bridge', 'game_data.gd');
mkdirSync(dirname(outPath), { recursive: true });
writeFileSync(outPath, lines.join('\n'), 'utf8');
console.log('wrote', outPath, 'bytes', Buffer.byteLength(lines.join('\n')));

// 词书数据：改成 .txt 扩展名，确保不会被 Godot 的 JSON 导入器吞掉，
// 并由导出预设的 include_filter("*.txt") 打进 PCK。
const srcBooks = join(root, 'data', 'books');
const dstBooks = join(root, 'assets', 'wordbooks');
mkdirSync(dstBooks, { recursive: true });
for (const name of ['catalog.json', 'cet4.json', 'cet6.json', 'gk.json', 'zk.json', 'ky.json', 'archived-words.json']) {
  copyFileSync(join(srcBooks, name), join(dstBooks, name + '.txt'));
}
console.log('copied wordbooks to', dstBooks);
