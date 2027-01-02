import { useState, type ReactNode } from 'react';
import { Icon, type IconName } from '../components/Icon';
import { BrandHead } from '../components/Logo';

/**
 * Guide de l'appli pour les nouveaux arrivants : page publique (#/guide), lisible avant même d'avoir un compte,
 * sur téléphone, sur l'iPad ou imprimée pour la salle de pause.
 * Les noms de boutons sont ceux de l'appli : les changer ici quand on les change dans les écrans.
 */
interface Part { id: string; icon: IconName; title: string; who?: string; body: ReactNode }

const B = ({ children }: { children: ReactNode }) => <b>« {children} »</b>;

const PARTS: Part[] = [
  {
    id: 'debut',
    icon: 'down',
    title: 'Premiers pas, à faire une fois',
    body: (
      <>
        <ol>
          <li>Donne ton adresse e-mail au gérant : il t'ajoute à l'équipe.</li>
          <li>Installe l'appli sur ton téléphone avec la page <a className="link" href="#/installer">Installer l'appli</a>. Ensuite, ouvre-la toujours depuis son icône.</li>
          <li>Touche <B>Créer mon compte</B> : ton prénom, la même adresse e-mail, et un mot de passe d'au moins 8 caractères.</li>
          <li>Ouvre l'e-mail de confirmation et touche le lien. Pas d'e-mail ? Regarde dans les courriers indésirables.</li>
          <li>Dans <b>Mon compte</b>, choisis ton code PIN à 4 chiffres : il te servira sur l'iPad de la Nuba.</li>
        </ol>
        <p>Pas d'adresse e-mail ? Le gérant te donne un code PIN : tu utiliseras seulement l'iPad.</p>
      </>
    ),
  },
  {
    id: 'pointer',
    icon: 'qr',
    title: 'Pointer ton arrivée et ton départ',
    body: (
      <>
        <p><b>Sur ton téléphone</b></p>
        <ol>
          <li>Dans <b>Aujourd'hui</b> ou <b>Pointeuse</b>, touche <B>Pointer mon arrivée</B>.</li>
          <li>Scanne le QR code affiché sur l'iPad de la Nuba. L'appareil photo ne marche pas ? Touche <B>Saisir le code</B> et tape les 6 chiffres.</li>
          <li>Pour ta pause : <B>Commencer ma pause</B>, puis <B>Reprendre le service</B>.</li>
          <li>En partant : <B>Pointer mon départ</B>, de la même façon.</li>
        </ol>
        <p><b>Sur l'iPad</b> : ouvre l'appli avec ton code PIN (voir plus bas), puis <B>Pointer mon arrivée</B>. Pas besoin de scanner.</p>
        <p>Le code change toutes les 30 secondes : une photo du code ne marche pas. Tu as oublié de pointer ? Préviens le gérant, il corrige. En prestation extérieure, le responsable affiche le QR code sur son téléphone.</p>
      </>
    ),
  },
  {
    id: 'ipad',
    icon: 'grid',
    title: "L'iPad de la Nuba",
    body: (
      <ol>
        <li>Il affiche en permanence la borne de pointage.</li>
        <li>Pour utiliser l'appli dessus : <B>Utiliser l'appli sur cet appareil</B>, touche ton prénom, tape ton code PIN.</li>
        <li>Tu fais tout comme sur ton téléphone : checklists, températures, stocks, réservations…</li>
        <li>Quand tu as fini : <B>Terminer</B>, en haut de l'écran. Sans activité, l'appli se referme seule au bout de deux minutes.</li>
        <li>Tout ce que tu fais est signé à ton nom : ne donne ton code à personne.</li>
      </ol>
    ),
  },
  {
    id: 'jour',
    icon: 'home',
    title: "Aujourd'hui : ce qu'il reste à faire",
    body: (
      <p>
        L'écran d'accueil rassemble ce qui t'attend : cases de checklists, relevés de température, dates limites, produits à commander,
        livraisons attendues, réservations et événements du jour, fermeture de caisse, procédures à lire. Touche une ligne pour y aller.
        Quand ton planning change, la carte <b>Ton planning a changé</b> te montre quoi ; touche <B>C'est noté</B> une fois lu.
      </p>
    ),
  },
  {
    id: 'checklists',
    icon: 'check',
    title: 'Checklists',
    body: (
      <ol>
        <li>Le jour où tu es au planning, tes listes s'affichent sur l'écran <b>Aujourd'hui</b> : celles de ton poste (salle, bar, cuisine) et celles de toute l'équipe. Dans Checklists, <B>Pour moi aujourd'hui</B> les garde seules ; <B>Toutes les listes</B> montre le reste.</li>
        <li>Les tâches de la semaine ou du mois s'ajoutent le jour prévu. La veille, l'écran Aujourd'hui les annonce (« Demain, à ton poste »). Pas faites, elles restent marquées « En retard ».</li>
        <li>Choisis la liste en haut : ouverture du bar, fermeture de la cuisine…</li>
        <li>Touche une ligne pour la cocher : ton prénom et l'heure sont enregistrés.</li>
        <li>Une erreur ? Touche de nouveau ta case pour la décocher.</li>
        <li>Les listes du jour repartent à zéro chaque matin à 5 h : la fermeture de la nuit compte pour la soirée.</li>
      </ol>
    ),
  },
  {
    id: 'hygiene',
    icon: 'thermo',
    title: 'Hygiène',
    body: (
      <ol>
        <li><b>Températures</b> : pour chaque frigo, tape la température et touche <B>Relever</B>. Si elle est hors limite, écris ce que tu as fait (régler, déplacer les produits, prévenir…) et touche <B>Noter</B>.</li>
        <li><b>Nettoyage</b> : coche les tâches du plan de nettoyage, comme une checklist.</li>
        <li><b>Dates limites</b> : quand tu prépares ou ouvres un produit, crée son étiquette avec sa date limite. Quand il est fini : <B>Terminé</B> ; s'il est périmé : <B>Jeter</B>.</li>
        <li><b>Friteuse</b> : note le test de l'huile, et <B>Huile changée</B> quand tu la changes.</li>
      </ol>
    ),
  },
  {
    id: 'planning',
    icon: 'cal',
    title: 'Planning, congés et échanges',
    body: (
      <ol>
        <li><b>Planning</b> montre tes services et ceux de l'équipe, semaine par semaine. Sous chacun de tes services passés : ce que tu as pointé (en vert à l'heure, en orange un retard ou un départ avant l'heure, en rouge « Pas pointé »). Au bout de ta ligne : tes heures prévues (pauses déduites) sur tes heures à faire de la semaine (ton contrat moins tes absences, formation et école comprises), puis ton cumul d'heures depuis le début de ton contrat.</li>
        <li>Pour un congé ou une absence : <B>Demander un congé</B>, choisis le motif (congés payés, récupération, événement familial…) et les dates, ou une demi-journée. Le gérant accepte ou refuse.</li>
        <li>Malade ? <B>Envoyer un arrêt de travail</B> : prends-le en photo, indique ses dates. Il est noté dans le planning et la comptable est prévenue. Tes collègues voient que tu es absent, pas pourquoi.</li>
        <li>Tes autres documents (pièce d'identité, carte Vitale, RIB…) s'envoient dans <b>Mon compte</b>, rubrique « Mes documents ». Seuls le gérant et la comptable les voient. Depuis ton téléphone, avec ton compte : pas depuis l'iPad.</li>
        <li>Tes bulletins de paie arrivent dans <b>Mon compte</b>, rubrique « Mes bulletins de paie ».</li>
        <li>Pour donner un de tes services à un collègue : <B>Céder un service</B>, choisis qui le reprend. Le gérant valide, et le planning se met à jour.</li>
        <li>Tes heures travaillées sont dans <b>Pointeuse</b>. Le <b>compteur d'heures</b> y compare chaque semaine (du lundi au dimanche) tes heures pointées et tes absences acceptées à ton contrat, et les additionne depuis le début de ton contrat : <b>à récupérer</b> si tu as fait plus, <b>à rattraper</b> si tu as fait moins. Un service que tu n'as pas pointé manque : pense à pointer. Une absence compte pour une journée de ton contrat ; une récupération ne compte pas, elle utilise tes heures à récupérer.</li>
        <li>Quand ton planning est publié, ou qu'un de tes services est ajouté, déplacé ou retiré, tu reçois un e-mail quelques minutes après (c'est le seul e-mail que l'appli t'envoie), et l'écran Aujourd'hui l'affiche jusqu'à ce que tu touches <B>C'est noté</B>.</li>
        <li>Pour être prévenu sur ton téléphone dès que ton planning est publié ou qu'il change : <b>Mon compte</b>, rubrique « Notifications », <B>Activer les notifications</B>. Sur iPhone, ouvre d'abord l'appli depuis l'écran d'accueil (elle doit être installée).</li>
      </ol>
    ),
  },
  {
    id: 'caisse',
    icon: 'cash',
    title: 'Fermeture de caisse',
    body: (
      <ol>
        <li>En fin de journée, ouvre <b>Fermeture de caisse</b> (sur l'iPad ou ton téléphone). Fais d'abord la checklist de fermeture si elle existe : elle s'affiche en haut.</li>
        <li><b>1. Les ventes, lues dans Zelty et Yavin</b> : le CA, les additions, chaque moyen de paiement et le terminal CB arrivent tout seuls, et se mettent à jour toutes les heures (toutes les 5 minutes tant que l'écran est ouvert). Rien à recopier. S'il reste une addition ouverte dans Zelty, encaisse-la puis touche <B>Actualiser</B>.</li>
        <li><b>2. Les espèces</b>, la seule chose à compter : le fond de départ et celui laissé pour demain sont déjà remplis (<B>Pas le bon fond ? Modifier</B> s'il le faut). Compte les billets et les pièces, note les achats payés avec l'argent de la caisse (glaçons, pain…) et prends en photo la facture ou le ticket de chacun avec <B>Facture</B>.</li>
        <li><b>3. Le bilan</b> montre les écarts en direct : espèces, et terminal CB comparé à Zelty. Au-delà de 2 € d'écart d'espèces, explique-le dans la note (rendu de monnaie, ticket annulé…).</li>
        <li>Si Zelty ne répond pas, l'écran demande de recopier le ticket Z (et de le prendre en photo) : tu peux clôturer quand même.</li>
        <li><B>Enregistrer le brouillon</B> pour reprendre plus tard, sur n'importe quel appareil ; <B>Clôturer la caisse</B> quand tout est juste. Le gérant reçoit le récapitulatif. Une fois clôturée, seuls le gérant et le responsable de la caisse peuvent corriger.</li>
      </ol>
    ),
  },
  {
    id: 'stocks',
    icon: 'box',
    title: 'Stocks et commandes',
    body: (
      <ol>
        <li><b>Stocks</b> : touche <b>−</b> quand tu prends un produit, <b>+</b> quand tu en ranges. <B>Faire l'inventaire</B> sert à tout recompter : la liste reprend toute la mercuriale Nuba (les produits pas encore suivis s'y ajoutent tout seuls, à 0 ; un produit qui n'y est pas manque dans l'onglet PRIX INGREDIENTS). Compte dans l'unité que tu as sous les yeux (bouteilles de 70 cl, colis, grammes), choisie à côté de la case ; l'appli la ramène à celle du stock (kg, L ou pièce). Un compte qui paraît faux (des grammes saisis en kg, plus de 1 000 €) est montré avant d'enregistrer : <B>Corriger</B>, ou <B>Enregistrer quand même</B>.</li>
        <li>Un inventaire complet se fait en plusieurs fois : ce que tu saisis reste sur ton appareil jusqu'à <B>Enregistrer l'inventaire</B>, même si l'appli se ferme ou se met à jour (<B>Reprendre l'inventaire</B>). Enregistre zone par zone (frigos, réserve, bar), ou à plusieurs, chacun sur son téléphone : les cases vides ne changent rien. Un produit compté aujourd'hui porte <b>Compté</b> ; <B>Pas encore comptés</B> montre ce qui reste. Compte aussi un produit qui a la bonne quantité : il est noté « rien à changer ».</li>
        <li>Pas de double compte : ce qui a bougé entre ton comptage et l'enregistrement (livraison, <b>−</b> au service) est rajouté ; une livraison arrivée avant ton comptage mais validée après, une facture ou une commande Mijote déjà partie ne s'ajoutent pas une deuxième fois. Prends le bon en photo dès que le livreur passe.</li>
        <li>Inventaire fait de zéro : juste avant de compter, le gérant touche <B>Repartir de zéro</B> en bas de Stocks. Les livraisons et les factures reçues jusque-là sont supprimées et chaque produit repart à 0 ; l'inventaire remplit le stock, un produit que personne ne compte reste à 0 (un produit déjà compté dans la journée garde son compte). Ensuite, chaque livraison reçue et chaque vente Zelty le font bouger tout seuls.</li>
        <li><b>Ventes Zelty</b>, en bas de Stocks : chaque plat ou boisson vendu sort du stock les ingrédients de sa fiche technique, environ une heure après la vente. Un article au même nom qu'une fiche y est relié tout seul. Les autres sont « À relier » : le gérant ou le responsable des stocks touche <B>Relier</B> et choisit sa fiche, un produit du stock (« 1 vente = 1 bouteille ») ou <B>Pas suivi</B>. Après un inventaire, seules les ventes réglées après le comptage sortent. Les offerts tapés dans Zelty sortent aussi.</li>
        <li>Un produit manque dans la liste ? Touche <B>Produit</B> et choisis-le dans la mercuriale Nuba : son nom, son unité d'achat (kg, L, pièce) et son fournisseur viennent de la mercuriale.</li>
        <li>Les commandes Mijote et les menus des prestations sortent leurs ingrédients du stock tout seuls, le lendemain, d'après les fiches techniques. Sous chaque produit, tu vois ce qui va sortir dans la semaine ; « Bientôt bas » prévient avant qu'il manque.</li>
        <li>La petite liste à droite d'un produit montre ses derniers mouvements : qui l'a changé, livraison, inventaire, commande Mijote, prestation.</li>
        <li>Sous un produit, « paquet de 4 pièces » : le contenu d'un colis, appris sur les bons de livraison. Le gérant ou le responsable des stocks le corrige avec la roue du produit, comme le contenant d'un produit en kg ou en L (« bouteille » de 70 cl, « fût » de 30 L).</li>
        <li>Un produit sous son seuil, ou qui le sera avec ce qui va sortir, apparaît dans <b>Commandes</b>, chez son fournisseur.</li>
        <li>Pour commander : <B>Préparer la commande</B>, ajuste les quantités, puis envoie-la (texte à copier, e-mail ou WhatsApp).</li>
      </ol>
    ),
  },
  {
    id: 'livraisons',
    icon: 'inbox',
    title: 'Réceptionner une livraison',
    body: (
      <ol>
        <li>Quand le livreur passe : ouvre <b>Livraisons</b> et touche <B>Photographier le bon</B>. Prends le bon à plat, bien éclairé. C'est tout : tu peux fermer l'appli.</li>
        <li>L'appli lit le bon : le fournisseur, le numéro, la date, chaque produit (retrouvé dans la mercuriale), la quantité, le prix, le lot et la date limite. Elle reprend toute seule la commande en attente de ce fournisseur. Elle compte dans l'unité du stock : 3 paquets de 4 steaks font 12 pièces, 500 g font 0,5 kg, et le contenu d'un colis est retenu pour la prochaine fois.</li>
        <li>Le bon compte en colis sans dire ce qu'il y a dedans, ou dans une autre unité que le stock ? La ligne est marquée <b>Unité à vérifier</b> et la réception attend : touche <B>Vérifier</B>, indique le nombre de pièces par colis (ou la quantité reçue), puis <B>C'est bon</B> et <B>Valider la réception</B>. Même chose quand les chiffres ne tiennent pas debout (quantité × prix loin du total de la ligne, prix très loin d'habitude, quantité dix fois plus grande que d'habitude) : indique la quantité reçue et le total HT de la ligne, le prix suit.</li>
        <li>Deux minutes après la lecture, la réception se valide toute seule : le stock augmente, la commande est close et le gérant est prévenu de chaque écart (manquant, quantité différente, produit pas commandé, prix en hausse par rapport au dernier bon ou à la mercuriale, date limite courte). L'appli retient le produit choisi pour chaque ligne d'un fournisseur : corrigé une fois, il est retrouvé la fois suivante. Le bon a plusieurs pages ? Ajoute-les avec <B>Ajouter une page</B> pendant ces deux minutes. Pressé : <B>Valider maintenant</B>.</li>
        <li>Un produit qui n'est pas encore dans la mercuriale devient un <b>nouveau produit</b> : il entre en stock et dans la mercuriale (en bas de Saveurs Nomades, avec le prix du bon). Le gérant n'a plus qu'à remplir ses allergènes.</li>
        <li>Tu préfères tout vérifier avant ? Touche <B>Je vérifie d'abord</B> : corrige une quantité dans sa case, la roue sert à changer le produit, le prix, le lot ou la date (transport ou consigne : « Pas suivi en stock » ; produit absent de la mercuriale : « Nouveau produit », avec son nom et sa catégorie), puis <B>Valider la réception</B>.</li>
        <li>Après coup : une ligne mal lue se corrige avec sa roue pendant 7 jours (le stock suit), et <B>Enregistrer le contrôle</B> note la température ou signale un problème au gérant.</li>
        <li>Une commande passée dans l'appli se réceptionne aussi depuis <b>Commandes</b> : <B>Réceptionner la livraison</B> ouvre la même page ; photographie le bon depuis là.</li>
        <li>Les <b>factures d'achat</b> reçues par e-mail arrivent aussi dans Livraisons, toutes seules (« Facture · fournisseur »), et entrent en stock comme un bon. Pas de double compte : une facture est reliée à ses bons de livraison (même numéro, bon cité sur la facture, même montant ou même jour), et n'ajoute que ce que les bons n'ont pas déjà fait entrer (« Déjà reçu avec le bon »). Un produit compté à l'inventaire depuis la livraison n'est pas ajouté une deuxième fois (« Déjà compté à l'inventaire »). Le gérant ou le responsable des stocks relie un bon oublié, ou en retire un, dans la facture ; il peut aussi ajouter une facture papier avec <B>Ajouter une facture (PDF ou photo)</B>.</li>
      </ol>
    ),
  },
  {
    id: 'reservations',
    icon: 'book',
    title: 'Réservations',
    body: (
      <ol>
        <li>Les réservations du jour sont dans <b>Réservations</b>. Celles faites sur le site arrivent toutes seules.</li>
        <li>Un client réserve par téléphone ou sur place : touche <B>Réservation</B> et note son nom, l'heure, le nombre de personnes et son téléphone. Note aussi son e-mail s'il le donne : la case <b>Envoyer la confirmation par e-mail</b> lui envoie la confirmation, et il reçoit un rappel la veille.</li>
        <li>Pour un groupe, une réservation faite en ligne peut arriver en <b>Demandes à valider</b>, en haut de l'écran : un petit groupe depuis la page de réservation, une grande table depuis la page « Groupes et événements ». Touche <B>Accepter</B> : le client reçoit la confirmation. Ou <B>Refuser</B>, avec un petit mot pour lui.</li>
        <li>Pour placer les clients, touche <B>+ Table</B> sur la ligne de la réservation et écris le numéro (12, ou Terrasse 4). Touche la table notée pour la changer ou la retirer. Le client ne la voit pas.</li>
        <li>Quand les clients arrivent : <B>Arrivés</B>. S'ils ne viennent pas : <B>Absents</B>.</li>
        <li>Un jour où la réservation en ligne est fermée (privatisation, fermeture exceptionnelle), un bandeau orange le dit en haut de la liste. Les clients ne peuvent plus réserver sur le site ce jour-là, mais toi, tu peux toujours noter une réservation prise au téléphone. Le gérant (ou le responsable des réservations) ferme un jour avec <B>Fermer la réservation en ligne ce jour-là</B> : toute la journée, le midi ou le soir.</li>
      </ol>
    ),
  },
  {
    id: 'evenements',
    icon: 'star',
    title: 'Événements',
    body: (
      <ol>
        <li>Privatisations, soirées, concerts, expositions, prestations extérieures : ouvre un événement pour lire son déroulé et voir son affiche.</li>
        <li>Les soirées, l'exposition et les rendez-vous de <b>Chaque semaine</b> viennent du fichier du site web : ils arrivent tout seuls et se modifient dans le fichier.</li>
        <li>Coche les choses à préparer au fur et à mesure.</li>
        <li>Une prestation peut avoir un <b>menu</b> (plats, boissons, fiches Mijote, avec leurs portions) : ses ingrédients sortent du stock le lendemain, si l'acompte est reçu ou la prestation confirmée. <B>Ce que ce menu sortira du stock</B> le détaille.</li>
        <li>Un client te parle d'une privatisation : touche <B>Demande</B> pour la noter. Le gérant le rappelle.</li>
        <li>Un groupe qui ne prend pas toute la salle n'est pas un événement : c'est une réservation. Si une demande de privatisation arrive pour une simple grande table, le gérant (ou le responsable des événements) ouvre l'événement et touche <B>Pas toute la salle ? En faire une réservation</B>.</li>
      </ol>
    ),
  },
  {
    id: 'production',
    icon: 'pot',
    title: 'Production (cuisine Nuba, Mijote)',
    body: (
      <ol>
        <li><b>Cuisine Nuba</b> : la production du jour. La cheffe écrit les fiches de la carte et les quantités voulues (portions, ou kilos d'une préparation maison), avec ce qui est <b>déjà prêt</b> (un reste de la veille). L'appli calcule les préparations maison à faire et les ingrédients à sortir, pertes comprises, d'après la mercuriale Nuba.</li>
        <li>Coche chaque préparation, chaque plat et chaque ingrédient sorti, au fur et à mesure : la case est cochée pour toute l'équipe, sur l'iPad comme sur les téléphones. Change de jour avec <B>Demain</B> ou la date.</li>
        <li>Pour la cheffe : <B>Reprendre un autre jour</B> recopie la liste d'un jour (par défaut, le même jour la semaine d'avant) ; tu ajustes ensuite les quantités. Il faut l'accès « Production du jour », donné par le gérant, et ton compte (pas le code PIN de l'iPad).</li>
        <li><b>Mijote</b> (Saveurs Nomades, Comptoir Méditerranéen), avec le bouton <B>Mijote</B> en haut :</li>
        <li><b>Commandes</b> : touche une commande pour voir les quantités à peser, fiche par fiche. <B>Fiche process : étapes et dressage</B> donne les étapes de production, la photo du dressage à viser et les règles d'hygiène, prêtes à imprimer pour le poste.</li>
        <li><b>Liste de courses</b> : tout ce qu'il faut acheter pour une livraison, par famille (fruits et légumes, crèmerie…) ou par fournisseur, pertes comprises. Coche chaque article mis dans le panier : la case est cochée pour toute l'équipe.</li>
        <li><b>Fiches</b> : chaque recette, à mettre à l'échelle du nombre de portions.</li>
        <li><b>Bon de livraison</b>, sous chaque jour de commandes : le bon de livraison prêt à imprimer, avec lot, DLC et allergènes. Écris la température au départ, corrige une quantité livrée si besoin, puis <B>Imprimer</B>. Le client le signe à la livraison.</li>
        <li>Les fiches et les commandes se modifient dans les mercuriales (Google Sheets), pas dans l'appli : elle suit toute seule.</li>
      </ol>
    ),
  },
  {
    id: 'fiches',
    icon: 'list',
    title: 'Fiches techniques, la carte et les allergènes',
    body: (
      <ol>
        <li><b>Cuisine</b> et <b>Bar</b> : chaque plat et chaque boisson de la carte, avec ses ingrédients, ses quantités et son prix. Touche une fiche, puis écris le nombre de portions : les quantités suivent.</li>
        <li>« À sortir » : la quantité à prendre en réserve, pertes comprises (épluchage, cuisson, mousse…).</li>
        <li><b>Maison</b> : les préparations maison (sauces, bases, garnitures). Dans une fiche, touche le nom d'une préparation pour l'ouvrir ; <B>Retour</B> pour revenir.</li>
        <li><b>Allergènes</b> : un client est allergique ? Touche ses allergènes : l'appli range la carte en « Possible », « À confirmer en cuisine » et « À éviter ».</li>
        <li><b>Quantités</b> : pour la mise en place ou un événement, choisis les plats et le nombre de portions. L'appli donne les préparations maison à faire et les ingrédients à sortir ou à commander, par fournisseur.</li>
        <li>La carte se modifie dans la mercuriale Nuba (Google Sheets), par la cheffe, la responsable bar ou le gérant : l'appli suit toute seule.</li>
      </ol>
    ),
  },
  {
    id: 'pannes',
    icon: 'tool',
    title: 'Signaler une panne',
    body: (
      <ol>
        <li>Dans <b>Maintenance</b>, touche <B>Signaler une panne</B>.</li>
        <li>Dis ce qui ne marche pas et où. Coche <b>Urgent</b> si ça gêne le service ou présente un danger.</li>
        <li>Tu suis ensuite la réparation au même endroit.</li>
      </ol>
    ),
  },
  {
    id: 'numeros',
    icon: 'phone',
    title: 'Numéros utiles',
    body: (
      <>
        <p>Urgences, dépannage, fournisseurs, équipe : dans <b>Numéros utiles</b>, touche un numéro pour l'appeler.</p>
        <p>En cas d'urgence : <b>15</b> (SAMU), <b>18</b> (pompiers), <b>17</b> (police), <b>112</b> (depuis n'importe quel téléphone). Odeur de gaz : coupe le gaz, aère, sors, puis appelle l'urgence gaz.</p>
        <p>Un numéro manque ou a changé ? Préviens le gérant ou ton responsable : eux seuls modifient la liste.</p>
      </>
    ),
  },
  {
    id: 'procedures',
    icon: 'doc',
    title: 'Procédures',
    body: <p>Les consignes de la Nuba. Lis chaque procédure marquée « À lire », puis touche <B>J'ai lu et compris</B>. Le gérant voit qui a lu quoi.</p>,
  },
  {
    id: 'compte',
    icon: 'user',
    title: 'Mon compte',
    body: <p>Ton mot de passe, ton code PIN pour l'iPad, l'apparence (claire ou sombre), la version de l'appli, et le bouton pour te déconnecter.</p>,
  },
  {
    id: 'aide',
    icon: 'alert',
    title: 'Un souci ?',
    body: (
      <ul>
        <li><b>Mot de passe oublié</b> : sur l'écran de connexion, <B>Mot de passe oublié</B>, puis le lien reçu par e-mail.</li>
        <li><b>« Tu n'as pas le droit de faire cette action »</b> : c'est réservé au gérant ou à un responsable. Demande-lui.</li>
        <li><b>Le scan ne marche pas</b> : autorise l'appareil photo pour l'appli, ou touche <B>Saisir le code</B>.</li>
        <li><b>Une nouveauté n'apparaît pas</b> : Mon compte, <B>Chercher une mise à jour</B>, et donne au gérant la version affichée.</li>
        <li><b>Pas de réseau</b> : l'appli a besoin d'Internet. Réessaie dès qu'il revient.</li>
      </ul>
    ),
  },
  {
    id: 'responsables',
    icon: 'team',
    title: 'Pour les responsables',
    who: 'Responsables',
    body: (
      <ul>
        <li>Dans <b>Pointeuse</b>, vue <b>Équipe</b> : qui est là, et les heures de chacun.</li>
        <li><B>Afficher le QR code</B> sur ton téléphone pour faire pointer l'équipe en prestation extérieure.</li>
        <li>Tu tiens à jour les <b>Numéros utiles</b> : <B>Numéro</B> pour en ajouter un, l'icône réglages pour le modifier.</li>
        <li>Le gérant peut te confier des parties de l'appli (checklists, stocks, procédures, planning…). Tu les modifies avec ton compte, pas avec le code PIN de l'iPad.</li>
      </ul>
    ),
  },
  {
    id: 'gerant',
    icon: 'cog',
    title: 'Pour le gérant',
    who: 'Gérant',
    body: (
      <ul>
        <li><b>Équipe</b> : ajouter une personne, son rôle, son code PIN, le lien de son dossier Drive ; <B>QR code d'installation</B> pour l'équipe.</li>
        <li><b>Administration</b> : accès des responsables, e-mails, bornes, mercuriales (Nuba, Saveurs Nomades, Comptoir), en-tête des bons de livraison, liens publics. Pour que la cheffe écrive la production du jour : rôle « responsable » dans Équipe, puis l'accès <B>Production du jour</B>.</li>
        <li><b>Tableau de bord</b> (gérants seulement) : solde, alertes, trésorerie sur 13 semaines, prévisionnel sur 12 mois et échéances, repris du fichier « Tableau de bord financier ». Les chiffres se modifient dans Google Sheets.</li>
        <li><b>Fiches techniques</b>, avec l'accès « fiches techniques » : coût matière, marge, coefficient et prix conseillé de chaque fiche, en rouge au-dessus de l'objectif.</li>
        <li><b>Accès comptable</b>, dans Administration : ajoute l'adresse e-mail de la comptable. Elle crée son compte avec cette adresse. Son espace : le récap du mois (heures et absences par motif, à télécharger pour la paie), les documents de l'équipe (elle y dépose les bulletins de paie de chacun : <B>Déposer les bulletins de paie</B>), et la caisse (fermetures de chaque soir avec la photo du Z, export du mois, lien Zelty). Dans Documents, elle a aussi la copie du dossier des salariés du Drive, à télécharger fichier par fichier. Elle reçoit un e-mail à chaque document envoyé.</li>
        <li><b>Équipe</b> : dans la fiche de chacun, ses documents ; <B>Ajouter un document</B> pour la DPAE ou le contrat.</li>
        <li><b>Dossier des salariés</b> : colle le lien de ton dossier Drive dans Administration, Mercuriales, <B>Nouveau script</B>. L'appli en garde une copie, même arborescence (un dossier par personne, ses contrats, DPAE, bulletins…) : la comptable et toi téléchargez les fichiers sans passer par le Drive. Tout ce qui change dans le Drive suit tout seul, toutes les dix minutes.</li>
        <li><b>Pointeuse</b>, vue Équipe : corriger un pointage, <B>Exporter pour le comptable</B>.</li>
        <li><b>Planning et pointages</b>, comme sur Skello : sous chaque service passé, les heures pointées (retard, départ avant l'heure, heures en plus, « Pas pointé ») ; un pointage sans service prévu apparaît en pointillé (« Pointé hors planning »). Au bout de chaque ligne, d'abord <b>la semaine</b> : les heures prévues (pause notée déduite, comme « pause 30 min » dans le fichier) sur les <b>heures à faire</b>, c'est-à-dire le contrat moins les absences (formation, congés, fermeture). <b>Ajoute 2 h</b> : il manque des heures cette semaine ; <b>retire 1 h</b> : il y en a trop. Ensuite <b>le cumul depuis le début du contrat</b>, en fin de semaine si le planning est suivi : heures à récupérer ou à rattraper. Les jours passés comptent les heures pointées : un service pas pointé manque. Les semaines « X école » du calendrier du fichier deviennent des absences « Formation » : rien à faire ces semaines-là. Les chiffres bougent dès que tu ajoutes, déplaces ou retires un service. Le détail est sous « Heures de la semaine ».</li>
        <li><b>Compteur d'heures</b> (Pointeuse, vue Équipe) : le solde de chacun, heures à récupérer ou à rattraper par rapport au contrat. <B>Détail</B> montre ses semaines et permet d'ajouter un solde de départ, des heures payées ou une correction. <B>Réglages</B> : le jour de départ du compteur, et les jours où la Nuba est fermée (comptés pour tout le monde). Les jours travaillés par semaine, le début et la fin du contrat se règlent dans la fiche de chacun (Équipe) : le cumul part du début du contrat et s'arrête à sa fin. Pas de compteur pour les extras. L'accès « Pointages » se confie à un responsable.</li>
        <li><b>Planning</b> : <B>Service</B> pour planifier, <B>Recopier la semaine précédente</B>, et les demandes de congé et d'échange à accepter. Le planning peut aussi venir de l'onglet « Planning équipe » de ton fichier tableau de bord : le script Google l'envoie toutes les dix minutes, et chacun est prévenu des changements. <B>Qui afficher</B> (dans Vue de la semaine) retire une personne du planning de l'équipe, sans toucher à ses services. Pour une coupure (midi puis soir), touche <B>Ajouter une coupure</B> en créant le service, ou le petit « + » sous un service déjà posé : la personne a alors deux services le même jour.</li>
        <li><b>Notifications de l'appli</b> (Administration) : à installer une fois dans Supabase en suivant les étapes de <B>Installer</B>. Ensuite, chacun les active dans Mon compte.</li>
        <li><b>Livraisons et stocks</b> : le catalogue vient de l'onglet PRIX INGREDIENTS de la mercuriale Nuba (par le script Google). Dans Administration, « Livraisons et stocks » explique comment activer la lecture des bons ; tu reçois un e-mail à chaque écart de livraison, et quand un bon n'a pas pu être réceptionné tout seul (photo illisible, lecture pas activée, unité à vérifier). Le contenu des colis (« 1 paquet = 4 pièces ») est appris sur les bons et se corrige dans Stocks, roue du produit. Un nouveau produit lu sur un bon est ajouté tout seul en bas de PRIX INGREDIENTS de Saveurs Nomades (catégorie, nom, unité, poids d'une pièce) et son prix dans HISTORIQUE PRIX, par le script Google : remplis ses allergènes. La liste est dans « Nouveaux produits des bons de livraison ». <b>Factures d'achat</b> : dans Administration, Mercuriales, colle le lien du dossier Drive des factures d'achat, puis « Créer le script » ; seules les factures de marchandises (aliments, boissons, entretien) entrent en stock, les autres restent dans la liste « Factures d'achat », que l'équipe ne voit pas.</li>
        <li><b>Valeur du stock</b> (Stocks, touche le montant) : chaque produit, sa quantité × le dernier prix payé (sinon la mercuriale), et en tête ce qui paraît faux (des grammes comptés en kg, plus de 1 000 € pour un produit, dix fois plus que d'habitude), avec sa plus grosse entrée. <B>Corriger en…</B> ou <B>Autre quantité</B> remet le bon chiffre. Les réceptions passées dont l'unité était fausse (5000 g entrés comme 5000 kg) ont été corrigées toutes seules ; la liste est en bas. Les ventes Zelty sortent du stock d'après les fiches techniques (partie <b>Ventes Zelty</b> de Stocks) ; un inventaire régulier reste utile pour les pertes et la casse.</li>
        <li><b>Sorties automatiques</b> (Stocks) : un ingrédient des fiches qui n'a pas le même nom qu'un produit suivi se relie une fois avec <B>Relier</B> ; si l'unité diffère (un fût, un carton), dis combien il vaut (1 fût = 30000 ml). <B>Ne pas suivre cet ingrédient en stock</B> pour le sel, l'eau… Dans un événement, <B>Ajouter une fiche</B> compose le menu de la prestation ; laisse-le vide si elle passe en caisse article par article.</li>
        <li><b>Fermeture de caisse</b> : rubrique <B>Historique</B> pour revoir chaque soir, corriger une fermeture et exporter le mois. Chaque jour avec des ventes dans Zelty y apparaît tout seul ; « Espèces à compter » : personne n'a encore compté la caisse ce jour-là. Le tableau de bord montre le CA, les couverts, le ticket moyen et les écarts. L'accès « Caisse » se confie à un responsable.</li>
        <li><b>Caisse automatique</b> (Administration) : à installer une fois en suivant les étapes de <B>Installer</B> (clés Zelty et Yavin au coffre de Supabase, fonction « caisse »). Ensuite, l'équipe ne compte que les espèces, et chaque matin le script Google recopie la veille dans « Ventes du jour » de ton fichier tableau de bord. Dans <B>Réglages</B> : le fond de caisse habituel, la sorte de chaque moyen de paiement de Zelty, et <B>Lire ce jour</B> pour vérifier un jour passé.</li>
      </ul>
    ),
  },
];

export default function Guide() {
  const [all, setAll] = useState(false);
  const [open, setOpen] = useState<Set<string>>(() => new Set(['debut']));

  function toggle(id: string, isOpen: boolean) {
    setOpen((s) => {
      const n = new Set(s);
      if (isOpen) n.add(id);
      else n.delete(id);
      return n;
    });
  }

  function print() {
    setAll(true);
    setTimeout(() => window.print(), 50);
  }

  return (
    <div className="full guide-page">
      <div className="card wide">
        <BrandHead />
        <div>
          <h1>Bienvenue dans l'appli de la Nuba</h1>
          <p className="sub">
            Elle sert à tout ce qui se passe pendant un service : pointer, cocher les checklists, relever les températures, suivre les stocks,
            les réservations et les événements. Elle marche sur ton téléphone et sur l'iPad de la Nuba.
          </p>
        </div>
        <div className="acts no-print">
          <a className="btn pri" href="#/installer"><Icon name="down" />Installer l'appli</a>
          <a className="btn" href="#/">Ouvrir l'appli</a>
        </div>
        <nav className="chips no-print" aria-label="Sommaire" style={{ flexWrap: 'wrap', overflow: 'visible' }}>
          {PARTS.map((p) => (
            <a key={p.id} className="chip" href={`#/guide`} onClick={(e) => { e.preventDefault(); toggle(p.id, true); document.getElementById(`g-${p.id}`)?.scrollIntoView({ behavior: 'smooth', block: 'start' }); }}>
              <Icon name={p.icon} size={16} />{p.title.split(' (')[0].split(',')[0]}
            </a>
          ))}
        </nav>
        {PARTS.map((p) => (
          <details
            key={p.id}
            id={`g-${p.id}`}
            className="guide"
            open={all || open.has(p.id)}
            onToggle={(e) => toggle(p.id, (e.currentTarget as HTMLDetailsElement).open)}
          >
            <summary><Icon name={p.icon} size={18} /> {p.title}{p.who ? <span className="pill info" style={{ marginLeft: 8 }}>{p.who}</span> : null}</summary>
            <div className="guide-body">{p.body}</div>
          </details>
        ))}
        <div className="acts no-print">
          <button type="button" className="btn" onClick={() => setAll(!all)}>{all ? 'Tout replier' : 'Tout déplier'}</button>
          <button type="button" className="btn" onClick={print}>Imprimer le guide</button>
        </div>
        <p className="note">Une question qui n'est pas ici ? Demande au gérant ou à ton responsable.</p>
      </div>
    </div>
  );
}
