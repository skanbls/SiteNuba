# Nuba Gestion

L'appli de gestion de la Nuba : une appli web installable sur iPhone, Android, iPad et ordinateur.

En ligne : https://skanbls.github.io/SiteNuba/ (mise à jour automatique à chaque changement de la branche `main`).

## Où en est-on

| Étape | Contenu | État |
| --- | --- | --- |
| 1. Socle et équipe | Comptes et rôles, pointeuse par QR code, export des heures | **En ligne** (migrations 0001 et 0003) |
| | Planning, congés et échanges de service | **En ligne**, une fois la migration 0002 exécutée |
| | iPad partagé : identification par code PIN | **En ligne**, une fois la migration 0004 exécutée |
| | Checklists | **En ligne**, une fois la migration 0005 exécutée |
| 2. Marchandise et hygiène | Hygiène : températures, nettoyage, dates limites, huile de friture | **En ligne**, une fois la migration 0005 exécutée |
| | Stocks, fournisseurs et commandes | **En ligne**, une fois la migration 0006 exécutée |
| 3. Clients et événements | Réservations de tables, en ligne et par l'équipe | **En ligne**, une fois la migration 0007 exécutée |
| | Événements (privatisations, concerts, expositions, prestations extérieures) et fichier clients | **En ligne**, une fois la migration 0008 exécutée |
| 4. Pilotage | Fiches techniques, pannes et échéances, procédures et formation | **En ligne**, une fois la migration 0009 exécutée |
| 5. Administration | Accès confiés aux responsables, écran Administration, lien Drive de chaque personne | **En ligne**, une fois la migration 0010 exécutée |
| | Créneaux de réservation calés sur la cuisine (midi 12 h – 14 h, soir 19 h – 22 h ou 22 h 30, dimanche 12 h – 15 h) | **En ligne**, une fois la migration 0010 exécutée |
| | Formulaire de réservation du site web relié à l'appli | Fichier du site remis au gérant, à publier avec le site |
| | E-mails : confirmation au client, alertes à la Nuba | Prêt avec la migration 0010 ; à activer après la mise en route de Brevo (Administration, E-mails) |
| | E-mails des comptes de l'équipe (inscription, mot de passe oublié) | À régler dans Supabase : SMTP de Brevo (voir plus bas) |
| | Checklists selon le planning : chaque liste a son poste (salle, bar, cuisine ou toute l'équipe) et s'affiche le jour J sur l'écran des personnes au planning ; les listes de la semaine ou du mois ont leur jour, s'ajoutent ce jour-là et sont rappelées la veille (écran et e-mail) | **En ligne**, une fois la migration 0025 exécutée ; rappels planifiés dans Administration, E-mails |
| | Stocks reliés à la mercuriale Nuba (onglet PRIX INGREDIENTS : nom, catégorie, unité d'achat, fournisseur, prix) ; inventaire en choisissant les produits dans la mercuriale ; page Livraisons : photo du bon, lecture automatique par Claude (produits, quantités, prix, lots, dates limites), commande en attente reprise, écarts montrés, validation qui met le stock à jour et prévient le gérant | **En ligne**, une fois la migration 0029 exécutée et le nouveau script Google installé ; lecture des bons (Claude Haiku, migration 0030, moins d'un centime par bon) à activer par une clé Anthropic dans le coffre de Supabase (Administration, Livraisons et stocks) |
| | Dossier des salariés : copie du dossier Google Drive (un dossier par personne, contrats, pièces d'identité, DPAE, bulletins, dossiers communs), même arborescence, téléchargeable par le gérant et la comptable sans passer par le Drive ; mise à jour toute seule (fichiers ajoutés, modifiés, retirés) | **En ligne**, une fois la migration 0028 exécutée, le lien du dossier collé dans Administration (Mercuriales, Nouveau script) et le nouveau script Google installé |
| | Fermeture de caisse : le Z de Zelty, le comptage des espèces par coupure, le fond de caisse, les achats payés en espèces avec la photo de leur facture (migration 0031), le terminal CB, les titres-restaurant et les chèques, les écarts calculés en direct (explication obligatoire au-delà de 2 €), la photo du Z, un récapitulatif au gérant ; historique et export CSV ; chiffres dans le tableau de bord et dans « Saisie hebdo » du fichier ; consultation par la comptable | **En ligne**, une fois la migration 0026 exécutée ; accès « Caisse » à confier dans Administration ; nouveau script Google pour « Saisie hebdo » |
| | Planning depuis l'onglet « Planning équipe » du tableau de bord (semaines types et calendrier, six semaines à l'avance) ; chacun prévenu de tout changement de son planning (écran Aujourd'hui et e-mail récapitulatif) | **En ligne**, une fois la migration 0027 exécutée et le nouveau script Google installé ; e-mails planifiés dans Administration, E-mails (pg_cron) |
| | Planning : choisir qui y apparaît (« Qui afficher », gérant ou responsable du planning) ; les services de la personne masquée restent | **En ligne**, une fois la migration 0032 exécutée |
| | Notifications de l'appli sur les téléphones : planning publié ou modifié (avec l'e-mail récapitulatif) ; activation dans Mon compte, invitation sur Aujourd'hui | **En ligne**, une fois la migration 0033 exécutée et la fonction Edge « push » collée dans Supabase (Administration, Notifications de l'appli, Installer) |
| | Caisse automatique : le soir, l'équipe ne compte que les espèces ; le CA, les additions, les couverts et chaque moyen de paiement viennent de Zelty, le terminal CB et les pourboires de Yavin ; écarts relevés (espèces, terminal contre Zelty), fonds de caisse préremplis, relecture chaque heure des trois derniers jours ; chaque jour terminé recopié dans « Ventes du jour » du tableau de bord (CA TTC, CB, espèces, titres-restaurant et autres, tickets, couverts) | **En ligne**, une fois la migration 0035 exécutée, les clés Zelty et Yavin mises au coffre de Supabase, la fonction Edge « caisse » collée (Administration, Caisse automatique, Installer) et le nouveau script Google installé |
| | Production du jour de la cuisine Nuba : la cheffe (accès « Production du jour ») écrit chaque jour les fiches de la mercuriale Nuba et les quantités voulues, avec ce qui est déjà prêt ; l'appli calcule les préparations maison à faire et les ingrédients à sortir (pertes comprises, par famille ou par fournisseur) ; l'équipe coche ce qui est fait, iPad compris ; reprise d'un autre jour | **En ligne**, une fois la migration 0036 exécutée et l'accès « Production du jour » donné à la cheffe (rôle responsable) |
| | Caisse automatique, réparation : la fonction « caisse » (et « push ») prend la nouvelle clé « secret » de Supabase, l'ancienne sinon ; si « Lire ce jour » n'aboutit pas, l'écran dit pourquoi d'après la réponse de Supabase (fonction introuvable, réglage « Verify JWT with legacy secret » encore actif, fonction qui ne démarre pas, clé refusée, ancien code) | **En ligne**, une fois la migration 0037 exécutée et le code de la fonction « caisse » recollé |
| | Groupes et numéros de table : une grande table pour un groupe (sans privatiser la salle) se demande sur la page « Groupes et événements » et arrive dans Réservations, en demande à valider, pas dans Événements ; une demande de privatisation qui ne prend pas toute la salle devient une réservation d'un geste ; le numéro de table se note depuis la liste des réservations (« + Table »), iPad compris | **En ligne**, une fois la migration 0038 exécutée |
| | Fermer la réservation en ligne un jour précis (toute la journée, le midi ou le soir, avec un message aux clients) depuis Réservations : la page de réservation, le site web et la demande de grande table ne proposent plus d'heure ce jour-là ; l'équipe voit un bandeau et peut toujours noter une réservation au téléphone | **En ligne**, une fois la migration 0039 exécutée |
| | Sorties de stock automatiques : les commandes Mijote (onglet PRESTATIONS) et le menu d'une prestation (fiches de la carte Nuba ou de Mijote, avec leurs portions) sortent leurs ingrédients du stock le lendemain, d'après les fiches techniques ; une commande changée ou une prestation annulée est corrigée ; Stocks montre ce qui va sortir dans la semaine (« Bientôt bas »), les mouvements de chaque produit et les ingrédients à relier ; Commandes compte ce qui va sortir. Ventes Zelty du restaurant : plus tard | **En ligne**, une fois la migration 0040 exécutée ; un inventaire juste avant |
| | Réception automatique des livraisons : on prend seulement le bon en photo ; l'appli le lit (numéro, date, produits, quantités, prix, lots, dates limites), même fermée, puis valide la réception toute seule deux minutes plus tard : stock mis à jour, commande close, écarts notés (manquant, quantité, produit pas commandé, produit pas trouvé dans la mercuriale, prix, date limite, total) et e-mail au gérant s'il y en a ; « Je vérifie d'abord » garde la vérification à la main ; une ligne mal lue se corrige pendant 7 jours, la température ou un problème se notent pendant 2 jours ; le gérant est prévenu d'un bon resté bloqué | **En ligne**, une fois la migration 0041 exécutée (après la 0040) ; lecture des bons activée (clé Anthropic dans le coffre de Supabase) |
| | Nouveaux produits des bons de livraison : une marchandise lue sur un bon et absente de la mercuriale devient un nouveau produit (nom propre, catégorie, unité, poids d'une pièce, prix du bon) ; elle entre en stock et dans le catalogue tout de suite, puis le script Google l'ajoute en bas de PRIX INGREDIENTS de la mercuriale Saveurs Nomades, avec son prix dans HISTORIQUE PRIX (aucune ligne existante changée) ; à la main, « Nouveau produit » dans la ligne ; corrigée après coup, l'ajout est annulé ; e-mail au gérant (allergènes à remplir) et liste dans Administration | **En ligne**, une fois la migration 0042 exécutée (après la 0041) et le nouveau script Google installé (Administration, Mercuriales, « Nouveau script ») |
| | Colis et unités à la réception : la base convertit chaque ligne lue dans l'unité du stock (colis avec leur contenu, g et kg, cl et L, kg et pièces avec le poids d'une pièce) ; le contenu d'un colis (« 1 paquet = 4 pièces ») est retenu pour chaque produit la première fois qu'un bon l'écrit ou qu'une personne le donne, se corrige dans Stocks et accompagne les lectures suivantes ; une ligne dont l'unité ne colle pas (colis sans contenu, contenu différent d'habitude, autre unité) arrête la réception automatique : « Unité à vérifier », bouton « Vérifier » sur la ligne, e-mail au gérant au bout d'un quart d'heure | **En ligne**, une fois la migration 0043 exécutée (après la 0042) |
| | Stock juste : les réceptions passées dont l'unité était fausse (5000 g entrés comme 5000 kg, colis comptés comme des pièces) sont corrigées toutes seules ; contenant des produits en kg ou en L (« bouteille » de 70 cl, « fût » de 30 L, deviné d'après la mercuriale, réglé dans Stocks) pour recevoir et compter en bouteilles ; à la réception, quantité × prix comparé au total de la ligne, prix comparé au dernier prix payé (sinon la mercuriale) et quantité comparée à ce qui est reçu d'habitude ; produit choisi pour une ligne retenu par fournisseur ; inventaire dans l'unité qu'on a sous les yeux, compte douteux montré avant d'enregistrer ; « Valeur du stock » détaillée (dernier prix payé, ce qui paraît faux, plus grosse entrée, correction) pour le gérant et les responsables des stocks | **En ligne**, une fois la migration 0044 exécutée (après la 0043) |
| | Compteur d'heures : chaque semaine (lundi – dimanche), heures pointées (pauses déduites) et absences acceptées comparées au contrat ; une absence vaut heures ÷ jours travaillés (fiche de chacun), la récupération ne compte pas, les jours où la Nuba est fermée comptent pour tous ; solde « à récupérer » ou « à rattraper », visible par chacun dans Pointeuse (code PIN compris), compteur de l'équipe avec solde de départ, heures payées et corrections pour l'accès « Pointages ». Caisse : Zelty lu toutes les heures, jour en cours compris, et chaque jour avec des ventes a sa fermeture (« Espèces à compter ») ; l'équipe ne compte que les espèces | **En ligne**, une fois la migration 0045 exécutée (après la 0044) |
| | Factures d'achat : les factures du dossier Drive des factures d'achat (par le script Google) ou ajoutées dans Livraisons sont lues comme les bons ; une facture de marchandises entre en stock toute seule, reliée à ses bons de livraison (même numéro, bon cité, même montant, même jour et mêmes produits) : pour chaque produit, seul ce que les bons n'ont pas apporté est ajouté, et un bon validé après sa facture lui reprend sa part ; un produit compté à l'inventaire depuis la livraison n'est pas ajouté ; un même fichier ou une même facture (fournisseur et numéro) ne comptent qu'une fois ; travaux, services, énergie, avoirs et factures d'avant la mise en route sont laissés de côté, visibles du gérant seul (Administration, « Factures d'achat ») ; un bon se relie ou se détache à la main (accès Stocks) | **En ligne**, une fois la migration 0046 exécutée (après la 0045) et le nouveau script Google installé avec le lien du dossier des factures (Administration, Mercuriales) |
| | Planning et pointages, comme sur Skello : sous chaque service passé, ce qui a été pointé (à l'heure, retard, départ avant l'heure, heures en plus, « Pas pointé »), et les pointages sans service (« hors planning ») ; au bout de chaque ligne de la semaine, les heures prévues sur celles du contrat et le compteur d'heures en fin de semaine si le planning est suivi (« ajoute 2 h », « retire 1 h »), recalculé à chaque service ajouté ou déplacé ; le détail dans « Heures de la semaine ». Le gérant et les accès « Planning » ou « Pointages » voient toute l'équipe ; chacun voit sa ligne (code PIN compris) | **En ligne**, une fois la migration 0047 exécutée (après la 0046) |
| | Compteur d'heures depuis le départ (1er décembre, jour des contrats) au bout de chaque ligne du planning, et non plus semaine par semaine ; un jour où personne n'a pointé comptait les heures du planning (retiré par la 0049) ; la pause notée dans un service (« pause 30 min ») est déduite des heures prévues | **En ligne**, une fois la migration 0048 exécutée (après la 0047) |
| | Au bout de chaque ligne du planning, la semaine en heures à faire (contrat moins absences : « ajoute 2 h », « retire 1 h ») puis le cumul depuis le début du contrat (début et fin du contrat dans la fiche de chacun) ; plus de « compté au planning » : un service pas pointé manque ; les semaines « X école » du calendrier du fichier deviennent des absences « Formation » | **En ligne**, une fois la migration 0049 exécutée (après la 0048) et le nouveau script Google collé |
| | Inventaire sans doublon : les quantités saisies restent sur l'appareil jusqu'à l'enregistrement (reprise après un rechargement), « Compté » et « Pas encore comptés », un produit compté sans changement est noté ; chaque compte garde son heure (ce qui a bougé depuis est rajouté, un compte plus récent n'est pas écrasé) ; un bon validé ou corrigé après l'inventaire, une facture ou une commande Mijote déjà partie n'ajoutent ni ne retirent une deuxième fois ce qui a été compté | **En ligne**, une fois la migration 0050 exécutée (après la 0046) |
| | Repartir de zéro avant un inventaire complet (gérant, bouton en bas de Stocks, « ZERO » à écrire) : livraisons et factures reçues supprimées (les factures du dossier ne reviennent pas, celles datées du jour ou d'avant ne comptent plus), historique des mouvements et des sorties effacé, chaque produit à 0, sauf ceux déjà comptés dans la journée ; l'inventaire remplit ensuite le stock | **En ligne**, une fois la migration 0051 exécutée (après la 0050) |
| | Ventes Zelty en stock : la fonction « caisse » lit aussi les articles vendus ; chaque plat ou boisson sort les ingrédients de sa fiche technique (raison « vente »), seulement pour les ventes réglées après le dernier comptage du produit ; articles reliés tout seuls par le nom, sinon « À relier » (fiche, produit du stock ou « pas suivi ») dans Stocks | **En ligne**, une fois la migration 0052 exécutée (après la 0051) et la fonction « caisse » recollée |
| | Toute la mercuriale Nuba dans l'inventaire : en commençant l'inventaire, les produits de la mercuriale pas encore suivis s'ajoutent tout seuls à la liste (à 0) ; un produit retiré du suivi n'est pas repris | **En ligne** (sans migration) |
| | Ventes relues depuis l'inventaire : les jours lus par l'ancienne fonction « caisse » (sans le détail des articles) sont relus une fois, tout seuls, pour que leurs ventes sortent du stock ; Stocks annonce les jours en attente | **En ligne**, une fois la migration 0053 exécutée (après la 0052) |
| | E-mails à l'équipe : seulement quand son planning est publié ou modifié (objet « Ton planning est publié » ou « Ton planning a changé ») ; plus de rappel des tâches ni d'avis de bulletin de paie par e-mail (tout reste dans l'appli). Le gérant, la comptable et les clients reçoivent leurs e-mails comme avant | **En ligne**, une fois la migration 0034 exécutée |
| | Fiches process des plats Mijote : étapes de production, dressage, hygiène et photo du dressage, ouvertes depuis chaque commande, imprimables ; import d'un fichier de fiches préparé | **En ligne**, une fois la migration 0023 exécutée et le fichier de fiches importé (Production, Fiches) |
| | Programmation du site dans Événements : soirées (quiz, DJ set, soirées à thème, concerts…), affiches, exposition et rendez-vous de la semaine, lus dans le fichier « Contenu du site » | **En ligne**, une fois la migration 0024 exécutée et le nouveau script Google installé (Administration, Mercuriales, 5e lien) |
| | Réservations : demandes à valider au-delà d'un nombre de personnes (« demande reçue » puis « confirmée » ou refus), confirmation par e-mail des réservations prises par l'équipe, rappel la veille, e-mails mis en page avec le logo | **En ligne**, une fois la migration 0022 exécutée ; rappels à planifier dans Administration, E-mails (pg_cron) ; nouveau fichier du site remis au gérant |
| 6. Production | Mercuriales Saveurs Nomades et Comptoir Méditerranéen : fiches, commandes clients, quantités à produire, liste de courses | **En ligne**, une fois les migrations 0011 à 0014 exécutées et le script Google installé (Administration, Mercuriales) |
| | Numéros utiles : urgences, dépannage, fournisseurs, équipe ; modifiés par le gérant et les responsables | **En ligne**, une fois la migration 0015 exécutée |
| | Accès de la comptable : heures travaillées seulement, fichier pour la paie | **En ligne**, une fois la migration 0016 exécutée |
| | Absences avec motifs (congés payés, maladie, accident du travail…) et demi-journées ; documents de l'équipe (arrêts, pièces d'identité, DPAE…) envoyés depuis l'appli ; espace comptable (récap mensuel, documents, caisse) ; liste de courses cochable, par famille | **En ligne**, une fois la migration 0020 exécutée |
| | Bulletins de paie : déposés par la comptable (ou le gérant) pour chaque salarié, mois par mois ; chacun retrouve les siens dans Mon compte, avec un e-mail | **En ligne**, une fois la migration 0021 exécutée |
| | Tableau de bord financier de la société (gérants seulement) : solde, alertes, trésorerie 13 semaines, prévisionnel 12 mois, échéances | **En ligne**, une fois la migration 0019 exécutée et le nouveau script Google installé |
| | Bons de livraison Saveurs Nomades et Comptoir, prêts à imprimer en A4 (lot, DLC, allergènes, température, quantités) | **En ligne**, une fois la migration 0018 exécutée et l'en-tête rempli dans Administration |
| | Carte Nuba (mercuriale Nuba) : fiches cuisine et bar, préparations maison, allergènes pour la salle, quantités pour la mise en place, coûts et marges | **En ligne**, une fois la migration 0017 exécutée et le nouveau script Google installé |
| | Ventes Zelty | En attente : accès à l'API à demander à Zelty, puis une fonction côté serveur pour garder la clé secrète |
| | Documents de l'équipe | Restent dans le Drive du gérant ; l'appli garde le lien du dossier de chaque personne |

## Comment ça marche

- **L'appli** (dossier `src/`) est écrite en React et TypeScript, construite avec Vite. Elle s'installe sur l'écran d'accueil du téléphone.
- **Les données** vivent dans un projet [Supabase](https://supabase.com) (base PostgreSQL, comptes, règles de sécurité). Les fichiers de `supabase/migrations/` décrivent toute la base.
- **La sécurité** est dans la base, pas dans l'appli : chaque table a des règles (RLS) qui disent qui peut lire ou écrire quoi.

### Rôles

| Rôle | Peut |
| --- | --- |
| Gérant | Tout : équipe, accès, administration, corrections de pointage, export |
| Responsable | Voir les pointages de l'équipe, afficher le QR code de pointage, et modifier ce que le gérant lui confie |
| Équipier | Pointer, voir ses propres heures, cocher, relever, signaler |

### Accès des responsables

Le gérant confie à chaque responsable des parties de l'appli, dans Administration ou dans sa fiche d'équipe : checklists, stocks et commandes (catalogue, fournisseurs), procédures, fiches techniques, hygiène, maintenance (sans les documents de l'équipe), planning, pointages, réservations, événements et clients. La base applique ces accès par la fonction `can('zone')`. Ils ne valent qu'avec le compte par e-mail : dans une session à code PIN sur l'iPad, chacun a les droits d'un équipier. L'équipe, les accès, les bornes, les lieux et les e-mails restent au gérant.

Le tout premier compte confirmé devient le gérant. Les autres personnes sont ajoutées par le gérant (écran Équipe), puis créent leur compte avec l'adresse e-mail enregistrée : le compte se rattache tout seul à leur fiche.

### Planning

Toute l'équipe voit le planning de la semaine ; seul le gérant l'écrit (un service = une personne, un jour, des heures, un poste). Chacun peut demander un congé ou proposer de céder un service à un collègue ; le gérant accepte ou refuse, et un échange accepté met le planning à jour. L'accueil du gérant compare le planning du jour aux pointages : prévu, en retard, en service, parti.

### Pointeuse

Une borne (un iPad fixe) affiche un QR code et un code à 6 chiffres qui changent toutes les 30 secondes. Pour pointer son arrivée ou son départ, il faut scanner ce QR code ou saisir ce code : une photo du code ne sert donc à rien plus tard. En prestation extérieure, un responsable affiche le même code sur son téléphone.

Pour transformer un appareil en borne : le gérant ouvre Réglages, « Ajouter une borne » (ou « Relier un appareil »), et tape le code à 6 chiffres obtenu sur l'appareil, depuis l'écran de connexion (« Cet appareil est une borne de pointage »). L'appareil s'ouvre ensuite toujours sur la borne. Relier un nouvel appareil remplace l'ancien.

### Checklists et hygiène

Une checklist se coche pour une période : le jour de service (de 5 h à 5 h le lendemain, pour que la fermeture appartienne à la soirée), la semaine ou le mois. Chaque case garde qui l'a cochée et quand. Le gérant compose les listes ; des modèles sont fournis.

Hygiène regroupe les relevés de température (hors de la cible, l'action corrective est demandée), le plan de nettoyage (des checklists), les dates limites des préparations et produits entamés, et le suivi de l'huile de friture. Le gérant exporte le tout en un fichier pour un contrôle. L'accueil rappelle à chacun ce qu'il reste à faire.

### Stocks et commandes

Chaque produit a une quantité, un seuil d'alerte, une quantité voulue et un fournisseur. La quantité ne change que par un mouvement signé : boutons − et +, inventaire, ou réception d'une commande. Sous son seuil, un produit est proposé à la commande chez son fournisseur ; la commande se prépare, s'envoie (texte à copier, e-mail ou WhatsApp) puis se réceptionne, ce qui met le stock à jour et garde le contrôle à réception. Toute l'équipe peut le faire ; le gérant tient le catalogue (produits, seuils, prix, fournisseurs) et peut annuler une commande.

### Réservations

Les clients réservent sur le formulaire du site web, ou sur une page publique, `#/reserver`, à ouvrir par un lien (Instagram, fiche Google) ou à intégrer dans une page avec le code donné dans les réglages. La réservation est confirmée à l'écran, avec un lien pour la consulter ou l'annuler, et par e-mail une fois les e-mails activés. En ligne : jusqu'à 9 personnes, au moins une heure à l'avance, sur les créneaux de la cuisine (dernière table 30 minutes avant sa fermeture, une heure le dimanche) ; à partir de 10, la page invite à appeler ou à demander une privatisation. L'équipe saisit les réservations prises par téléphone ou sur place, sans limite, et note les arrivées et les absences. Le gérant règle les créneaux jour par jour, la capacité par créneau, le téléphone affiché, et peut fermer la réservation en ligne.

### Événements et fichier clients

Un événement est une privatisation, un concert, une exposition ou une prestation extérieure. Il avance de la demande au devis, à l'acompte, puis à la confirmation, et porte sa liste de choses à préparer, que l'équipe coche. Les clients envoient une demande par la page publique `#/privatiser` ; l'équipe peut aussi en noter une. Le gérant chiffre, confirme et modifie ; toute l'équipe consulte. L'accueil montre les événements du jour et, au gérant, les demandes à traiter. Le fichier clients regroupe particuliers, entreprises, artistes et prestataires ; une demande en ligne crée sa fiche toute seule.

### Pilotage

Les fiches techniques décrivent chaque recette : ingrédients et grammages, préparation, allergènes. Un ingrédient relié à un produit du stock prend son coût tout seul ; le gérant voit le coût par portion, sa part du prix hors taxe et la marge, l'équipe voit la recette et le tableau des allergènes. Dans Maintenance, toute l'équipe signale et suit les pannes ; le gérant y tient ses échéances (contrôles, contrats, documents de l'équipe), rappelées sur son accueil 30 jours avant. Les procédures se lisent dans l'appli et chacun confirme sa lecture ; le gérant voit qui a lu quoi.

### Administration

L'écran Administration (gérant) réunit les accès des responsables, les raccourcis vers tout ce qui se modifie (listes, catalogue, procédures, horaires…), les liens publics de réservation et de privatisation, les e-mails, les bornes et les lieux. Les documents de l'équipe restent dans le Drive du gérant : sa fiche garde seulement le lien de son dossier, visible du gérant seul.

### E-mails

Les e-mails partent de la base, par l'extension `pg_net`, vers le service Brevo : confirmation au client à chaque réservation en ligne et annulation, alerte à la Nuba pour chaque réservation, annulation par le client et demande de privatisation en ligne. Rien ne part tant que le gérant ne l'a pas activé. Un envoi qui échoue ne bloque jamais une réservation ; le journal des derniers e-mails est dans Administration.

Mise en route, une seule fois :

1. Créer un compte Brevo, y ajouter et valider l'adresse d'expédition, et de préférence authentifier le nom de domaine.
2. Créer une clé API dans Brevo (SMTP et API, Clés API).
3. Dans Supabase, Vault : ajouter un secret nommé `brevo_api_key` avec cette clé. Elle ne va jamais dans l'appli, dans ce dépôt ni dans une conversation.
4. Dans l'appli, Administration, E-mails : activer, indiquer les adresses, enregistrer, puis « Envoyer un essai ».

Pour les e-mails des comptes de l'équipe (inscription, mot de passe oublié), Supabase envoie lui-même, avec une limite très basse tant qu'il utilise son propre service : dans Authentication, Emails, SMTP Settings, activer le SMTP personnalisé avec `smtp-relay.brevo.com`, port 587, l'identifiant et une clé SMTP de Brevo ; puis relever la limite d'e-mails par heure dans Authentication, Rate Limits.

### Site web

Le formulaire de réservation du site de la Nuba appelle directement les fonctions publiques de la base : `booking_info` (jours ouverts, nombre maximum de personnes, téléphone), `booking_slots` (tables libres d'un jour) et `book_table` (réserver). Il utilise l'adresse du projet et sa clé publique, et renvoie les groupes vers la page `#/privatiser`. Le fichier du site n'est pas dans ce dépôt.

### Production (mercuriales Google Sheets)

Les mercuriales Saveurs Nomades et Comptoir Méditerranéen restent dans Google Sheets : on y crée les fiches (onglet COMPOSITION), les prix et les commandes (PRESTATIONS). Un petit script Google, généré dans Administration avec une clé de synchronisation, lit RECETTES, COMPOSITION CALCUL, PRESTATIONS, GRAMMAGES SUR MESURE et PRIX INGREDIENTS, et les envoie à la base (`sync_mercuriale`) toutes les dix minutes quand quelque chose a changé. Les colonnes sont retrouvées par leur titre.

L'écran Production montre, pour chaque commande, les quantités nettes à produire, fiche par fiche ; pour un plat sur mesure, chaque élément (base, protéine, légume, sauce) est multiplié par son facteur. La liste de courses d'une livraison additionne les besoins, pertes comprises, par fournisseur et dans l'unité d'achat. Toute l'équipe lit fiches et commandes ; les prix, coûts et marges demandent l'accès « fiches techniques ». La clé ne permet que d'envoyer les mercuriales ; une nouvelle clé remplace l'ancienne.

### iPad partagé

Sur un appareil relié à une borne, « Utiliser l'appli sur cet appareil » ouvre l'appli au nom de la personne : elle touche son prénom et tape son code PIN à 4 chiffres. Cette session a les droits d'un équipier (jamais ceux du gérant), permet de pointer directement sur la borne, et se referme avec « Terminer » ou seule après deux minutes sans activité. Chacun choisit son code dans Mon compte ; le gérant peut en donner un, y compris à un extra sans adresse e-mail, qui n'utilise alors que l'iPad.

### Guide et installation

Deux pages publiques, lisibles sans compte : `#/installer` (installer l'appli sur iPhone, Android ou ordinateur, avec le QR code de l'appli) et `#/guide`, le tutoriel des nouveaux arrivants, partie par partie, imprimable. On les ouvre depuis l'écran de connexion, le menu (« Guide de l'appli ») et l'écran Équipe.

### Mises à jour

L'appli se met à jour toute seule : elle cherche une nouvelle version à chaque retour à l'écran et toutes les cinq minutes, puis se recharge. La version en cours (date de construction) s'affiche sur l'écran de connexion, sur la borne et dans Mon compte.

## Relier l'appli à Supabase

Pour une base qui a déjà les scripts 0001 à 0003, `supabase/installation/0004-a-0009.sql` regroupe les six suivants en un seul collage, tout ou rien. Les migrations 0010 à 0053 se collent ensuite une par une ; elles aussi passent en entier ou pas du tout.

1. Créer un projet sur supabase.com, région Europe.
2. Dans **SQL Editor**, coller et exécuter les fichiers de `supabase/migrations/`, dans l'ordre de leur numéro.
3. Dans **Authentication**, laisser la confirmation des adresses e-mail activée, et indiquer l'adresse de l'appli comme adresse de redirection.
4. Copier `.env.example` vers `.env` et y mettre l'adresse du projet et sa clé publique (« publishable » ou « anon »). Ne jamais y mettre la clé « secret » ou « service_role ».

## Commandes

```bash
npm install
```

```bash
npm run dev
```

```bash
npm run build
```

```bash
npm test
```

`npm test` vérifie les calculs d'heures et la lecture des QR codes.

`npm run test:db` rejoue les migrations sur un PostgreSQL local et vérifie les règles de sécurité et la pointeuse (voir `scripts/local-db.sh`).

`npm run test:update` vérifie qu'une appli restée ouverte passe seule à une nouvelle version.

`npm run test:e2e` joue le parcours complet dans un vrai navigateur contre cette base locale : inscription du gérant, équipe, borne, pointage d'un équipier, corrections, export (voir `e2e/`). Il demande Playwright.
