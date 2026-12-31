import { readdirSync, readFileSync } from 'node:fs';
import { describe, expect, it } from 'vitest';
import { cronsOff, CRONS, linksToText, parseLinks, sqlEditorUrl, toInstall, UPDATES } from './install';

const files = readdirSync('supabase/migrations').filter((f) => f.endsWith('.sql')).sort();
const sql = files.map((f) => readFileSync(`supabase/migrations/${f}`, 'utf8'));

describe('mises à jour de la base', () => {
  it('chaque fichier du dépôt a sa ligne, dans l\'ordre', () => {
    expect(UPDATES.map((x) => `${x.file}.sql`)).toEqual(files);
  });
  it('chaque preuve vient bien de sa mise à jour', () => {
    UPDATES.forEach((x, i) => {
      expect(sql[i], x.id).toMatch(new RegExp(`function public\\.${x.fn}\\s*\\(`));
      if (x.has) expect(sql[i], x.id).toContain(x.has);
    });
  });
  it('chaque tâche planifiée existe dans une mise à jour', () => {
    for (const [job] of CRONS) expect(sql.join('\n'), job).toContain(`'${job}'`);
  });
  it('garde l\'ordre d\'installation et nomme les tâches coupées', () => {
    expect(toInstall(['0044', '0031']).map((x) => x.id)).toEqual(['0031', '0044']);
    expect(cronsOff(null)).toEqual([]);
    expect(cronsOff(CRONS.map(([j]) => j).filter((j) => j !== 'nuba-stock'))).toEqual(['Sorties de stock']);
  });
  it('ouvre l\'éditeur SQL du bon projet', () => {
    expect(sqlEditorUrl('https://abcdefgh.supabase.co')).toBe('https://supabase.com/dashboard/project/abcdefgh/sql/new');
    expect(sqlEditorUrl('http://localhost:54321')).toBe('https://supabase.com/dashboard');
  });
});

describe('mes accès', () => {
  it('lit une ligne par accès et la réécrit à l\'identique', () => {
    const t = 'Banque | https://banque.example/a?b=1\nSite | https://site.example/';
    expect(linksToText(parseLinks(t).links)).toBe(t);
  });
  it('accepte les lignes vides et les autres séparateurs', () => {
    expect(parseLinks('\n Banque : https://banque.example/ \n\nMon fichier https://x.example/d#gid=0').links).toEqual([
      { label: 'Banque', url: 'https://banque.example/' }, { label: 'Mon fichier', url: 'https://x.example/d#gid=0' }]);
  });
  it('dit quelle ligne corriger', () => {
    expect(parseLinks('Banque | https://a.example/\nSans lien').error).toContain('Sans lien');
    expect(parseLinks('https://a.example/').error).toContain('À corriger');
    expect(parseLinks('Piège | javascript:alert(1)').error).toContain('Piège');
  });
});
