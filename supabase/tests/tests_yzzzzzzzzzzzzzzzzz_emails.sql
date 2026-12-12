-- Tests de la migration 0034 : l'équipe ne reçoit que les e-mails de son planning. Adresses inventées.
\set ON_ERROR_STOP on
reset role;
reset request.headers;
update public.email_settings set enabled = true, sender_email = 'appli@nuba.fr', notify_email = 'alertes@nuba.fr' where true;
delete from public.email_outbox where true;

do $$ begin
  -- Un équipier et une responsable : seulement le planning.
  assert public._email_queue('planning', 'theo@nuba.fr', 'Ton planning a changé', 'x'), 'le planning part à Théo';
  assert public._email_queue('planning', 'INES@nuba.fr', 'Ton planning est publié', 'x'), 'et à Inès, quelle que soit la casse';
  assert not public._email_queue('bulletin', 'theo@nuba.fr', 'Ton bulletin', 'x'), 'plus de bulletin par e-mail';
  assert not public._email_queue('rappel_taches', 'Ines@Nuba.fr', 'Demain', 'x'), 'plus de rappel de tâches';
  assert not public._email_queue('document', 'ines@nuba.fr', 'Document', 'x'), 'ni rien d''autre';
  assert not exists (select 1 from public.email_outbox where kind <> 'planning'), 'rien n''est noté pour les e-mails retenus';
  assert (select count(*) from public.email_outbox where kind = 'planning') = 2, 'les deux e-mails de planning sont partis';

  -- Une réservation faite comme client : l'e-mail part, même à une adresse de l'équipe.
  assert public._email_queue('reservation', 'theo@nuba.fr', 'Votre réservation', 'x'), 'confirmation de réservation';
  assert public._email_queue('client_rappel', 'theo@nuba.fr', 'À demain', 'x'), 'rappel au client';
  assert public._email_queue('annulation', 'theo@nuba.fr', 'Annulation', 'x'), 'annulation au client';

  -- Le gérant, la comptable, l'adresse des alertes et les clients : comme avant.
  assert public._email_queue('rappel_taches', 'boss@nuba.fr', 'Personne au poste', 'x'), 'le gérant reçoit ses alertes';
  assert public._email_queue('document', 'compta@cabinet.fr', 'Document', 'x'), 'la comptable aussi';
  assert public._email_queue('livraison', 'alertes@nuba.fr', 'Écart', 'x'), 'l''adresse des alertes aussi';
  assert public._email_queue('reservation', 'client@exemple.fr', 'Votre réservation', 'x'), 'et les clients';
end $$;

-- L'adresse des alertes peut être celle d'une responsable : c'est le choix du gérant.
update public.email_settings set notify_email = 'ines@nuba.fr' where true;
do $$ begin
  assert public._email_queue('alerte_reservation', 'ines@nuba.fr', 'Réservation en ligne', 'x'), 'Inès reçoit les alertes choisies pour elle';
end $$;

-- Le récapitulatif de planning : « publié » quand il n'y a que des ajouts, sinon « a changé ».
update public.email_settings set notify_email = 'alertes@nuba.fr', notify_planning = true where true;
update public.shift_changes set emailed_at = now() where emailed_at is null;
delete from public.email_outbox where true;
insert into public.shifts (profile_id, starts_at, ends_at, area)
  select id, (current_date + 30) + time '10:00', (current_date + 30) + time '14:30', 'Salle' from public.profiles where email = 'theo@nuba.fr'
  union all select id, (current_date + 30) + time '18:30', (current_date + 30) + time '23:00', 'Salle' from public.profiles where email = 'theo@nuba.fr';
do $$ begin
  perform public.send_shift_notices(now() + interval '6 minutes');
  assert (select count(*) from public.email_outbox where kind = 'planning' and to_email = 'theo@nuba.fr'
          and subject = 'Ton planning est publié (2 services)' and body like '%Ton planning à la Nuba est publié :%+ Ajouté : %+ Ajouté : %') = 1,
    'publication : ' || coalesce((select subject from public.email_outbox where kind = 'planning' and to_email = 'theo@nuba.fr'), 'rien');
end $$;
update public.shift_changes set emailed_at = now() where emailed_at is null;
delete from public.email_outbox where true;
update public.shifts set ends_at = ends_at + interval '30 minutes'
  where profile_id = (select id from public.profiles where email = 'theo@nuba.fr') and starts_at = (current_date + 30) + time '18:30';
do $$ begin
  perform public.send_shift_notices(now() + interval '6 minutes');
  assert (select count(*) from public.email_outbox where kind = 'planning' and to_email = 'theo@nuba.fr'
          and subject = 'Ton planning a changé (1 changement)' and body like '%Ton planning à la Nuba a changé :%~ Modifié : %') = 1,
    'modification : ' || coalesce((select subject from public.email_outbox where kind = 'planning' and to_email = 'theo@nuba.fr'), 'rien');
end $$;
delete from public.shifts where profile_id = (select id from public.profiles where email = 'theo@nuba.fr') and starts_at::date = current_date + 30;
update public.shift_changes set emailed_at = now() where emailed_at is null;

-- Remise en état
delete from public.email_outbox where true;
update public.email_settings set enabled = false, sender_email = '', notify_email = '' where true;
