// Parcours complet joué dans un vrai navigateur contre la base locale :
// le gérant s'inscrit, compose l'équipe, crée la borne ; un équipier s'inscrit et pointe avec le code de la borne.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const { execFileSync } = require('node:child_process');
const { createHash } = require('node:crypto');
const { chromium } = require('playwright');

const APP = 'http://127.0.0.1:4173/';
const SHOTS = 'e2e/.out/shots';
const PW = 'motdepasse123';
const errors = [];

async function main() {
  const browser = await chromium.launch();
  const open = async (name, viewport, extra = {}) => {
    const ctx = await browser.newContext({ viewport, deviceScaleFactor: 1, locale: 'fr-FR', timezoneId: 'Europe/Paris', serviceWorkers: 'block', acceptDownloads: true, ...extra });
    const page = await ctx.newPage();
    page.on('pageerror', (e) => errors.push(`${name}: ${e.message}`));
    page.on('console', (m) => m.type() === 'error' && !/Failed to load resource/.test(m.text()) && errors.push(`${name} console: ${m.text()}`));
    return page;
  };
  const shot = (page, name) => page.screenshot({ path: `${SHOTS}/${name}.png`, fullPage: true });
  const noOverflow = async (page, where) => {
    const over = await page.evaluate(() => document.documentElement.scrollWidth - window.innerWidth);
    assert.ok(over <= 0, `${where} : la page déborde de ${over}px en largeur`);
  };
  const signup = async (page, name, email) => {
    await page.goto(APP);
    await page.getByRole('button', { name: 'Créer mon compte' }).click();
    await page.fill('#login-name', name);
    await page.fill('#login-email', email);
    await page.fill('#login-pw', PW);
    await page.locator('form button').click();
  };
  const see = (page, text) => page.getByText(text, { exact: false }).first().waitFor({ timeout: 8000 });
  const step = (s) => console.log('  ✓ ' + s);

  // 1. Le premier compte devient gérant.
  const boss = await open('gérant', { width: 1180, height: 820 });
  await boss.goto(APP);
  await see(boss, "Connecte-toi pour accéder à l'appli");
  await shot(boss, '01-connexion');
  await signup(boss, 'Sam', 'boss@nuba.test');
  await see(boss, 'Bonjour Sam');
  await see(boss, 'Pas encore pointé');
  step('le premier compte devient gérant');

  // 2. Il compose l'équipe.
  await boss.goto(APP + '#/equipe');
  for (const [first, last, email, role, job, hours] of [['Théo', 'Martin', 'Theo@Nuba.test', 'equipier', 'Serveur', '30'], ['Inès', 'Durand', 'ines@nuba.test', 'responsable', 'Responsable salle', '35']]) {
    await boss.getByRole('button', { name: 'Ajouter' }).click();
    await boss.fill('#m-first', first);
    await boss.fill('#m-last', last);
    await boss.fill('#m-email', email);
    await boss.selectOption('#m-role', role);
    await boss.fill('#m-job', job);
    await boss.fill('#m-hours', hours);
    await boss.getByRole('button', { name: 'Enregistrer' }).click();
    await see(boss, `${first} ${last}`);
  }
  await see(boss, "En attente d'inscription");
  await boss.getByRole('button', { name: 'Ajouter' }).click();
  await boss.fill('#m-first', 'Doublon');
  await boss.fill('#m-email', 'theo@nuba.test');
  await boss.getByRole('button', { name: 'Enregistrer' }).click();
  await see(boss, "a déjà cette adresse e-mail");
  await boss.getByRole('button', { name: 'Fermer' }).click();
  await shot(boss, '02-equipe');
  step("le gérant compose l'équipe, les doublons d'adresse sont refusés");

  // 3. Il crée la borne : l'appli lui donne un code de liaison à 6 chiffres.
  await boss.goto(APP + '#/reglages');
  await boss.getByRole('button', { name: 'Ajouter une borne' }).click();
  await boss.getByRole('button', { name: 'Créer la borne' }).click();
  await see(boss, 'Relier « iPad du bar »');
  const pairCode = await boss.locator('[data-testid=pair-code]').innerText();
  assert.match(pairCode, /^\d{6}$/);
  await shot(boss, '03-borne-code');
  await boss.getByRole('button', { name: "C'est fait" }).click();
  await see(boss, "aucun appareil relié pour l'instant");
  step('le gérant crée la borne et reçoit un code de liaison');

  // 4. Sur l'iPad, sans compte : « Cet appareil est une borne », on tape le code, la borne s'affiche.
  const ipad = await open('borne', { width: 1024, height: 768 });
  await ipad.goto(APP);
  await ipad.getByRole('link', { name: 'Cet appareil est une borne de pointage' }).click();
  await see(ipad, 'Relier cette borne');
  await ipad.fill('#pair-code', String((Number(pairCode) + 1) % 1000000).padStart(6, '0'));
  await ipad.getByRole('button', { name: 'Relier' }).click();
  await see(ipad, 'Code refusé ou expiré');
  await shot(ipad, '04a-relier-borne');
  await ipad.fill('#pair-code', pairCode);
  await ipad.getByRole('button', { name: 'Relier' }).click();
  await see(ipad, 'Scanne ce code pour pointer');
  const code = () => ipad.locator('[data-testid=code]').innerText();
  assert.match(await code(), /^\d{6}$/);
  await see(ipad, 'La Nuba');
  await shot(ipad, '04-borne-ipad');
  step('la borne se relie par son code et affiche le QR code sans compte');

  // 4 bis. Une seconde borne sur un appareil où le gérant se connecte aussi :
  // l'appli s'y rouvre toujours sur la borne, et le code ne sert qu'une fois.
  await boss.getByRole('button', { name: 'Ajouter une borne' }).click();
  await boss.fill('#kiosk-label', 'iPad cuisine');
  await boss.getByRole('button', { name: 'Créer la borne' }).click();
  await see(boss, 'Relier « iPad cuisine »');
  const pairCode2 = await boss.locator('[data-testid=pair-code]').innerText();
  await boss.getByRole('button', { name: "C'est fait" }).click();
  const installed = await open('iPad installé', { width: 1024, height: 768 });
  await installed.goto(APP);
  await installed.getByRole('link', { name: 'Cet appareil est une borne de pointage' }).click();
  await installed.fill('#pair-code', pairCode);            // code déjà utilisé par le premier iPad
  await installed.getByRole('button', { name: 'Relier' }).click();
  await see(installed, 'Code refusé ou expiré');
  await installed.fill('#pair-code', pairCode2);
  await installed.getByRole('button', { name: 'Relier' }).click();
  await see(installed, 'Scanne ce code pour pointer');
  await installed.goto('about:blank');
  await installed.goto(APP);                      // relance de l'appli : directement la borne
  await see(installed, 'Scanne ce code pour pointer');
  await installed.getByRole('button', { name: 'Connexion du gérant, avec e-mail' }).click();
  await see(installed, "Connecte-toi pour accéder à l'appli");
  await installed.getByRole('link', { name: 'Revenir à la borne de pointage' }).click();
  await see(installed, 'Scanne ce code pour pointer');
  // Le gérant se connecte sur cet appareil, ferme l'appli, la rouvre : c'est encore la borne.
  await installed.getByRole('button', { name: 'Connexion du gérant, avec e-mail' }).click();
  await installed.fill('#login-email', 'boss@nuba.test');
  await installed.fill('#login-pw', PW);
  await installed.getByRole('button', { name: 'Se connecter' }).click();
  await see(installed, 'Bonjour Sam');
  await installed.goto('about:blank');
  await installed.goto(APP);
  await see(installed, 'Scanne ce code pour pointer');
  await installed.getByRole('button', { name: 'Connexion du gérant, avec e-mail' }).click();
  await see(installed, 'Bonjour Sam');
  await installed.goto(APP + '#/compte');
  await see(installed, 'Afficher la borne');
  await shot(installed, '04c-compte-borne');
  await installed.goto('about:blank');
  await installed.goto(APP + '#/pointeuse');      // un lien précis garde sa destination
  await installed.getByRole('heading', { name: 'Pointeuse' }).waitFor({ timeout: 8000 });
  step("l'appli installée se relie à la borne et s'y rouvre toujours, même avec quelqu'un de connecté");

  // 5. Théo s'inscrit avec l'adresse enregistrée : son compte se rattache à sa fiche.
  const theo = await open('équipier', { width: 390, height: 844 });
  await signup(theo, 'Peu importe', 'theo@nuba.test');
  await see(theo, 'Bonjour Théo');
  assert.equal(await theo.getByRole('link', { name: 'Équipe' }).count(), 0, "un équipier ne doit pas voir l'onglet Équipe");
  await noOverflow(theo, 'accueil équipier');
  await shot(theo, '05-accueil-equipier');
  step('un équipier se rattache à sa fiche et ne voit pas les écrans du gérant');

  // 6. Arrivée : mauvais code refusé, bon code accepté.
  await theo.goto(APP + '#/pointeuse');
  await theo.getByRole('button', { name: 'Pointer mon arrivée' }).click();
  await see(theo, 'Caméra indisponible');   // pas de caméra dans le navigateur de test : repli sur la saisie
  const good = await code();
  const wrong = String((Number(good) + 1) % 1000000).padStart(6, '0');
  await theo.fill('input.code', wrong);
  await theo.getByRole('dialog').getByRole('button', { name: 'Pointer mon arrivée' }).click();
  await see(theo, 'Code refusé');
  await shot(theo, '06-code-refuse');
  await theo.waitForTimeout(2600);
  await theo.fill('input.code', await code());
  await theo.getByRole('dialog').getByRole('button', { name: 'Pointer mon arrivée' }).click();
  await see(theo, 'Arrivée pointée');
  await see(theo, 'En service');
  await noOverflow(theo, 'pointeuse équipier');
  await shot(theo, '07-en-service');
  step('un mauvais code est refusé, le bon code pointe l\'arrivée');

  // 7. Pause puis reprise.
  await theo.getByRole('button', { name: 'Commencer ma pause' }).click();
  await see(theo, 'En pause');
  await theo.getByRole('button', { name: 'Reprendre le service' }).click();
  await see(theo, 'Service repris');
  step('pause et reprise');

  // 8. Le gérant voit Théo présent.
  await boss.goto(APP + '#/');
  await see(boss, 'Théo Martin');
  await shot(boss, '08-accueil-gerant');
  step('le gérant voit qui est présent');

  // 9. Départ par le lien du QR code (comme un scan avec l'appareil photo du téléphone).
  const qrLink = await ipad.locator('.qr').getAttribute('data-link');
  assert.match(qrLink, /#\/pointer\?s=[0-9a-f-]{36}&c=\d{6}$/);
  await theo.goto(qrLink);
  await see(theo, 'La Nuba');
  await theo.getByRole('button', { name: 'Pointer mon départ' }).click();
  await see(theo, 'Départ pointé');
  await see(theo, 'Pas pointé');
  await shot(theo, '09-apres-depart');
  step('le lien du QR code pointe le départ');

  // 10. Un inconnu reste à la porte.
  const intrus = await open('inconnu', { width: 390, height: 844 });
  await signup(intrus, 'Intrus', 'intrus@ailleurs.test');
  await see(intrus, 'Compte en attente');
  await shot(intrus, '10-compte-en-attente');
  step("un compte sans fiche d'équipe n'entre pas");

  // 11. Le gérant corrige le pointage de Théo, en ajoute un pour Inès, puis exporte.
  await boss.goto(APP + '#/pointeuse');
  await boss.getByRole('button', { name: 'Équipe' }).click();
  await boss.locator('button.row', { hasText: 'Théo Martin' }).first().click();
  await see(boss, 'Corriger le pointage');
  await boss.fill('#entry-break', '0');
  await boss.fill('#entry-note', 'Vérifié');
  await boss.getByRole('button', { name: 'Enregistrer' }).click();
  await see(boss, 'Pointage corrigé');
  await boss.getByRole('button', { name: 'Ajouter un pointage' }).click();
  await boss.selectOption('#entry-who', { label: 'Inès Durand' });
  const d = new Date(Date.now() - 86_400_000).toISOString().slice(0, 10);
  await boss.fill('#entry-in', `${d}T17:00`);
  await boss.fill('#entry-out', `${d}T16:00`);
  await boss.getByRole('button', { name: 'Enregistrer' }).click();
  await see(boss, 'Le départ est avant');
  await boss.fill('#entry-out', `${d}T23:30`);
  await boss.fill('#entry-break', '30');
  await boss.getByRole('button', { name: 'Enregistrer' }).click();
  await see(boss, 'Pointage ajouté');
  // Le 1er du mois, la veille tombe le mois dernier : la liste s'ouvre sur « Ce mois ».
  const otherMonth = d.slice(0, 7) !== new Date().toLocaleDateString('sv-SE', { timeZone: 'Europe/Paris' }).slice(0, 7);
  const exportCsv = async () => {
    const [download] = await Promise.all([boss.waitForEvent('download'), boss.getByRole('button', { name: 'Exporter pour le comptable' }).click()]);
    return fs.readFileSync(await download.path(), 'utf8');
  };
  if (otherMonth) await boss.getByRole('button', { name: 'Mois dernier' }).click();
  await see(boss, 'Saisie manuelle');
  await see(boss, '6 h 00');
  let csv = await exportCsv();
  assert.ok(csv.startsWith('﻿Nom;Date;Arrivée'), "l'export doit commencer par les en-têtes");
  assert.match(csv, /Inès Durand;[^\n]*;17:00;23:30;30;6 h 00;6;La Nuba;Manuelle/);
  if (otherMonth) {
    await boss.getByRole('button', { name: 'Ce mois' }).click();
    csv = await exportCsv();
  }
  assert.match(csv, /Théo Martin;[^\n]*;QR code;Vérifié/);
  assert.match(csv, /Total par personne/);
  await shot(boss, '11-pointages-equipe');
  step('le gérant corrige, ajoute et exporte les heures');

  // 12. Une responsable voit l'équipe et peut afficher le QR code, mais ne corrige pas.
  const ines = await open('responsable', { width: 820, height: 1180 });
  await signup(ines, 'Inès', 'ines@nuba.test');
  await see(ines, 'Bonjour Inès');
  await ines.goto(APP + '#/pointeuse');
  await ines.getByRole('button', { name: 'Équipe' }).click();
  await see(ines, 'Théo Martin');
  assert.equal(await ines.getByRole('button', { name: 'Ajouter un pointage' }).count(), 0, 'une responsable ne doit pas ajouter de pointage');
  await ines.getByRole('button', { name: 'Afficher le QR code' }).click();
  await ines.locator('[data-testid=code]').waitFor();
  await shot(ines, '12-qr-responsable');
  await ines.goto(APP + '#/equipe');
  await see(ines, 'Bonjour Inès');   // écran réservé au gérant : retour à l'accueil
  step('une responsable voit les pointages et affiche le QR code, sans droits de gérant');

  // 13. Déconnexion puis reconnexion, mauvais mot de passe refusé.
  await theo.goto(APP + '#/compte');
  await shot(theo, '13-compte');
  await noOverflow(theo, 'compte');
  await theo.getByRole('button', { name: 'Se déconnecter' }).click();
  await see(theo, "Connecte-toi pour accéder à l'appli");
  await theo.fill('#login-email', 'theo@nuba.test');
  await theo.fill('#login-pw', 'mauvais');
  await theo.getByRole('button', { name: 'Se connecter' }).click();
  await see(theo, 'E-mail ou mot de passe incorrect');
  await theo.fill('#login-pw', PW);
  await theo.getByRole('button', { name: 'Se connecter' }).click();
  await theo.getByRole('heading', { name: 'Mon compte' }).waitFor({ timeout: 8000 });
  step('déconnexion, mauvais mot de passe refusé, reconnexion');

  // 13 bis. Planning : le gérant planifie, Théo demande un congé et cède un service, le gérant décide.
  await boss.goto(APP + '#/planning');
  await boss.getByRole('heading', { name: 'Planning' }).waitFor({ timeout: 8000 });
  const plan = await boss.evaluate(() => {
    const pad = (n) => String(n).padStart(2, '0');
    const key = (d) => `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}`;
    const monday = (d) => new Date(d.getFullYear(), d.getMonth(), d.getDate() - ((d.getDay() + 6) % 7)).getTime();
    const now = new Date();
    const at = (n) => new Date(now.getFullYear(), now.getMonth(), now.getDate() + n);
    const tom = at(1);
    return { tom: key(tom), num: tom.getDate(), label: tom.toLocaleDateString('fr-FR', { day: 'numeric', month: 'short' }), nextWeek: monday(tom) !== monday(now), from: key(at(10)), to: key(at(12)) };
  });
  const toWeek = async (page) => { if (plan.nextWeek) await page.getByRole('button', { name: 'Semaine suivante' }).click(); };
  const pickDay = (page) => page.getByRole('group', { name: 'Jour' }).getByRole('button', { name: new RegExp(` ${plan.num}(,|$)`) }).first().click();
  await toWeek(boss);
  await boss.getByRole('button', { name: 'Service', exact: true }).click();
  await boss.selectOption('#shift-who', { label: 'Théo Martin' });
  await boss.fill('#shift-day', plan.tom);
  await boss.fill('#shift-start', '18:00');
  await boss.fill('#shift-end', '01:00');
  await boss.fill('#shift-area', 'Salle');
  await boss.getByRole('button', { name: 'Enregistrer' }).click();
  await see(boss, 'Service ajouté');
  await pickDay(boss);
  await see(boss, '18:00 – 01:00');
  await see(boss, '7 h 00');
  await boss.getByRole('button', { name: 'Service', exact: true }).click();
  await boss.selectOption('#shift-who', { label: 'Théo Martin' });
  await boss.fill('#shift-day', plan.tom);
  await boss.fill('#shift-start', '23:00');
  await boss.fill('#shift-end', '02:00');
  await boss.getByRole('button', { name: 'Enregistrer' }).click();
  await see(boss, 'déjà un service sur ce créneau');
  await boss.getByRole('button', { name: 'Fermer' }).click();
  await boss.getByRole('button', { name: `Ajouter un service pour Inès le ${plan.label}` }).click();
  assert.equal(await boss.inputValue('#shift-day'), plan.tom, 'la case touchée doit préremplir le jour');
  await boss.fill('#shift-start', '17:00');
  await boss.fill('#shift-end', '23:00');
  await boss.fill('#shift-area', 'Bar');
  await boss.getByRole('button', { name: 'Enregistrer' }).click();
  await see(boss, 'Service ajouté');
  await shot(boss, '13b-planning-gerant');
  step('le gérant planifie, les chevauchements sont refusés');

  await theo.goto(APP + '#/planning');
  await toWeek(theo);
  await pickDay(theo);
  await see(theo, 'Théo Martin (toi)');
  assert.equal(await theo.getByRole('button', { name: 'Service', exact: true }).count(), 0, 'un équipier ne doit pas pouvoir ajouter de service');
  await theo.getByRole('button', { name: 'Demander un congé' }).click();
  await theo.fill('#leave-from', plan.from);
  await theo.fill('#leave-to', plan.to);
  await theo.fill('#leave-note', 'Mariage');
  await theo.getByRole('button', { name: 'Envoyer la demande' }).click();
  await see(theo, 'Demande envoyée au gérant');
  await theo.getByRole('button', { name: 'Céder un service' }).click();
  await theo.selectOption('#swap-shift', { index: 1 });
  await theo.selectOption('#swap-to', { label: 'Inès Durand' });
  await theo.getByRole('button', { name: 'Envoyer la demande' }).click();
  await see(theo, 'Théo Martin cède à Inès Durand');
  await noOverflow(theo, 'planning équipier');
  await shot(theo, '13c-planning-equipier');
  step('un équipier voit le planning, demande un congé et propose de céder un service');

  await boss.reload();
  await toWeek(boss);
  await see(boss, 'Demandes à traiter');
  const swapRow = boss.locator('.row', { hasText: 'Théo Martin cède à Inès Durand' }).first();
  await swapRow.getByRole('button', { name: 'Accepter' }).click();
  await see(boss, 'déjà un service sur ce créneau');   // Inès travaille déjà ce soir-là
  await boss.getByRole('button', { name: /^Inès, / }).click();
  await boss.getByRole('button', { name: 'Supprimer ce service' }).click();
  await boss.getByRole('button', { name: 'Supprimer définitivement' }).click();
  await see(boss, 'Service supprimé');
  await swapRow.getByRole('button', { name: 'Accepter' }).click();
  await see(boss, 'Échange accepté');
  await boss.getByRole('button', { name: /^Inès, .*18:00 – 01:00/ }).waitFor({ timeout: 8000 });
  await boss.locator('.row', { hasText: 'Théo Martin · Congé' }).first().getByRole('button', { name: 'Accepter' }).click();
  await see(boss, 'Demande acceptée');
  await theo.reload();
  await theo.locator('.row', { hasText: 'Théo Martin · Congé' }).first().getByText('Acceptée').waitFor({ timeout: 8000 });
  await boss.getByRole('button', { name: 'Semaine suivante' }).click();
  await boss.getByRole('button', { name: 'Recopier la semaine précédente' }).click();
  await see(boss, '1 service recopié');
  await shot(boss, '13d-planning-semaine-suivante');
  await boss.goto(APP + '#/');
  await see(boss, 'Équipe du jour');
  await see(boss, 'Mes prochains services');
  step('le gérant décide : un échange impossible est refusé, puis accepté ; la semaine se recopie');

  // 13 ter. iPad partagé : un extra sans e-mail reçoit un code PIN, ouvre l'appli sur la borne et y pointe.
  await boss.goto(APP + '#/equipe');
  await boss.getByRole('button', { name: 'Ajouter' }).click();
  await boss.fill('#m-first', 'Hugo');
  await boss.fill('#m-job', 'Extra bar');
  await boss.selectOption('#m-contract', 'extra');
  await boss.getByRole('button', { name: 'Enregistrer' }).click();
  await see(boss, 'Indique une adresse e-mail, ou donne un code PIN');
  await boss.fill('#m-pin', '0000');
  await boss.getByRole('button', { name: 'Enregistrer' }).click();
  await see(boss, 'trop facile à deviner');
  await boss.fill('#m-pin', '2580');
  await boss.getByRole('button', { name: 'Enregistrer' }).click();
  await see(boss, "Hugo peut utiliser l'iPad avec son code PIN");
  await see(boss, 'iPad, avec code PIN');
  assert.equal(await boss.locator('button.row', { hasText: 'Hugo' }).count(), 1, 'une seule fiche Hugo, même après un code refusé');

  await theo.goto(APP + '#/compte');
  await theo.fill('#acc-pin', '2468');
  await theo.getByRole('button', { name: 'Enregistrer mon code PIN' }).click();
  await see(theo, 'Code PIN enregistré');

  await ipad.getByRole('button', { name: "Utiliser l'appli sur cet appareil" }).click();
  await see(ipad, 'Qui es-tu ?');
  await ipad.getByRole('dialog').getByRole('button', { name: /Hugo/ }).click();
  await ipad.fill('#pin-code', '9999');
  await see(ipad, 'Code incorrect');
  await ipad.fill('#pin-code', '2580');
  await see(ipad, 'Bonjour Hugo');
  assert.equal(await ipad.getByRole('link', { name: 'Équipe' }).count(), 0, 'une session à code PIN ne doit pas voir les écrans du gérant');
  await ipad.evaluate(() => { window.location.hash = '#/reglages'; });
  await see(ipad, 'Bonjour Hugo');
  await ipad.getByRole('link', { name: 'Pointeuse' }).first().click();
  await ipad.getByRole('button', { name: 'Pointer mon arrivée' }).click();
  await see(ipad, 'Arrivée pointée');
  await see(ipad, 'En service');
  await shot(ipad, '13e-ipad-code-pin');
  await ipad.getByRole('button', { name: /Terminer/ }).click();
  await see(ipad, 'Scanne ce code pour pointer');
  await boss.goto(APP + '#/');
  await see(boss, 'Présent sans service prévu');
  step("sur l'iPad, un extra sans e-mail s'identifie par code PIN et pointe");

  // Verrouillage automatique : Théo ouvre sa session sur la borne, puis ne touche plus à rien.
  await ipad.getByRole('button', { name: "Utiliser l'appli sur cet appareil" }).click();
  await ipad.getByRole('dialog').getByRole('button', { name: /Théo/ }).click();
  await ipad.fill('#pin-code', '2468');
  await see(ipad, 'Bonjour Théo');
  await ipad.getByText('Scanne ce code pour pointer').waitFor({ timeout: 20_000 });
  step("la session à code PIN se referme seule sans activité");

  // 13 quater. Checklists et hygiène, sur le téléphone, sur l'iPad par code PIN, puis l'export du gérant.
  await theo.goto(APP + '#/checklists');
  await see(theo, 'Ouverture bar');
  await theo.locator('button.row', { hasText: 'Machine à glaçons' }).click();
  await see(theo, 'Fait par Théo');
  await noOverflow(theo, 'checklists');
  await shot(theo, '13f-checklists');
  await boss.goto(APP + '#/');
  await see(boss, "À faire aujourd'hui");
  await see(boss, 'cases cochées');
  await boss.goto(APP + '#/checklists');
  await boss.locator('button.row', { hasText: 'Machine à glaçons' }).waitFor();
  await boss.getByRole('button', { name: 'Nouvelle liste' }).click();
  await boss.fill('#cl-name', 'Brunch');
  await boss.getByLabel('Case 1').fill('Dresser le buffet');
  await boss.getByRole('button', { name: 'Ajouter une case' }).click();
  await boss.getByLabel('Case 2').fill('Presser les oranges');
  await boss.getByRole('button', { name: 'Enregistrer' }).click();
  await see(boss, 'Liste créée');
  await boss.locator('button.row', { hasText: 'Dresser le buffet' }).waitFor();
  await shot(boss, '13g-checklists-gerant');
  step('chacun coche ses checklists, le gérant compose ses listes');

  await theo.goto(APP + '#/hygiene');
  await theo.getByLabel('Température de Frigo bar').fill('3,4');
  await theo.locator('[data-unit="Frigo bar"]').getByRole('button', { name: 'Relever' }).click();
  await see(theo, 'Relevé enregistré');
  const vitrine = theo.locator('[data-unit="Vitrine desserts"]');
  await theo.getByLabel('Température de Vitrine desserts').fill('6');
  await vitrine.getByRole('button', { name: 'Relever' }).click();
  await see(theo, 'Hors limite');
  await theo.getByLabel('Action corrective pour Vitrine desserts').fill('Porte refermée, recontrôle dans 30 min');
  await vitrine.getByRole('button', { name: 'Noter' }).click();
  await see(theo, 'Action corrective enregistrée');
  await vitrine.getByText('Corrigé').waitFor();
  await noOverflow(theo, 'hygiène, températures');
  await shot(theo, '13h-hygiene-temperatures');
  await theo.getByRole('button', { name: 'Dates limites', exact: true }).click();
  await theo.fill('#trace-name', 'Chimichurri maison');
  await theo.getByRole('button', { name: '+3 j' }).click();
  await theo.getByRole('button', { name: "Enregistrer l'étiquette" }).click();
  await see(theo, 'Étiquette enregistrée');
  await see(theo, 'Encore 3 j');
  await noOverflow(theo, 'hygiène, dates limites');
  await theo.locator('[data-trace="Chimichurri maison"]').getByRole('button', { name: 'Terminé' }).click();
  await see(theo, 'Chimichurri maison : terminé');
  await theo.getByRole('button', { name: 'Friteuse', exact: true }).click();
  await theo.fill('#oil-pct', '27');
  await theo.getByRole('button', { name: 'Noter le test' }).click();
  await see(theo, "l'huile est à changer");
  await theo.getByRole('button', { name: 'Huile changée' }).click();
  await see(theo, "Huile changée aujourd'hui");
  await theo.getByRole('button', { name: 'Nettoyage', exact: true }).click();
  await see(theo, 'Nettoyage du jour');
  await theo.locator('button.row', { hasText: 'Sanitaires' }).click();
  await see(theo, 'Fait par Théo');
  step('hygiène : relevé conforme, hors limite corrigé, date limite, friteuse, nettoyage');

  await ipad.getByRole('button', { name: "Utiliser l'appli sur cet appareil" }).click();
  await ipad.getByRole('dialog').getByRole('button', { name: /Hugo/ }).click();
  await ipad.fill('#pin-code', '2580');
  await see(ipad, 'Bonjour Hugo');
  await ipad.getByRole('link', { name: 'Checklists' }).first().click();
  await ipad.locator('button.row', { hasText: 'Fûts contrôlés' }).click();
  await see(ipad, 'Fait par Hugo');
  await ipad.getByRole('link', { name: 'Hygiène' }).first().click();
  await ipad.getByLabel('Température de Chambre froide').fill('2,5');
  await ipad.locator('[data-unit="Chambre froide"]').getByRole('button', { name: 'Relever' }).click();
  await see(ipad, 'Relevé enregistré');
  await shot(ipad, '13i-ipad-hygiene');
  await ipad.getByRole('button', { name: /Terminer/ }).click();
  await see(ipad, 'Scanne ce code pour pointer');
  step("sur l'iPad, par code PIN, on coche et on relève aussi");

  await boss.goto(APP + '#/hygiene');
  await boss.locator('[data-unit="Chambre froide"]').getByText('Conforme').waitFor();
  const [hyg] = await Promise.all([boss.waitForEvent('download'), boss.getByRole('button', { name: /Exporter le dossier/ }).click()]);
  const hygCsv = fs.readFileSync(await hyg.path(), 'utf8');
  for (const part of ['RELEVÉS DE TEMPÉRATURE', 'Vitrine desserts;6;Non;Porte refermée, recontrôle dans 30 min;Théo Martin', 'Chambre froide;2,5;Oui;;Hugo', 'PLAN DE NETTOYAGE', 'Nettoyage du jour;Sanitaires;Théo Martin', 'Chimichurri maison;Préparation', 'HUILE DE FRITURE', 'Test;27;Théo Martin']) {
    assert.ok(hygCsv.includes(part), "l'export d'hygiène doit contenir : " + part + '\n' + hygCsv);
  }
  step("le gérant exporte le dossier d'hygiène");

  // 13 quinquies. Stocks et commandes.
  await boss.goto(APP + '#/commandes');
  await see(boss, 'Aucun fournisseur. Ajoute le premier');
  await boss.getByRole('button', { name: 'Ajouter un fournisseur' }).click();
  await boss.fill('#sup-name', 'Cave Garonne');
  await boss.fill('#sup-phone', '06 12 34 56 78');
  await boss.fill('#sup-email', 'commandes@cave.test');
  await boss.fill('#sup-days', 'Mardi et vendredi');
  await boss.getByRole('button', { name: 'Enregistrer' }).click();
  await see(boss, 'Fournisseur ajouté');
  await boss.goto(APP + '#/stocks');
  for (const [name, unit, threshold, target, price] of [['Gin', 'bouteille 70 cl', '3', '8', '21'], ['Vin blanc', 'bouteille', '12', '', '6,5']]) {
    await boss.getByRole('button', { name: 'Produit', exact: true }).click();
    await boss.fill('#prod-name', name);
    await boss.fill('#prod-unit', unit);
    await boss.fill('#prod-threshold', threshold);
    await boss.fill('#prod-target', target);
    await boss.fill('#prod-price', price);
    await boss.selectOption('#prod-supplier', { label: 'Cave Garonne' });
    await boss.getByRole('button', { name: 'Enregistrer' }).click();
    await see(boss, 'Produit ajouté');
    await boss.locator(`[data-product="${name}"]`).waitFor();
  }
  await boss.locator('[data-product="Gin"]').getByText('Rupture').waitFor();
  await shot(boss, '13j-stocks-gerant');
  step('le gérant crée un fournisseur et ses produits');

  await theo.goto(APP + '#/stocks');
  const gin = theo.locator('[data-product="Gin"]');
  await gin.getByRole('button', { name: 'Ajouter 1 Gin' }).click();
  await gin.getByLabel('Quantité de Gin').getByText('1', { exact: true }).waitFor();
  await gin.getByText('Bas').waitFor();
  await theo.getByRole('button', { name: "Faire l'inventaire" }).click();
  await theo.getByLabel('Quantité comptée de Vin blanc').fill('9');
  await theo.getByRole('button', { name: /Enregistrer l'inventaire \(1\)/ }).click();
  await see(theo, 'Inventaire enregistré : 1 quantité mise à jour');
  await noOverflow(theo, 'stocks');
  await shot(theo, '13k-stocks');
  await theo.getByRole('link', { name: /Préparer les commandes \(2 à commander\)/ }).click();
  await theo.locator('[data-suggest="Cave Garonne"]').getByRole('button', { name: 'Préparer la commande' }).click();
  await see(theo, 'Cave Garonne · brouillon');
  await theo.locator('[data-line="Gin"]').getByText('7', { exact: true }).waitFor();          // 8 voulues − 1 en stock
  await theo.locator('[data-line="Vin blanc"]').getByText('15', { exact: true }).waitFor();   // 2 × 12 − 9
  await theo.getByRole('button', { name: 'Commander 1 Gin de moins' }).click();
  await theo.fill('#order-note', 'Livraison avant 16 h');
  assert.match(await theo.getByRole('link', { name: 'Par WhatsApp' }).getAttribute('href'), /^https:\/\/wa\.me\/33612345678\?text=.*6%20%C3%97%20Gin/);
  await noOverflow(theo, 'commande');
  await shot(theo, '13l-commande');
  await theo.getByRole('button', { name: 'Commande envoyée' }).click();
  await see(theo, 'Commande notée comme envoyée');
  await theo.locator('[data-order="Cave Garonne"]').getByText('Envoyée', { exact: true }).waitFor();
  step("un équipier ajuste le stock, fait l'inventaire, prépare et envoie la commande");

  // La livraison arrive : Hugo la réceptionne sur l'iPad, avec un manquant.
  await ipad.getByRole('button', { name: "Utiliser l'appli sur cet appareil" }).click();
  await ipad.getByRole('dialog').getByRole('button', { name: /Hugo/ }).click();
  await ipad.fill('#pin-code', '2580');
  await see(ipad, 'Bonjour Hugo');
  await see(ipad, '1 livraison attendue');
  await ipad.getByRole('link', { name: 'Commandes' }).first().click();
  await ipad.locator('[data-order="Cave Garonne"]').click();
  await ipad.getByRole('button', { name: 'Réceptionner la livraison' }).click();
  await ipad.getByLabel('Quantité reçue de Vin blanc').fill('12');
  await ipad.selectOption('#rec-ok', 'non');
  await ipad.getByRole('button', { name: 'Valider la réception' }).click();
  await see(ipad, 'Décris le problème constaté');
  await ipad.fill('#rec-note', '3 bouteilles manquantes');
  await ipad.getByRole('button', { name: 'Valider la réception' }).click();
  await see(ipad, 'Livraison réceptionnée, stock mis à jour');
  await ipad.getByRole('link', { name: 'Stocks' }).first().click();
  await ipad.locator('[data-product="Gin"]').getByLabel('Quantité de Gin').getByText('7', { exact: true }).waitFor();          // 1 + 6
  await ipad.locator('[data-product="Vin blanc"]').getByLabel('Quantité de Vin blanc').getByText('21', { exact: true }).waitFor();   // 9 + 12
  await shot(ipad, '13m-ipad-stocks');
  await ipad.getByRole('button', { name: /Terminer/ }).click();
  await see(ipad, 'Scanne ce code pour pointer');
  await boss.goto(APP + '#/commandes');
  await boss.locator('[data-order="Cave Garonne"]').getByText('Problème signalé').waitFor();
  step("sur l'iPad, la livraison est réceptionnée et le stock mis à jour");

  // 13 sexies. Réservations : un client réserve sur la page publique, l'équipe suit, le client annule, le gérant règle.
  const client = await open('client', { width: 390, height: 844 });
  await client.goto(APP + '#/reserver');
  await see(client, 'Réserver une table');
  await client.getByRole('button', { name: '10 ou plus' }).click();
  await see(client, 'À partir de 10 personnes');
  await client.getByRole('button', { name: '4 personnes', exact: true }).click();
  const bookDay = await client.evaluate(() => {
    const now = new Date();
    let n = 1;
    while (new Date(now.getFullYear(), now.getMonth(), now.getDate() + n).getDay() !== 2) n++;   // prochain mardi
    const d = new Date(now.getFullYear(), now.getMonth(), now.getDate() + n);
    return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`;
  });
  await client.fill('#book-day', bookDay);
  const hours = client.getByRole('group', { name: 'Heure' });
  await hours.getByRole('button', { name: '22:00' }).waitFor();
  assert.equal(await hours.getByRole('button', { name: '22:30' }).count(), 0, 'le mardi, le dernier créneau est 22 h');
  assert.equal(await hours.getByRole('button', { name: '14:30' }).count(), 0, 'le mardi, la cuisine ferme à 14 h 30 : dernier créneau du midi à 14 h');
  assert.equal(await hours.getByRole('button', { name: '17:00' }).count(), 0, "pas de créneau l'après-midi");
  await hours.getByRole('button', { name: '19:00' }).waitFor();
  await hours.getByRole('button', { name: '20:00' }).click();
  await client.fill('#book-name', 'Camille Roux');
  await client.fill('#book-phone', '06 11 22 33 44');
  await client.fill('#book-note', 'Anniversaire');
  await noOverflow(client, 'page publique de réservation');
  await shot(client, '13n-reserver');
  await client.getByRole('button', { name: /Réserver pour 4 personnes/ }).click();
  await see(client, "C'est réservé");
  await shot(client, '13o-reserve');
  const manage = await client.getByRole('link', { name: 'Voir ou annuler ma réservation' }).getAttribute('href');
  assert.match(manage, /#\/reservation\?r=[0-9a-f-]{36}&c=[0-9a-f]{20}$/);
  step('un client réserve en ligne, sans compte, et reçoit son lien');

  await theo.goto(APP + '#/reservations');
  await theo.fill('#res-day', bookDay);
  const camille = theo.locator('[data-res="Camille Roux"]');
  await camille.getByText('Camille Roux · 4 pers.').waitFor();
  await camille.getByText(/En ligne · 0611223344/).waitFor();
  await camille.getByText('Anniversaire').waitFor();
  await theo.getByRole('button', { name: 'Réservation', exact: true }).click();
  await theo.fill('#res-name', 'Table Martin');
  await theo.fill('#res-party', '12');
  await theo.fill('#res-slot', '21:00');
  await theo.fill('#res-table', 'Grande table');
  await theo.getByRole('button', { name: 'Enregistrer' }).click();
  await see(theo, 'Réservation ajoutée');
  await theo.locator('[data-res="Table Martin"]').getByText('Table Martin · 12 pers.').waitFor();
  await see(theo, 'Soir · 16 couverts');
  await noOverflow(theo, 'réservations');
  await shot(theo, '13p-reservations');

  await client.goto(manage);
  await see(client, 'Votre réservation');
  await client.getByRole('button', { name: 'Annuler ma réservation' }).click();
  await client.getByRole('button', { name: 'Oui, annuler' }).click();
  await see(client, 'Votre réservation est bien annulée');
  await theo.reload();
  await theo.fill('#res-day', bookDay);
  await theo.locator('[data-res="Camille Roux"]').getByText('Annulée').waitFor();
  await theo.locator('[data-res="Camille Roux"]').getByRole('button', { name: 'Rétablir' }).click();
  await see(theo, 'Camille Roux : de nouveau attendu');
  await theo.locator('[data-res="Table Martin"]').getByRole('button', { name: 'Arrivés' }).click();
  await theo.locator('[data-res="Table Martin"]').getByText('À table').waitFor();
  step("l'équipe voit la réservation en ligne, en saisit une, le client annule avec son lien");

  await boss.goto(APP + '#/reservations');
  await boss.getByRole('button', { name: 'Réglages et lien de réservation' }).click();
  assert.match(await boss.inputValue('#bk-link'), /#\/reserver$/);
  await boss.fill('#bk-phone', '05 61 00 00 00');
  await boss.fill('#bk-cap', '14');
  await boss.getByLabel('Mardi, dernier créneau').fill('21:00');
  await shot(boss, '13q-reglages-reservations');
  await boss.getByRole('button', { name: 'Enregistrer les réglages' }).click();
  await see(boss, 'Réglages des réservations enregistrés');
  await client.goto(APP + '#/reserver');
  await client.getByRole('button', { name: '10 ou plus' }).click();
  await see(client, '05 61 00 00 00');
  await client.getByRole('button', { name: '4 personnes', exact: true }).click();
  await client.fill('#book-day', bookDay);
  await hours.getByRole('button', { name: '20:30' }).waitFor();
  assert.equal(await hours.getByRole('button', { name: '21:00' }).count(), 0, 'à 21 h, 12 couverts sur 14 : plus de place pour 4');
  assert.equal(await hours.getByRole('button', { name: '21:30' }).count(), 0, 'le gérant a ramené le dernier créneau du mardi à 21 h');
  step('le gérant règle la capacité et les créneaux ; la page publique suit');

  // Demandes à valider : à partir de 6 personnes, la réservation en ligne attend la réponse de l'équipe.
  await boss.getByRole('button', { name: 'Réglages et lien de réservation' }).click();
  await boss.selectOption('#bk-review', '6');
  await boss.getByRole('button', { name: 'Enregistrer les réglages' }).click();
  await see(boss, 'Réglages des réservations enregistrés');
  await client.goto(APP + '#/reserver');
  await client.reload();
  await client.getByRole('button', { name: '7 personnes', exact: true }).click();
  await client.fill('#book-day', bookDay);
  await hours.getByRole('button', { name: '19:30' }).click();
  await client.locator('#book-review').getByText("l'équipe confirme chaque réservation").waitFor();
  await client.fill('#book-name', 'Groupe Lefèvre');
  await client.fill('#book-phone', '06 22 33 44 55');
  await client.fill('#book-email', 'lefevre@exemple.fr');
  await client.getByRole('button', { name: /Demander une table pour 7 personnes/ }).click();
  await see(client, 'Demande envoyée');
  await shot(client, '13q2-demande-envoyee');
  const follow = await client.getByRole('link', { name: 'Suivre ma demande' }).getAttribute('href');
  await client.goto(follow);
  await see(client, 'Demande en attente');
  await theo.goto(APP + '#/reservations');
  await theo.reload();
  const ask = theo.locator('#res-pending [data-ask="Groupe Lefèvre"]');
  await ask.getByText('Groupe Lefèvre · 7 pers.').waitFor();
  await see(theo, 'Demandes à valider · 1');
  await noOverflow(theo, 'demandes à valider');
  await shot(theo, '13q3-demandes-a-valider');
  await ask.getByRole('button', { name: 'Accepter' }).click();
  await see(theo, 'Groupe Lefèvre : réservation confirmée');
  await theo.locator('#res-pending').waitFor({ state: 'detached' });
  await client.reload();
  await see(client, 'Votre réservation confirmée');
  step("à partir de 6 personnes, la réservation en ligne est une demande : l'équipe l'accepte, le client le voit");

  await theo.getByRole('button', { name: 'Réservation', exact: true }).click();
  await theo.fill('#res-d', bookDay);
  await theo.fill('#res-name', 'Famille Roche');
  await theo.fill('#res-party', '3');
  await theo.fill('#res-slot', '12:30');
  await theo.fill('#res-email', 'roche@exemple.fr');
  assert.ok(await theo.locator('#res-notify').isChecked(), 'la confirmation par e-mail est proposée');
  await shot(theo, '13q4-reservation-telephone');
  await theo.getByRole('button', { name: 'Enregistrer' }).click();
  await see(theo, 'Réservation ajoutée, confirmation envoyée par e-mail');
  await theo.fill('#res-day', bookDay);
  await theo.locator('[data-res="Famille Roche"]').getByText('Famille Roche · 3 pers.').waitFor();
  step("une réservation prise au téléphone part avec sa confirmation par e-mail");

  // Une grande table pour un groupe, sans privatiser la salle : une demande à valider dans Réservations, pas un événement.
  await client.goto(APP + '#/privatiser');
  await see(client, 'Votre groupe ou votre événement à la Nuba');
  assert.equal(await client.inputValue('#pe-kind'), 'groupe', 'la grande table est proposée en premier');
  await client.fill('#pe-day', bookDay);
  await client.fill('#pe-guests', '14');
  await client.selectOption('#pe-slot', '20:00');
  await client.fill('#pe-name', 'Équipe Garnier');
  await client.fill('#pe-company', 'Atelier Garnier');
  await client.fill('#pe-phone', '06 33 44 55 66');
  await client.fill('#pe-email', 'garnier@exemple.fr');
  await client.fill('#pe-message', "Pot de fin d'année");
  await noOverflow(client, 'demande de grande table');
  await shot(client, '13q5-grande-table');
  await client.getByRole('button', { name: 'Demander une table' }).click();
  await see(client, 'Demande envoyée');
  await see(client, '14 personnes, au nom de Équipe Garnier');
  assert.match(await client.getByRole('link', { name: 'Suivre ma demande' }).getAttribute('href'), /#\/reservation\?r=[0-9a-f-]{36}&c=[0-9a-f]{20}$/);
  await theo.goto(APP + '#/reservations');
  await theo.reload();
  const garnierAsk = theo.locator('#res-pending [data-ask="Équipe Garnier"]');
  await garnierAsk.getByText('Équipe Garnier · 14 pers.').waitFor();
  await garnierAsk.getByText(/Atelier Garnier · Pot de fin d'année/).waitFor();
  await garnierAsk.getByRole('button', { name: 'Accepter' }).click();
  await see(theo, 'Équipe Garnier : réservation confirmée');
  await theo.goto(APP + '#/evenements');
  await theo.getByRole('button', { name: 'Voir les passés' }).waitFor();
  assert.equal(await theo.locator('[data-event*="Garnier"]').count(), 0, 'la grande table ne va pas dans les événements');
  step("une grande table pour un groupe arrive dans Réservations, en demande à valider, pas dans Événements");

  // Le numéro de table : Théo le note d'un geste depuis la liste, Hugo le change sur l'iPad.
  await theo.goto(APP + '#/reservations');
  await theo.fill('#res-day', bookDay);
  const garnier = theo.locator('[data-res="Équipe Garnier"]');
  await garnier.getByRole('button', { name: 'Noter la table de Équipe Garnier' }).click();
  await theo.fill('#res-table-quick', '12');
  await shot(theo, '13q6-numero-de-table');
  await theo.getByRole('dialog').getByRole('button', { name: 'Enregistrer' }).click();
  await see(theo, 'Équipe Garnier : Table 12');
  await garnier.getByRole('button', { name: 'Table 12, pour Équipe Garnier : changer' }).waitFor();
  await theo.locator('[data-res="Table Martin"]').getByRole('button', { name: 'Grande table, pour Table Martin : changer' }).waitFor();
  await noOverflow(theo, 'réservations avec tables');
  await shot(theo, '13q7-reservations-tables');
  await ipad.getByRole('button', { name: "Utiliser l'appli sur cet appareil" }).click();
  await ipad.getByRole('dialog').getByRole('button', { name: /Hugo/ }).click();
  await ipad.fill('#pin-code', '2580');
  await see(ipad, 'Bonjour Hugo');
  await ipad.getByRole('link', { name: 'Réservations' }).first().click();
  await ipad.fill('#res-day', bookDay);
  await ipad.locator('[data-res="Équipe Garnier"]').getByRole('button', { name: 'Table 12, pour Équipe Garnier : changer' }).click();
  await ipad.fill('#res-table-quick', '12 + 13');
  await ipad.getByRole('dialog').getByRole('button', { name: 'Enregistrer' }).click();
  await see(ipad, 'Équipe Garnier : 12 + 13');
  await ipad.locator('[data-res="Famille Roche"]').getByRole('button', { name: 'Noter la table de Famille Roche' }).click();
  await ipad.fill('#res-table-quick', '4');
  await ipad.getByRole('dialog').getByRole('button', { name: 'Enregistrer' }).click();
  await see(ipad, 'Famille Roche : Table 4');
  await ipad.locator('[data-res="Famille Roche"]').getByRole('button', { name: 'Table 4, pour Famille Roche : changer' }).click();
  await ipad.getByRole('button', { name: 'Retirer la table' }).click();
  await see(ipad, 'Famille Roche : table retirée');
  await ipad.locator('[data-res="Famille Roche"]').getByRole('button', { name: 'Noter la table de Famille Roche' }).waitFor();
  await ipad.getByRole('button', { name: /Terminer/ }).click();
  await see(ipad, 'Scanne ce code pour pointer');
  step("le numéro de table se note d'un geste depuis la liste des réservations, sur le téléphone comme sur l'iPad");

  // Un jour précis fermé à la réservation en ligne : le soir, puis toute la journée ; l'équipe le voit, les clients n'ont plus d'heure.
  const [closeDay, closeLong] = await client.evaluate((d) => {
    const x = new Date(d + 'T12:00:00');
    x.setDate(x.getDate() + 1);   // le mercredi qui suit
    return [`${x.getFullYear()}-${String(x.getMonth() + 1).padStart(2, '0')}-${String(x.getDate()).padStart(2, '0')}`, x.toLocaleDateString('fr-FR', { weekday: 'long', day: 'numeric', month: 'long' })];
  }, bookDay);
  await boss.goto(APP + '#/reservations');
  await boss.fill('#res-day', closeDay);
  await boss.getByRole('button', { name: 'Fermer la réservation en ligne ce jour-là' }).click();
  await boss.selectOption('#close-part', 'soir');
  await boss.fill('#close-note', 'Soirée privée, à bientôt !');
  await shot(boss, '13q8-fermer-un-jour');
  await boss.getByRole('dialog').getByRole('button', { name: 'Fermer la réservation en ligne' }).click();
  await see(boss, 'Réservation en ligne fermée le soir');
  await boss.getByTestId('res-closed').getByText('Réservation en ligne fermée le soir ce jour-là').waitFor();
  await theo.goto(APP + '#/reservations');
  await theo.reload();
  await theo.fill('#res-day', closeDay);
  await theo.getByTestId('res-closed').getByText('Message aux clients : « Soirée privée, à bientôt ! »').waitFor();
  assert.equal(await theo.getByRole('button', { name: 'Modifier ou rouvrir' }).count(), 0, "un équipier ne rouvre pas");
  assert.equal(await theo.locator('#res-close-day').count(), 0, "un équipier ne ferme pas");
  await noOverflow(theo, 'jour fermé en ligne');
  await shot(theo, '13q9-jour-ferme-equipe');
  await client.goto(APP + '#/reserver');
  await client.reload();
  await client.getByRole('button', { name: '2 personnes', exact: true }).click();
  await client.fill('#book-day', closeDay);
  await hours.getByRole('button', { name: '12:30' }).waitFor();
  assert.equal(await hours.getByRole('button', { name: '20:00' }).count(), 0, 'le soir fermé ne se réserve plus');
  await client.locator('#book-closed').getByText('Le soir, la réservation en ligne est fermée ce jour-là. Soirée privée, à bientôt !').waitFor();
  await boss.getByRole('button', { name: 'Modifier ou rouvrir' }).click();
  await boss.selectOption('#close-part', 'jour');
  await boss.getByRole('dialog').getByRole('button', { name: 'Enregistrer' }).click();
  await see(boss, 'Réservation en ligne fermée toute la journée');
  await client.reload();
  await client.getByRole('button', { name: '2 personnes', exact: true }).click();
  assert.ok(await client.getByRole('button', { name: `${closeLong}, réservation en ligne fermée` }).isDisabled(), 'le jour fermé est grisé');
  await client.fill('#book-day', closeDay);
  await client.locator('#book-none').getByText(/La réservation en ligne est fermée ce jour-là\. Soirée privée, à bientôt ! Pour réserver, joignez-nous/).waitFor();
  await shot(client, '13q10-jour-ferme-client');
  await client.goto(APP + '#/privatiser');
  await client.reload();
  await client.fill('#pe-day', closeDay);
  await client.locator('#pe-slot-none').getByText(/La réservation en ligne est fermée ce jour-là/).waitFor();
  await boss.getByRole('button', { name: 'Réglages et lien de réservation' }).click();
  await boss.locator(`#bk-closures [data-closure="${closeDay}"]`).getByText('Toute la journée · « Soirée privée, à bientôt ! »').waitFor();
  await boss.locator(`#bk-closures [data-closure="${closeDay}"]`).getByRole('button', { name: 'Rouvrir' }).click();
  await see(boss, 'Réservation en ligne rouverte');
  await boss.locator('#bk-closures').waitFor({ state: 'detached' });
  await boss.getByRole('button', { name: 'Fermer', exact: true }).click();
  await boss.getByTestId('res-closed').waitFor({ state: 'detached' });
  await client.goto(APP + '#/reserver');
  await client.reload();
  await client.getByRole('button', { name: '2 personnes', exact: true }).click();
  await client.fill('#book-day', closeDay);
  await hours.getByRole('button', { name: '20:00' }).waitFor();
  step("le gérant ferme la réservation en ligne un jour précis (le soir, puis toute la journée) et la rouvre ; l'équipe le voit, le site ne propose plus d'heure");

  // 13 septies. Événements et fichier clients.
  await client.goto(APP + '#/privatiser');
  await client.reload();
  await see(client, 'Votre groupe ou votre événement à la Nuba');
  await client.selectOption('#pe-kind', 'privatisation');
  const evtDay = await client.evaluate(() => { const d = new Date(Date.now() + 30 * 86400000); return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`; });
  await client.fill('#pe-day', evtDay);
  await client.fill('#pe-guests', '40');
  await client.fill('#pe-name', 'Nadia Benali');
  await client.fill('#pe-phone', '12');
  await client.fill('#pe-message', 'Anniversaire, cocktail dînatoire');
  await noOverflow(client, 'demande de privatisation');
  await client.getByRole('button', { name: 'Envoyer ma demande' }).click();
  await see(client, 'Indiquez votre nom et un numéro de téléphone valide');
  await client.fill('#pe-phone', '06 55 44 33 22');
  await client.getByRole('button', { name: 'Envoyer ma demande' }).click();
  await see(client, 'Demande envoyée');
  step('un client envoie une demande de privatisation depuis la page publique');

  await boss.goto(APP + '#/');
  await see(boss, "Demandes d'événement");
  await boss.goto(APP + '#/evenements');
  await boss.locator('[data-event="Privatisation, Nadia Benali"]').click();
  await boss.fill('#evt-title', 'Anniversaire de Nadia');
  await boss.selectOption('#evt-status', 'acompte');
  await boss.fill('#evt-time', '19:30');
  await boss.fill('#evt-amount', '1280');
  await boss.fill('#evt-deposit', '384');
  await boss.check('#evt-paid');
  await boss.fill('#evt-details', 'Cocktail dînatoire, 32 € par personne');
  await boss.getByRole('button', { name: 'Enregistrer' }).click();
  await see(boss, 'Événement enregistré');
  const nadia = boss.locator('[data-event="Anniversaire de Nadia"]');
  await nadia.getByText('Acompte reçu').waitFor();
  await nadia.getByText(/40 pers\. · Nadia Benali · préparation 0\/5/).waitFor();
  await nadia.click();
  await boss.fill('#evt-task', 'Gâteau du client : prévoir le frigo');
  await boss.getByRole('button', { name: 'Ajouter', exact: true }).click();
  await boss.locator('button.row', { hasText: 'Gâteau du client' }).waitFor();
  await shot(boss, '13r-evenement');
  await boss.getByRole('button', { name: 'Fermer' }).click();
  await boss.getByRole('button', { name: 'Événement', exact: true }).click();
  await boss.selectOption('#evt-kind', 'exposition');
  await boss.fill('#evt-title', 'Lignes de nuit');
  const todayKey = await boss.evaluate(() => { const d = new Date(Date.now() - 5 * 3600000); return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`; });
  await boss.fill('#evt-day', todayKey);
  await boss.fill('#evt-end', evtDay);
  await boss.getByRole('button', { name: 'Enregistrer' }).click();
  await see(boss, 'Événement créé');
  await boss.goto(APP + '#/');
  await see(boss, "Exposition, aujourd'hui");
  step('le gérant chiffre la demande, complète la préparation, crée une exposition');

  await theo.goto(APP + '#/evenements');
  await theo.locator('[data-event="Anniversaire de Nadia"]').click();
  await see(theo, 'Cocktail dînatoire, 32 € par personne');
  assert.equal(await theo.locator('#evt-amount').count(), 0, "un équipier ne voit pas le formulaire du gérant");
  await theo.locator('button.row', { hasText: 'Menu validé avec la cuisine' }).click();
  await see(theo, 'Fait par Théo');
  await noOverflow(theo, 'événement');
  await shot(theo, '13s-evenement-equipier');
  await theo.getByRole('button', { name: 'Fermer' }).click();
  await theo.goto(APP + '#/clients');
  await theo.locator('[data-customer="Nadia Benali"]').getByText('0655443322').waitFor();
  await theo.getByRole('button', { name: 'Fiche', exact: true }).click();
  await theo.fill('#cust-name', 'Trio Django');
  await theo.selectOption('#cust-kind', 'artiste');
  await theo.fill('#cust-phone', '06 99 88 77 66');
  await theo.getByRole('button', { name: 'Enregistrer' }).click();
  await see(theo, 'Fiche ajoutée');
  await theo.getByRole('button', { name: 'Artistes' }).click();
  await theo.locator('[data-customer="Trio Django"]').waitFor();
  await noOverflow(theo, 'clients');
  step("l'équipe lit l'événement, coche la préparation et tient le fichier clients");

  // Une privatisation qui ne prend pas toute la salle devient une réservation, avec sa table.
  await client.goto(APP + '#/privatiser');
  await client.reload();
  await client.selectOption('#pe-kind', 'privatisation');
  await client.fill('#pe-day', evtDay);
  await client.fill('#pe-guests', '25');
  await client.fill('#pe-name', 'Club Rando');
  await client.fill('#pe-phone', '06 77 88 99 00');
  await client.fill('#pe-email', 'rando@exemple.fr');
  await client.fill('#pe-message', 'Repas après la sortie');
  await client.getByRole('button', { name: 'Envoyer ma demande' }).click();
  await see(client, 'Demande envoyée');
  await boss.goto(APP + '#/evenements');
  await boss.reload();
  await boss.locator('[data-event="Privatisation, Club Rando"]').click();
  await boss.getByRole('button', { name: 'Pas toute la salle ? En faire une réservation' }).click();
  assert.equal(await boss.inputValue('#evt-res-party'), '25', 'le nombre de personnes de la demande');
  await boss.fill('#evt-res-time', '20:30');
  await boss.fill('#evt-res-table', '5');
  assert.ok(await boss.locator('#evt-res-mail').isChecked(), 'la confirmation au client est proposée');
  await noOverflow(boss, 'privatisation en réservation');
  await shot(boss, '13s2-privatisation-en-reservation');
  await boss.getByRole('button', { name: 'Faire la réservation' }).click();
  await see(boss, 'Réservation faite, confirmation envoyée au client');
  await boss.locator('[data-event="Anniversaire de Nadia"]').waitFor();
  assert.equal(await boss.locator('[data-event="Privatisation, Club Rando"]').count(), 0, "la demande a quitté les événements");
  await boss.goto(APP + '#/reservations');
  await boss.fill('#res-day', evtDay);
  const rando = boss.locator('[data-res="Club Rando"]');
  await rando.getByText('Club Rando · 25 pers.').waitFor();
  await rando.getByText(/Repas après la sortie/).waitFor();
  await rando.getByRole('button', { name: 'Table 5, pour Club Rando : changer' }).waitFor();
  step("une privatisation qui ne prend pas toute la salle devient une réservation confirmée, avec sa table, et quitte les événements");

  // 13 octies. Pilotage : fiches techniques, pannes et échéances, procédures.
  await boss.goto(APP + '#/fiches');
  await boss.getByRole('button', { name: 'Fiche', exact: true }).click();
  await boss.fill('#rec-name', 'Gin tonic');
  await boss.fill('#rec-category', 'Cocktails');
  await boss.fill('#rec-sale', '9');
  await boss.selectOption('#rec-vat', '20');
  await boss.getByRole('button', { name: 'Ajouter un ingrédient' }).click();
  await boss.getByLabel('Ingrédient 1, produit du stock').selectOption({ label: 'Gin (bouteille 70 cl)' });
  await boss.getByLabel('Ingrédient 1, quantité').fill('4');
  await boss.getByLabel('Ingrédient 1, unité').fill('cl');
  await boss.getByLabel('Ingrédient 1, contenance du produit').fill('70');
  await boss.getByRole('button', { name: 'Ajouter un ingrédient' }).click();
  await boss.getByLabel('Ingrédient 2, nom').fill('Tonic');
  await boss.getByLabel('Ingrédient 2, quantité').fill('12');
  await boss.getByLabel('Ingrédient 2, unité').fill('cl');
  await boss.getByLabel('Ingrédient 2, coût').fill('0,30');
  // Gin : 4 cl sur 70 à 21 € = 1,20 € ; tonic 0,30 € ; prix hors taxe 9 / 1,2 = 7,50 € ; coût 20 %.
  await boss.locator('.stat', { hasText: 'coût par portion' }).getByText('1,50 €').waitFor();
  await boss.locator('.stat', { hasText: 'du prix hors taxe' }).getByText('20 %').waitFor();
  await boss.locator('.stat', { hasText: 'marge par portion' }).getByText('6,00 €').waitFor();
  await boss.fill('#rec-method', 'Verre rempli de glace, gin, tonic, zeste de citron vert.');
  await boss.getByRole('group', { name: 'Allergènes' }).getByRole('button', { name: 'sulfites' }).click();
  await shot(boss, '13t-fiche-technique');
  await boss.getByRole('button', { name: 'Enregistrer' }).click();
  await see(boss, 'Fiche créée');
  await boss.locator('[data-recipe="Gin tonic"]').getByText('20 % de coût').waitFor();
  await theo.goto(APP + '#/fiches');
  await theo.locator('[data-recipe="Gin tonic"]').click();
  await see(theo, 'Verre rempli de glace');
  assert.equal(await theo.getByText('coût par portion').count(), 0, "un équipier ne voit pas les coûts");
  await noOverflow(theo, 'fiche technique');
  await theo.getByRole('button', { name: 'Fermer' }).click();
  await theo.getByRole('button', { name: 'Tableau des allergènes' }).click();
  await theo.getByRole('dialog').getByText('sulfites').waitFor();
  await theo.getByRole('button', { name: 'Fermer' }).click();
  step('fiches techniques : coût et marge pour le gérant, recette et allergènes pour l\'équipe');

  await theo.goto(APP + '#/maintenance');
  await theo.getByRole('button', { name: 'Signaler une panne' }).click();
  await theo.fill('#iss-title', 'Frigo du bar qui goutte');
  await theo.fill('#iss-place', 'Bar');
  await theo.check('#iss-urgent');
  await theo.getByRole('button', { name: 'Signaler', exact: true }).click();
  await see(theo, 'Panne signalée');
  assert.equal(await theo.getByRole('button', { name: 'Échéances', exact: true }).count(), 0, "un équipier ne voit pas les échéances");
  await noOverflow(theo, 'maintenance');
  await boss.goto(APP + '#/');
  await see(boss, 'Pannes en cours');
  await see(boss, '1 urgente');
  await boss.goto(APP + '#/maintenance');
  await boss.locator('[data-issue="Frigo du bar qui goutte"]').click();
  await boss.fill('#iss-resolution', 'Joint remplacé');
  await boss.getByRole('button', { name: 'Réparée', exact: true }).click();
  await see(boss, 'Panne réparée');
  await boss.getByRole('button', { name: 'Échéances', exact: true }).click();
  await boss.getByRole('button', { name: 'Extincteurs : vérification' }).click();
  const due10 = await boss.evaluate(() => { const d = new Date(Date.now() - 5 * 3600000 + 10 * 86400000); return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`; });
  await boss.fill('#dl-due', due10);
  await boss.getByRole('button', { name: 'Enregistrer' }).click();
  await see(boss, 'Échéance ajoutée');
  const ext = boss.locator('[data-deadline="Extincteurs : vérification"]');
  await ext.getByText('Dans 10 j').waitFor();
  await shot(boss, '13u-echeances');
  await boss.goto(APP + '#/');
  await see(boss, '1 échéance dans les 30 jours');
  await boss.goto(APP + '#/maintenance');
  await boss.getByRole('button', { name: 'Échéances', exact: true }).click();
  await ext.getByRole('button', { name: 'Fait' }).click();
  await see(boss, 'prochaine échéance reportée');
  step("pannes signalées par l'équipe, échéances suivies par le gérant");

  await theo.goto(APP + '#/');
  await see(theo, 'Procédures à lire');
  await theo.goto(APP + '#/procedures');
  await theo.locator('[data-procedure="Hygiène : les gestes de base"]').click();
  await theo.getByRole('button', { name: "J'ai lu et compris" }).click();
  await see(theo, 'Lecture confirmée');
  await theo.locator('[data-procedure="Hygiène : les gestes de base"]').getByText('Lue', { exact: true }).waitFor();
  await noOverflow(theo, 'procédures');
  await boss.goto(APP + '#/procedures');
  await boss.locator('[data-procedure="Hygiène : les gestes de base"]').click();
  await boss.getByRole('dialog').locator('.row', { hasText: 'Théo Martin' }).getByText(/Lue le/).waitFor();
  await boss.getByRole('dialog').locator('.row', { hasText: 'Inès Durand' }).getByText('Pas encore').waitFor();
  await boss.getByRole('button', { name: 'Fermer' }).click();
  await boss.getByRole('button', { name: 'Procédure', exact: true }).click();
  await boss.fill('#proc-title', 'Fermeture de la caisse');
  await boss.fill('#proc-category', 'Service');
  await boss.fill('#proc-body', 'Compter le fond de caisse.\nRanger l\'enveloppe au coffre.');
  await boss.getByRole('button', { name: 'Enregistrer' }).click();
  await see(boss, 'Procédure créée');
  await boss.locator('[data-procedure="Fermeture de la caisse"]').waitFor();
  step('procédures : lecture confirmée par chacun, suivie par le gérant');

  // 13 nonies. Administration : le gérant confie des accès à Inès, range le lien Drive de Théo, règle les e-mails.
  await ines.goto(APP + '#/checklists');
  await ines.locator('button.row', { hasText: 'Machine à glaçons' }).waitFor();
  assert.equal(await ines.getByRole('button', { name: 'Nouvelle liste' }).count(), 0, 'sans accès, une responsable ne compose pas de liste');
  await boss.goto(APP + '#/reglages');
  await see(boss, 'Accès des responsables');
  await boss.locator('[data-lead="Inès Durand"]').getByText("Ne modifie rien pour l'instant").waitFor();
  await boss.locator('[data-lead="Inès Durand"]').click();
  await boss.locator('input[data-area="checklists"]').check();
  await boss.locator('input[data-area="stocks"]').check();
  await shot(boss, '13x-acces-responsable');
  await boss.getByRole('button', { name: 'Enregistrer' }).click();
  await see(boss, 'Accès de Inès enregistrés');
  await boss.locator('[data-lead="Inès Durand"]').getByText('Checklists, Stocks et commandes').waitFor();
  await ines.reload();
  await ines.getByRole('button', { name: 'Nouvelle liste' }).click();
  await ines.fill('#cl-name', 'Terrasse');
  await ines.getByLabel('Case 1').fill('Sortir les parasols');
  await ines.getByRole('button', { name: 'Enregistrer' }).click();
  await see(ines, 'Liste créée');
  await ines.goto(APP + '#/stocks');
  await ines.getByRole('button', { name: 'Produit', exact: true }).waitFor();
  await ines.goto(APP + '#/fiches');
  await ines.getByRole('heading', { name: 'Fiches techniques' }).waitFor();
  assert.equal(await ines.getByRole('button', { name: 'Fiche', exact: true }).count(), 0, 'pas de fiche technique sans cet accès');
  assert.equal(await ines.getByRole('link', { name: 'Administration' }).count(), 0, "une responsable ne voit pas l'administration");
  step('le gérant confie checklists et stocks à une responsable, qui les tient, et rien de plus');

  // Checklists selon le planning : chaque liste a son poste ; une liste de la semaine a son jour, rappelé la veille.
  const sd = await boss.evaluate(() => {
    const p = (x) => String(x).padStart(2, '0');
    const k = (d) => `${d.getFullYear()}-${p(d.getMonth() + 1)}-${p(d.getDate())}`;
    const n = new Date(Date.now() - 5 * 3600000);
    const t = new Date(n.getFullYear(), n.getMonth(), n.getDate() + 1);
    return { today: k(n), tomorrow: k(t), wd: ((t.getDay() + 6) % 7) + 1 };
  });
  await boss.goto(APP + '#/planning');
  await boss.getByRole('button', { name: 'Service', exact: true }).click();
  await boss.selectOption('#shift-who', { label: 'Théo Martin' });
  await boss.fill('#shift-day', sd.today);
  await boss.fill('#shift-start', '06:00');
  await boss.fill('#shift-end', '07:00');
  await boss.fill('#shift-area', 'Bar');
  await boss.getByRole('button', { name: 'Enregistrer' }).click();
  await see(boss, 'Service ajouté');
  // Inès est en salle le lendemain (jour de service suivant), le matin.
  await boss.getByRole('button', { name: 'Service', exact: true }).click();
  await boss.selectOption('#shift-who', { label: 'Inès Durand' });
  await boss.fill('#shift-day', sd.tomorrow);
  await boss.fill('#shift-start', '10:00');
  await boss.fill('#shift-end', '11:00');
  await boss.fill('#shift-area', 'Salle');
  await boss.getByRole('button', { name: 'Enregistrer' }).click();
  await see(boss, 'Service ajouté');
  await boss.goto(APP + '#/checklists');
  await boss.reload();
  for (const [list, poste] of [['Ouverture bar', 'Bar'], ['Ouverture cuisine', 'Cuisine']]) {
    await boss.getByRole('group', { name: 'Listes' }).getByRole('button', { name: new RegExp(`^${list}`) }).click();
    await boss.getByRole('button', { name: 'Modifier cette liste' }).click();
    await boss.selectOption('#cl-area', poste);
    await boss.getByRole('button', { name: 'Enregistrer' }).click();
    await see(boss, 'Liste enregistrée');
  }
  await boss.getByRole('button', { name: 'Nouvelle liste' }).click();
  await boss.fill('#cl-name', 'Vitres de la salle');
  await boss.selectOption('#cl-frequency', 'weekly');
  await boss.selectOption('#cl-area', 'Salle');
  await boss.selectOption('#cl-weekday', String(sd.wd));
  await boss.getByLabel('Case 1').fill('Laver les vitres');
  await shot(boss, '13zd-checklist-poste-jour');
  await boss.getByRole('button', { name: 'Enregistrer' }).click();
  await see(boss, 'Liste créée');
  await boss.locator('[data-list="Vitres de la salle"]').getByText(/Chaque semaine, le .* · Salle/).waitFor();
  // Théo, au bar aujourd'hui, voit les listes du bar ; pas celle de la cuisine.
  await theo.goto(APP + '#/');
  await theo.reload();
  await theo.locator('[data-my-list="Ouverture bar"]').waitFor();
  assert.equal(await theo.locator('[data-my-list="Ouverture cuisine"]').count(), 0, 'pas la liste de la cuisine');
  await shot(theo, '13ze-mes-checklists');
  await theo.locator('[data-my-list="Ouverture bar"]').click();
  await theo.getByRole('button', { name: "Pour moi aujourd'hui", pressed: true }).waitFor();
  await theo.locator('[data-list="Ouverture bar"]').waitFor();
  assert.equal(await theo.getByRole('group', { name: 'Listes' }).getByRole('button', { name: /^Ouverture cuisine/ }).count(), 0, 'seulement ses listes du jour');
  // Inès, en salle demain, voit le rappel sur Aujourd'hui ; pas d'e-mail (l'équipe ne reçoit que son planning, 0034).
  await ines.goto(APP + '#/');
  await ines.reload();
  await ines.locator('[data-tomorrow]').getByText('Vitres de la salle (1 tâche)').waitFor();
  const sent = execFileSync('psql', [process.env.DB_URL, '-Atc',
    // Les e-mails ne sont activés qu'à l'étape suivante : on les ouvre le temps de l'envoi, puis on remet l'état d'avant.
    `update public.email_settings set enabled = true, sender_email = 'appli@nuba.test' where true;
     select public.send_task_reminders(('${sd.today}'::date + time '18:00') at time zone 'Europe/Paris');
     select count(*) from public.email_outbox where kind = 'rappel_taches' and to_email = 'ines@nuba.test' and body like '%Vitres de la salle (Salle) :%- Laver les vitres%';
     update public.email_settings set enabled = false, sender_email = '' where true;
     delete from public.email_outbox where kind = 'rappel_taches';`]).toString().trim().split('\n').filter((l) => !/^UPDATE|^DELETE/.test(l));
  assert.equal(sent[1], '0', `pas d'e-mail de tâches pour Inès (${sent.join(' / ')})`);
  await boss.goto(APP + '#/reglages');
  await boss.getByRole('button', { name: 'Régler' }).click();
  assert.ok(await boss.locator('#mail-remind-tasks').isChecked(), 'le rappel des tâches est proposé');
  await boss.getByRole('button', { name: 'Fermer' }).click();
  step("checklists selon le planning : chacun voit les listes de son poste du jour ; la liste de la semaine est rappelée la veille, à l'écran et par e-mail");

  await boss.goto(APP + '#/equipe');
  await boss.locator('button.row', { hasText: 'Inès Durand' }).getByText('Gère : Checklists, Stocks et commandes').waitFor();
  await boss.locator('button.row', { hasText: 'Théo Martin' }).click();
  await boss.fill('#m-folder', 'https://drive.google.com/drive/folders/exemple');
  await boss.getByRole('button', { name: 'Enregistrer' }).click();
  await see(boss, 'Fiche enregistrée');
  await boss.locator('button.row', { hasText: 'Théo Martin' }).click();
  assert.equal(await boss.getByRole('link', { name: 'Ouvrir son dossier' }).getAttribute('href'), 'https://drive.google.com/drive/folders/exemple');
  await boss.getByRole('button', { name: 'Fermer' }).click();
  step("le lien du dossier Drive de chacun est rangé dans sa fiche");

  await boss.goto(APP + '#/reglages');
  await see(boss, 'Envoi coupé');
  await boss.getByRole('button', { name: 'Régler' }).click();
  await boss.locator('#mail-enabled').check();
  await boss.fill('#mail-from', 'reservations@nuba.test');
  await boss.fill('#mail-notify', 'boss@nuba.test');
  assert.ok(await boss.locator('#mail-remind').isChecked(), 'le rappel de la veille est proposé');
  await boss.getByRole('button', { name: 'Planifier les rappels' }).click();
  await see(boss, "pg_cron n'est pas activé");
  await shot(boss, '13y-emails');
  await boss.getByRole('button', { name: 'Enregistrer' }).click();
  await see(boss, 'Réglages des e-mails enregistrés');
  await see(boss, 'De La Nuba <reservations@nuba.test>');
  await boss.getByRole('button', { name: 'Envoyer un essai' }).click();
  await see(boss, 'nom attendu : brevo_api_key');
  await boss.locator('.pill.bad', { hasText: 'Échec' }).first().waitFor();
  await shot(boss, '13z-administration');
  const bossPhone = await open('gérant téléphone', { width: 390, height: 844 });
  await bossPhone.goto(APP);
  await bossPhone.fill('#login-email', 'boss@nuba.test');
  await bossPhone.fill('#login-pw', PW);
  await bossPhone.getByRole('button', { name: 'Se connecter' }).click();
  await see(bossPhone, 'Bonjour Sam');
  await bossPhone.goto(APP + '#/reglages');
  await see(bossPhone, 'Accès des responsables');
  await noOverflow(bossPhone, 'administration');
  await shot(bossPhone, '13z-administration-telephone');
  step("e-mails : sans la clé dans le coffre de Supabase, l'essai dit ce qui manque");

  // 13 decies. Production : le gérant relie les mercuriales Google Sheets ; le script généré envoie fiches et commandes.
  await boss.goto(APP + '#/reglages');
  await boss.locator('[data-merc="saveurs_nomades"]').getByText('Jamais reçue').waitFor();
  await boss.getByRole('button', { name: 'Relier', exact: true }).click();
  await boss.fill('#merc-sn', 'pas un lien');
  await boss.getByRole('button', { name: 'Créer le script' }).click();
  await see(boss, 'Lien non reconnu pour Saveurs Nomades');
  await boss.fill('#merc-sn', 'https://docs.google.com/spreadsheets/d/SN_feuille_test_123/edit#gid=9006');
  await boss.fill('#merc-cm', 'https://docs.google.com/spreadsheets/d/CM_feuille_test_456/edit');
  await boss.fill('#merc-nuba', 'https://docs.google.com/spreadsheets/d/NB_feuille_test_789/edit');
  await boss.fill('#merc-tableau', 'https://docs.google.com/spreadsheets/d/TB_feuille_test_321/edit');
  await boss.fill('#merc-site', 'https://docs.google.com/spreadsheets/d/ST_feuille_test_654/edit');
  await boss.fill('#merc-docs', 'https://docs.google.com/spreadsheets/d/pas_un_dossier_123/edit');
  await boss.getByRole('button', { name: 'Créer le script' }).click();
  await see(boss, 'Lien du dossier des salariés non reconnu');
  await boss.fill('#merc-docs', 'https://drive.google.com/drive/folders/DS_dossier_test_987?usp=sharing');
  await boss.getByRole('button', { name: 'Créer le script' }).click();
  const script = await boss.inputValue('#merc-script');
  assert.match(script, /"dossierSalaries": "DS_dossier_test_987"/);
  assert.match(script, /"cleSynchro": "nuba_[0-9a-f]{64}"/);
  assert.match(script, /"saveurs_nomades": "SN_feuille_test_123"/);
  assert.match(script, /"nuba": "NB_feuille_test_789"/);
  assert.match(script, /"tableau": "TB_feuille_test_321"/);
  assert.match(script, /"site": "ST_feuille_test_654"/);
  await shot(boss, '13za-script-mercuriales');
  await boss.getByRole('button', { name: "C'est fait" }).click();
  // Tant que le script n'est pas collé et lancé, chaque feuille dit qu'elle l'attend.
  await boss.locator('[data-merc-wait="saveurs_nomades"]').getByText('En attente du nouveau script').waitFor();
  await boss.locator('[data-merc-wait="tableau"]').waitFor();
  await boss.getByTestId('merc-key').waitFor();

  // Faux Google Sheets : deux mercuriales réduites ; les envois partent vraiment vers la base locale.
  const iso = (n) => { const d = new Date(Date.now() + n * 86400000); return new Date(Date.UTC(d.getFullYear(), d.getMonth(), d.getDate())); };
  const sheets = {
    SN_feuille_test_123: { name: 'MERCURIALE SAVEURS NOMADES', tabs: {
      RECETTES: [['Recette', 'Catégorie', 'Portions produites par la fiche', 'Coût matière / portion (€)', 'Coût / portion avec pertes (€)', 'Prix de vente HT (€)', 'Coût matière %', 'État de la fiche', 'Allergènes'],
        ['Purée de patate douce', 'BASE', 1, 0.5, 0.62, '', '', 'OK', 'Lait'], ['Poulet Moutarde Miel (Mariné)', 'PROTEINE', 1, 0.9, 0.95, '', '', 'OK', 'Moutarde'], ['Brownie', 'Dessert', 10, 0.7, 0.74, 1.8, 0.41, 'OK', 'Gluten, Œufs']],
      'COMPOSITION CALCUL': [['Recette', 'Ingrédient', 'Quantité', 'Unité', 'Prix unitaire (€)', 'Coût (€)', 'Fournisseur', 'Quantité pour la liste de courses', 'Allergènes', 'Coefficient de pertes'],
        ['Purée de patate douce', 'Patate douce', 200, 'g', 0.002, 0.4, 'Primeur', 0, '', 0.25], ['Purée de patate douce', 'Beurre', 10, 'g', 0.0064, 0.064, 'Metro', 0, 'Lait', 0.05],
        ['Poulet Moutarde Miel (Mariné)', 'Cuisse de poulet s/os', 100, 'g', 0.0072, 0.72, 'Boucherie', 0, '', 0.05],
        ['Brownie', 'Oeufs', 5, 'pièce', 0.272, 1.36, 'Metro', 0, 'Œufs', 0.05], ['Brownie', 'Beurre', 200, 'g', 0.0064, 1.28, 'Metro', 0, 'Lait', 0.05]],
      PRESTATIONS: [['Date de livraison', 'Type de formule', 'Plat', 'Portions', 'Contrôle des fiches', 'Facteur base', 'Facteur protéine', 'Facteur légume', 'Facteur sauce'],
        [iso(2), 'Sur mesure', 'Purée de patate douce + Poulet Moutarde Miel (Mariné)', 100, 'OK', 0.85, 0.7, 0, 0], [iso(2), 'Dessert', 'Brownie', 80, 'OK', '', '', '', ''], [iso(-20), 'Dessert', 'Brownie', 30, 'OK', '', '', '', '']],
      'GRAMMAGES SUR MESURE': [['Grammages du plat sur mesure'], [], [], ['Recette', 'Rôle', 'Type'], ['Purée de patate douce', 'BASE', 'Purée'], ['Poulet Moutarde Miel (Mariné)', 'PROTEINE', 'Sauce incluse']],
      'PRIX INGREDIENTS': [['Catégorie', 'Ingrédient', 'Fournisseur retenu (le moins cher, automatique)', "Prix d'achat HT retenu (€, automatique)", "Unité d'achat", "Poids d'une pièce (g)", 'Prix unitaire recette (€)', 'Unité en recette'],
        ['LEGUMES', 'Patate douce', 'Primeur', 2, 'kg', '', 0.002, 'g'], ['CREMERIE', 'Beurre', 'Metro', 6.4, 'kg', '', 0.0064, 'g'],
        ['VIANDES', 'Cuisse de poulet s/os', 'Boucherie', 7.2, 'kg', '', 0.0072, 'g'], ['EPICERIE', 'Oeufs', 'Metro', 0.272, 'pièce', '', 0.272, 'pièce']],
      'HISTORIQUE PRIX': [['Date', 'Ingrédient', 'Ancien prix HT (€)', 'Nouveau prix HT (€)', 'Variation', 'Fournisseur', 'Document source', 'Statut'],
        [{ d: '31/07/2026', v: new Date(2026, 6, 31) }, 'Patate douce', 2, 2, '0,0%', 'Primeur', 'Facture test', 'Prix retenu']],
    } },
    CM_feuille_test_456: { name: 'MERCURIALE COMPTOIR MEDITERRANEEN', tabs: {
      RECETTES: [['Recette', 'Catégorie', 'Portions produites par la fiche', 'État de la fiche'], ['Taboulé oriental', 'Entrée', 1, 'OK']],
      'COMPOSITION CALCUL': [['Recette', 'Ingrédient', 'Quantité pour la fiche', 'Unité', 'Fournisseur', 'Coefficient de pertes'], ['Taboulé oriental', 'Semoule', 40, 'g', 'Metro', 0.05]],
      PRESTATIONS: [['Date de livraison', 'Catégorie', 'Plat', 'Portions', 'Contrôle des fiches'], [iso(3), 'Entrée', 'Taboulé oriental', 40, 'OK']],
    } },
    // Le tableau de bord financier (gérants seulement) : texte affiché et valeurs brutes, données inventées.
    TB_feuille_test_321: { name: 'TABLEAU DE BORD TEST', tabs: (() => {
      const e = (n) => ({ d: `${Math.round(n).toLocaleString('fr-FR').replace(/\u202f/g, ' ')} €`, v: n });
      const weeks = ['01/12', '08/12', '15/12', '22/12', '29/12', '05/01', '12/01', '19/01', '26/01', '02/02', '09/02', '16/02', '23/02'];
      const wk = [20000, 18000, 15000, 12500, 11000, 9500, 8200, 9000, 10500, 12000, 13500, 15500, 17000];
      const months = ['déc. 2026', 'janv. 2027', 'févr. 2027', 'mars 2027', 'avr. 2027', 'mai 2027'];
      const mo = [15000, 9800, 11000, 14000, 18000, 23000];
      return {
        'Tableau de bord': [
          ['Société test : tableau de bord financier'],
          ['Solde de référence du 01/12/2026.'],
          [],
          ['Trésorerie'],
          ['Solde bancaire retenu', e(20000), '01/12/2026'],
          ['Statut sur 13 semaines', 'ORANGE'],
          ['Marge de manœuvre', e(-1200), 'DÉPASSEMENT'],
          ['Seuil vert / seuil rouge', e(10000), e(5000)],
          ["Budget d'ouverture"],
          ['Encore disponible dans l\'enveloppe', e(3000), 'OK'],
          [],
          ['Alertes', '', '2 alerte(s) active(s)'],
          [],
          ['Trésorerie sous le seuil vert la semaine du 12/01 : pas de nouvelle dépense.'],
          ['Une échéance importante à régler sous 30 jours.'],
          [],
          ['Prochaines échéances (30 jours)'],
          ['Date', 'Libellé', 'Montant'],
          [{ d: '10/12/2026', v: new Date(Date.UTC(2026, 11, 10)) }, 'Assurance test', { d: '-300,00 €', v: -300 }],
          [{ d: '05/12/2026', v: new Date(Date.UTC(2026, 11, 5)) }, 'Loyer test', { d: '-1 200,00 €', v: -1200 }],
        ],
        'Tréso 13 semaines': [
          ['Trésorerie test (13 semaines)'], [],
          ['Début de semaine', '', ...weeks],
          ['Solde fin de semaine', '', ...wk.map(e)],
          ['Seuil vert', '', ...wk.map(() => e(10000))],
          ['Seuil rouge', '', ...wk.map(() => e(5000))],
          ['Statut', '', ...wk.map((v) => (v < 10000 ? 'ORANGE' : 'VERT'))],
        ],
        'Prévisionnel 12 mois': [
          ['Prévisionnel test'], [],
          ['Mois', '', ...months],
          ['Solde fin de mois', '', ...mo.map(e)],
          ['Seuil vert', '', ...mo.map(() => e(10000))],
          ['Seuil rouge', '', ...mo.map(() => e(5000))],
          ['Solde fin si le CA est inférieur de 30 % (test de résistance)', '', ...mo.map((v) => e(v * 0.7))],
        ],
        'Historique KPI': [['Date', 'Solde retenu', 'Statut 13 semaines'], ['24/11/2026', e(21000), 'VERT'], ['01/12/2026', e(20000), 'ORANGE']],
      };
    })() },
    // Le contenu du site web : programmation, rendez-vous, exposition (données inventées).
    ST_feuille_test_654: { name: 'Contenu du site test', tabs: {
      Programmation: [
        ['Date', 'Type', 'Titre', 'Description', 'Horaire', 'Entrée', 'Visible', 'Titre EN', 'Réf. Titre', 'Affiche'],
        [{ d: 'date', v: iso(5) }, 'DJ set', 'Soirée test DJ', 'House et disco.', '22h → 2h', 'Entrée libre', '', 'Test DJ night', 'Soirée test DJ', 'https://drive.google.com/file/d/AfficheTest123456/view?usp=sharing'],
        [{ d: 'date', v: iso(6) }, 'Concert', 'Concert test', 'Un trio.', '21h → 23h30', '5 €', 'OUI', '', '', ''],
        [{ d: 'date', v: iso(7) }, 'Quiz', 'Quiz masqué', '', '20h30', '', 'NON', '', '', ''],
      ],
      'Chaque semaine': [['Jour', 'Rendez-vous', 'Horaire', 'Visible'], ['Jeudi', 'Quiz test du jeudi', 'dès 20h30', 'OUI'], ['Samedi', 'Caché', '', 'NON']],
      Exposition: [['Champ', 'Français'], ["Afficher l'exposition", 'OUI'], ['Titre', 'Expo test'], ['Artiste', 'Artiste test, peintures'],
        ['Début', { d: 'date', v: iso(-2) }], ['Fin', { d: 'date', v: iso(40) }], ['Accès', 'Entrée libre']],
      'Œuvres': [['Titre', 'Technique', 'Dimensions', 'Image', 'Visible'], ['Toile test', 'Acrylique', '60 × 60 cm', '', '']],
    } },
    // La mercuriale Nuba : la carte du restaurant, en blocs (données inventées).
    NB_feuille_test_789: { name: 'MERCURIALE NUBA', tabs: {
      // Le catalogue des stocks : trois produits inventés.
      'PRIX INGREDIENTS': [
        ['Catégorie', 'Ingrédient', 'Fournisseur retenu (le moins cher, automatique)', "Prix d'achat HT retenu (€, automatique)", "Unité d'achat", "Poids d'une pièce (g)", 'Prix unitaire recette (€)', 'Unité en recette', 'Date de la facture retenue', 'Source du prix retenu', 'Allergènes', "Nom sur l'étiquette"],
        ['FRUITS / LEGUMES', 'Carottes test', 'Primeur Test', { d: '1,50 €', v: 1.5 }, 'kg', '', { d: '0,0015 €', v: 0.0015 }, 'g', '20/11/2026', 'Facture test', '', ''],
        ['CREMERIE', 'Crème liquide test', 'Primeur Test', { d: '3,80 €', v: 3.8 }, 'L', '', { d: '0,0038 €', v: 0.0038 }, 'ml', '', '', 'Lait', ''],
        ['FRUITS / LEGUMES', 'Citron jaune test', 'Primeur Test', { d: '3,10 €', v: 3.1 }, 'kg', '', { d: '0,0031 €', v: 0.0031 }, 'g', '', '', '', 'Citron'],
      ],
      'FICHES PLATS': [
        ['Fiches techniques cuisine'], [],
        ['Plat', 'Velouté test', '', '', 'État de la fiche', '', 'OK'],
        ['Catégorie', 'Entrée', '', '', 'Coût matière / portion (€)', '', 1.25, 'Allergènes', 'Lait'],
        ['Portions produites par la fiche', 2, '', '', 'Prix de vente HT (€)', '', 6.363636, 'Marge brute / portion (€)', 5.11],
        ['Prix de vente TTC carte (€)', 7, '', '', 'Coût matière %', '', 0.1964, 'Coefficient (prix TTC / coût)', 5.6],
        ['Taux de TVA (selon la catégorie)', 0.1, '', '', 'Objectif coût matière %', '', 0.25, 'Prix TTC conseillé (€)', 5.5],
        ['Ingrédient', 'Quantité nette pour la fiche', 'Unité', 'Pertes', 'Quantité brute à sortir', 'Prix unitaire (€)', 'Coût avec pertes (€)', 'Fournisseur', 'Allergènes'],
        ['Légume test', 300, 'g', 0.2, 360, 0.002, 0.72, 'Primeur', ''],
        ['Crème test', '', 'ml', 0.05, '', 0.004, '', 'Grossiste', 'Lait'],
        ['Sauce test (maison)', 40, 'g', 0, 40, 0.0025, 0.1, 'Maison', 'Lait'],
        [], [],
        ['Plat', 'Burger test', '', '', 'État de la fiche', '', 'Quantités à saisir'],
        ['Catégorie', 'Plat', '', '', 'Coût matière / portion (€)', '', '', 'Allergènes', 'Gluten, Œufs'],
        ['Portions produites par la fiche', 1, '', '', 'Prix de vente HT (€)', '', 15, 'Marge brute / portion (€)', ''],
        ['Prix de vente TTC carte (€)', 16.5, '', '', 'Coût matière %', '', '', 'Coefficient (prix TTC / coût)', ''],
        ['Taux de TVA (selon la catégorie)', 0.1, '', '', 'Objectif coût matière %', '', 0.3, 'Prix TTC conseillé (€)', ''],
        ['Ingrédient', 'Quantité nette pour la fiche', 'Unité', 'Pertes', 'Quantité brute à sortir', 'Prix unitaire (€)', 'Coût avec pertes (€)', 'Fournisseur', 'Allergènes'],
        ['Pain test', '', 'pièce', 0, '', 0.5, '', 'Boulanger', 'Gluten, Œufs'],
        [], [],
        ['Plat', '', '', '', 'État de la fiche', '', ''],
      ],
      'FICHES BOISSONS': [
        ['Boisson', 'Cocktail test', '', '', 'État de la fiche', '', 'Doses à saisir'],
        ['Catégorie', 'Cocktail', '', '', 'Coût matière / portion (€)', '', '', 'Allergènes', 'Aucun déclaré'],
        ['Portions produites par la fiche', 1, '', '', 'Prix de vente HT (€)', '', 7.5],
        ['Prix de vente TTC carte (€)', 9],
        ['Ingrédient', 'Dose (cl, g ou pièce)', 'Unité', 'Pertes', 'Quantité brute', 'Prix unitaire (€)', 'Coût avec pertes (€)', 'Fournisseur', 'Allergènes'],
        ['Rhum test', '', 'cl', 0.02, '', 0.3, '', 'Cave', ''],
      ],
      'PREPARATIONS MAISON': [
        ['Préparation', 'Sauce test (maison)', '', '', 'État de la fiche', '', 'OK'],
        ['Rendement : quantité finale obtenue', 1.2, '', '', 'Coût matière total (€)', '', 3, 'Allergènes', 'Lait'],
        ['Unité du rendement (kg, L ou pièce)', 'kg', '', '', 'Coût par kg, L ou pièce (€)', '', 2.5, 'Utilisée dans', 'Velouté test'],
        ['Unité dans les fiches', 'g', '', '', 'Coût par unité dans les fiches (€)', '', 0.0025],
        ['Rendement : poids (kg), volume (L) ou nombre de portions (pièce) obtenu en fin de recette, pesé ou compté.'],
        ['Ingrédient', 'Quantité nette pour la fiche', 'Unité', 'Pertes', 'Quantité brute à sortir', 'Prix unitaire (€)', 'Coût avec pertes (€)', 'Fournisseur', 'Allergènes'],
        ['Yaourt test', 1000, 'g', 0.05, 1050, 0.0028, 2.94, 'Grossiste', 'Lait'],
      ],
      CALCUL: [
        ['Ingrédient (base de prix)', 'Unité cuisine', 'Prix / unité cuisine (€)', 'Unité bar', 'Prix / unité bar (€)', 'Pertes', 'Fournisseur', 'Allergènes', 'Allergènes à vérifier'],
        ['Yaourt test', 'g', 0.0028, 'g', 0.0028, 0.05, 'Grossiste', 'Lait', "Vérifier l'étiquette"],
      ],
    } },
  };
  const props = new Map();
  const notes = new Map();
  // Faux Google Drive : le dossier des salariés, un dossier par personne (noms et fichiers inventés).
  const driveAt = new Date(Date.UTC(2026, 9, 1, 9));
  const driveRoot = { id: 'DS_dossier_test_987', name: 'DOSSIER SALARIES TEST', files: [], folders: [
    { id: 'DS_theo_dossier_01', name: 'THÉO MARTIN', files: [], folders: [
      { id: 'DS_theo_dpae_0001', name: 'DPAE', folders: [], files: [{ id: 'DS_fichier_dpae_01', name: 'DPAE Théo.pdf', mime: 'application/pdf', size: 12, modified: driveAt, data: 'dpae de test' }] },
      { id: 'DS_theo_contrat_01', name: 'CONTRATS DE TRAVAIL (SIGNES)', folders: [], files: [{ id: 'DS_fichier_contrat', name: 'Contrat Théo', mime: 'application/vnd.google-apps.document', size: 0, modified: driveAt, data: 'contrat de test' }] },
      { id: 'DS_theo_paie_00001', name: 'BULLETINS DE PAIE', folders: [], files: [] },
    ] },
    { id: 'DS_fiches_poste_01', name: 'FICHES DE POSTE', folders: [], files: [
      { id: 'DS_fichier_fiche_1', name: 'Serveur.pdf', mime: 'application/pdf', size: 20, modified: driveAt, data: 'fiche de poste' },
      { id: 'DS_fichier_video_1', name: 'Formation.mp4', mime: 'video/mp4', size: 60 * 1024 * 1024, modified: driveAt, data: '' },
    ] },
  ] };
  const driveIter = (xs) => { let i = 0; return { hasNext: () => i < xs.length, next: () => xs[i++] }; };
  const driveFiles = new Map();
  const driveFolder = (f) => ({ getId: () => f.id, getName: () => f.name, getFiles: () => driveIter(f.files.map(driveFile)), getFolders: () => driveIter(f.folders.map(driveFolder)) });
  const driveFile = (x) => {
    driveFiles.set(x.id, x);
    return { getId: () => x.id, getName: () => x.name, getMimeType: () => x.mime, getSize: () => x.size, getLastUpdated: () => x.modified,
      getBlob: () => ({ getBytes: () => [...Buffer.from(x.data)] }), getAs: () => ({ getBytes: () => [...Buffer.from(`PDF ${x.data}`)] }) };
  };
  const google = {
    SpreadsheetApp: { flush: () => {}, openById: (id) => ({ getName: () => sheets[id].name, getSheetByName: (n) => {
      const t = sheets[id].tabs[n];
      if (!t) return null;
      // Une case peut donner sa valeur et son texte affiché, comme Google Sheets.
      const shown = (c) => c !== null && typeof c === 'object' && !(c instanceof Date);
      return {
        getDataRange: () => ({ getValues: () => t.map((r) => r.map((c) => (shown(c) ? c.v : c))), getDisplayValues: () => t.map((r) => r.map((c) => (shown(c) ? c.d : String(c)))) }),
        // Une case : sa note et sa valeur (« Saisie hebdo » reçoit les totaux de la caisse).
        getRange: (r, c) => ({ getNote: () => notes.get(`${n}!${r},${c}`) ?? '', setNote: (v) => notes.set(`${n}!${r},${c}`, v),
          setValue: (v) => { while (t.length < r) t.push([]); t[r - 1][c - 1] = v; } }),
        // Comme une vraie feuille : des lignes vides en réserve sous les données (les nouveaux produits s'y ajoutent).
        getMaxRows: () => t.length + 20,
        insertRowsAfter: () => {},
      };
    } }) },
    PropertiesService: { getScriptProperties: () => ({ getProperty: (k) => props.get(k) ?? null, setProperty: (k, v) => props.set(k, v) }) },
    UrlFetchApp: { fetch: (url, o) => {
      // Comme UrlFetchApp : méthode, type du contenu, et un contenu en texte ou en octets (un fichier).
      const body = o.payload === undefined ? null : Array.isArray(o.payload) ? Buffer.from(o.payload) : o.payload;
      const out = execFileSync('curl', ['-s', '-w', '\n%{http_code}', '-X', (o.method || 'post').toUpperCase(), url,
        ...(body === null ? [] : ['-H', `Content-Type: ${o.contentType || 'application/json'}`]),
        ...Object.entries(o.headers).flatMap(([k, v]) => ['-H', `${k}: ${v}`]), ...(body === null ? [] : ['--data-binary', '@-'])],
      body === null ? {} : { input: body }).toString();
      const i = out.lastIndexOf('\n');
      return { getResponseCode: () => Number(out.slice(i + 1)), getContentText: () => out.slice(0, i) };
    } },
    DriveApp: {
      getFolderById: (id) => { if (id !== driveRoot.id) throw new Error('dossier introuvable'); return driveFolder(driveRoot); },
      getFileById: (id) => { const x = driveFiles.get(id); if (!x) throw new Error('fichier introuvable'); return driveFile(x); },
    },
    Utilities: { formatDate: (d) => d.toISOString().slice(0, 10), computeDigest: (_a, t) => [...createHash('sha256').update(t).digest()], base64Encode: (b) => Buffer.from(b).toString('base64'), DigestAlgorithm: { SHA_256: 1 }, Charset: { UTF_8: 1 } },
    ScriptApp: { getProjectTriggers: () => [], deleteTrigger: () => {}, newTrigger: () => ({ timeBased: () => ({ everyMinutes: () => ({ create: () => {} }) }) }) },
    console: { log: () => {} },
  };
  const gs = new Function(...Object.keys(google), `${script}\nreturn { installer, envoyerSiChangement };`)(...Object.values(google));
  gs.installer();
  await boss.reload();
  await boss.locator('[data-merc="saveurs_nomades"]').getByText('3 fiches, 3 commandes').waitFor();
  await boss.locator('[data-merc="comptoir"]').getByText('1 fiche, 1 commande').waitFor();
  await boss.locator('[data-merc="nuba"]').getByText('2 plats, 1 boisson, 1 préparation maison · 2 fiches à compléter').waitFor();
  await boss.locator('[data-merc="tableau"]').getByText(/Reçu .* gérants seulement/).waitFor();
  await boss.locator('[data-merc="site"]').getByText('2 soirées, 1 rendez-vous de la semaine, une exposition').waitFor();
  // Le dossier des salariés : trois fichiers copiés (le Google Doc en PDF), Théo reconnu, la vidéo trop lourde signalée.
  await boss.locator('[data-merc="documents"]').getByText(/Reçu .* 3 fichiers, 1 personne reconnue · gérant et comptable seulement/).waitFor();
  await boss.locator('[data-merc="documents"] [data-drive-problems]').getByText(/Trop lourd pour l.appli \(plus de 45 Mo\) : FICHES DE POSTE \/ Formation\.mp4/).waitFor();
  step('le gérant relie les mercuriales : le script Google généré envoie fiches, commandes et prix');

  // La programmation du site arrive dans Événements, affiche comprise.
  await theo.goto(APP + '#/evenements');
  await theo.reload();
  const dj = theo.locator('[data-event="Soirée test DJ"]');
  await dj.getByText('DJ set').waitFor();
  await dj.getByText(/22h → 2h/).waitFor();
  await theo.locator('[data-event="Concert test"]').waitFor();
  await theo.locator('[data-event="Expo test"]').waitFor();
  assert.equal(await theo.locator('[data-event="Quiz masqué"]').count(), 0, 'une soirée masquée dans le fichier ne vient pas');
  await theo.locator('#weekly [data-weekly="Quiz test du jeudi"]').getByText('Jeudi · dès 20h30').waitFor();
  await noOverflow(theo, 'programmation');
  await shot(theo, '13zaa-programmation');
  await dj.click();
  const djSheet = theo.getByRole('dialog');
  await djSheet.locator('[data-site-event]').waitFor();
  await djSheet.locator('img.poster, a:has-text("Voir l\'affiche")').first().waitFor();
  await djSheet.getByText('House et disco.').waitFor();
  await djSheet.getByText('Animateur ou DJ confirmé').waitFor();
  await shot(theo, '13zab-soiree-du-site');
  await djSheet.getByRole('button', { name: 'Fermer' }).click();
  step("la programmation du site arrive toute seule dans Événements : soirées, affiche, exposition, rendez-vous de la semaine");

  await theo.goto(APP + '#/production');
  // La page s'ouvre sur la cuisine Nuba ; l'appareil retient ensuite le choix de Mijote.
  await theo.getByRole('group', { name: 'Production' }).getByRole('button', { name: 'Mijote' }).click();
  await theo.locator('[data-order="Purée de patate douce + Poulet Moutarde Miel (Mariné)"]').click();
  await theo.getByRole('dialog').locator('[data-need="Patate douce"]').getByText('17,00 kg').waitFor();   // 200 g × 0,85 × 100
  await theo.getByRole('dialog').getByText('à acheter, pertes comprises : 21,25 kg').waitFor();
  await theo.getByRole('dialog').locator('[data-need="Cuisse de poulet s/os"]').getByText('7,00 kg').waitFor();
  assert.equal(await theo.getByText('Coût matière estimé').count(), 0, "un équipier ne voit pas les coûts");
  await shot(theo, '13zb-production-commande');
  await theo.getByRole('button', { name: /^Liste de courses du/ }).click();
  await theo.locator('[data-buy="Beurre"]').getByText('2,57 kg').waitFor();   // (10 × 0,85 × 100 + 200 ÷ 10 × 80) × 1,05 = 2 572,5 g
  await theo.locator('[data-buy="Oeufs"]').getByText('42 pièces').waitFor();
  // Classée par famille ; une case cochée sur le téléphone l'est aussi sur les autres appareils.
  await theo.locator('[data-family="Crèmerie"] [data-buy="Beurre"]').waitFor();
  await theo.locator('[data-family="Fruits et légumes"] [data-buy="Patate douce"]').waitFor();
  await theo.getByLabel('Beurre dans le panier').check();
  await theo.getByTestId('courses-progression').getByText(/^1 sur \d+ dans le panier$/).waitFor();
  assert.equal(await theo.locator('[data-buy="Semoule"]').count(), 0, "le taboulé du Comptoir est livré un autre jour");
  await noOverflow(theo, 'production');
  await shot(theo, '13zc-production-courses');
  step("l'équipe voit, pour chaque commande, les quantités à produire et la liste de courses par fournisseur");

  // Fiches process : le gérant importe le fichier préparé (étapes, dressage, photo) ; l'équipe l'ouvre depuis la commande.
  const procFile = 'e2e/.out/fiches-process-test.json';
  const pixel = 'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAABAAAAAMCAIAAADkharWAAAAF0lEQVR4nGPc5mXGQApgIkn1qIYRpAEA5BYBTmaiENwAAAAASUVORK5CYII=';
  fs.writeFileSync(procFile, JSON.stringify({ format: 'nuba-process-1', items: [
    { brand: 'saveurs_nomades', name: 'Purée de patate douce + Poulet Moutarde Miel (Mariné)', dressing: 'Purée au fond de la barquette.\nPoulet tranché par-dessus.', haccp: 'Fermer et étiqueter aussitôt.', photo: pixel },
    { brand: 'saveurs_nomades', name: 'Purée de patate douce', steps: '# Cuisson\nÉplucher les patates douces test.\n2. Cuire à l\'eau salée.\n# Finition\nMixer avec le beurre.', haccp: 'Refroidir sous 10 °C en moins de 2 h.' },
    { brand: 'saveurs_nomades', name: 'Poulet Moutarde Miel (Mariné)', steps: 'Mariner 12 h au froid.\nCuire à cœur à 75 °C.' },
    { brand: 'nuba', name: 'Ignorée' },
  ] }));
  await boss.goto(APP + '#/production');
  await boss.reload();
  await boss.getByRole('group', { name: 'Production' }).getByRole('button', { name: 'Mijote' }).click();
  await boss.getByRole('button', { name: 'Fiches', exact: true }).click();
  await boss.getByRole('button', { name: 'Importer des fiches process' }).click();
  await boss.setInputFiles('#process-import', procFile);
  await boss.getByTestId('process-import-count').getByText('3 fiches dans le fichier, dont 1 avec photo.').waitFor();
  await boss.getByRole('dialog').getByRole('button', { name: 'Importer', exact: true }).click();
  await see(boss, '3 fiches process importées');
  await theo.goto(APP + '#/production');
  await theo.reload();
  await theo.locator('[data-order="Purée de patate douce + Poulet Moutarde Miel (Mariné)"]').click();
  await theo.getByRole('link', { name: 'Fiche process : étapes et dressage' }).click();
  await see(theo, 'Éplucher les patates douces test.');
  await theo.locator('.process-phase h3', { hasText: 'Cuisson' }).first().waitFor();
  await theo.locator('[data-process-qty="Purée de patate douce"]').getByText('17,00 kg').waitFor();
  await see(theo, 'Cuire à cœur à 75 °C.');
  await see(theo, 'Poulet tranché par-dessus.');
  await see(theo, 'Refroidir sous 10 °C en moins de 2 h.');
  await theo.waitForFunction(() => { const i = document.querySelector('.process-figure img'); return !!i && i.complete && i.naturalWidth > 0; });
  assert.equal(await theo.getByRole('button', { name: 'Modifier' }).count(), 0, 'un équipier ne modifie pas les fiches process');
  await noOverflow(theo, 'fiche process');
  await shot(theo, '13zca-fiche-process');
  await theo.goto(APP + '#/production');
  await theo.locator('[data-order="Purée de patate douce + Poulet Moutarde Miel (Mariné)"]').waitFor();
  step('fiches process : importées par le gérant, ouvertes par l\'équipe depuis la commande, avec étapes, quantités, dressage et photo');

  await boss.goto(APP + '#/production');
  await boss.getByRole('button', { name: 'Liste de courses', exact: true }).first().click();
  await see(boss, 'Coût total estimé');
  await boss.locator('input[aria-label="Beurre dans le panier"]:checked').waitFor();   // la case cochée par Théo l'est aussi pour le gérant
  await boss.getByRole('button', { name: 'Par fournisseur' }).click();
  await boss.locator('[data-family="Metro"] [data-buy="Beurre"]').waitFor();
  await boss.getByRole('button', { name: 'Par famille' }).click();
  await boss.locator('[data-buy="Patate douce"]').getByText(/42,50/).waitFor();   // 21,25 kg × 2 €
  await boss.getByRole('button', { name: 'Fiches', exact: true }).click();
  await boss.locator('[data-merc-recipe="Brownie"]').click();
  await boss.fill('#merc-portions', '30');
  await boss.getByRole('dialog').getByText('15 pièces').waitFor();
  await boss.getByRole('dialog').getByText('coût matière 41,0 %').waitFor();
  await boss.getByRole('button', { name: 'Fermer' }).click();
  step('le gérant voit les prix, les coûts et met une fiche à l\'échelle');

  sheets.SN_feuille_test_123.tabs.PRESTATIONS[1][3] = 120;
  gs.envoyerSiChangement();
  await theo.reload();
  await theo.locator('[data-order="Purée de patate douce + Poulet Moutarde Miel (Mariné)"]').getByText('120 portions').waitFor();
  step('une commande modifiée dans la feuille arrive toute seule dans l\'appli');

  // Bons de livraison : le gérant remplit l'en-tête une fois ; le bon de chaque jour se fabrique tout seul.
  await boss.goto(APP + '#/reglages');
  await boss.getByTestId('bl-reglages').getByText('En-tête à remplir').waitFor();
  await boss.getByRole('button', { name: "Modifier l'en-tête" }).click();
  await boss.fill('#bl-sender_name', 'Société Test');
  await boss.fill('#bl-sender_siret', '000 000 000 00000');
  await boss.fill('#bl-client_name', 'Client Test');
  await boss.fill('#bl-place_name', 'Cuisine du client');
  await boss.fill('#bl-slot', '06h30');
  await boss.getByRole('button', { name: 'Enregistrer' }).click();
  await see(boss, 'En-tête des bons de livraison enregistré');
  await boss.getByTestId('bl-reglages').getByText('Société Test → Client Test').waitFor();
  await boss.goto(APP + '#/');   // quitter Administration : la revisiter plus loin la rechargera

  const blDay = iso(2).toISOString().slice(0, 10);
  const pad2 = (n) => String(n).padStart(2, '0');
  const veille = new Date(iso(1)), dlc = new Date(iso(5));
  const lot = `L${String(veille.getUTCFullYear()).slice(2)}${pad2(veille.getUTCMonth() + 1)}${pad2(veille.getUTCDate())}`;
  await theo.goto(APP + '#/production');
  await theo.locator(`[data-bl-day="${blDay}"]`).click();
  await theo.locator('[data-bl]').waitFor();
  assert.equal(await theo.locator('[data-bl]').getAttribute('data-bl'), `BL-${blDay.slice(0, 4)}-${blDay.slice(5, 7)}${blDay.slice(8)}-01`);
  const surMesure = theo.locator('[data-bl-line="Purée de patate douce / Poulet Moutarde Miel (Mariné)"]');
  await surMesure.getByText('Allergènes : Lait, Moutarde').waitFor();
  await surMesure.getByText('Sur mesure · Barquettes scellées').waitFor();
  await theo.locator('[data-bl-line="Brownie"]').getByText(lot).waitFor();
  await theo.locator('[data-bl-line="Brownie"]').getByText(`${pad2(dlc.getUTCDate())}/${pad2(dlc.getUTCMonth() + 1)}/${dlc.getUTCFullYear()}`).waitFor();   // DLC : livraison + 3 jours
  await see(theo, 'Société Test');
  await theo.fill('#bl-temp', '2');
  await theo.locator('[data-bl-line="Brownie"]').getByText('+2,0 °C').waitFor();
  await theo.getByLabel('Quantité livrée, Brownie').fill('78');
  await theo.getByTestId('bl-total').getByText('198').waitFor();   // 120 + 78
  await noOverflow(theo, 'bon de livraison');
  await shot(theo, '13zba-bon-de-livraison');
  await theo.evaluate(() => { window.print = () => { window.__printed = document.title; }; });
  await theo.getByRole('button', { name: 'Imprimer' }).click();
  assert.match(await theo.evaluate(() => window.__printed), /^BL-\d{4}-\d{4}-01$/, 'le PDF prend le numéro du bon pour nom');
  await theo.emulateMedia({ media: 'print' });
  assert.equal(await theo.locator('.bl-bar').isVisible(), false, "la barre d'outils ne s'imprime pas");
  const pdf = await theo.pdf({ path: `${SHOTS}/13zba-bon-de-livraison.pdf`, format: 'A4', printBackground: true });
  assert.equal((pdf.toString('latin1').match(/\/Type\s*\/Page[^s]/g) || []).length, 1, 'le bon tient sur une page A4');
  await theo.emulateMedia({ media: 'screen' });
  await theo.getByRole('group', { name: 'Marque' }).getByRole('button', { name: 'Comptoir' }).click();
  await see(theo, 'Aucune commande à cette date.');
  assert.match(await theo.locator('[data-bl]').getAttribute('data-bl'), /-CM$/);
  step('bon de livraison du jour, prêt à imprimer en A4 : lot, DLC, allergènes, température et quantités livrées');

  // Un envoi refusé se voit dans Administration, sous la mercuriale concernée.
  const conf = JSON.parse(/var NUBA = (\{[\s\S]*?\n\});/.exec(script)[1]);
  execFileSync('curl', ['-s', '-X', 'POST', conf.adresse, '-H', 'Content-Type: application/json', '-H', `apikey: ${conf.clePublique}`,
    '--data-binary', JSON.stringify({ p_key: 'nuba_ancienne_cle', p_payload: { brand: 'saveurs_nomades', recipes: [], lines: [], orders: [] } })]);
  await boss.goto(APP + '#/reglages');
  // Le dernier script envoie bien : le refus vient d'un ancien script resté en route dans Google.
  await boss.locator('[data-merc-old-script="saveurs_nomades"]').getByText(/Les données arrivent bien\. Mais un ancien script Google envoie encore/).waitFor();
  assert.equal(await boss.locator('[data-merc-error="saveurs_nomades"]').count(), 0, "ce n'est pas le dernier script qui est refusé");
  assert.equal(await boss.locator('[data-merc-old-script="comptoir"], [data-merc-error="comptoir"]').count(), 0, 'le Comptoir n\'a pas d\'erreur');
  step("un envoi refusé est expliqué sous la mercuriale concernée : ici, un ancien script resté en route");

  // 13 decies bis. La carte Nuba : fiches pour la cuisine et le bar, allergènes pour la salle, quantités pour la mise en place.
  await theo.goto(APP + '#/fiches');
  await theo.locator('[data-carte="Velouté test"]').getByText('7,00 €').waitFor();
  await theo.locator('[data-carte="Burger test"]').getByText('Quantités à saisir').waitFor();
  assert.equal(await theo.getByTestId('carte-synthese').count(), 0, "un équipier ne voit pas la synthèse des coûts");
  await theo.locator('[data-carte="Velouté test"]').click();
  await theo.getByTestId('fiche-allergenes').getByText('Lait').waitFor();
  await theo.fill('#carte-qty', '10');
  await theo.locator('[data-line="Légume test"]').getByText('1,5 kg').waitFor();             // 300 g pour 2 portions, 10 portions
  await theo.locator('[data-line="Légume test"]').getByText('à sortir : 1,8 kg').waitFor();
  await theo.locator('[data-line="Crème test"]').getByText('à saisir').waitFor();
  assert.equal(await theo.getByTestId('fiche-couts').count(), 0, "un équipier ne voit pas les coûts");
  await noOverflow(theo, 'fiche de la carte');
  await shot(theo, '13zd-carte-fiche');
  await theo.getByRole('button', { name: 'Sauce test (maison)' }).click();
  await theo.locator('[data-line="Yaourt test"]').getByText('1 kg').waitFor();
  await see(theo, "Vérifier l'étiquette");
  await theo.getByRole('button', { name: /Retour à Velouté test/ }).click();
  await theo.locator('[data-line="Légume test"]').waitFor();
  await theo.getByRole('button', { name: 'Fermer' }).click();

  await theo.getByRole('button', { name: 'Allergènes', exact: true }).click();
  const allergic = theo.getByRole('group', { name: 'Allergènes du client' });
  await allergic.getByRole('button', { name: 'Œufs' }).click();
  await theo.getByTestId('allergenes-ok').locator('[data-allergen-row="Cocktail test"]').waitFor();
  await theo.getByTestId('allergenes-check').locator('[data-allergen-row="Velouté test"]').waitFor();   // yaourt de la sauce à vérifier
  await theo.getByTestId('allergenes-non').locator('[data-allergen-row="Burger test"]').waitFor();
  await allergic.getByRole('button', { name: 'Lait' }).click();
  await theo.getByTestId('allergenes-non').locator('[data-allergen-row="Velouté test"]').waitFor();
  await noOverflow(theo, 'allergènes de la carte');
  await shot(theo, '13zd-carte-allergenes');

  await theo.getByRole('button', { name: 'Quantités', exact: true }).click();
  await theo.selectOption('#qty-pick', { label: 'Velouté test' });
  await theo.fill('#qty-n', '10');
  await theo.getByRole('button', { name: 'Ajouter', exact: true }).click();
  await theo.locator('[data-prep="Sauce test (maison)"]').getByText('200 g').waitFor();          // 40 g pour 2 portions, 10 portions
  await theo.locator('[data-raw="Légume test"]').getByText('1,8 kg').waitFor();
  await theo.locator('[data-raw="Yaourt test"]').getByText('175 g').waitFor();                    // 1 050 g pour 1,2 kg de sauce, 200 g de sauce
  await theo.getByTestId('quantites-manques').getByText(/Crème test/).waitFor();
  assert.equal(await theo.getByText('Coût matière estimé').count(), 0, "un équipier ne voit pas les coûts");
  await noOverflow(theo, 'quantités de la carte');
  await shot(theo, '13zd-carte-quantites');
  await theo.reload();
  await theo.getByRole('button', { name: 'Quantités', exact: true }).click();
  await theo.locator('[data-want="Velouté test"]').waitFor();
  await theo.getByRole('button', { name: "Fiches de l'appli" }).click();
  await theo.locator('[data-recipe="Gin tonic"]').waitFor();
  await ines.goto(APP + '#/fiches');
  await ines.reload();   // déjà sur cette page : même adresse, pas de rechargement
  await ines.locator('[data-carte="Velouté test"]').waitFor();
  assert.equal(await ines.getByTestId('carte-synthese').count(), 0, "sans l'accès fiches techniques, pas de coûts");
  step("la carte Nuba : fiches à l'échelle, préparations maison, allergènes pour la salle, quantités pour la mise en place");

  await boss.goto(APP + '#/fiches');
  await boss.getByTestId('carte-synthese').getByText('1 / 2').waitFor();
  await boss.locator('[data-carte="Velouté test"]').getByText('19,6 %').waitFor();
  await boss.locator('[data-carte="Velouté test"]').click();
  await boss.getByTestId('fiche-couts').getByText('objectif 25,0 %').waitFor();
  await boss.locator('[data-line="Légume test"]').getByText(/2,00\s€ le kg/).waitFor();
  await boss.locator('[data-line="Légume test"]').getByText(/0,72\s€/).waitFor();
  await shot(boss, '13zd-carte-gerant');
  await boss.getByRole('button', { name: 'Fermer' }).click();
  await boss.getByRole('button', { name: 'Quantités', exact: true }).click();
  await boss.selectOption('#qty-pick', { label: 'Velouté test' });
  await boss.fill('#qty-n', '10');
  await boss.getByRole('button', { name: 'Ajouter', exact: true }).click();
  await see(boss, 'Coût matière estimé');
  step('le gérant voit coûts, marges et objectif de chaque fiche de la carte');

  const psqlProd = (sql) => execFileSync('psql', [process.env.DB_URL, '-Atc', sql]).toString().trim();
  // 13 decies ter. Production du jour de la cuisine Nuba : la cheffe (Inès, accès « Production du jour ») écrit les besoins
  // à partir de la mercuriale Nuba ; l'appli en tire les préparations et les ingrédients ; l'équipe coche, iPad compris.
  await theo.goto(APP + '#/production');
  await theo.getByRole('group', { name: 'Production' }).getByRole('button', { name: 'Cuisine Nuba' }).click();
  await see(theo, 'Rien de prévu pour ce jour.');
  assert.equal(await theo.locator('#prod-pick').count(), 0, "un équipier n'écrit pas les besoins");
  await boss.goto(APP + '#/reglages');
  await boss.locator('[data-lead="Inès Durand"]').click();
  await boss.locator('input[data-area="production"]').check();
  await boss.getByRole('button', { name: 'Enregistrer' }).click();
  await see(boss, 'Accès de Inès enregistrés');
  await boss.locator('[data-lead="Inès Durand"]').getByText(/Production du jour/).waitFor();
  await ines.goto(APP + '#/production');
  await ines.reload();
  await ines.selectOption('#prod-pick', { label: 'Velouté test' });
  await ines.fill('#prod-qty', '20');
  await ines.fill('#prod-ready', '4');
  await ines.fill('#prod-note', 'pour le soir');
  await ines.getByRole('button', { name: 'Ajouter', exact: true }).click();
  await ines.locator('[data-dish="Velouté test"]').getByText('16 portions', { exact: true }).waitFor();             // 20 voulues, 4 prêtes
  await ines.locator('[data-prep="Sauce test (maison)"]').getByText('320 g', { exact: true }).waitFor();            // 40 g pour 2 portions, 16 portions
  // Un reste de sauce de la veille : seulement « déjà prêt ».
  await ines.selectOption('#prod-pick', { label: 'Sauce test (maison)' });
  await ines.fill('#prod-ready', '0,12');
  await ines.getByRole('button', { name: 'Ajouter', exact: true }).click();
  await ines.locator('[data-prep="Sauce test (maison)"]').getByText('200 g', { exact: true }).waitFor();            // 320 g − 120 g prêts
  await ines.locator('[data-raw="Yaourt test"]').getByText('175 g', { exact: true }).waitFor();                     // 1 050 g pour 1,2 kg, 200 g à faire
  await ines.locator('[data-raw="Légume test"]').getByText('2,88 kg', { exact: true }).waitFor();                   // 360 g pour 2 portions, 16 portions
  await ines.getByTestId('prod-manques').getByText(/Crème test/).waitFor();
  await ines.locator('[data-need="Velouté test"]').getByText('pour le soir').waitFor();
  assert.equal(await ines.getByText('Coût matière estimé').count(), 0, "sans l'accès fiches techniques, pas de coûts");
  await noOverflow(ines, 'production du jour');
  await shot(ines, '13zda-production-du-jour');

  await theo.reload();
  await theo.locator('[data-need="Velouté test"]').getByText('20 portions').waitFor();
  await theo.getByLabel('Sauce test (maison) fait').check();
  await theo.getByTestId('prod-progression').getByText('1 sur 2 fait').waitFor();
  await theo.getByLabel('Yaourt test sorti').check();
  await boss.goto(APP + '#/production');
  await boss.getByRole('group', { name: 'Production' }).getByRole('button', { name: 'Cuisine Nuba' }).click();
  await boss.locator('input[aria-label="Sauce test (maison) fait"]:checked').waitFor();          // cochée par Théo, vue par le gérant
  await see(boss, 'Coût matière estimé');

  // Sur l'iPad de la cuisine, par code PIN : la liste du jour, à cocher, sans rien pouvoir réécrire.
  await ipad.getByRole('button', { name: "Utiliser l'appli sur cet appareil" }).click();
  await ipad.getByRole('dialog').getByRole('button', { name: /Hugo/ }).click();
  await ipad.fill('#pin-code', '2580');
  await see(ipad, 'Bonjour Hugo');
  await ipad.getByRole('link', { name: 'Production' }).first().click();
  await ipad.locator('[data-dish="Velouté test"]').waitFor();
  assert.equal(await ipad.locator('#prod-pick').count(), 0, "l'iPad n'écrit pas les besoins");
  await ipad.getByLabel('Velouté test fait').check();
  await ipad.getByTestId('prod-progression').getByText('2 sur 2 faits').waitFor();
  await shot(ipad, '13zda-production-ipad');
  await ipad.getByRole('button', { name: /Terminer/ }).click();
  await see(ipad, 'Scanne ce code pour pointer');

  // Demain : Inès reprend la journée ; quantités recopiées, sans « déjà prêt » ni les cases cochées.
  await ines.getByRole('group', { name: 'Jours' }).getByRole('button', { name: 'Demain' }).click();
  await see(ines, 'Rien de prévu pour ce jour.');
  await ines.getByRole('button', { name: 'Reprendre un autre jour' }).click();
  await ines.fill('#prod-copy-from', psqlProd('select public.service_day()'));
  await ines.getByRole('dialog').getByRole('button', { name: 'Reprendre', exact: true }).click();
  await see(ines, '1 fiche reprise');
  await ines.locator('[data-dish="Velouté test"]').getByText('20 portions', { exact: true }).waitFor();
  await ines.locator('[data-prep="Sauce test (maison)"]').getByText('400 g', { exact: true }).waitFor();
  assert.equal(await ines.locator('input[aria-label="Velouté test fait"]:checked').count(), 0, 'rien de coché le lendemain');
  step("production du jour : la cheffe écrit les besoins de la cuisine Nuba, l'appli calcule préparations et ingrédients, l'équipe coche, iPad compris");

  // 13 decies quater. Tableau de bord financier : les gérants seulement.
  await boss.goto(APP + '#/tableau-de-bord');
  await boss.getByTestId('dash-hero').getByText('20 000 €').waitFor();
  await boss.getByTestId('dash-hero').locator('[data-status="ORANGE"]').waitFor();
  await boss.getByTestId('dash-alertes').getByText('pas de nouvelle dépense').waitFor();
  await boss.locator('[data-kpi="Marge de manœuvre"]').locator('[data-status="DÉPASSEMENT"]').waitFor();
  await boss.locator('[data-kpi="Seuil vert / seuil rouge"]').getByText('10 000 € / 5 000 €').waitFor();
  assert.deepEqual(await boss.getByTestId('dash-echeances').locator('[data-due]').evaluateAll((els) => els.map((e) => e.getAttribute('data-due'))), ['Loyer test', 'Assurance test'], 'échéances par date');
  const chart13 = boss.getByTestId('chart-13');
  await chart13.locator('path.line.is-main').waitFor();
  await chart13.getByText(/plus bas 8\s200\s€/).waitFor();
  const plot = await chart13.locator('svg rect').boundingBox();
  await boss.mouse.move(plot.x + plot.width / 2, plot.y + plot.height / 2);
  await chart13.locator('.chart-tip').getByText('État : ORANGE').waitFor();
  await boss.getByTestId('chart-12').locator('.chart-legend').getByText('Si le CA est 30 % plus bas').waitFor();
  await boss.getByTestId('chart-12').getByText('Voir les chiffres').click();
  await boss.getByTestId('chart-12').locator('table').getByText('janv. 2027').waitFor();
  await shot(boss, '13zf-tableau-de-bord');
  await bossPhone.goto(APP + '#/tableau-de-bord');
  await bossPhone.getByTestId('chart-13').locator('path.line.is-main').waitFor();
  await noOverflow(bossPhone, 'tableau de bord');
  await shot(bossPhone, '13zf-tableau-de-bord-telephone');
  await boss.goto(APP + '#/');
  await boss.getByTestId('today-tresorerie').getByText('ORANGE').waitFor();
  for (const [who, page] of [['un équipier', theo], ['une responsable', ines]]) {
    await page.goto(APP + '#/tableau-de-bord');
    await page.waitForFunction(() => location.hash === '#/');
    assert.equal(await page.getByRole('link', { name: 'Tableau de bord' }).count(), 0, `${who} n'a pas le tableau de bord dans le menu`);
  }
  step('tableau de bord financier : alertes, trésorerie et échéances, pour les gérants seulement');

  // 13 decies ter. Stocks reliés à la mercuriale Nuba : inventaire, puis une livraison lue sur la photo du bon.
  const psqlLiv = (sql) => execFileSync('psql', [process.env.DB_URL, '-Atc', sql]).toString().trim();
  await boss.goto(APP + '#/reglages');
  await boss.getByTestId('merc-products').getByText(/3 produits \(onglet PRIX INGREDIENTS\)/).waitFor();
  await boss.getByTestId('bl-reading').getByText('À activer').waitFor();
  await theo.goto(APP + '#/stocks');
  await theo.getByRole('button', { name: "Faire l'inventaire" }).click();
  await theo.getByRole('button', { name: 'Produit', exact: true }).click();
  await theo.fill('#pick-search', 'carott');
  await theo.getByTestId('pick-merc').locator('[data-pick="Carottes test"]').click();
  await see(theo, 'Carottes test est suivi en stock : saisis sa quantité');
  await theo.getByLabel('Quantité comptée de Carottes test').fill('3');
  await theo.getByRole('button', { name: /Enregistrer l'inventaire/ }).click();
  await see(theo, 'Inventaire enregistré');
  await theo.locator('[data-product="Carottes test"]').getByText('kg').first().waitFor();
  assert.equal(psqlLiv("select quantity || ' ' || unit || ' ' || unit_price from public.products where merc_key = 'carottes test'"), '3.00 kg 1.50', 'suivi depuis la mercuriale');
  // La lecture du bon est activée (clé dans le coffre) ; Théo photographie le bon sur son téléphone.
  psqlLiv("insert into vault.decrypted_secrets (name, decrypted_secret) values ('anthropic_api_key', 'cle-de-test') on conflict (name) do update set decrypted_secret = excluded.decrypted_secret");
  await theo.goto(APP + '#/livraisons');
  await theo.getByTestId('delivery-start').waitFor();
  await noOverflow(theo, 'livraisons');
  await shot(theo, '13zl-livraisons');
  await theo.setInputFiles('#bl-photo', { name: 'bl.png', mimeType: 'image/png', buffer: Buffer.from(pixel.split(',')[1], 'base64') });
  await theo.locator('[data-scan="pending"]').getByText(/Tu peux fermer l'appli/).waitFor();
  const asked = JSON.parse(psqlLiv("select body from net.sent where url = 'https://api.anthropic.com/v1/messages' order by id desc limit 1"));
  assert.equal(asked.model, 'claude-haiku-5-5');
  assert.match(asked.messages[0].content[1].text, /Carottes test \| kg \| Primeur Test/, 'la mercuriale accompagne la photo');
  // Ce que Claude répond (imité) : trois lignes, dont le transport.
  const tomorrow = psqlLiv('select (public.service_day() + 1)::text');
  const answer = JSON.stringify({ stop_reason: 'end_turn', content: [{ type: 'text', text: JSON.stringify({
    readable: true, supplier: 'Primeur Test', bl_number: 'BL-2026-118', bl_date: '2026-11-25', total_ht: 57.8, remarks: '',
    lines: [
      { label: 'CAROTTES CAT.1 SAC 10KG', product: 'Carottes test', quantity: 10, unit: 'kg', unit_price: 1.7, lot: '', use_by: '', new_name: '', category: '', piece_g: null },
      // 0043 : un carton de 6 L, écrit sur le bon ; la base le convertit et retient le carton.
      { label: 'CREME LIQ 35% 1L', product: 'Crème liquide test', quantity: 1, unit: 'carton', unit_price: 22.8, lot: 'L4521', use_by: tomorrow, new_name: '', category: '', piece_g: null, packs: 1, pack_name: 'carton', pack_size: 6 },
      { label: 'Frais de livraison', product: '', quantity: 1, unit: '', unit_price: 9, lot: '', use_by: '', new_name: '', category: '', piece_g: null },
      // 0042 : une marchandise absente de la mercuriale devient un nouveau produit.
      { label: 'BURRATA 125G X6', product: '', quantity: 6, unit: 'pièce', unit_price: 1.5, lot: '', use_by: '', new_name: 'Burrata test', category: 'CREMERIE', piece_g: 125 },
    ] }) }] });
  psqlLiv(`insert into net._http_response (id, status_code, content) select max(id), 200, '${answer.replace(/'/g, "''")}' from net.sent where url = 'https://api.anthropic.com/v1/messages'`);
  await theo.locator('[data-scan="done"]').waitFor({ timeout: 15_000 });
  // 0041 : rien à vérifier, la réception se valide toute seule deux minutes plus tard.
  const armed = theo.locator('[data-auto="armed"]');
  await armed.getByText('Bon lu : la réception se valide toute seule').waitFor();
  await armed.locator('[data-auto-left]').getByText(/^dans (2 min|1 min) /).waitFor();
  const lines = theo.getByTestId('delivery-lines');
  await lines.locator('[data-line="Carottes test"]').getByText('Prix +13 %').waitFor();
  await lines.locator('[data-line="Crème liquide test"]').getByText(/^DLC /).waitFor();
  assert.equal(await theo.getByLabel('Quantité reçue de Crème liquide test').inputValue(), '6', 'un carton de 6 L = 6 L');
  await lines.locator('[data-line="Frais de livraison"] .pill', { hasText: 'Pas suivi en stock' }).waitFor();
  await lines.locator('[data-line="Burrata test"] .pill', { hasText: 'Nouveau : sera ajouté à la mercuriale' }).waitFor();
  await theo.locator('[data-new-products="1"]').waitFor();
  assert.match(asked.messages[0].content[1].text, /Catégories : .*CREMERIE/, 'les catégories accompagnent la photo');
  assert.equal(await theo.inputValue('#bl-number'), 'BL-2026-118');
  assert.equal(await theo.getByRole('button', { name: 'Valider la réception' }).count(), 0, 'rien à valider à la main');
  assert.equal(await lines.getByRole('textbox').first().getAttribute('readonly'), '', 'les quantités lues ne se touchent pas pendant le compte à rebours');
  await noOverflow(theo, 'livraison lue');
  await shot(theo, '13zl-livraison-lue');
  await theo.getByRole('button', { name: 'Valider maintenant' }).click();
  await see(theo, 'Livraison réceptionnée, stock mis à jour');
  await theo.locator('[data-done]').getByText(/toute seule, d'après la photo de Théo/).waitFor();
  const issues = theo.getByTestId('delivery-issues');
  await issues.locator('[data-issue="price"]').getByText('Prix en hausse de 13 % par rapport à la mercuriale').waitFor();
  await issues.locator('[data-issue="use_by"]').waitFor();
  await issues.locator('[data-issue="new"]').getByText('Nouveau produit ajouté à la mercuriale (CREMERIE, 1,50 € HT / pièce) : allergènes à compléter').waitFor();
  await lines.locator('[data-line="Burrata test"] .pill', { hasText: 'Nouveau dans la mercuriale' }).waitFor();
  assert.equal(psqlLiv("select string_agg(name || '=' || quantity, ', ' order by name) from public.products where merc_key in ('carottes test', 'creme liquide test', 'burrata test')"),
    'Burrata test=6.00, Carottes test=13.00, Crème liquide test=6.00', 'le stock suit la livraison');
  assert.equal(psqlLiv("select category || ' ' || unit || ' ' || piece_g || ' ' || supplier from public.merc_products where key = 'burrata test'"), 'CREMERIE pièce 125.0 Primeur Test', 'la burrata entre dans la mercuriale');
  assert.equal(psqlLiv("select pack_size || ' ' || pack_name from public.products where merc_key = 'creme liquide test'"), '6.000 carton', 'le carton de crème est retenu');
  assert.equal(psqlLiv("select status || ' ' || bl_number from public.merc_additions where key = 'burrata test'"), 'pending BL-2026-118', 'en file pour Saveurs Nomades');
  assert.equal(psqlLiv("select count(*) from public.email_outbox where kind = 'livraison' and subject = 'Livraison Primeur Test : 2 écart(s), 1 nouveau produit' and body like 'Réception automatique%'"), '1', 'le gérant est prévenu');
  // Après coup : les carottes étaient 12 kg (mal lues), et la température se note.
  await theo.getByRole('button', { name: 'Corriger la ligne Carottes test' }).click();
  await theo.fill('#fix-qty', '12');
  await theo.getByRole('button', { name: 'Enregistrer la correction' }).click();
  await see(theo, 'Ligne corrigée, stock mis à jour');
  await issues.locator('[data-issue="total"]').getByText(/Total du bon 57,80/).waitFor();   // le bon ne colle plus : le gérant le voit
  await theo.fill('#rec-temp', '4');
  await theo.getByRole('button', { name: 'Enregistrer le contrôle' }).click();
  await see(theo, 'Contrôle enregistré');
  await theo.locator('[data-done]').getByText(/4 °C/).waitFor();
  await noOverflow(theo, 'livraison validée');
  await shot(theo, '13zl-livraison-validee');
  assert.equal(psqlLiv("select quantity || ' ' || (select count(*) from public.stock_moves m where m.product_id = p.id and m.note like '%(correction)') from public.products p where merc_key = 'carottes test'"),
    '15.00 1', 'la correction suit dans le stock');
  // Un deuxième bon : Théo préfère vérifier avant de valider.
  await theo.getByRole('button', { name: 'Toutes les livraisons' }).click();
  await theo.setInputFiles('#bl-photo', { name: 'bl2.png', mimeType: 'image/png', buffer: Buffer.from(pixel.split(',')[1], 'base64') });
  await theo.locator('[data-scan="pending"]').waitFor();
  const answer2 = JSON.stringify({ stop_reason: 'end_turn', content: [{ type: 'text', text: JSON.stringify({
    readable: true, supplier: 'Primeur Test', bl_number: 'BL-2026-119', bl_date: '2026-11-26', total_ht: 11, remarks: '',
    lines: [{ label: 'CAROTTES VRAC', product: 'Carottes test', quantity: 2, unit: 'kg', unit_price: 1.5, lot: '', use_by: '', new_name: '', category: '', piece_g: null },
      { label: 'MOZZA DI BUFALA', product: '', quantity: 1, unit: 'kg', unit_price: 8, lot: '', use_by: '', new_name: '', category: '', piece_g: null }] }) }] });
  psqlLiv(`insert into net._http_response (id, status_code, content) select max(id), 200, '${answer2.replace(/'/g, "''")}' from net.sent where url = 'https://api.anthropic.com/v1/messages'`);
  await theo.locator('[data-auto="armed"]').waitFor({ timeout: 15_000 });
  await theo.getByRole('button', { name: "Je vérifie d'abord" }).click();
  await theo.getByLabel('Quantité reçue de Carottes test').fill('3');
  assert.equal(await theo.locator('[data-auto="armed"]').count(), 0, 'plus de compte à rebours');
  // 0044 : le prix est comparé au dernier prix payé (le premier bon est plus récent que la mercuriale).
  await lines.locator('[data-line="Carottes test"]').getByText('Prix −12 %').waitFor();
  await lines.locator('[data-line="Carottes test"]').getByText(/dernier bon : 1,70/).waitFor();
  // La lecture n'a pas reconnu la mozzarella : Théo en fait un nouveau produit.
  await lines.locator('[data-line="MOZZA DI BUFALA"] .pill', { hasText: 'Produit à choisir' }).waitFor();
  await theo.getByRole('button', { name: 'Modifier la ligne MOZZA DI BUFALA' }).click();
  await theo.check('#line-new');
  await theo.fill('#line-new-name', 'Mozzarella test');
  await theo.selectOption('#line-new-category', 'CREMERIE');
  await noOverflow(theo, 'nouveau produit');
  await shot(theo, '13zl-nouveau-produit');
  await theo.getByRole('button', { name: 'OK', exact: true }).click();
  await lines.locator('[data-line="Mozzarella test"] .pill', { hasText: 'Nouveau : sera ajouté à la mercuriale' }).waitFor();
  await theo.getByRole('button', { name: 'Valider la réception' }).click();
  await see(theo, 'Livraison réceptionnée, stock mis à jour');
  await theo.locator('[data-done]').getByText(/Réceptionnée\s+par Théo/).waitFor();
  assert.equal(psqlLiv("select quantity || ' ' || (select bool_or(auto) from public.deliveries where bl_number = 'BL-2026-119') from public.products where merc_key = 'carottes test'"),
    '18.00 false', 'vérifiée à la main : 15 + 3');
  assert.equal(psqlLiv("select p.quantity || ' ' || m.category || ' ' || a.status from public.products p join public.merc_products m on m.key = p.merc_key join public.merc_additions a on a.key = m.key where m.key = 'mozzarella test'"),
    '1.00 CREMERIE pending', 'la mozzarella entre en stock et dans la mercuriale');
  await theo.getByTestId('delivery-issues').locator('[data-issue="price"]').getByText('Prix en baisse de 12 % par rapport au dernier bon (1,70').waitFor();
  assert.equal(psqlLiv("select count(*) from public.delivery_aliases a join public.products p on p.id = a.product_id where a.label_key = 'mozza di bufala' and p.name = 'Mozzarella test'"), '1', 'la ligne du bon est retenue pour ce fournisseur');
  assert.equal(psqlLiv("select last_price || ' ' || last_price_at from public.products where merc_key = 'carottes test'"), '1.5000 2026-11-26', 'le dernier prix payé');
  // 0043 : un troisième bon, en colis. La crème arrive en cartons (6 L, appris au premier bon) ; la burrata en colis, sans leur contenu.
  await theo.getByRole('button', { name: 'Toutes les livraisons' }).click();
  await theo.setInputFiles('#bl-photo', { name: 'bl3.png', mimeType: 'image/png', buffer: Buffer.from(pixel.split(',')[1], 'base64') });
  await theo.locator('[data-scan="pending"]').waitFor();
  const asked3 = JSON.parse(psqlLiv("select body from net.sent where url = 'https://api.anthropic.com/v1/messages' order by id desc limit 1"));
  assert.match(asked3.messages[0].content[1].text, /Crème liquide test \| L \| Primeur Test \| colis : carton de 6 L/, 'le carton appris accompagne la photo');
  const answer3 = JSON.stringify({ stop_reason: 'end_turn', content: [{ type: 'text', text: JSON.stringify({
    readable: true, supplier: 'Primeur Test', bl_number: 'BL-2026-120', bl_date: '2026-11-27', total_ht: 63.6, remarks: '',
    lines: [{ label: 'CREME LIQ 35% 1L', product: 'Crème liquide test', quantity: 2, unit: 'carton', unit_price: 22.8, lot: '', use_by: '', new_name: '', category: '', piece_g: null, packs: 2, pack_name: 'carton', pack_size: null },
      { label: 'BURRATA 125G', product: 'Burrata test', quantity: 2, unit: 'colis', unit_price: 9, lot: '', use_by: '', new_name: '', category: '', piece_g: null, packs: 2, pack_name: 'colis', pack_size: null }] }) }] });
  psqlLiv(`insert into net._http_response (id, status_code, content) select max(id), 200, '${answer3.replace(/'/g, "''")}' from net.sent where url = 'https://api.anthropic.com/v1/messages'`);
  await theo.locator('[data-scan="done"]').waitFor({ timeout: 15_000 });
  // La burrata ne colle pas : la réception attend qu'on vérifie, au lieu de se valider toute seule.
  await theo.locator('[data-auto="error"]').getByText(/Unité à vérifier\. Burrata test : le bon compte 2 colis\. Combien de pièces par colis \?/).waitFor();
  assert.equal(await theo.locator('[data-auto="armed"]').count(), 0, 'pas de validation automatique');
  assert.equal(await theo.getByLabel('Quantité reçue de Crème liquide test').inputValue(), '12', '2 cartons de 6 L = 12 L');
  await lines.locator('[data-line="Burrata test"] .pill', { hasText: 'Unité à vérifier' }).waitFor();
  await lines.locator('[data-line="Burrata test"] [data-raw-qty]').getByText('2 colis').waitFor();
  await theo.locator('[data-unit-pending="1"]').waitFor();
  await theo.getByRole('button', { name: 'Vérifier la ligne Burrata test' }).click();
  await theo.getByTestId('unit-check').getByText('Le bon compte 2 colis. Combien de pièces par colis ?').waitFor();
  await theo.fill('#line-pack-size', '6');
  await theo.locator('[data-unit-total]').getByText(/^Soit 12 pièces en stock/).waitFor();
  await noOverflow(theo, 'unité à vérifier');
  await shot(theo, '13zl-unite-a-verifier');
  await theo.click('#line-unit-ok');
  assert.equal(await theo.getByLabel('Quantité reçue de Burrata test').inputValue(), '12', '2 colis de 6 = 12 pièces');
  await lines.locator('[data-line="Burrata test"]').getByText(/1,50.€ HT/).waitFor();   // 9 € le colis = 1,50 € la pièce
  assert.equal(await theo.locator('[data-unit-pending]').count(), 0, 'plus rien à vérifier');
  await theo.getByRole('button', { name: 'Valider la réception' }).click();
  await see(theo, 'Livraison réceptionnée, stock mis à jour');
  assert.equal(psqlLiv("select string_agg(name || '=' || quantity || ' ' || pack_name || ' ' || pack_size, ', ' order by name) from public.products where merc_key in ('burrata test', 'creme liquide test')"),
    'Burrata test=18.00 colis 6.000, Crème liquide test=18.00 carton 6.000', 'le stock suit, le colis de burrata est retenu');
  psqlLiv("delete from vault.decrypted_secrets where name = 'anthropic_api_key'");
  // Le gérant retrouve les livraisons et leurs écarts.
  await boss.goto(APP + '#/livraisons');
  await boss.locator('[data-delivery="Primeur Test"]').first().getByText(/BL BL-2026-120/).waitFor();
  await boss.locator('[data-delivery="Primeur Test"]').filter({ hasText: 'BL-2026-118' }).getByText('3 écarts').waitFor();
  await boss.locator('[data-delivery="Primeur Test"]').filter({ hasText: 'BL-2026-118' }).getByText(/1 nouveau produit/).waitFor();
  // Dans Stocks, le contenu des colis appris sur les bons ; le gérant peut le corriger.
  await boss.goto(APP + '#/stocks');
  await boss.locator('[data-product="Burrata test"]').getByText(/colis de 6 pièces/).waitFor();
  await boss.getByRole('button', { name: 'Modifier Burrata test' }).click();
  assert.equal(await boss.inputValue('#prod-pack-size'), '6');
  await boss.fill('#prod-pack-size', '8');
  await boss.getByRole('button', { name: 'Enregistrer', exact: true }).click();
  await see(boss, 'Produit enregistré');
  await boss.locator('[data-product="Burrata test"]').getByText(/colis de 8 pièces/).waitFor();
  assert.equal(psqlLiv("select pack_size || ' ' || pack_name from public.products where merc_key = 'burrata test'"), '8.000 colis', 'corrigé par le gérant');
  // 0044 : la crème arrive en briques de 50 cl ; le gérant le dit dans la fiche du produit.
  await boss.getByRole('button', { name: 'Modifier Crème liquide test' }).click();
  await boss.fill('#prod-size-name', 'brique');
  await boss.fill('#prod-size', '50 cl');
  await boss.getByRole('button', { name: 'Enregistrer', exact: true }).click();
  await see(boss, 'Produit enregistré');
  await boss.locator('[data-product="Crème liquide test"]').getByText(/brique de 50 cl/).waitFor();
  assert.equal(psqlLiv("select unit_size || ' ' || unit_name || ' ' || unit_size_guess from public.products where merc_key = 'creme liquide test'"), '0.500 brique false', 'le contenant est retenu');
  // À l'inventaire, Théo compte la crème en briques et les carottes en grammes ; l'appli ramène tout à l'unité du stock.
  await theo.goto(APP + '#/stocks');
  await theo.getByRole('button', { name: "Faire l'inventaire" }).click();
  assert.equal(await theo.getByLabel('Unité comptée de Crème liquide test').inputValue(), 'size', 'la crème se compte en briques');
  await theo.getByLabel('Quantité comptée de Crème liquide test').fill('30');
  await theo.locator('[data-count-hint="Crème liquide test"]').getByText('Soit 15 L en stock').waitFor();
  await theo.getByLabel('Quantité comptée de Carottes test').fill('5000');   // des grammes, mais la case est restée en kg
  await theo.getByRole('button', { name: /Enregistrer l'inventaire/ }).click();
  await theo.getByTestId('count-doubts').locator('[data-doubt="Carottes test"]').getByText(/n'aurais-tu pas compté en grammes/).waitFor();
  await noOverflow(theo, 'inventaire à vérifier');
  await shot(theo, '13zl-inventaire-a-verifier');
  await theo.getByRole('dialog').getByRole('button', { name: 'Corriger', exact: true }).click();
  await theo.getByLabel('Unité comptée de Carottes test').selectOption('g');
  await theo.locator('[data-count-hint="Carottes test"]').getByText('Soit 5 kg en stock').waitFor();
  await theo.getByRole('button', { name: "Enregistrer l'inventaire (2)" }).click();
  await see(theo, 'Inventaire enregistré : 2 quantités mises à jour');
  assert.equal(psqlLiv("select string_agg(name || '=' || quantity, ', ' order by name) from public.products where merc_key in ('carottes test', 'creme liquide test')"),
    'Carottes test=5.00, Crème liquide test=15.00', "les comptes sont ramenés à l'unité du stock");
  await theo.goto(APP + '#/');
  // Une erreur d'unité d'avant (des ml entrés comme des L) : le gérant la retrouve dans la valeur du stock et la corrige.
  psqlLiv("update public.products set quantity = 15000 where merc_key = 'creme liquide test'");
  await boss.reload();
  await boss.click('#stock-value');
  const valueFlagged = boss.getByTestId('value-flagged');
  await valueFlagged.locator('[data-value="Crème liquide test"] [data-flag="grams"]').getByText('Ressemble à des cl ou des ml comptés en L').waitFor();
  await valueFlagged.locator('[data-value="Crème liquide test"]').getByText(/15\s000 L × 3,80\s€ \(dernier bon, le 27\/11\)/).waitFor();
  await noOverflow(boss, 'valeur du stock');
  await shot(boss, '13zl-valeur-du-stock');
  await valueFlagged.locator('[data-suggest="Crème liquide test"]').click();
  await see(boss, 'Crème liquide test : 15 L en stock');
  assert.equal(psqlLiv("select p.quantity || ' ' || m.note from public.products p join public.stock_moves m on m.product_id = p.id where p.merc_key = 'creme liquide test' order by m.done_at desc, m.id desc limit 1"),
    '15.00 Valeur du stock : ressemble à des cl ou des ml comptés en L', 'corrigée, avec la raison');
  await valueFlagged.locator('[data-value="Crème liquide test"]').waitFor({ state: 'detached' });
  await boss.keyboard.press('Escape');
  // Dans Administration, la liste des nouveaux produits, en attente du script Google.
  await boss.goto(APP + '#/reglages');
  await boss.getByTestId('merc-additions').getByText(/2 ajoutés ces 60 derniers jours, dont 2 pas encore dans la feuille/).waitFor();
  await boss.getByTestId('merc-additions').getByRole('button', { name: 'Voir' }).click();
  await boss.getByTestId('merc-additions-list').locator('[data-addition="Burrata test"]').getByText('En attente du script Google (10 minutes au plus)').waitFor();
  await boss.getByTestId('merc-additions-list').locator('[data-addition="Burrata test"]').getByText(/CREMERIE · par pièce · 1,50.€ HT · 125 g la pièce/).waitFor();
  await noOverflow(boss, 'nouveaux produits');
  await shot(boss, '13zl-nouveaux-produits');
  await boss.keyboard.press('Escape');
  // Le script Google passe : les deux produits s'ajoutent en bas de Saveurs Nomades, prix dans HISTORIQUE PRIX.
  gs.envoyerSiChangement();
  const snTabs = sheets.SN_feuille_test_123.tabs;
  assert.deepEqual(snTabs['PRIX INGREDIENTS'].slice(5).map((r) => [r[0], r[1], r[2], r[4], r[5]]),
    [['CREMERIE', 'Burrata test', undefined, 'pièce', 125], ['CREMERIE', 'Mozzarella test', undefined, 'kg', undefined]], 'ajoutés en bas de PRIX INGREDIENTS, formules intactes');
  assert.equal(snTabs['PRIX INGREDIENTS'][1][1], 'Patate douce', 'les lignes existantes ne bougent pas');
  assert.deepEqual(snTabs['HISTORIQUE PRIX'].slice(2).map((r) => [r[1], r[2], r[3], r[4], r[5], r[6]]), [
    ['Burrata test', 1.5, 1.5, undefined, 'Primeur Test', 'Bon de livraison Primeur Test n°BL-2026-118 (« BURRATA 125G X6 »), lu par l\'appli Nuba'],
    ['Mozzarella test', 8, 8, undefined, 'Primeur Test', 'Bon de livraison Primeur Test n°BL-2026-119 (« MOZZA DI BUFALA »), lu par l\'appli Nuba']], 'prix dans HISTORIQUE PRIX');
  assert.ok(snTabs['HISTORIQUE PRIX'][2][0] instanceof Date, 'une vraie date');
  assert.equal(psqlLiv("select string_agg(key || ' ' || status || ' ' || sheet_row, ', ' order by key) from public.merc_additions"), 'burrata test written 6, mozzarella test written 7', 'le script a écrit');
  assert.equal(psqlLiv("select count(*) from public.merc_products where key in ('burrata test', 'mozzarella test')"), '2', 'gardés en attendant la copie dans la mercuriale Nuba');
  await boss.reload();
  await boss.getByTestId('merc-additions').getByRole('button', { name: 'Voir' }).click();
  await boss.getByTestId('merc-additions-list').locator('[data-addition="Burrata test"]').getByText('Écrit dans Saveurs Nomades, ligne 6 · bientôt dans la mercuriale Nuba').waitFor();
  await boss.keyboard.press('Escape');
  step("stocks reliés à la mercuriale Nuba : inventaire depuis la mercuriale ; le bon de livraison photographié est lu et réceptionné tout seul, corrigé après coup, et le stock suit");
  step('un nouveau produit lu sur un bon entre en stock et dans la mercuriale : le script Google l\'ajoute en bas de Saveurs Nomades, avec son prix');
  step("un bon en colis : le carton appris au premier bon convertit le suivant ; des colis sans contenu attendent qu'on les vérifie, et le contenu est retenu");
  step("stock juste : prix comparé au dernier bon, ligne retenue par fournisseur, inventaire en briques et en grammes avec un compte douteux montré avant, valeur du stock corrigée par le gérant");

  // 13 decies quinquies. Sorties automatiques : les commandes Mijote et le menu d'une prestation sortent leurs ingrédients du stock.
  await boss.goto(APP + '#/stocks');
  const outUnlinked = boss.getByTestId('out-unlinked');
  await outUnlinked.locator('[data-unlinked="Semoule"]').getByText('1,68 kg pour Mijote Comptoir Méditerranéen').waitFor();   // 40 taboulés × 40 g × 1,05
  await boss.getByTestId('out-sources').locator('[data-out-source="Mijote Comptoir Méditerranéen"]').waitFor();
  // Le gérant suit la semoule en stock, en sacs de 5 kg, et relie l'ingrédient des fiches à ce produit.
  await boss.getByRole('button', { name: 'Produit', exact: true }).click();
  await boss.getByRole('button', { name: /Produit hors mercuriale/ }).click();
  await boss.fill('#prod-name', 'Semoule fine');
  await boss.fill('#prod-unit', 'sac 5 kg');
  await boss.fill('#prod-threshold', '2');
  await boss.selectOption('#prod-supplier', { label: 'Cave Garonne' });
  await boss.getByRole('button', { name: 'Enregistrer' }).click();
  await see(boss, 'Produit ajouté');
  await outUnlinked.getByRole('button', { name: 'Relier Semoule', exact: true }).click();
  await boss.fill('#pick-search', 'semoule');
  await boss.getByTestId('pick-stock').locator('[data-pick="Semoule fine"]').click();
  assert.ok(await boss.locator('#link-base').isDisabled(), 'les fiches comptent la semoule en grammes');
  await boss.fill('#link-per', '5000');
  await boss.getByRole('dialog').getByRole('button', { name: 'Relier', exact: true }).click();
  await see(boss, '« Semoule » relié à Semoule fine');
  await boss.locator('[data-need="Semoule fine"]').getByText(/^0,34 sac 5 kg à sortir d'ici le /).waitFor();   // 1 680 g ÷ 5 000 g
  assert.equal(await boss.locator('[data-unlinked="Semoule"]').count(), 0, 'la semoule est reliée');
  await boss.getByTestId('out-links').locator('[data-link="Semoule"]').waitFor({ state: 'attached' });
  await noOverflow(boss, 'sorties automatiques');
  await shot(boss, '13zm-sorties-stock');
  // Théo a compté deux sacs avant-hier ; la commande Mijote d'hier sort toute seule quand il rouvre Stocks.
  await theo.goto(APP + '#/stocks');
  assert.equal(await theo.getByTestId('out-unlinked').getByRole('button', { name: 'Relier' }).count(), 0, "un équipier ne relie pas d'ingrédient");
  await theo.getByRole('button', { name: "Faire l'inventaire" }).click();
  await theo.getByLabel('Quantité comptée de Semoule fine').fill('2');
  await theo.getByRole('button', { name: /Enregistrer l'inventaire/ }).click();
  await see(theo, 'Inventaire enregistré');
  // 0050 : compté aujourd'hui, la commande d'hier serait déjà dans le compte ; le comptage date d'avant-hier.
  psqlLiv("update public.stock_moves set counted_at = now() - interval '2 days' where reason = 'inventaire' and product_id = (select id from public.products where name = 'Semoule fine')");
  psqlLiv("update public.products set counted_at = now() - interval '2 days' where name = 'Semoule fine'");
  psqlLiv("update public.stock_settings set out_from = public.service_day() - 1 where id");
  psqlLiv("insert into public.merc_orders (brand, position, day, formula, dish, portions) values ('comptoir', 99, public.service_day() - 1, 'Entrée', 'Taboulé oriental', 10)");
  await theo.reload();
  await theo.locator('[data-product="Semoule fine"]').getByLabel('Quantité de Semoule fine').getByText('1,92', { exact: true }).waitFor();   // 2 − 420 g ÷ 5 000 g
  await theo.getByRole('button', { name: 'Mouvements de Semoule fine' }).click();
  const movesSheet = theo.getByRole('dialog');
  await movesSheet.locator('[data-move="mijote"]').getByText('Commande Mijote').waitFor();
  await movesSheet.locator('[data-move="mijote"]').getByText('−0,08').waitFor();
  await movesSheet.locator('[data-move="inventaire"]').waitFor();
  await movesSheet.getByTestId('moves-need').getByText('Mijote Comptoir Méditerranéen').waitFor();
  await noOverflow(theo, 'mouvements du stock');
  await shot(theo, '13zm-mouvements');
  await movesSheet.getByRole('button', { name: 'Fermer' }).click();
  assert.equal(psqlLiv("select count(*) from public.stock_moves m join public.products p on p.id = m.product_id where p.name = 'Semoule fine' and m.reason = 'mijote'"), '1', 'sortie une seule fois');
  // Commandes : la semoule passe sous le seuil d'ici la livraison du Comptoir.
  await theo.goto(APP + '#/commandes');
  await theo.locator('[data-suggest="Cave Garonne"] [data-detail="Semoule fine"]').getByText(/0,34 à sortir d'ici le/).waitFor();
  await theo.getByTestId('order-outlook').getByText(/Mijote Comptoir Méditerranéen/).waitFor();
  // Le menu d'une prestation : le gérant y met le taboulé du Comptoir, pour 40 personnes.
  await boss.goto(APP + '#/evenements');
  await boss.locator('[data-event="Anniversaire de Nadia"]').click();
  await boss.locator('#menu-add').click();
  await boss.fill('#menu-search', 'taboul');
  await boss.locator('[data-pick-fiche="Taboulé oriental"]').click();
  assert.equal(await boss.getByLabel('Quantité de Taboulé oriental').inputValue(), '40', 'une portion par personne');
  await boss.locator('#menu-save').click();
  await see(boss, 'Menu enregistré');
  await boss.getByTestId('event-needs').locator('summary').click();
  const needSemoule = boss.getByTestId('event-needs').locator('[data-need-line="Semoule"]');
  await needSemoule.getByText('→ Semoule fine (en stock 1,92 sac 5 kg)').waitFor();
  await needSemoule.getByText('0,34 sac 5 kg').waitFor();
  await noOverflow(boss, 'menu de la prestation');
  await shot(boss, '13zm-menu-prestation');
  await boss.getByRole('button', { name: 'Fermer' }).click();
  await theo.goto(APP + '#/evenements');
  await theo.locator('[data-event="Anniversaire de Nadia"]').click();
  await theo.getByTestId('event-menu').locator('[data-menu-line="Taboulé oriental"]').getByText('40 portions').waitFor();
  assert.equal(await theo.locator('#menu-add').count(), 0, "un équipier ne change pas le menu");
  await theo.getByRole('button', { name: 'Fermer' }).click();
  psqlLiv("delete from public.merc_orders where brand = 'comptoir' and position = 99");
  step("sorties automatiques : la commande Mijote d'hier sort du stock, la semaine à venir compte dans Commandes, le menu d'une prestation dit ce qu'il sortira");

  // 13 decies sexies. Factures d'achat (0046) : la facture d'un bon déjà reçu n'ajoute que ce que le bon n'a pas apporté.
  psqlLiv("update public.invoice_settings set start_on = '2026-11-01' where id");
  psqlLiv("insert into vault.decrypted_secrets (name, decrypted_secret) values ('anthropic_api_key', 'cle-de-test') on conflict (name) do update set decrypted_secret = excluded.decrypted_secret");
  const qtyOf = () => psqlLiv("select string_agg(name || '=' || trim_scale(quantity), ', ' order by name) from public.products where merc_key in ('carottes test', 'burrata test', 'mozzarella test')");
  const before = Object.fromEntries(qtyOf().split(', ').map((x) => x.split('=')).map(([k, v]) => [k, Number(v)]));
  await boss.goto(APP + '#/livraisons');
  await boss.setInputFiles('#invoice-file', { name: 'facture-881.pdf', mimeType: 'application/pdf', buffer: Buffer.from('%PDF-1.4 facture de test') });
  await boss.locator('[data-invoice-sent]').getByText(/Facture envoyée : l'appli la lit/).waitFor();
  const askedInv = JSON.parse(psqlLiv("select body from net.sent where url = 'https://api.anthropic.com/v1/messages' order by id desc limit 1"));
  assert.equal(askedInv.messages[0].content[0].type, 'document', 'le PDF part tel quel');
  assert.match(askedInv.messages[0].content[1].text, /dossier des factures d'achat/, 'avec la consigne des factures');
  const invLine = (label, product, quantity, unit, price) => ({ label, product, quantity, unit, unit_price: price, line_total: null, lot: '', use_by: '', new_name: '', category: '', piece_g: null, packs: null, pack_name: '', pack_size: null });
  const invAnswer = JSON.stringify({ stop_reason: 'end_turn', content: [{ type: 'text', text: JSON.stringify({
    readable: true, doc_type: 'facture', goods: true, supplier: 'Primeur Test', bl_number: 'FAC-881', bl_date: '2026-11-28', total_ht: 45.4, remarks: '',
    refs: [{ number: 'BL-2026-118', date: '2026-11-25' }],
    lines: [invLine('CAROTTES CAT.1', 'Carottes test', 12, 'kg', 1.7), invLine('BURRATA 125G', 'Burrata test', 6, 'pièce', 1.5), invLine('MOZZARELLA BUFALA', 'Mozzarella test', 2, 'kg', 8)] }) }] });
  psqlLiv(`insert into net._http_response (id, status_code, content) select max(id), 200, '${invAnswer.replace(/'/g, "''")}' from net.sent where url = 'https://api.anthropic.com/v1/messages'`);
  psqlLiv('select public.delivery_auto_run()');   // la tâche de chaque minute relève la lecture
  assert.equal(psqlLiv("select status from public.invoice_files where name = 'facture-881.pdf'"), 'goods', 'une facture de marchandises');
  psqlLiv("update public.deliveries set auto_after = now() where doc_kind = 'facture' and status = 'draft'");
  psqlLiv('select public.delivery_auto_run()');   // deux minutes plus tard : elle entre en stock toute seule
  const afterInv = Object.fromEntries(qtyOf().split(', ').map((x) => x.split('=')).map(([k, v]) => [k, Number(v)]));
  assert.deepEqual([afterInv['Carottes test'] - before['Carottes test'], afterInv['Burrata test'] - before['Burrata test'], afterInv['Mozzarella test'] - before['Mozzarella test']], [0, 0, 2],
    'carottes et burrata déjà reçues avec le bon cité (carottes comptées depuis), la mozzarella en plus');
  await boss.reload();
  const invRow = boss.locator('[data-kind="facture"]').filter({ hasText: 'n° FAC-881' });
  await invRow.getByText('Facture · Primeur Test').waitFor();
  await boss.locator('[data-delivery="Primeur Test"]').filter({ hasText: 'BL-2026-118' }).getByText(/facturé/).waitFor();
  await invRow.click();
  await boss.locator('[data-done]').getByText(/Entrée en stock\s+toute seule, d'après la facture/).waitFor();
  const invLinks = boss.getByTestId('delivery-links');
  await invLinks.locator('[data-bon="BL-2026-118"]').getByText(/cité sur la facture/).waitFor();
  const invLines = boss.getByTestId('delivery-lines');
  await invLines.locator('[data-line="Burrata test"] [data-flag="Déjà reçu avec le bon"]').waitFor();
  await boss.getByTestId('delivery-issues').locator('[data-issue="counted"]').getByText(/Compté à l'inventaire depuis la livraison/).waitFor();
  assert.equal(await boss.getByRole('button', { name: /Voir la facture/ }).count(), 1, 'le PDF se rouvre');
  await noOverflow(boss, 'facture d\'achat');
  await shot(boss, '13zn-facture-achat');
  // Le bon de la mozzarella n'est pas cité sur la facture : le gérant le relie, la mozzarella ne compte plus deux fois.
  const bon119 = await boss.locator('#link-to option', { hasText: 'BL-2026-119' }).getAttribute('value');
  await boss.selectOption('#link-to', bon119);
  await boss.getByRole('button', { name: 'Relier', exact: true }).click();
  await see(boss, 'Bon relié à la facture : le stock ne compte plus deux fois');
  await invLinks.locator('[data-bon="BL-2026-119"]').getByText(/relié à la main/).waitFor();
  await invLines.locator('[data-line="Mozzarella test"] [data-flag="1 kg en plus du bon"]').waitFor();
  assert.equal(Number(psqlLiv("select trim_scale(quantity) from public.products where merc_key = 'mozzarella test'")), before['Mozzarella test'] + 1, 'seul le kilo en plus reste');
  assert.equal(psqlLiv("select count(*) from public.email_outbox where kind = 'livraison' and subject like 'Facture Primeur Test : %' and body like 'Facture entrée en stock toute seule%BL-2026-118%'"), '1', 'le gérant est prévenu des écarts');
  // Un équipier voit la facture, sans pouvoir relier ni détacher.
  await theo.goto(APP + '#/livraisons');
  await theo.locator('[data-kind="facture"]').filter({ hasText: 'n° FAC-881' }).click();
  await theo.getByTestId('delivery-links').locator('[data-bon="BL-2026-119"]').waitFor();
  assert.equal(await theo.locator('#link-to').count() + await theo.getByRole('button', { name: 'Retirer', exact: true }).count(), 0, 'un équipier ne relie rien');
  assert.equal(await theo.locator('#invoice-file').count(), 0, "un équipier n'ajoute pas de facture");
  // Administration : les factures reçues, et le dossier à relier.
  await boss.goto(APP + '#/reglages');
  await boss.getByTestId('invoice-files').getByText(/Pas encore relié/).waitFor();
  await boss.getByTestId('invoice-files').getByText(/1 facture en stock/).waitFor();
  await boss.getByTestId('invoice-files').getByRole('button', { name: 'Voir' }).click();
  await boss.getByTestId('invoice-files-list').locator('[data-invoice-file="facture-881.pdf"]').getByText('Dans Livraisons').waitFor();
  await noOverflow(boss, 'factures d\'achat');
  await shot(boss, '13zn-factures-reglages');
  await boss.keyboard.press('Escape');
  psqlLiv("delete from vault.decrypted_secrets where name = 'anthropic_api_key'");
  step("factures d'achat : la facture d'un bon déjà reçu n'ajoute que ce qui manque ; un bon oublié se relie à la main ; le gérant suit les factures reçues");

  // 13 decies septies. Inventaire complet (0050) : les comptes restent sur l'appareil, un compte juste est noté, un bon validé
  // après l'inventaire n'ajoute pas ce qui a déjà été compté.
  await theo.goto(APP + '#/stocks');
  await theo.getByRole('button', { name: "Faire l'inventaire" }).click();
  const semouleCount = theo.getByLabel('Quantité comptée de Semoule fine');
  await semouleCount.fill(await semouleCount.getAttribute('placeholder'));   // la même quantité que l'appli
  await theo.getByLabel('Quantité comptée de Carottes test').fill('6');
  await theo.reload();   // l'appli se recharge pendant le comptage (mise à jour, écran verrouillé)
  await theo.getByTestId('count-resumed').getByText('Comptage repris : 2 produits déjà saisis sur cet appareil.').waitFor();
  assert.equal(await theo.getByLabel('Quantité comptée de Carottes test').inputValue(), '6', 'le compte est repris');
  await theo.getByTestId('count-progress').getByText(/reste \d+ à compter/).waitFor();
  await theo.getByRole('button', { name: "Enregistrer l'inventaire (2)" }).click();
  await see(theo, 'Inventaire enregistré : 1 quantité mise à jour, 1 produit compté sans changement');
  await theo.locator('[data-counted="Semoule fine"]').waitFor();
  await theo.locator('[data-counted="Carottes test"]').waitFor();
  assert.equal(psqlLiv("select m.delta || ' ' || m.note || ' ' || (m.counted_at <= m.done_at) from public.stock_moves m join public.products p on p.id = m.product_id where p.name = 'Semoule fine' and m.reason = 'inventaire' order by m.id desc limit 1"),
    '0.00 rien à changer true', 'un compte juste est noté, avec son heure');
  await theo.getByRole('button', { name: 'Mouvements de Semoule fine' }).click();
  await theo.getByRole('dialog').locator('[data-move="inventaire"]').first().getByText('Inventaire · rien à changer').waitFor();
  await theo.getByRole('dialog').getByRole('button', { name: 'Fermer' }).click();
  assert.equal(await theo.getByRole('button', { name: "Faire l'inventaire" }).count(), 1, "plus rien en cours sur l'appareil");
  await noOverflow(theo, 'inventaire enregistré');
  await shot(theo, '13zs-inventaire');
  // Une livraison arrivée une heure avant l'inventaire, validée après (laissée « Je vérifie d'abord ») : les carottes comptées
  // ne sont pas ajoutées une deuxième fois.
  const carottesAvant = psqlLiv("select trim_scale(quantity) from public.products where merc_key = 'carottes test'");
  assert.equal(carottesAvant, '6', 'carottes comptées');
  psqlLiv(`with d as (insert into public.deliveries (supplier_name, bl_number, bl_date, scan_status, auto_off, created_at)
             values ('Grossiste Inventaire', 'BL-2026-150', public.service_day(), 'done', true, now() - interval '1 hour') returning id)
           insert into public.delivery_lines (delivery_id, position, label, product_id, quantity, unit, unit_price, source)
             select d.id, 1, 'CAROTTES CAT.1', (select id from public.products where merc_key = 'carottes test'), 4, 'kg', 1.7, 'scan' from d`);
  psqlLiv("select public._delivery_validate(id, true, null, '', null, false) from public.deliveries where bl_number = 'BL-2026-150' and supplier_name = 'Grossiste Inventaire'");
  assert.equal(psqlLiv("select trim_scale(quantity) from public.products where merc_key = 'carottes test'"), '6', 'déjà dans le compte : pas ajoutées');
  await boss.goto(APP + '#/livraisons');
  await boss.locator('[data-delivery="Grossiste Inventaire"]').filter({ hasText: 'BL-2026-150' }).click();
  await boss.getByTestId('delivery-lines').locator('[data-line="Carottes test"] [data-flag="Déjà compté à l\'inventaire"]').waitFor();
  await boss.getByTestId('delivery-issues').locator('[data-issue="counted"]').getByText(/le bon ne l'ajoute pas une deuxième fois/).waitFor();
  await noOverflow(boss, 'bon validé après l\'inventaire');
  await boss.keyboard.press('Escape');
  step("inventaire complet : les comptes restent sur l'appareil quand l'appli se recharge, un produit compté sans changement est noté, un bon validé après l'inventaire n'ajoute pas ce qui a déjà été compté");

  // 13 undecies. Numéros utiles : la responsable en ajoute un, l'équipier l'appelle d'un geste.
  await ines.goto(APP + '#/numeros');
  await ines.locator('[data-contact="SAMU, urgence médicale"]').waitFor();
  await ines.getByRole('button', { name: 'Numéro', exact: true }).click();
  await ines.fill('#ct-name', 'Plombier Garcia');
  await ines.fill('#ct-phone', '06 12 34 56 78');
  await ines.fill('#ct-note', 'Fuite, évacuation bouchée');
  await ines.getByRole('button', { name: 'Enregistrer' }).click();
  await see(ines, 'Numéro ajouté');
  await theo.goto(APP + '#/numeros');
  assert.equal(await theo.locator('[data-contact="Plombier Garcia"] a').getAttribute('href'), 'tel:0612345678');
  assert.equal(await theo.locator('[data-contact="SAMU, urgence médicale"] a').getAttribute('href'), 'tel:15');
  assert.equal(await theo.getByRole('button', { name: 'Numéro', exact: true }).count(), 0, "un équipier n'ajoute pas de numéro");
  assert.equal(await theo.getByRole('button', { name: 'Modifier Plombier Garcia' }).count(), 0, "un équipier ne modifie pas de numéro");
  await noOverflow(theo, 'numéros utiles');
  await shot(theo, '13zd-numeros');
  step("les numéros utiles s'appellent d'un geste ; seuls gérant et responsables les modifient");

  // 13 undecies bis. Documents : Théo envoie son arrêt de travail depuis son téléphone.
  const sick = new Date();
  const ymd = (d) => `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`;
  await theo.goto(APP + '#/compte');
  await theo.getByTestId('mes-documents').getByText('Aucun document envoyé.').waitFor();
  await theo.getByRole('button', { name: 'Envoyer un document' }).click();
  await theo.selectOption('#doc-category', 'arret');
  await theo.setInputFiles('#doc-file', { name: 'arret.pdf', mimeType: 'application/pdf', buffer: Buffer.from('%PDF-1.4 arrêt de test') });
  await theo.fill('#doc-start', ymd(sick));
  await theo.fill('#doc-end', ymd(sick));
  await shot(theo, '13zg-envoyer-arret');
  await theo.getByRole('dialog').getByRole('button', { name: 'Envoyer', exact: true }).click();
  await see(theo, 'Arrêt envoyé');
  await theo.getByTestId('mes-documents').getByText('Arrêt de travail (maladie)').waitFor();
  await theo.goto(APP + '#/planning');
  await theo.getByText(/Théo Martin · Arrêt maladie/).first().waitFor();
  await ines.goto(APP + '#/planning');
  await ines.reload();
  await ines.locator('.week [data-away]').first().waitFor();
  // L'équipe sait qui est absent ; le motif, seulement les responsables et le gérant.
  await boss.goto(APP + '#/equipe');
  await boss.locator('button.row', { hasText: 'Théo Martin' }).click();
  await boss.getByTestId('membre-documents').getByText('Arrêt de travail (maladie)').waitFor();
  await boss.getByRole('button', { name: 'Fermer' }).click();
  step("un employé envoie son arrêt de travail depuis l'appli : noté dans le planning, rangé dans ses documents");

  // 13 duodecies. Accès comptable : récap du mois, documents de l'équipe, caisse.
  await boss.goto(APP + '#/reglages');
  await boss.getByRole('button', { name: 'Ajouter', exact: true }).click();
  await boss.fill('#acc-name', 'Cabinet Durand');
  await boss.fill('#acc-email', 'Compta@Cabinet.test');
  await boss.getByRole('button', { name: 'Enregistrer' }).click();
  await see(boss, 'Accès créé');
  await boss.locator('[data-accountant="compta@cabinet.test"]').getByText("En attente d'inscription").waitFor();
  const compta = await open('comptable', { width: 1180, height: 820 });
  await signup(compta, 'Claire', 'compta@cabinet.test');
  await compta.getByRole('heading', { name: 'Espace comptable' }).waitFor();
  await compta.getByRole('button', { name: 'Ce mois', exact: true }).click();
  await compta.locator('[data-person="Théo Martin"]').waitFor();
  await compta.locator('[data-person="Théo Martin"] summary').click();
  await compta.locator('[data-absences="Théo Martin"]').getByText('Arrêt maladie').waitFor();
  assert.equal(await compta.locator('nav.side').count(), 0, "la comptable n'a pas le menu de l'équipe");
  const [hoursFile] = await Promise.all([compta.waitForEvent('download'), compta.getByRole('button', { name: /Détail des pointages/ }).click()]);
  const hoursCsv = fs.readFileSync(await hoursFile.path(), 'utf8');
  assert.ok(hoursCsv.includes('Théo Martin') && hoursCsv.includes('Total par personne'), 'le détail des pointages');
  const [recapFile] = await Promise.all([compta.waitForEvent('download'), compta.getByRole('button', { name: /Télécharger le récap/ }).click()]);
  const recapCsv = fs.readFileSync(await recapFile.path(), 'utf8');
  assert.ok(recapCsv.includes('Récapitulatif') && recapCsv.includes('Martin') && recapCsv.includes('Arrêt maladie (jours calendaires)'), 'le récap du mois pour la paie');
  await shot(compta, '13ze-comptable');
  await compta.getByRole('button', { name: 'Documents', exact: true }).click();
  const recent = compta.getByTestId('docs-recents').locator('[data-doc="Arrêt de travail (maladie)"]');
  await recent.getByText('Théo Martin').waitFor();
  // La fenêtre s'ouvre vide au toucher (sinon l'iPhone la bloque), puis reçoit le lien temporaire du fichier.
  const docRequest = compta.context().waitForEvent('request', (r) => /\/storage\/v1\/object\/sign\/staff-docs\//.test(r.url()) && r.method() === 'GET');
  const [docTab] = await Promise.all([compta.waitForEvent('popup'), recent.getByRole('button', { name: /Ouvrir/ }).click()]);
  const docUrl = (await docRequest).url();
  const fetched = await compta.request.get(docUrl);
  assert.ok((await fetched.body()).toString().includes('arrêt de test'), 'le lien temporaire donne le fichier envoyé');
  await docTab.close().catch(() => {});
  await shot(compta, '13ze-comptable-documents');
  await compta.getByRole('button', { name: 'Caisse', exact: true }).click();
  await compta.getByTestId('caisse').getByText("Le gérant n'a pas encore ajouté le lien de la caisse.").waitFor();
  await compta.goto(APP + '#/planning');
  await compta.getByRole('heading', { name: 'Espace comptable' }).waitFor();
  assert.equal(await compta.getByText('Bonjour').count(), 0, "aucun autre écran de l'appli");
  await boss.reload();
  await boss.locator('[data-accountant="compta@cabinet.test"]').getByText('Compte créé').waitFor();
  step("la comptable a son espace : récap du mois avec les absences, documents de l'équipe, caisse ; rien d'autre");

  // Le dossier des salariés, copié du Drive : même arborescence, téléchargé sans passer par le Drive.
  await compta.getByRole('button', { name: 'Documents', exact: true }).click();
  const tree = compta.getByTestId('drive-tree');
  await tree.locator('[data-folder="THÉO MARTIN"] > summary').click();
  await tree.locator('[data-folder="THÉO MARTIN / DPAE"] > summary').click();
  await tree.locator('[data-folder="THÉO MARTIN / CONTRATS DE TRAVAIL (SIGNES)"] > summary').click();
  await tree.locator('[data-drive-file="Contrat Théo.pdf"]').waitFor();
  await shot(compta, '13zk-dossier-salaries');
  const dlRequest = compta.context().waitForEvent('request', (r) => /\/storage\/v1\/object\/sign\/staff-docs\/drive\//.test(r.url()) && r.method() === 'GET');
  const [dlTab] = await Promise.all([compta.waitForEvent('popup'), tree.locator('[data-drive-file="DPAE Théo.pdf"]').getByRole('button', { name: /Télécharger/ }).click()]);
  const dlUrl = (await dlRequest).url();
  assert.match(decodeURIComponent(dlUrl), /download=DPAE Théo\.pdf/, 'enregistré sous son nom : ' + dlUrl);
  assert.equal((await (await compta.request.get(dlUrl)).body()).toString(), 'dpae de test', 'le fichier du Drive');
  await dlTab.close().catch(() => {});
  // Le Drive change : un bulletin ajouté, une fiche retirée, la DPAE remplacée. L'appli suit toute seule.
  const theoDrive = driveRoot.folders[0];
  theoDrive.folders[2].files.push({ id: 'DS_fichier_paie_01', name: 'Bulletin octobre.pdf', mime: 'application/pdf', size: 30, modified: new Date(), data: 'paie de test' });
  driveRoot.folders[1].files.splice(0, 1);
  theoDrive.folders[0].files[0] = { ...theoDrive.folders[0].files[0], modified: new Date(), data: 'dpae signée' };
  gs.envoyerSiChangement();
  await compta.reload();
  await compta.getByRole('button', { name: 'Documents', exact: true }).click();
  await tree.locator('[data-folder="THÉO MARTIN"] > summary').click();
  await tree.locator('[data-folder="THÉO MARTIN / BULLETINS DE PAIE"] > summary').click();
  await tree.locator('[data-drive-file="Bulletin octobre.pdf"]').getByRole('button', { name: /Télécharger/ }).waitFor();
  await tree.locator('[data-folder="FICHES DE POSTE"]').waitFor({ state: 'detached' });
  assert.equal(execFileSync('psql', [process.env.DB_URL, '-Atc', "select count(*) from storage.objects where name like 'drive/DS_fichier_dpae_01/%'"]).toString().trim(), '1',
    "l'ancienne version de la DPAE est retirée");
  // Le gérant retrouve le dossier de Théo dans sa fiche ; un équipier n'y a pas accès.
  await boss.goto(APP + '#/equipe');
  await boss.locator('button.row', { hasText: 'Théo Martin' }).click();
  await boss.getByTestId('drive-personne').locator('[data-folder="DPAE"]').waitFor();
  await boss.getByRole('button', { name: 'Fermer' }).click();
  step("le dossier des salariés du Drive est copié dans l'appli, même arborescence : la comptable télécharge sans passer par le Drive, et l'appli suit les changements");

  // Bulletins de paie : la comptable dépose celui de Théo, qui le retrouve dans son compte.
  const payMonth = ymd(new Date()).slice(0, 7);
  await compta.getByRole('button', { name: 'Documents', exact: true }).click();
  await compta.getByRole('button', { name: 'Déposer les bulletins de paie' }).click();
  await compta.fill('#paie-month', payMonth);
  await compta.getByLabel('Bulletin de Théo Martin').setInputFiles({ name: 'bulletin.pdf', mimeType: 'application/pdf', buffer: Buffer.from('%PDF-1.4 bulletin de test') });
  await shot(compta, '13zh-deposer-bulletins');
  await compta.getByRole('button', { name: 'Déposer 1 bulletin' }).click();
  await see(compta, 'bulletin de');
  const slip = compta.locator(`[data-person-docs="Théo Martin"] [data-month="${payMonth}"]`);
  await slip.waitFor();
  await theo.goto(APP + '#/compte');
  await theo.getByTestId('mes-bulletins').locator(`[data-month="${payMonth}"]`).getByText('Bulletin de paie').waitFor();
  assert.equal(await theo.getByTestId('mes-documents').getByText('Bulletin de paie').count(), 0, 'les bulletins ont leur propre rubrique');
  await shot(theo, '13zh-mes-bulletins');
  await slip.getByRole('button', { name: /Supprimer/ }).click();
  await see(compta, 'Bulletin retiré');
  await slip.waitFor({ state: 'detached' });
  step('la comptable dépose les bulletins de paie du mois ; chaque salarié retrouve le sien dans son compte');

  // 13 terdecies. Fermeture de caisse : Hugo la fait sur l'iPad avec son code PIN, en fin de journée.
  const psql = (sql) => execFileSync('psql', [process.env.DB_URL, '-Atc', sql]).toString().trim();
  const cashDay = psql('select public.service_day()');
  await ipad.getByRole('button', { name: "Utiliser l'appli sur cet appareil" }).click();
  await ipad.getByRole('dialog').getByRole('button', { name: /Hugo/ }).click();
  await ipad.fill('#pin-code', '2580');
  await see(ipad, 'Bonjour Hugo');
  await ipad.getByTestId('today-caisse').getByText('En fin de journée').waitFor();
  await ipad.getByTestId('today-caisse').click();
  await ipad.locator('#z-number').waitFor();
  assert.equal(await ipad.getByRole('button', { name: 'Historique' }).count(), 0, "l'équipe ne voit pas l'historique de la caisse");
  for (const [id, v] of [['#z-number', 'Z-0042'], ['#z-total', '1250,50'], ['#z-covers', '42'], ['#z-tickets', '30'], ['#z-cash', '200'], ['#z-card', '1000,50'], ['#z-meal', '50'],
    ['#float-start', '150'], ['#cnt-5000', '4'], ['#cnt-2000', '5'], ['#cnt-1000', '3'], ['#cnt-500', '1'], ['#cnt-200', '2'], ['#cnt-100', '1']]) await ipad.fill(id, v);
  await ipad.getByRole('button', { name: 'Ajouter un achat' }).click();
  await ipad.fill('#exp-label-0', 'Glaçons');
  await ipad.fill('#exp-amount-0', '10');
  await ipad.fill('#float-end', '150');
  await ipad.getByRole('button', { name: 'Enregistrer le brouillon' }).click();
  await see(ipad, 'Brouillon enregistré');
  // La photo du Z, après le brouillon : ce qui est tapé reste à l'écran.
  await ipad.setInputFiles('#z-photo', { name: 'z.png', mimeType: 'image/png', buffer: Buffer.from(pixel.split(',')[1], 'base64') });
  await see(ipad, 'Photo du Z enregistrée');
  await ipad.getByRole('img', { name: 'Photo du ticket Z' }).waitFor();
  assert.equal(await ipad.inputValue('#float-end'), '150', 'la saisie reste après la photo');
  // La facture des glaçons achetés avec l'argent de la caisse.
  await ipad.getByTestId('receipts-missing').waitFor();
  await ipad.setInputFiles('#exp-photo-0', { name: 'ticket.png', mimeType: 'image/png', buffer: Buffer.from(pixel.split(',')[1], 'base64') });
  await see(ipad, 'Facture enregistrée');
  await ipad.locator('[data-expense="Glaçons"] [data-receipt]').waitFor();
  assert.equal(await ipad.getByTestId('receipts-missing').count(), 0, 'chaque achat a sa facture');
  await ipad.fill('#card-counted', '1000,50');
  await ipad.fill('#meal-counted', '45');
  await ipad.getByTestId('cash-counted').getByText(/340,00\s€/).waitFor();
  await ipad.locator('[data-gap="Écart espèces"]').getByText(/^0,00\s€$/).waitFor();
  await ipad.locator('[data-gap="Écart titres-restaurant"]').getByText(/^-5,00\s€$/).waitFor();
  await ipad.getByTestId('bank-deposit').getByText(/190,00\s€/).waitFor();
  await noOverflow(ipad, 'fermeture de caisse');
  await shot(ipad, '13zi-fermeture-caisse');
  await ipad.getByRole('button', { name: 'Clôturer la caisse' }).click();
  await ipad.getByRole('alert').getByText("Il y a un écart de plus de 2 €").waitFor();
  await ipad.fill('#cash-note', 'Un titre-restaurant rendu au client');
  await ipad.getByRole('button', { name: 'Clôturer la caisse' }).click();
  await see(ipad, 'Caisse clôturée');
  await ipad.locator('[data-closed]').getByText('par Hugo').waitFor();
  assert.equal(await ipad.getByRole('button', { name: /Clôturer|Enregistrer/ }).count(), 0, 'une caisse clôturée ne se corrige plus sans accès');
  await ipad.getByRole('button', { name: /Terminer/ }).click();
  assert.equal(psql(`select count(*) from public.email_outbox where kind = 'fermeture_caisse' and to_email = 'boss@nuba.test' and subject like 'Écart de caisse, %'`), '1',
    'le gérant reçoit le récapitulatif, objet « Écart de caisse »');

  // Le gérant : la ligne du jour, l'historique, l'export, le tableau de bord.
  await boss.goto(APP + '#/');
  await boss.getByTestId('today-caisse').getByText(/Faite par Hugo · 1\s250,50\s€ TTC/).waitFor();
  await boss.goto(APP + '#/caisse');
  await boss.getByRole('button', { name: 'Historique' }).click();
  const closingRow = boss.locator(`[data-closing="${cashDay}"]`);
  await closingRow.getByText(/Écart -5,00\s€/).waitFor();
  await closingRow.getByText('Factures 1/1').waitFor();
  const [cashFile] = await Promise.all([boss.waitForEvent('download'), boss.getByRole('button', { name: /Exporter le mois/ }).click()]);
  const cashCsv = fs.readFileSync(await cashFile.path(), 'utf8');
  assert.ok(cashCsv.includes('Z-0042') && cashCsv.includes('1250,5') && cashCsv.includes('Hugo') && cashCsv.includes('Un titre-restaurant rendu au client'), "l'export du mois : " + cashCsv.slice(0, 300));
  await closingRow.click();
  await boss.locator('#z-number').waitFor();
  await boss.fill('#tips', '12');
  await boss.getByRole('button', { name: 'Enregistrer la correction' }).click();
  await see(boss, 'Caisse clôturée');
  assert.equal(psql(`select tips from public.cash_closings where day = '${cashDay}'`), '12.00', 'le gérant corrige une caisse clôturée');
  await boss.goto(APP + '#/tableau-de-bord');
  await boss.getByTestId('dash-caisse').getByText(/1\s250,50\s€/).first().waitFor();
  await boss.getByTestId('chart-caisse').waitFor();
  await shot(boss, '13zi-tableau-de-bord-caisse');
  // La comptable voit les fermetures et la photo du Z ; l'équipier ne voit que le jour.
  await compta.getByRole('button', { name: 'Caisse', exact: true }).click();
  const comptaRow = compta.locator(`[data-closing="${cashDay}"]`);
  await comptaRow.getByText(/1\s250,50\s€ TTC · 42 couverts · Hugo/).waitFor();
  await comptaRow.getByRole('button', { name: 'Z' }).click();
  await compta.getByRole('dialog').getByRole('img', { name: 'Photo du ticket Z' }).waitFor();
  await compta.getByRole('button', { name: 'Fermer' }).click();
  // Les achats payés en espèces, avec leur facture.
  await comptaRow.getByRole('button', { name: /Achats 1\/1/ }).click();
  await compta.getByTestId('achats').locator('[data-expense="Glaçons"]').getByRole('button', { name: 'Voir la facture' }).click();
  await compta.getByRole('dialog').getByRole('img', { name: 'Facture · Glaçons' }).waitFor();
  await compta.getByRole('button', { name: 'Fermer' }).click();
  await theo.goto(APP + '#/caisse');
  await theo.locator('[data-closed]').waitFor();
  assert.equal(await theo.getByRole('button', { name: 'Historique' }).count(), 0, "un équipier n'a pas l'historique");
  step("fermeture de caisse : Hugo compte et clôture sur l'iPad ; le gérant reçoit le récapitulatif, corrige, exporte ; tableau de bord et comptable suivent");

  // 13 quaterdecies. Le planning vient de l'onglet « Planning équipe » du tableau de bord ; chacun est prévenu.
  // Une semaine terminée de fermetures part aussi dans « Saisie hebdo ».
  const isoDay = (d) => d.toISOString().slice(0, 10);
  const plusD = (iso, n) => { const x = new Date(`${iso}T12:00:00Z`); x.setUTCDate(x.getUTCDate() + n); return isoDay(x); };
  const frD = (iso) => `${iso.slice(8, 10)}/${iso.slice(5, 7)}/${iso.slice(0, 4)}`;
  const todayIso = isoDay(new Date());
  const w1 = plusD(todayIso, 7 - ((new Date(`${todayIso}T12:00:00Z`).getUTCDay() + 6) % 7));   // lundi prochain
  const lastMonday = plusD(w1, -14);
  psql(`insert into public.cash_closings (day, status, z_total, z_card, card_counted, z_covers) values ('${lastMonday}', 'closed', 900, 600, 600, 30)`);
  // Un mardi, le service d'Inès recopié plus haut tombe le mercredi suivant, sur celui du fichier : on le retire.
  psql(`delete from public.shifts where source = 'app' and profile_id = (select id from public.profiles where email = 'ines@nuba.test') and starts_at >= '${w1}' and starts_at < '${plusD(w1, 7)}'`);
  const days7 = ['Lun', 'Mar', 'Mer', 'Jeu', 'Ven', 'Sam', 'Dim'];
  const tb = sheets.TB_feuille_test_321.tabs;
  tb['Planning équipe'] = [
    ['Planning test'], [],
    ["Horaires d'ouverture au public"],
    ['', '', ...days7],
    ['Nuba test', '', 'Fermé', '12h00 – 00h00', '12h00 – 00h00', '12h00 – 00h00', '12h00 – 02h00', '12h00 – 03h00', '12h00 – 16h00'],
    [],
    [`Semaine type A – Test (${frD(w1)} → ${frD(plusD(w1, 6))})`],
    ['Personne', 'Poste', ...days7, 'Heures/sem'],
    ['Théo MARTIN', 'Serveur', 'Repos', '18:00–fermeture (pause 30 min)', 'Repos', 'Repos', 'Repos', 'Repos', 'Repos', '6'],
    ['Inès DURAND (responsable)', 'Barmaid', 'Repos', 'Repos', '17:00–23:00', 'Repos', 'Repos', 'Repos', 'Repos', '6'],
    ['Prestataire test', 'Programmation', 'Repos', '20:00–23:00', '', '', '', '', ''],
    [],
    ['Calendrier hebdomadaire'],
    ['Semaine du', 'Au', 'Phase', 'Remarques'],
    [frD(w1), frD(plusD(w1, 6)), 'A – Test', ''],
  ];
  tb['Saisie hebdo'] = [['Saisie du lundi (test)'], [], ['Semaine du (lundi)', 'CA TTC Nuba', 'dont CB', 'Couverts'], [frD(lastMonday), '', '', ''], [frD(plusD(lastMonday, 7)), '4000', '', '']];
  gs.envoyerSiChangement();
  assert.deepEqual(tb['Saisie hebdo'][3].slice(1), [900, 600, 30], 'la semaine terminée arrive dans « Saisie hebdo »');
  assert.deepEqual(tb['Saisie hebdo'][4].slice(1), ['4000', '', ''], "une case tapée à la main n'est pas touchée");
  assert.match(notes.get('Saisie hebdo!4,2') ?? '', /^Nuba Gestion : total des fermetures de caisse \(1 jour\)/);
  assert.equal(psql(`select count(*) from public.shifts where source = 'sheet'`), '2', 'deux services venus du fichier');
  await boss.goto(APP + '#/reglages');
  const planRow = boss.locator('[data-merc="planning"]');
  await planRow.getByText(/Reçu .* 2 services à venir · dernier envoi : 2 ajoutés/).waitFor();
  await planRow.locator('[data-planning-problems]').getByText("Pas dans l'équipe de l'appli : Prestataire test").waitFor();
  await boss.goto(APP + '#/planning');
  await boss.getByRole('button', { name: 'Semaine suivante' }).click();
  await boss.locator('.shift[data-source="sheet"]').first().waitFor();
  assert.equal(await boss.locator('.shift[data-source="sheet"]').count(), 2, 'les deux services du fichier, marqués');
  await boss.locator('button.shift[data-source="sheet"]').first().click();
  await boss.getByTestId('shift-from-sheet').waitFor();
  await boss.getByRole('button', { name: 'Fermer' }).click();
  await boss.getByTestId('planning-sheet-note').waitFor();
  await shot(boss, '13zj-planning-fichier');
  // Théo voit ce qui change, et le note ; l'e-mail récapitulatif part cinq minutes après.
  await theo.goto(APP + '#/');
  await theo.reload();
  const changed = theo.getByTestId('planning-changed');
  await changed.locator('[data-change="added"]').getByText(/18:00 – 00:00 \(Salle\)/).first().waitFor();
  await noOverflow(theo, 'planning changé');
  await shot(theo, '13zj-planning-change');
  await theo.getByRole('button', { name: "C'est noté" }).click();
  await changed.waitFor({ state: 'detached' });
  // Ici l'envoi réel échoue (pas de pg_net) : on regarde les e-mails préparés.
  psql(`select public.send_shift_notices(now() + interval '6 minutes')`);
  assert.equal(psql(`select count(distinct to_email) from public.email_outbox where kind = 'planning' and to_email in ('theo@nuba.test', 'ines@nuba.test')`), '2', 'un e-mail pour Théo, un pour Inès');
  assert.equal(psql(`select count(*) from public.email_outbox where kind = 'planning' and to_email = 'theo@nuba.test' and body like '%+ Ajouté : %'`), '1', "l'e-mail de Théo");
  // Le service retiré du fichier disparaît, et Inès en est prévenue.
  tb['Planning équipe'][9][4] = 'Repos';
  gs.envoyerSiChangement();
  await ines.goto(APP + '#/');
  await ines.reload();
  await ines.getByTestId('planning-changed').locator('[data-change="removed"]').getByText(/17:00 – 23:00 \(Bar\)/).first().waitFor();
  assert.equal(psql(`select count(*) from public.shifts where source = 'sheet'`), '1', 'le service retiré du fichier est retiré');
  psql(`delete from public.cash_closings where day = '${lastMonday}'`);
  step("planning : l'onglet « Planning équipe » remplit le planning, signale les noms inconnus ; chacun voit ses changements et reçoit un e-mail ; la caisse remplit « Saisie hebdo »");

  // 13 quindecies. Le gérant choisit qui apparaît sur le planning.
  await boss.goto(APP + '#/planning');
  const weekRow = (page, name) => page.locator('table.week tbody th', { hasText: name });
  await weekRow(boss, 'Théo').waitFor();
  await boss.getByTestId('planning-who').click();
  await boss.locator('input[data-who="Théo"]').uncheck();
  await see(boss, 'Théo : retiré du planning');
  await shot(boss, '13zk-planning-qui-afficher');
  await boss.getByRole('button', { name: 'Fermer' }).click();
  await weekRow(boss, 'Théo').waitFor({ state: 'detached' });
  await boss.getByTestId('planning-hidden-note').waitFor();
  assert.equal(psql(`select on_planning from public.profiles where email = 'theo@nuba.test'`), 'f', 'Théo masqué en base');
  await theo.goto(APP + '#/planning');
  await theo.reload();
  await weekRow(theo, 'Inès').waitFor();
  assert.equal(await weekRow(theo, 'Théo').count(), 0, "Théo n'est plus sur le planning de l'équipe");
  assert.equal(await theo.getByTestId('planning-who').count(), 0, "un équipier ne choisit pas qui afficher");
  await boss.getByTestId('planning-who').click();
  await boss.locator('input[data-who="Théo"]').check();
  await see(boss, 'Théo : de nouveau sur le planning');
  await boss.getByRole('button', { name: 'Fermer' }).click();
  await weekRow(boss, 'Théo').waitFor();
  step('planning : le gérant choisit qui apparaît sur le planning ; un équipier ne le peut pas');

  // 13 sexdecies. Notifications de l'appli : le gérant voit l'installation, Théo les active, son planning publié le notifie.
  await boss.goto(APP + '#/reglages');
  await boss.locator('[data-push-ready="non"]').waitFor();
  assert.equal(psql(`select function_url from public.push_config`), 'http://127.0.0.1:54321/functions/v1/push', "l'adresse de la fonction est apprise");
  await boss.getByTestId('push-admin').click();
  await see(boss, 'Verify JWT with legacy secret');
  await shot(boss, '13zm-notifications-installer');
  await boss.getByRole('button', { name: 'Fermer' }).click();
  // Ce que ferait la fonction à son premier appel : ses clés (inventées ici).
  const { publicKey: vapidPub } = require('node:crypto').generateKeyPairSync('ec', { namedCurve: 'P-256' });
  const vapidRaw = vapidPub.export({ format: 'jwk' });
  const vapidB64 = Buffer.concat([Buffer.from([4]), Buffer.from(vapidRaw.x, 'base64url'), Buffer.from(vapidRaw.y, 'base64url')]).toString('base64url');
  psql(`insert into vault.decrypted_secrets (name, decrypted_secret) values ('push_vapid_private', '{"d":"test"}'); update public.push_config set public_key = '${vapidB64}' where true`);
  // Le téléphone de Théo : pas de vrai service de notifications dans le banc d'essai, on imite pushManager.
  await theo.context().addInitScript(() => {
    let sub = null;
    // Chromium sans écran refuse toujours les notifications : on imite l'accord du téléphone.
    let perm = 'default';
    Object.defineProperty(Notification, 'permission', { get: () => perm });
    Notification.requestPermission = async () => (perm = 'granted');
    const fakeSub = (key) => ({
      endpoint: 'https://push.example.test/theo', options: { applicationServerKey: key.buffer },
      toJSON: () => ({ endpoint: 'https://push.example.test/theo', keys: { p256dh: 'B'.repeat(87), auth: 'a'.repeat(22) } }),
      unsubscribe: async () => { sub = null; return true; },
    });
    const reg = {
      scope: location.origin + '/', update: async () => {}, installing: null, waiting: null, active: null, addEventListener: () => {},
      pushManager: { getSubscription: async () => sub, subscribe: async (o) => (sub = fakeSub(o.applicationServerKey)) },
    };
    if (navigator.serviceWorker) {
      Object.defineProperty(navigator.serviceWorker, 'ready', { get: () => Promise.resolve(reg) });
      navigator.serviceWorker.getRegistration = async () => reg;
    }
  });
  await theo.goto(APP + '#/');
  await theo.reload();
  const invite = theo.getByTestId('push-invite');
  await invite.waitFor();
  await noOverflow(theo, 'invitation aux notifications');
  await shot(theo, '13zm-notifications-invitation');
  await invite.getByRole('button', { name: 'Activer' }).click();
  await see(theo, 'Notifications activées');
  await invite.waitFor({ state: 'detached' });
  assert.equal(psql(`select device || ' ' || endpoint from public.push_subscriptions s join public.profiles p on p.id = s.profile_id where p.email = 'theo@nuba.test'`), 'Navigateur https://push.example.test/theo', 'appareil de Théo inscrit');
  await theo.goto(APP + '#/compte');
  await theo.locator('[data-push="on"]').waitFor();
  psql(`delete from net.sent where true`);
  // La base a perdu ce téléphone (nouvelles clés, ménage…) : l'essai le réinscrit tout seul.
  psql(`delete from public.push_subscriptions where true`);
  await theo.getByRole('button', { name: 'Envoyer un essai' }).click();
  await see(theo, "Notification d'essai envoyée");
  assert.equal(psql(`select count(*) from public.push_outbox where kind = 'essai'`), '1', "l'essai attend la fonction");
  assert.equal(psql(`select count(*) from net.sent where url = 'http://127.0.0.1:54321/functions/v1/push'`), '1', 'la fonction est appelée');
  await shot(theo, '13zm-notifications-compte');
  // Le gérant publie deux services pour Théo : une notification « Ton planning est publié ».
  psql(`insert into public.shifts (profile_id, starts_at, ends_at, area) select id, (current_date + 20) + time '10:00', (current_date + 20) + time '14:00', 'Salle' from public.profiles where email = 'theo@nuba.test'
        union all select id, (current_date + 21) + time '10:00', (current_date + 21) + time '14:00', 'Salle' from public.profiles where email = 'theo@nuba.test'`);
  psql(`select public.send_shift_notices(now() + interval '6 minutes')`);
  assert.equal(psql(`select payload ->> 'title' from public.push_outbox where kind = 'planning' order by id desc limit 1`), 'Ton planning est publié', 'notification de publication');
  await theo.getByRole('button', { name: 'Désactiver' }).click();
  await see(theo, 'Notifications coupées');
  await theo.locator('[data-push="off"]').waitFor();
  assert.equal(psql(`select count(*) from public.push_subscriptions`), '0', 'désinscrit');
  step("notifications de l'appli : installation guidée pour le gérant, Théo les active, reçoit un essai, et son planning publié le notifie");

  // 13 septdecies. Coupure : deux services le même jour pour Inès (midi puis soir).
  const today = await boss.evaluate(() => {
    const d = new Date();
    const pad = (n) => String(n).padStart(2, '0');
    return { key: `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}`, label: d.toLocaleDateString('fr-FR', { day: 'numeric', month: 'short' }) };
  });
  // La base compte en UTC, le navigateur à l'heure de Paris : on prend le jour du navigateur.
  const inesToday = `profile_id = (select id from public.profiles where email = 'ines@nuba.test')
        and starts_at >= '${today.key}'::timestamp at time zone 'Europe/Paris' and starts_at < ('${today.key}'::timestamp + interval '1 day') at time zone 'Europe/Paris'`;
  psql(`delete from public.shifts where ${inesToday}`);
  await boss.goto(APP + '#/planning');
  await boss.reload();
  await boss.getByRole('button', { name: `Ajouter un service pour Inès le ${today.label}` }).click();
  assert.equal(await boss.inputValue('#shift-day'), today.key, 'le jour touché est prérempli');
  await boss.getByRole('button', { name: 'Ajouter une coupure' }).click();
  assert.equal(await boss.inputValue('#shift-start'), '10:00', 'une coupure propose le midi…');
  assert.equal(await boss.inputValue('#shift-start2'), '18:30', '… puis le soir');
  await boss.fill('#shift-area', 'Salle');
  await boss.fill('#shift-start2', '14:00');
  await boss.getByRole('button', { name: 'Enregistrer' }).click();
  await see(boss, 'La reprise doit commencer après la fin du premier service');
  await boss.fill('#shift-start2', '18:30');
  await shot(boss, '13zn-planning-coupure');
  await boss.getByRole('button', { name: 'Enregistrer' }).click();
  await see(boss, 'Coupure ajoutée : 2 services');
  assert.equal(psql(`select string_agg(to_char(starts_at at time zone 'Europe/Paris', 'HH24:MI') || '-' || to_char(ends_at at time zone 'Europe/Paris', 'HH24:MI'), ' ' order by starts_at)
        from public.shifts where ${inesToday}`),
    '10:00-14:30 18:30-23:00', 'deux services pour Inès ce jour-là');
  const inesRow = boss.locator('table.week tbody tr', { has: boss.locator('th', { hasText: 'Inès' }) });
  const todayRe = today.label.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
  await inesRow.getByRole('button', { name: new RegExp(`^Inès, .*${todayRe}, 10:00 – 14:30`) }).waitFor();
  await inesRow.getByRole('button', { name: new RegExp(`^Inès, .*${todayRe}, 18:30 – 23:00`) }).waitFor();
  // Un troisième service s'ajoute aussi par le petit « + » sous ceux déjà posés.
  await boss.getByRole('button', { name: `Ajouter un autre service pour Inès le ${today.label}` }).click();
  assert.equal(await boss.inputValue('#shift-day'), today.key, 'le petit « + » préremplit le jour');
  await boss.fill('#shift-start', '12:00');
  await boss.fill('#shift-end', '13:00');
  await boss.getByRole('button', { name: 'Enregistrer' }).click();
  await see(boss, 'déjà un service sur ce créneau');
  await boss.getByRole('button', { name: 'Fermer' }).click();
  await shot(boss, '13zn-planning-coupure-semaine');
  // Sur Aujourd'hui, l'équipe du jour garde une ligne pour Inès, avec ses deux services.
  await boss.goto(APP + '#/');
  await boss.locator('[data-team-today="Inès"]').getByText('Salle · 10:00 – 14:30 puis 18:30 – 23:00').waitFor();
  await noOverflow(boss, 'équipe du jour avec une coupure');
  step("planning : une coupure met deux services le même jour, sans chevauchement ; l'équipe du jour les montre sur une ligne");

  // 13 octodecies. Caisse automatique : Zelty et Yavin donnent les ventes, Théo ne compte que les espèces.
  // La fonction « caisse » est imitée : la base reçoit ce qu'elle aurait lu (montants inventés).
  psql(`delete from public.cash_closings where day = '${cashDay}'; delete from public.cash_sync where true; delete from net.sent where true;
        insert into vault.decrypted_secrets (name, decrypted_secret) values ('zelty_api_key', 'zelty-e2e'), ('yavin_api_key', 'yavin-e2e');
        update public.cash_auto set usual_float = 150 where id`);
  await boss.goto(APP + '#/reglages');
  await boss.locator('[data-source="Zelty"]').getByText('En attente').waitFor();
  assert.equal(psql(`select function_url from public.cash_auto`), 'http://127.0.0.1:54321/functions/v1/caisse', "l'adresse de la fonction caisse est apprise");
  await theo.goto(APP + '#/caisse');
  await theo.locator('[data-testid="caisse-auto"]').getByText('Lecture de Zelty et Yavin…').waitFor();
  assert.equal(psql(`select count(*) from net.sent where url = 'http://127.0.0.1:54321/functions/v1/caisse'`), '1', 'la lecture est demandée à la fonction');
  assert.equal(await theo.locator('#z-total').count(), 0, 'rien à recopier du Z');
  assert.equal(await theo.locator('#card-counted').count(), 0, 'ni le ticket du terminal');
  psql(`select public.cash_sync_batch(3)`);
  psql(`select public.cash_sync_done($j$${JSON.stringify({
    results: [{
      day: cashDay,
      zelty: { ok: true, ca_ttc: 1480.5, tickets: 52, covers: 61, open_orders: 0, z_number: 'Z-77', payments: [
        { id: '1', name: 'Espèces', amount: 320.5, guess: 'cash' }, { id: '2', name: 'CB', amount: 1010, guess: 'card' },
        { id: '3', name: 'Swile', amount: 60, guess: 'meal_card' }, { id: '4', name: 'Ticket resto', amount: 90, guess: 'meal_paper' }] },
      yavin: { ok: true, total: 1070, gifts: 3, count: 48, refunds: 0, card: 1010, meal: 60, other: 0, by_scheme: { CB: 1010, CONECS: 60 }, terminals: ['SN-E2E'] },
    }],
    methods: [{ id: '1', name: 'Espèces', guess: 'cash' }, { id: '2', name: 'CB', guess: 'card' }, { id: '3', name: 'Swile', guess: 'meal_card' }, { id: '4', name: 'Ticket resto', guess: 'meal_paper' }],
    terminals: ['SN-E2E'],
  })}$j$::jsonb)`);
  // 0045 : un jour avec des ventes a sa fermeture, même avant que l'équipe l'ouvre ; l'historique dit « Espèces à compter ».
  assert.equal(psql(`select status || ' ' || z_total || ' ' || coalesce(cash_counted::text, 'vide') from public.cash_closings where day = '${cashDay}'`), 'draft 1480.50 vide',
    'la fermeture du jour est prête');
  await boss.goto(APP + '#/caisse');
  await boss.getByRole('button', { name: 'Historique' }).click();
  await boss.locator(`[data-closing="${cashDay}"]`).getByText('Espèces à compter').waitFor();
  await boss.goto(APP + '#/reglages');
  const autoBox = theo.locator('[data-testid="caisse-auto"]');
  await autoBox.locator('[data-auto="ca"]').getByText(/1\s480,50\s€/).waitFor();
  await autoBox.locator('[data-auto="tickets"]').getByText('52 additions · 61 couverts').waitFor();
  await autoBox.locator('[data-kind="meal_paper"]').getByText(/90,00\s€/).waitFor();
  await autoBox.locator('[data-auto="yavin"]').getByText(/1\s070,00\s€/).waitFor();
  // Seules les espèces se comptent : les fonds de caisse sont préremplis sur deux lignes, pas de couverts à taper.
  await theo.locator('[data-float="start"]').getByText(/150,00\s€/).waitFor();
  await theo.locator('[data-float="end"]').getByText(/150,00\s€/).waitFor();
  assert.equal(await theo.locator('#float-start').count(), 0, 'le fond de départ ne se tape plus');
  assert.equal(await theo.locator('#z-covers').count(), 0, 'ni les couverts');
  await theo.getByTestId('auto-read-at').getByText(/toutes les heures/).waitFor();
  for (const [id, v] of [['#cnt-5000', '9'], ['#cnt-2000', '1'], ['#cnt-50', '1']]) await theo.fill(id, v);
  await theo.getByTestId('cash-counted').getByText(/470,50\s€/).waitFor();
  await theo.locator('[data-gap="Écart espèces"]').getByText(/^0,00\s€$/).waitFor();
  await theo.locator('[data-gap="Écart terminal Yavin"]').getByText(/^0,00\s€$/).waitFor();
  await theo.getByTestId('bank-deposit').getByText(/320,50\s€/).waitFor();
  await noOverflow(theo, 'fermeture de caisse automatique');
  await shot(theo, '13zo-caisse-automatique');
  // « Modifier » rouvre les fonds, préremplis.
  await theo.click('#floats-edit');
  assert.equal(await theo.inputValue('#float-start'), '150', 'fond de départ prérempli');
  assert.equal(await theo.inputValue('#float-end'), '150', 'fond laissé prérempli');
  await theo.getByRole('button', { name: 'Clôturer la caisse' }).click();
  await see(theo, 'Caisse clôturée');
  assert.equal(psql(`select z_total || ' ' || z_cash || ' ' || z_meal || ' ' || tpe_total || ' ' || card_gap || ' ' || cash_gap || ' ' || tips from public.cash_closings where day = '${cashDay}'`),
    '1480.50 320.50 150.00 1070.00 0.00 0.00 3.00', 'la fermeture garde les chiffres de Zelty et Yavin');
  assert.equal(psql(`select count(*) from public.email_outbox where kind = 'fermeture_caisse' and body like '%Chiffres lus dans Zelty et Yavin.%Terminal Yavin : 1 070,00 €%'`), '1',
    'le récapitulatif au gérant dit d\'où viennent les chiffres');
  // Le gérant retrouve Zelty et Yavin reliés, et la sorte de chaque moyen de paiement.
  await boss.reload();
  await boss.locator('[data-source="Zelty"]').getByText('Relié').waitFor();
  await boss.locator('[data-source="Yavin"]').getByText('Relié').waitFor();
  await boss.getByTestId('caisse-auto-admin').click();
  assert.equal(await boss.locator('[data-method="Swile"] select').inputValue(), 'meal_card', 'Swile est un titre-restaurant par carte');
  assert.equal(await boss.inputValue('#caisse-float'), '150');
  await shot(boss, '13zo-caisse-automatique-reglages');
  // « Lire ce jour » sans réponse de la fonction : l'écran dit pourquoi, d'après ce que Supabase a répondu à la base.
  const lastKick = () => psql(`select coalesce(last_kick, 0) from public.cash_auto`);
  const kick0 = lastKick();
  await boss.getByRole('button', { name: 'Lire ce jour' }).click();
  for (let i = 0; i < 40 && lastKick() === kick0; i++) await boss.waitForTimeout(250);
  assert.notEqual(lastKick(), kick0, 'la base a noté son appel de la fonction');
  psql(`insert into net._http_response (id, status_code, content, timed_out)
        select last_kick, 401, '{"code":401,"message":"Missing authorization header"}', false from public.cash_auto`);
  const why = boss.getByTestId('caisse-test-erreur');
  await why.getByText(/bloque l.appel avant la fonction.*Verify JWT with legacy secret/).waitFor({ timeout: 30000 });
  await why.getByText('Réponse de Supabase : 401 · {"code":401,"message":"Missing authorization header"}', { exact: false }).waitFor();
  await why.scrollIntoViewIfNeeded();
  await why.screenshot({ path: `${SHOTS}/13zo-caisse-automatique-diagnostic.png` });
  // Si le diagnostic lui-même échoue, l'écran montre l'erreur telle quelle (pour une capture), sans accuser la 0037.
  psql(`revoke execute on function public.cash_auto_check(date) from authenticated`);
  await boss.getByRole('button', { name: 'Lire ce jour' }).click();
  await why.getByText("l'appli n'arrive pas à savoir pourquoi", { exact: false }).waitFor({ timeout: 30000 });
  await why.getByText(/Erreur : 42501 · permission denied for function cash_auto_check/).waitFor();
  psql(`grant execute on function public.cash_auto_check(date) to authenticated`);
  await boss.getByRole('button', { name: 'Fermer' }).click();
  psql(`delete from vault.decrypted_secrets where name in ('zelty_api_key', 'yavin_api_key'); delete from public.cash_sync where true;
        delete from net._http_response where true`);
  step("caisse automatique : Zelty et Yavin donnent le CA, les paiements et le terminal ; Théo ne compte que les espèces, les écarts sont relevés ; si la fonction ne répond pas, le gérant voit pourquoi");

  // 13 vicies. Compteur d'heures : Théo (30 h sur 5 jours) a travaillé 4 × 8 h la semaine dernière et était malade le samedi.
  const lastWeek = psql(`select date_trunc('week', public.service_day()::timestamp)::date - 7`);
  psql(`update public.hours_bank_settings set start_on = '${lastWeek}' where id;
        update public.profiles set created_at = now() - interval '30 days' where first_name = 'Théo';
        delete from public.leave_requests where profile_id = (select id from public.profiles where first_name = 'Théo')
          and end_date >= '${lastWeek}' and start_date <= '${lastWeek}'::date + 6;
        delete from public.time_entries where profile_id = (select id from public.profiles where first_name = 'Théo')
          and clock_in >= ('${lastWeek}'::date + time '05:00') at time zone 'Europe/Paris'
          and clock_in < ('${lastWeek}'::date + 7 + time '05:00') at time zone 'Europe/Paris';
        insert into public.time_entries (profile_id, clock_in, clock_out, source)
          select p.id, ('${lastWeek}'::date + i + time '11:00') at time zone 'Europe/Paris', ('${lastWeek}'::date + i + time '19:00') at time zone 'Europe/Paris', 'manuel'
          from public.profiles p cross join generate_series(1, 4) i where p.first_name = 'Théo';
        insert into public.leave_requests (profile_id, kind, start_date, end_date, status, reason)
          select id, 'conge', '${lastWeek}'::date + 5, '${lastWeek}'::date + 5, 'approved', 'maladie' from public.profiles where first_name = 'Théo'`);
  await theo.goto(APP + '#/');
  await theo.goto(APP + '#/pointeuse');
  const myBank = theo.getByTestId('my-hour-bank');
  await myBank.locator('[data-balance]').getByText('8 h à récupérer').waitFor();
  await myBank.locator(`[data-week="${lastWeek}"]`).getByText("32 h pointées + 6 h d'absence sur 30 h").waitFor();
  await myBank.locator('[data-week="current"]').waitFor();
  await noOverflow(theo, 'mon compteur d\'heures');
  await shot(theo, '13zp-mon-compteur');
  // Le gérant : la fiche de Théo dit ce que vaut une journée ; le compteur de l'équipe, un paiement d'heures, un jour fermé.
  await boss.goto(APP + '#/equipe');
  await boss.locator('button.row', { hasText: 'Théo Martin' }).click();
  assert.equal(await boss.inputValue('#m-days'), '5', 'cinq jours par défaut');
  await see(boss, "une journée d'absence compte pour 6 h");
  await boss.getByRole('button', { name: 'Fermer' }).click();
  await boss.goto(APP + '#/pointeuse');
  await boss.getByRole('button', { name: 'Équipe' }).click();
  const teamBank = boss.getByTestId('team-hour-bank');
  await teamBank.locator('[data-bank="Théo"]').getByText('8 h à récupérer').waitFor();
  await boss.getByRole('button', { name: 'Compteur de Théo' }).click();
  const theoBank = boss.getByTestId('person-hour-bank');
  await theoBank.locator(`[data-week="${lastWeek}"]`).getByText('+8 h').waitFor();
  await boss.getByRole('button', { name: 'Heures payées' }).click();
  await boss.fill('#adj-hours', '3');
  await boss.fill('#adj-note', 'Payées sur décembre');
  await boss.getByRole('button', { name: 'Ajouter au compteur' }).click();
  await see(boss, 'Compteur mis à jour');
  await theoBank.locator('[data-balance]').getByText('5 h à récupérer').waitFor();
  await boss.locator('[data-adjust="paiement"]').getByText('Payées sur décembre', { exact: false }).waitFor();
  await shot(boss, '13zp-compteur-de-theo');
  await boss.getByRole('button', { name: 'Fermer' }).click();
  await boss.click('#bank-settings');
  await boss.fill('#closed-day', psql(`select '${lastWeek}'::date + 6`));
  await boss.fill('#closed-note', 'Fermeture exceptionnelle');
  await boss.getByRole('button', { name: 'Ajouter ce jour' }).click();
  await see(boss, 'Jour de fermeture noté');
  await boss.getByRole('button', { name: 'Fermer' }).click();
  await teamBank.locator('[data-bank="Théo"]').getByText('11 h à récupérer').waitFor();
  await noOverflow(boss, "compteur d'heures de l'équipe");
  await shot(boss, '13zp-compteur-equipe');
  assert.equal(psql(`select count(*) from public.hour_adjustments where kind = 'paiement' and minutes = -180 and note = 'Payées sur décembre'`), '1', 'le paiement est gardé');
  step("compteur d'heures : chaque semaine, heures pointées et absences comparées au contrat ; Théo voit son solde, le gérant ajoute des heures payées et un jour de fermeture");

  // 13 vicies semel. Planning comparé aux pointages (0047) : la semaine dernière de Théo, services prévus en face de ses pointages.
  const hmTxt = (m) => { const a = Math.round(Math.abs(m)); const h = Math.floor(a / 60); const r = a % 60; return h === 0 && r > 0 ? `${r} min` : r === 0 ? `${h} h` : `${h} h ${String(r).padStart(2, '0')}`; };
  const counterTxt = (m) => (Math.abs(m) < 15 ? '0 h' : `${m > 0 ? '+' : '−'}${hmTxt(m)}`);
  const theoId = psql(`select id from public.profiles where first_name = 'Théo'`);
  const weekOf = (w) => `profile_id = '${theoId}' and starts_at >= ('${w}'::date + time '05:00') at time zone 'Europe/Paris'
        and starts_at < ('${w}'::date + 7 + time '05:00') at time zone 'Europe/Paris'`;
  const nextWeek = psql(`select '${lastWeek}'::date + 14`);
  psql(`delete from public.shifts where ${weekOf(lastWeek)};
        delete from public.shifts where ${weekOf(nextWeek)};
        insert into public.shifts (profile_id, starts_at, ends_at, area)
          select '${theoId}', ('${lastWeek}'::date + d + t0) at time zone 'Europe/Paris', ('${lastWeek}'::date + d + t1) at time zone 'Europe/Paris', 'Salle'
          from (values (1, time '11:00', time '19:00'), (2, time '10:30', time '19:00'), (3, time '11:00', time '19:00'),
                       (4, time '11:00', time '19:00'), (6, time '11:00', time '15:00')) v(d, t0, t1);
        insert into public.time_entries (profile_id, clock_in, clock_out, source)
          values ('${theoId}', ('${lastWeek}'::date + time '09:00') at time zone 'Europe/Paris', ('${lastWeek}'::date + time '10:00') at time zone 'Europe/Paris', 'manuel');
        -- Le samedi, personne n'a pointé ; Inès avait un service de 11 h à 15 h 30 avec une pause de 30 min : il manque (0049).
        delete from public.time_entries where clock_in >= ('${lastWeek}'::date + 5 + time '05:00') at time zone 'Europe/Paris'
          and clock_in < ('${lastWeek}'::date + 6 + time '05:00') at time zone 'Europe/Paris';
        delete from public.shifts where profile_id = (select id from public.profiles where first_name = 'Inès')
          and starts_at >= ('${lastWeek}'::date + 5 + time '05:00') at time zone 'Europe/Paris' and starts_at < ('${lastWeek}'::date + 6 + time '05:00') at time zone 'Europe/Paris';
        insert into public.shifts (profile_id, starts_at, ends_at, area, note)
          select id, ('${lastWeek}'::date + 5 + time '11:00') at time zone 'Europe/Paris', ('${lastWeek}'::date + 5 + time '15:30') at time zone 'Europe/Paris', 'Bar', 'pause 30 min'
          from public.profiles where first_name = 'Inès'`);
  await boss.goto(APP + '#/planning');
  await boss.reload();
  await boss.getByRole('button', { name: 'Semaine précédente' }).click();
  const theoWeek = boss.locator('table.week tbody tr', { has: boss.locator('th', { hasText: 'Théo' }) });
  await theoWeek.locator('[data-real="ok"]', { hasText: '11:00–19:00' }).first().waitFor();
  assert.equal(await theoWeek.locator('[data-real="ok"]').count(), 3, 'trois services à l\'heure');
  await theoWeek.locator('[data-real="late"]', { hasText: '11:00–19:00' }).waitFor();
  await theoWeek.getByText('retard 30 min').waitFor();
  await theoWeek.locator('[data-real="missing"]').getByText('Pas pointé').waitFor();
  await theoWeek.locator('[data-extra]', { hasText: '09:00–10:00' }).getByText('Pointé hors planning').waitFor();
  // Un jour où personne n'a pointé : le service manque (l'équipe pointe), il n'est pas compté d'après le planning.
  const inesWeek = boss.locator('table.week tbody tr', { has: boss.locator('th', { hasText: 'Inès' }) });
  await inesWeek.locator('[data-real="missing"]').getByText('Pas pointé').waitFor();
  const sinceTxt = new Date(`${lastWeek}T12:00:00Z`).toLocaleDateString('fr-FR', { day: 'numeric', month: 'short', timeZone: 'UTC' }).replace(/^1 /, '1er ');
  await boss.getByTestId('planning-totals-head').getByText('à faire, puis cumul depuis le contrat').waitFor();
  // Au bout de la ligne : la semaine (36 h 30 prévues sur les heures à faire, 15 h de plus) puis le cumul : 15 h à récupérer.
  const theoTotal = boss.locator('[data-week-total="Théo"]');
  const theoLast = JSON.parse(psql(`select public._hours_week('${theoId}', '${lastWeek}')::text`));
  await theoTotal.getByText('36 h 30').waitFor();
  await theoTotal.getByText(`/ ${hmTxt(theoLast.todo)} à faire`).waitFor();
  await theoTotal.locator('[data-week-hint]').getByText('15 h de plus').waitFor();
  await theoTotal.getByText('pointé 33 h').waitFor();
  await theoTotal.locator('[data-counter]').getByText('+15 h', { exact: true }).waitFor();
  await theoTotal.locator('[data-counter-hint]').getByText('15 h à récupérer').waitFor();
  await boss.getByTestId('planning-totals-note').waitFor();
  await boss.getByTestId('planning-hours').locator('[data-hours="Théo"]').getByText(`Cumul depuis le début du contrat (${sinceTxt}) : 0 h avant la semaine, +15 h à la fin.`).waitFor();
  await noOverflow(boss, 'planning et pointages');
  await shot(boss, '13zq-planning-pointages');
  // La semaine prochaine, vide pour Théo : le gérant ajoute un service et voit la semaine et le cumul bouger.
  const endNext = () => Number(psql(`select public._hours_week('${theoId}', '${nextWeek}') ->> 'balance_end'`));
  const gapNext = () => Number(psql(`select public._hours_week('${theoId}', '${nextWeek}') ->> 'gap'`));
  const weekTxt = (g) => (Math.abs(g) < 15 ? 'semaine juste' : g < 0 ? `ajoute ${hmTxt(g)}` : `retire ${hmTxt(g)}`);
  const e0 = endNext();
  const g0 = gapNext();
  await boss.getByRole('button', { name: 'Semaine suivante' }).click();
  await boss.getByRole('button', { name: 'Semaine suivante' }).click();
  await theoTotal.locator('[data-counter]').getByText(counterTxt(e0), { exact: true }).waitFor();
  await theoTotal.locator('[data-week-hint]').getByText(weekTxt(g0)).waitFor();
  const tuesday = await boss.evaluate((w) => new Date(`${w}T12:00:00`).toLocaleDateString('fr-FR', { day: 'numeric', month: 'short' }), psql(`select '${nextWeek}'::date + 1`));
  await boss.getByRole('button', { name: `Ajouter un service pour Théo le ${tuesday}` }).click();
  await boss.fill('#shift-start', '11:00');
  await boss.fill('#shift-end', '18:00');
  await boss.fill('#shift-area', 'Salle');
  await boss.getByRole('button', { name: 'Enregistrer' }).click();
  await see(boss, 'Service ajouté');
  assert.equal(endNext(), e0 + 420, 'sept heures de plus au compteur');
  assert.equal(gapNext(), g0 + 420, 'sept heures de plus dans la semaine');
  await theoTotal.locator('[data-counter]').getByText(counterTxt(e0 + 420), { exact: true }).waitFor();
  await theoTotal.locator('[data-week-hint]').getByText(weekTxt(g0 + 420)).waitFor();
  await theoTotal.getByText(/^7 h/).waitFor();
  await shot(boss, '13zq-planning-compteur');
  // Théo voit ses pointages et son compteur sur sa ligne, pas ceux des autres.
  await theo.goto(APP + '#/planning');
  await theo.reload();
  await theo.getByRole('button', { name: 'Semaine précédente' }).click();
  const theoOwn = theo.locator('[data-week-total="Théo"]');
  await theoOwn.locator('[data-counter]').getByText('+15 h', { exact: true }).waitFor();
  await theo.locator('table.week tbody tr', { has: theo.locator('th', { hasText: 'Théo' }) }).locator('[data-real="late"]').waitFor();
  assert.equal(await theo.locator('[data-week-total="Inès"]').count(), 0, "pas le compteur d'Inès");
  assert.equal(await theo.locator('table.week tbody tr', { has: theo.locator('th', { hasText: 'Inès' }) }).locator('[data-real]').count(), 0, "ni ses pointages");
  await noOverflow(theo, 'mon planning et mes pointages');
  step("planning et pointages : chaque service passé montre ce qui a été pointé (à l'heure, en retard, pas pointé, hors planning) ; au bout de la ligne, la semaine en heures à faire (ajoute, retire) puis le cumul depuis le début du contrat, qui bougent quand le gérant ajoute un service");

  // 13 vicies bis. Début du contrat (Équipe) et semaines d'école du calendrier du fichier en absences « Formation » (0049).
  const fmtShort = (iso) => new Date(`${iso}T12:00:00Z`).toLocaleDateString('fr-FR', { day: 'numeric', month: 'short', timeZone: 'UTC' }).replace(/^1 /, '1er ');
  const school = plusD(w1, 7);
  const cal = tb['Planning équipe'];
  const calHead = cal.findIndex((r) => r[0] === 'Semaine du');
  cal[calHead] = ['Semaine du', 'Au', 'Phase', 'Inès', 'Remarques'];
  cal[calHead + 1] = [frD(w1), frD(plusD(w1, 6)), 'A – Test', 'Nuba', ''];
  cal.push([frD(school), frD(plusD(school, 6)), 'A – Test', 'X école', '']);
  gs.envoyerSiChangement();
  const inesId = psql(`select id from public.profiles where email = 'ines@nuba.test'`);
  assert.equal(psql(`select count(*) from public.leave_requests where profile_id = '${inesId}' and reason = 'formation' and status = 'approved'
                     and start_date = '${school}' and end_date = '${plusD(school, 6)}' and sheet_key is not null`), '1', "la semaine d'école devient une formation");
  await boss.goto(APP + '#/equipe');
  await boss.locator('button.row', { hasText: 'Inès Durand' }).click();
  await boss.fill('#m-cstart', school);
  await boss.getByRole('button', { name: 'Enregistrer' }).click();
  await see(boss, 'Fiche enregistrée');
  assert.equal(psql(`select contract_start from public.profiles where id = '${inesId}'`), school, 'début du contrat enregistré');
  await boss.goto(APP + '#/planning');
  await boss.reload();
  const inesTotal = boss.locator('[data-week-total="Inès"]');
  await inesTotal.locator('[data-counter-hint]').getByText(`cumul à partir du ${fmtShort(school)}`).waitFor();
  await boss.getByRole('button', { name: 'Semaine suivante' }).click();
  await boss.getByRole('button', { name: 'Semaine suivante' }).click();
  await inesWeek.locator('[data-away]').first().getByText('Formation').waitFor();
  await inesTotal.getByText('/ 0 h à faire').waitFor();
  await inesTotal.locator('[data-week-hint]').getByText('absence comptée').waitFor();
  await inesTotal.locator('[data-counter-hint]').getByText('à jour').waitFor();
  await noOverflow(boss, "semaine d'école");
  await shot(boss, '13zr-planning-formation');
  // Retirée du calendrier, la formation disparaît ; le début du contrat se vide.
  cal.pop();
  gs.envoyerSiChangement();
  assert.equal(psql(`select count(*) from public.leave_requests where profile_id = '${inesId}' and sheet_key is not null`), '0', 'retirée avec le fichier');
  psql(`update public.profiles set contract_start = null where id = '${inesId}'`);
  step("début du contrat dans la fiche, et semaines d'école du calendrier du fichier en absences « Formation » : rien à faire cette semaine-là, le cumul ne bouge pas");

  // 14. Le gérant désactive Théo : il perd l'accès.
  await boss.goto(APP + '#/equipe');
  await boss.locator('button.row', { hasText: 'Théo Martin' }).click();
  await boss.getByRole('button', { name: "Désactiver l'accès" }).click();
  await see(boss, 'Accès désactivé');
  await theo.reload();
  await see(theo, 'Compte désactivé');
  step("un membre désactivé perd l'accès");

  // 15. Le gérant désactive la borne : l'iPad n'affiche plus de code.
  await boss.goto(APP + '#/reglages');
  await boss.locator('.row', { hasText: 'iPad du bar' }).getByRole('button', { name: 'Désactiver' }).click();
  await see(boss, 'Borne désactivée');
  await ipad.getByText('Borne désactivée').waitFor({ timeout: 45_000 });
  await shot(ipad, '15-borne-desactivee');
  await ipad.getByRole('button', { name: 'Relier à une nouvelle borne' }).click();
  await see(ipad, 'Relier cette borne');
  step("une borne désactivée n'affiche plus de code");

  // 15 bis. Relier un autre appareil à la borne de la cuisine : il remplace l'ancien.
  await boss.locator('.row', { hasText: 'iPad cuisine' }).getByRole('button', { name: 'Relier un appareil' }).click();
  await see(boss, 'Relier « iPad cuisine »');
  const pairCode3 = await boss.locator('[data-testid=pair-code]').innerText();
  await boss.getByRole('button', { name: "C'est fait" }).click();
  await ipad.fill('#pair-code', pairCode3);
  await ipad.getByRole('button', { name: 'Relier' }).click();
  await see(ipad, 'Scanne ce code pour pointer');
  await installed.goto(APP + '#/borne');
  await installed.getByText('Borne désactivée').waitFor({ timeout: 45_000 });
  step("relier un nouvel appareil remplace l'ancien");

  // 16. Thème sombre, pour l'œil.
  const dark = await open('sombre', { width: 390, height: 844 }, { colorScheme: 'dark' });
  await dark.goto(APP);
  await dark.fill('#login-email', 'ines@nuba.test');
  await dark.fill('#login-pw', PW);
  await dark.getByRole('button', { name: 'Se connecter' }).click();
  await see(dark, 'Bonjour Inès');
  await dark.goto(APP + '#/pointeuse');
  await see(dark, 'Mes heures');
  await shot(dark, '16-pointeuse-sombre');
  await dark.goto(APP + '#/compte');
  await dark.getByRole('button', { name: 'Clair', exact: true }).click();
  assert.equal(await dark.evaluate(() => document.documentElement.dataset.theme), 'light');
  await dark.reload();
  await see(dark, 'Apparence');
  assert.equal(await dark.evaluate(() => getComputedStyle(document.body).backgroundColor), 'rgb(247, 237, 225)', 'le choix « Clair » tient après rechargement');
  await shot(dark, '16b-compte-clair');
  await dark.getByRole('button', { name: "Comme l'appareil" }).click();
  assert.equal(await dark.evaluate(() => document.documentElement.dataset.theme ?? ''), '');
  step('chacun choisit le thème clair ou sombre sur son appareil');

  // 17. Installer l'appli : page publique avec QR code, étapes adaptées à l'appareil.
  const phone = await open('téléphone', { width: 390, height: 844 }, { userAgent: 'Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1' });
  await phone.goto(APP);
  await phone.getByRole('link', { name: "Installer l'appli sur cet appareil" }).click();
  await phone.getByRole('heading', { name: "Installer l'appli" }).waitFor();
  await shot(phone, '17-installer');
  assert.equal(await phone.locator('details[data-device="ios"]').getAttribute('open'), '', "les étapes de l'iPhone sont ouvertes");
  await phone.locator('details[data-device="ios"]').getByText(/Sur l.écran d.accueil/).waitFor();
  await phone.locator('.install-qr svg').waitFor();
  await noOverflow(phone, "page d'installation");
  await shot(phone, '17-installer');
  step("la page d'installation guide pas à pas et donne le QR code de l'appli");

  // 18. Le guide de l'appli, lisible sans compte.
  await phone.getByRole('link', { name: "Ensuite : lire le guide de l'appli" }).click();
  await phone.getByRole('heading', { name: "Bienvenue dans l'appli de la Nuba" }).waitFor();
  await phone.locator('#g-debut').getByText('Créer mon compte').waitFor();
  assert.equal(await phone.locator('#g-hygiene').getAttribute('open'), null, 'les parties sont repliées au départ');
  await phone.getByRole('navigation', { name: 'Sommaire' }).getByText('Hygiène', { exact: true }).click();
  await phone.locator('#g-hygiene').getByText('Relever').waitFor();
  await noOverflow(phone, "guide de l'appli");
  await shot(phone, '18-guide');
  step("le guide explique l'appli pas à pas, partie par partie");

  // 19. Repartir de zéro (0051) : avant un inventaire complet, le gérant supprime les livraisons et remet chaque produit à 0.
  await dark.goto(APP + '#/stocks');
  await dark.locator('[data-product="Gin"]').waitFor();
  assert.equal(await dark.locator('#stock-reset').count(), 0, 'seul le gérant remet le stock à zéro');
  await boss.goto(APP + '#/stocks');
  await boss.locator('#stock-reset').click();
  const resetGo = boss.getByRole('button', { name: 'Tout remettre à zéro' });
  assert.equal(await resetGo.isDisabled(), true, 'il faut écrire ZERO');
  await boss.fill('#reset-word', 'zero');
  await noOverflow(boss, 'repartir de zéro');
  await shot(boss, '19-stock-zero');
  await resetGo.click();
  await see(boss, /Stock remis à zéro : \d+ livraisons? et \d+ factures? supprimées, \d+ produits? déjà compté/);
  assert.equal(psqlLiv("select (select count(*) from public.deliveries) + (select count(*) from public.stock_moves where reason <> 'inventaire')"), '0',
    'livraisons et mouvements supprimés');
  await boss.locator('[data-product="Gin"]').getByLabel('Quantité de Gin').getByText('0', { exact: true }).waitFor();
  // Les carottes, comptées plus tôt dans la journée, gardent leur compte.
  await boss.locator('[data-product="Carottes test"]').getByLabel('Quantité de Carottes test').getByText('6', { exact: true }).waitFor();
  step('le gérant repart de zéro avant un inventaire complet : livraisons, factures et mouvements supprimés, chaque produit à 0 sauf ceux déjà comptés dans la journée');

  // 20. Ventes Zelty (0052) : la fonction « caisse » rend les articles vendus ; un plat relié à sa fiche sort ses ingrédients,
  // un article inconnu se relie à la main. Seules les ventes d'après le comptage des carottes comptent.
  await boss.goto(APP + '#/stocks');
  await boss.getByTestId('sales-wait').waitFor();
  psqlLiv(`insert into public.menu_items (kind, name, position, portions) values ('plat', 'Velouté e2e', 990, 1) on conflict do nothing;
    insert into public.menu_lines (kind, recipe, position, ingredient, quantity, unit) values ('plat', 'Velouté e2e', 1, 'Carottes test', 200, 'g') on conflict do nothing`);
  const soldAt = psqlLiv("select to_char((now() + interval '1 minute') at time zone 'Europe/Paris', 'YYYY-MM-DD HH24:MI')");
  const earlier = psqlLiv("select to_char(now() at time zone 'Europe/Paris' - interval '1 day', 'YYYY-MM-DD HH24:MI')");
  const items = JSON.stringify([
    { key: 'z:d:501', name: 'Velouté e2e', kind: 'dish', at: soldAt, qty: 5 },
    { key: 'z:d:501', name: 'Velouté e2e', kind: 'dish', at: earlier, qty: 7 },   // avant le comptage : déjà dans le compte
    { key: 'z:d:502', name: 'Cocktail mystère e2e', kind: 'dish', at: soldAt, qty: 2 },
  ]).replace(/'/g, "''");
  psqlLiv("insert into public.cash_sync (day, status) values (public.service_day(), 'running') on conflict (day) do update set status = 'running'");
  psqlLiv(`select public.cash_sync_done(jsonb_build_object('results', jsonb_build_array(jsonb_build_object('day', public.service_day(),
    'zelty', jsonb_build_object('ok', true, 'ca_ttc', 50, 'payments', '[]'::jsonb, 'items', '${items}'::jsonb),
    'yavin', jsonb_build_object('ok', false, 'skipped', true)))))`);
  await boss.reload();
  await boss.getByTestId('sales-days').getByText(/Aujourd'hui 14/).waitFor();
  await boss.locator('[data-product="Carottes test"]').getByLabel('Quantité de Carottes test').getByText('5', { exact: true }).waitFor();   // 6 − 5 × 0,2 kg
  await boss.getByTestId('sales-todo').locator('[data-sale="Cocktail mystère e2e"]').getByText('2 vendus').waitFor();
  await boss.getByRole('button', { name: 'Relier Cocktail mystère e2e' }).click();
  await boss.getByRole('button', { name: 'Un produit du stock' }).click();
  await boss.selectOption('#sale-product', { label: 'Carottes test (kg)' });
  await boss.fill('#sale-per', '0,5');
  await noOverflow(boss, 'relier un article vendu');
  await shot(boss, '20-vente-relier');
  await boss.getByRole('button', { name: 'Enregistrer' }).click();
  await see(boss, '« Cocktail mystère e2e » relié : ses ventes sortent du stock');
  await boss.locator('[data-product="Carottes test"]').getByLabel('Quantité de Carottes test').getByText('4', { exact: true }).waitFor();   // − 2 × 0,5 kg
  await boss.getByTestId('sales-done').getByRole('button', { name: /Articles reliés \(2\)/ }).click();
  await boss.getByTestId('sales-done').getByText('Fiche plat « Velouté e2e » : une portion par vente (relié tout seul)').waitFor();
  assert.equal(psqlLiv("select count(*) from public.stock_moves m join public.products p on p.id = m.product_id where p.name = 'Carottes test' and m.reason = 'vente'"), '2');
  // 0053 : un jour depuis la remise à zéro lu par l'ancienne fonction (sans articles) est annoncé, puis relu tout seul.
  psqlLiv(`update public.stock_settings set out_from = public.service_day() - 1 where id;
    insert into public.cash_sync (day, status, requested_at, finished_at, zelty) values (public.service_day() - 1, 'done', now(), now() - interval '1 day', '{"ok": true}')
      on conflict (day) do update set status = 'done', items = null`);
  await boss.reload();
  const yday = psqlLiv("select to_char(public.service_day() - 1, 'DD/MM')");
  await boss.getByTestId('sales-unread').getByText(`Ventes du ${yday} pas encore sorties du stock`).waitFor();
  psqlLiv("delete from public.cash_sync where day = public.service_day() - 1; update public.stock_settings set out_from = public.service_day() where id");
  step('ventes Zelty : un plat relié à sa fiche sort ses ingrédients après le comptage, un article inconnu se relie à un produit, un jour lu sans les articles est annoncé');

  // 21. Toute la mercuriale à l'inventaire : en commençant l'inventaire, les produits de la mercuriale pas encore suivis
  // s'ajoutent à la liste (à 0) ; un produit retiré du suivi n'est pas repris.
  psqlLiv(`insert into public.merc_products (key, name, category, supplier, unit, position) values
      ('tonic e2e', 'Tonic e2e', 'BOISSONS', 'Cave test', 'pièce', 9901), ('sirop retire e2e', 'Sirop retiré e2e', 'SIROPS / JUS', 'Cave test', 'L', 9902)
      on conflict (key) do nothing;
    insert into public.products (name, category, unit, merc_key, active) values ('Sirop retiré e2e', 'SIROPS / JUS', 'L', 'sirop retire e2e', false)`);
  await dark.goto(APP + '#/stocks');
  await dark.reload();
  await dark.getByRole('button', { name: /Faire l'inventaire|Reprendre l'inventaire/ }).click();
  await see(dark, /produits? de la mercuriale ajoutés? à la liste : toute la mercuriale Nuba est à compter/);
  await dark.getByLabel('Quantité comptée de Tonic e2e').fill('24');
  await noOverflow(dark, 'inventaire de toute la mercuriale');
  await shot(dark, '21-inventaire-mercuriale');
  await dark.getByRole('button', { name: /Enregistrer l'inventaire/ }).click();
  await see(dark, /Inventaire enregistré/);
  assert.equal(psqlLiv("select quantity::int || ' ' || category || ' ' || active from public.products where merc_key = 'tonic e2e'"), '24 BOISSONS true', 'le tonic, ajouté à la liste, est compté');
  assert.equal(psqlLiv("select count(*) || ' ' || bool_or(active) from public.products where merc_key = 'sirop retire e2e'"), '1 false', 'le sirop retiré du suivi le reste');
  assert.equal(psqlLiv("select count(*) from public.merc_products m where not exists (select 1 from public.products p where p.merc_key = m.key)"), '0', 'toute la mercuriale est suivie');
  step("toute la mercuriale à l'inventaire : les produits pas encore suivis s'ajoutent à la liste, un produit retiré du suivi n'est pas repris");

  await browser.close();
  assert.deepEqual(errors, [], 'erreurs dans le navigateur :\n' + errors.join('\n'));
  console.log('Parcours complet : OK');
}

main().catch((e) => {
  console.error('\nÉCHEC : ' + (e && e.message ? e.message : e));
  if (errors.length) console.error('Erreurs du navigateur :\n' + errors.join('\n'));
  process.exit(1);
});
