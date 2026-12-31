/**
 * Mises à jour de la base (supabase/migrations) : pour chacune, une fonction qui prouve qu'elle est installée
 * (et, quand elle ne fait que réécrire une fonction, un morceau de son nouveau texte). La base répond par
 * install_check (migration 0050). Une mise à jour ajoutée au dépôt doit avoir sa ligne ici : un test le vérifie.
 */
export interface Update {
  id: string;
  /** Nom du fichier sans « .sql ». */
  file: string;
  label: string;
  fn: string;
  has?: string;
}

const u = (file: string, label: string, fn: string, has?: string): Update => ({ id: file.slice(0, 4), file, label, fn, ...(has ? { has } : {}) });

export const UPDATES: Update[] = [
  u('0001_socle_pointeuse', 'Comptes et pointeuse', 'save_time_entry'),
  u('0002_planning', 'Planning, congés et échanges', 'decide_swap'),
  u('0003_bornes_code', 'Bornes de pointage', 'claim_kiosk'),
  u('0004_ipad_pin', 'iPad partagé et codes PIN', 'punch_kiosk'),
  u('0005_checklists_hygiene', 'Checklists et hygiène', 'close_trace'),
  u('0006_stocks_commandes', 'Stocks et commandes', 'receive_order'),
  u('0007_reservations', 'Réservations', 'set_reservation_status'),
  u('0008_evenements_clients', 'Événements et clients', 'request_private_event'),
  u('0009_pilotage', 'Fiches, pannes, procédures', 'ack_procedure'),
  u('0010_administration', 'Administration et e-mails', 'send_test_email'),
  u('0011_production', 'Production Mijote', 'sync_mercuriale'),
  u('0012_correctif_mercuriales', 'Mercuriales : correctif', 'sync_mercuriale', 'delete from public.merc_ingredients where true;'),
  u('0013_mercuriales_erreurs', 'Mercuriales : erreurs visibles', 'sync_mercuriale', "return jsonb_build_object('ok', false, 'error', 'db', 'message', sqlerrm);"),
  u('0014_mercuriales_dates', 'Mercuriales : dates', '_mdate', "date '1899-12-30'"),
  u('0015_numeros_utiles', 'Numéros utiles', 'contacts_stamp'),
  u('0016_acces_comptable', 'Accès de la comptable', 'accountant_me'),
  u('0017_carte_nuba', 'Carte Nuba', 'sync_carte'),
  u('0018_bons_de_livraison', 'Bons de livraison Mijote', 'delivery_settings_stamp'),
  u('0019_tableau_de_bord', 'Tableau de bord financier', 'sync_dashboard'),
  u('0020_absences_documents_comptable', "Absences et documents de l'équipe", 'check_shopping'),
  u('0021_bulletins_de_paie', 'Bulletins de paie', 'delete_payslip'),
  u('0022_reservations_emails', 'E-mails de réservation', 'send_booking_reminders'),
  u('0023_fiches_process', 'Fiches process Mijote', 'delete_process'),
  u('0024_programmation_site', 'Programmation du site', 'sync_site'),
  u('0025_checklists_planning', 'Checklists selon le planning', 'send_task_reminders'),
  u('0026_fermeture_caisse', 'Fermeture de caisse', 'closings_weekly'),
  u('0027_planning_fichier_notifications', 'Planning du fichier et changements', 'ack_shift_changes'),
  u('0028_dossier_salaries_drive', 'Dossier des salariés', 'drive_done'),
  u('0029_stocks_mercuriale_livraisons', 'Livraisons et mercuriale', 'delivery_scan_status'),
  u('0030_lecture_bons_haiku', 'Lecture des bons', 'delivery_scan', "'claude-haiku-5-5'"),
  u('0031_factures_achats_caisse', 'Factures des achats en espèces', 'expense_photo'),
  u('0032_planning_affichage', 'Qui apparaît sur le planning', 'set_on_planning'),
  u('0033_notifications_appli', "Notifications de l'appli", 'push_setup'),
  u('0034_emails_equipe_planning', "E-mails à l'équipe", '_email_queue', "p_kind <> 'planning'"),
  u('0035_caisse_automatique', 'Caisse automatique', 'closings_daily'),
  u('0036_production_du_jour', 'Production du jour', 'prod_check'),
  u('0037_caisse_diagnostic', 'Caisse : diagnostic', 'cash_auto_check'),
  u('0038_groupes_et_tables', 'Groupes et tables', 'set_reservation_table'),
  u('0039_jours_fermes', 'Jours fermés à la réservation', 'set_booking_closure'),
  u('0040_sorties_stock', 'Sorties de stock', 'stock_outlook'),
  u('0041_reception_automatique', 'Réception automatique', 'delivery_auto_run'),
  u('0042_nouveaux_produits_mercuriale', 'Nouveaux produits des bons', 'merc_additions_list'),
  u('0043_colis_et_unites', 'Colis et unités', 'set_product_pack'),
  u('0044_stock_juste', 'Stock juste', 'stock_correct'),
  u('0045_compteur_heures_caisse', "Compteur d'heures", 'hours_bank_team'),
  u('0046_factures_achat', "Factures d'achat", 'invoice_files_list'),
  u('0047_planning_pointages', 'Planning et pointages', 'planning_hours'),
  u('0048_compteur_depuis_le_debut', 'Compteur depuis le départ', '_hours_daily'),
  u('0049_cumul_contrat_formation', 'Cumul au contrat, école', '_leave_detach'),
  u('0050_acces_et_installation', 'Mes accès et mises à jour', 'install_check'),
];

/** Tâches que la base lance toute seule (pg_cron). */
export const CRONS: [string, string][] = [
  ['nuba-caisse', 'Lecture de la caisse'],
  ['nuba-livraisons', 'Réception des livraisons'],
  ['nuba-planning', 'Changements de planning'],
  ['nuba-rappels-reservations', 'Rappels des réservations'],
  ['nuba-rappels-taches', 'Alerte « personne au poste »'],
  ['nuba-stock', 'Sorties de stock'],
];

export interface InstallState {
  missing: string[];
  crons: string[] | null;
}

/** Les mises à jour à installer, dans l'ordre. */
export const toInstall = (missing: string[]) => UPDATES.filter((x) => missing.includes(x.id));

/** Les tâches planifiées qui manquent ; rien si la base ne sait pas répondre. */
export const cronsOff = (crons: string[] | null) => (crons ? CRONS.filter(([job]) => !crons.includes(job)).map(([, label]) => label) : []);

/** Le texte à coller : celui du dépôt public, branche principale (la même que l'appli en ligne). */
export const sqlUrl = (file: string) => `https://raw.githubusercontent.com/skanbls/SiteNuba/main/supabase/migrations/${file}.sql`;

/** Éditeur SQL du projet Supabase, d'après l'adresse du projet. */
export function sqlEditorUrl(projectUrl: string | undefined): string {
  const ref = /^https:\/\/([a-z0-9]+)\.supabase\.co/.exec(projectUrl ?? '')?.[1];
  return ref ? `https://supabase.com/dashboard/project/${ref}/sql/new` : 'https://supabase.com/dashboard';
}

/* ---------- Mes accès ---------- */
export interface QuickLink {
  label: string;
  url: string;
}

export const linksToText = (links: QuickLink[]) => links.map((l) => `${l.label} | ${l.url}`).join('\n');

/** Une ligne par accès : « Nom | https://… ». Rend la liste, ou la première ligne à corriger. */
export function parseLinks(text: string): { links: QuickLink[]; error: string } {
  const links: QuickLink[] = [];
  for (const raw of text.split('\n')) {
    const line = raw.trim();
    if (!line) continue;
    const m = /^(.*?)[\s|:]*(https:\/\/\S+)$/.exec(line);
    const label = m?.[1].trim() ?? '';
    if (!m || !label) return { links: [], error: `À corriger : « ${line.slice(0, 60)} ». Écris le nom, puis le lien qui commence par https://` };
    if (label.length > 40) return { links: [], error: `Le nom « ${label.slice(0, 40)}… » est trop long (40 caractères au plus).` };
    links.push({ label, url: m[2] });
  }
  if (links.length > 40) return { links: [], error: 'Quarante accès au plus.' };
  return { links, error: '' };
}
