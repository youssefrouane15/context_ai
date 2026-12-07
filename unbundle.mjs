// Reconstruit les fichiers d'un export produit par export-module.ps1 et verifie leur integrite.
// Usage : node local/unbundle.mjs <fichier-export.txt> <dossier-cible>
//   ex.  : node local/unbundle.mjs inbox/microservice-onboarding-pp__onboarding-pp-container.txt microservice-onboarding-pp
import { readFileSync, writeFileSync, mkdirSync } from 'node:fs';
import { createHash } from 'node:crypto';
import { dirname, resolve, sep } from 'node:path';

const [, , bundle, target] = process.argv;
if (!bundle || !target) { console.error('Usage : node unbundle.mjs <export.txt> <dossier-cible>'); process.exit(1); }

const root = resolve(target);
const lines = readFileSync(bundle, 'utf8').replace(/\r\n/g, '\n').split('\n');
const header = /^<<<<<< FILE: (.+?) \| lines=(\d+) \| sha256=([0-9a-f]{64}) \| encoding=(\S+) \| final_newline=(true|false) \| masked=(\d+) >>>>>>$/;
let ok = 0, ko = 0, masked = 0, latin = [];

for (let i = 0; i < lines.length; i++) {
  const m = header.exec(lines[i]);
  if (!m) continue;
  const [, rel, n, hash, enc, finalNl, mk] = m;
  const end = lines.indexOf('<<<<<< END FILE >>>>>>', i + 1);
  if (end < 0) { console.error(`KO  ${rel} : marqueur de fin absent`); ko++; break; }
  const body = lines.slice(i + 1, end);
  const empty = Number(n) === 0 && finalNl === 'false' && body.length === 1 && body[0] === '';
  if (empty) body.length = 0;
  const content = body.join('\n') + (finalNl === 'true' ? '\n' : '');
  const actual = createHash('sha256').update(content, 'utf8').digest('hex');
  const dest = resolve(root, rel);
  if (rel.includes('..') || !dest.startsWith(root + sep)) { console.error(`KO  ${rel} : chemin refuse`); ko++; i = end; continue; }
  if (actual !== hash || body.length !== Number(n)) {
    console.error(`KO  ${rel} : ${body.length}/${n} lignes, empreinte ${actual === hash ? 'ok' : 'differente'}`); ko++;
  } else {
    mkdirSync(dirname(dest), { recursive: true });
    writeFileSync(dest, content, 'utf8');
    ok++;
    if (Number(mk) > 0) masked += Number(mk);
    if (enc !== 'UTF-8') latin.push(`${rel} (${enc})`);
  }
  i = end;
}
console.log(`${ok} fichiers reconstruits, ${ko} en erreur, ${masked} valeurs masquees.`);
if (latin.length) console.log(`Fichiers non UTF-8 a l'origine (reecrits en UTF-8, a verifier) :\n  ${latin.join('\n  ')}`);
process.exit(ko ? 2 : 0);
