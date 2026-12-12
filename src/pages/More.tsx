import { Link } from 'react-router-dom';
import { Icon } from '../components/Icon';
import { Layout, navFor } from '../components/ui';
import { useMe } from '../lib/session';

const HINT: Record<string, string> = {
  '/reservations': 'Tables réservées en ligne, par téléphone ou sur place',
  '/evenements': 'Privatisations, concerts, expositions, prestations extérieures',
  '/clients': 'Particuliers, entreprises, artistes et prestataires',
  '/hygiene': 'Températures, nettoyage, dates limites, huile de friture',
  '/stocks': 'Quantités, seuils d\'alerte, inventaire',
  '/commandes': 'Commandes aux fournisseurs et réception des livraisons',
  '/fiches': 'La carte : recettes, quantités, allergènes',
  '/tableau-de-bord': 'Trésorerie, alertes, échéances (gérants)',
  '/production': 'Production du jour de la cuisine Nuba, commandes Mijote, liste de courses',
  '/maintenance': 'Pannes à signaler, contrôles et échéances',
  '/procedures': 'Consignes et formation de l\'équipe',
  '/numeros': 'Urgences, dépannage, fournisseurs : à appeler en un geste',
  '/equipe': "Qui a accès à l'appli, avec quel rôle et quels droits",
  '/reglages': 'Accès des responsables, e-mails, liens du site, bornes',
  '/compte': 'Mes informations, mon mot de passe, me déconnecter',
  '/guide': "Comment se servir de l'appli, pas à pas",
};

/** Sur téléphone : les écrans qui n'ont pas leur onglet. */
export default function More() {
  const me = useMe();
  const rest = navFor(me.role).filter((n) => !n.tab);
  return (
    <Layout title="Plus">
      <div className="list">
        {rest.map((n) => (
          <Link className="row" to={n.to} key={n.to}>
            <Icon name={n.icon} />
            <div className="grow">
              <span className="t">{n.label}</span>
              <span className="sub">{HINT[n.to]}</span>
            </div>
            <span className="chev"><Icon name="chev" size={18} /></span>
          </Link>
        ))}
      </div>
    </Layout>
  );
}
