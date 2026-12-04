// 一次性工具：把 legacy TS 中的数据表导出成 JSON，供 GDScript 端生成 game_data.gd。
// 运行：node godot/bridge/dump-legacy-data.mjs
import './loader.mjs';
import { writeFileSync } from 'node:fs';

const base = '../legacy/packages/client/src/academy/';
const mods = {};
for (const name of ['words', 'notebook-data', 'expedition-data', 'monster-data', 'character-data', 'combat-skills', 'spell-cards', 'battle-identity', 'audio-library-data']) {
  mods[name] = await import(base + name + '.ts');
}

const out = {
  PACKS: mods['words'].PACKS,
  WORDS: mods['words'].WORDS,
  SPIRITS: mods['words'].SPIRITS,
  ACADEMIC_WORDS: mods['notebook-data'].ACADEMIC_WORDS,
  EXPEDITION: mods['expedition-data'].EXPEDITION,
  RUNES: mods['expedition-data'].RUNES,
  MONSTERS: mods['monster-data'].MONSTERS,
  CHARACTERS: mods['character-data'].CHARACTERS,
  ALL_OPERATOR_IDS: mods['character-data'].ALL_OPERATOR_IDS,
  CHARACTER_SKILLS: mods['combat-skills'].CHARACTER_SKILLS,
  SPIRIT_SKILLS: mods['combat-skills'].SPIRIT_SKILLS,
  SPELL_CARDS: mods['spell-cards'].SPELL_CARDS,
  TACTICS: mods['battle-identity'].TACTICS,
  HERO_GROWTH: mods['battle-identity'].HERO_GROWTH,
  SPIRIT_FORMS: mods['battle-identity'].SPIRIT_FORMS,
  HUMAN_CLIPS: mods['audio-library-data'].HUMAN_CLIPS
};
writeFileSync(new URL('./legacy-data.json', import.meta.url), JSON.stringify(out));
for (const [k, v] of Object.entries(out)) {
  console.log(k, Array.isArray(v) ? v.length : Object.keys(v ?? {}).length);
}
