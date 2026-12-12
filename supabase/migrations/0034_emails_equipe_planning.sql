-- =====================================================================
-- 0034 · E-mails à l'équipe : seulement quand son planning est publié ou modifié
--
-- Choix du gérant : l'équipe ne reçoit plus d'e-mail de l'appli, sauf le récapitulatif de son
-- planning (publié ou modifié, send_shift_notices). Plus de rappel des tâches la veille ni d'avis
-- de bulletin de paie : chacun les retrouve dans l'appli (Aujourd'hui, Mon compte).
-- La règle vit dans _email_queue, par où passent tous les e-mails : une adresse de l'équipe
-- (fiche dans profiles, sauf le gérant) n'y reçoit que le planning. Restent permis : une
-- réservation faite comme client, et les alertes envoyées à l'adresse choisie par le gérant.
-- Le gérant, la comptable et les clients reçoivent leurs e-mails comme avant.
-- Les e-mails de connexion (créer son compte, mot de passe oublié) ne passent pas par ici :
-- ils partent de Supabase et restent nécessaires.
-- =====================================================================
begin;

do $$ begin
  if to_regprocedure('public._email_html(text, text, text)') is null
     or to_regprocedure('public.send_shift_notices(timestamp with time zone)') is null then
    raise exception 'Il manque une mise à jour plus ancienne. Exécute d''abord la 0027, puis relance celle-ci (0034).';
  end if;
end $$;

-- Même rôle que dans la 0022 ; en plus, la règle de l'équipe.
create or replace function public._email_queue(p_kind text, p_to text, p_subject text, p_body text) returns boolean
language plpgsql security definer set search_path = '' as $$
declare
  s     public.email_settings;
  v_id  bigint;
  v_key text;
  v_req bigint;
  v_err text := '';
  v_sub text := left(regexp_replace(coalesce(p_subject, ''), '[\r\n]+', ' ', 'g'), 200);
  v_txt text := public._email_text(p_body);
begin
  select * into s from public.email_settings;
  if not s.enabled or s.sender_email = '' then return false; end if;
  if coalesce(p_to, '') !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then return false; end if;

  -- 0034 : un membre de l'équipe (sauf le gérant) ne reçoit que les e-mails de son planning.
  -- Restent permis à son adresse : une réservation qu'il a faite comme client, et les alertes
  -- envoyées à l'adresse que le gérant a choisie pour les recevoir.
  if p_kind <> 'planning'
     and p_kind not in ('reservation', 'annulation') and p_kind not like 'client\_%'
     and lower(btrim(p_to)) <> lower(btrim(coalesce(s.notify_email, '')))
     and exists (select 1 from public.profiles pr
                 where lower(btrim(pr.email)) = lower(btrim(p_to)) and pr.role <> 'gerant') then
    return false;
  end if;

  delete from public.email_outbox where created_at < now() - interval '60 days';
  insert into public.email_outbox (kind, to_email, subject, body)
    values (p_kind, lower(p_to), v_sub, v_txt)
    returning id into v_id;

  if (select count(*) from public.email_outbox where created_at > now() - interval '24 hours') > 250 then
    v_err := 'Plafond de 250 e-mails par jour atteint.';
  elsif to_regprocedure('net.http_post(text, jsonb, jsonb, jsonb, integer)') is null then
    v_err := 'L''extension pg_net n''est pas activée dans Supabase.';
  elsif to_regclass('vault.decrypted_secrets') is null then
    v_err := 'Le coffre (Vault) n''est pas activé dans Supabase.';
  else
    begin
      execute 'select decrypted_secret from vault.decrypted_secrets where name = $1 limit 1' into v_key using 'brevo_api_key';
      if coalesce(btrim(v_key), '') = '' then
        v_err := 'La clé de Brevo n''est pas dans le coffre de Supabase (nom attendu : brevo_api_key).';
      else
        execute 'select net.http_post(url := $1, body := $2, headers := $3, timeout_milliseconds := 10000)' into v_req
          using 'https://api.brevo.com/v3/smtp/email',
                jsonb_build_object(
                  'sender', jsonb_build_object('name', s.sender_name, 'email', s.sender_email),
                  'to', jsonb_build_array(jsonb_build_object('email', lower(p_to))),
                  'subject', v_sub,
                  'textContent', v_txt,
                  'htmlContent', public._email_html(v_sub, p_body, s.app_url)),
                jsonb_build_object('api-key', btrim(v_key), 'Content-Type', 'application/json', 'Accept', 'application/json');
      end if;
    exception when others then
      v_err := left(sqlerrm, 300);
    end;
  end if;

  update public.email_outbox
    set status = case when v_err = '' then 'sent' else 'failed' end, request_id = v_req, error = v_err
    where id = v_id;
  return v_err = '';
exception when others then
  return false;
end $$;

-- ---------- Planning : l'e-mail dit « publié » ou « a changé », comme la notification ------
-- Comme en 0033 ; seul l'objet et la première phrase de l'e-mail changent : « Ton planning est
-- publié » quand il n'y a que des services ajoutés, sinon « Ton planning a changé ».
create or replace function public.send_shift_notices(p_now timestamptz default now()) returns int
language plpgsql security definer set search_path = '' as $$
declare
  m       public.email_settings;
  p       record;
  c       record;
  v_body  text;
  v_short text;
  v_n     int;
  v_add   int;
  v_sent  int := 0;
  v_push  int := 0;
begin
  select * into m from public.email_settings;
  for p in
    select pr.id, pr.first_name, pr.email, count(*) as n, max(sc.created_at) as last_at
    from public.shift_changes sc join public.profiles pr on pr.id = sc.profile_id
    where sc.emailed_at is null
    group by pr.id, pr.first_name, pr.email
    having max(sc.created_at) < p_now - interval '5 minutes'
  loop
    v_body := '';
    v_short := '';
    v_n := 0;
    v_add := 0;
    -- Un même service ajouté puis retiré (ou l'inverse) avant l'envoi ne compte pas ; sinon, seul le dernier état est dit.
    for c in
      select * from public.shift_changes c0 where c0.profile_id = p.id and c0.emailed_at is null and c0.ends_at > p_now
        and not (c0.kind in ('added', 'removed') and (
          exists (select 1 from public.shift_changes c1
                  where c1.profile_id = c0.profile_id and c1.emailed_at is null and c1.kind in ('added', 'removed')
                    and c1.starts_at = c0.starts_at and c1.ends_at = c0.ends_at and c1.id > c0.id)
          or (select count(*) filter (where c1.kind = 'added') - count(*) filter (where c1.kind = 'removed')
              from public.shift_changes c1
              where c1.profile_id = c0.profile_id and c1.emailed_at is null and c1.kind in ('added', 'removed')
                and c1.starts_at = c0.starts_at and c1.ends_at = c0.ends_at) = 0))
      order by c0.starts_at, c0.id
    loop
      v_n := v_n + 1;
      if c.kind = 'added' then v_add := v_add + 1; end if;
      if v_n <= 15 then
        v_body := v_body || E'\n' || case c.kind
          when 'added' then '+ Ajouté : ' || public._shift_label(c.starts_at, c.ends_at, c.area)
          when 'removed' then '– Retiré : ' || public._shift_label(c.starts_at, c.ends_at, c.area)
          else '~ Modifié : ' || public._shift_label(c.starts_at, c.ends_at, c.area)
               || ' (avant : ' || public._fr_time((c.old_starts_at at time zone 'Europe/Paris')::time) || ' – '
               || public._fr_time((c.old_ends_at at time zone 'Europe/Paris')::time)
               || case when coalesce(c.old_area, '') <> coalesce(c.area, '') and coalesce(c.old_area, '') <> '' then ', ' || c.old_area else '' end || ')'
          end;
      end if;
      if v_n <= 3 then
        v_short := v_short || case when v_n > 1 then E'\n' else '' end || case c.kind
          when 'added' then '+ ' when 'removed' then '– ' else '~ ' end || public._shift_label(c.starts_at, c.ends_at, c.area);
      end if;
    end loop;
    if v_n > 15 then v_body := v_body || E'\n… et ' || (v_n - 15) || ' autre(s) changement(s), à voir dans l''appli.'; end if;
    if v_n > 3 then v_short := v_short || E'\n… et ' || (v_n - 3) || ' autre' || case when v_n > 4 then 's' else '' end; end if;

    if v_n > 0 and m.enabled and m.notify_planning and coalesce(p.email, '') <> '' and public._email_queue('planning', p.email,
         case when v_add = v_n
              then 'Ton planning est publié (' || v_n || ' service' || case when v_n > 1 then 's' else '' end || ')'
              else 'Ton planning a changé (' || v_n || ' changement' || case when v_n > 1 then 's' else '' end || ')' end,
         'Bonjour ' || p.first_name || E',\n\n'
         || case when v_add = v_n then E'Ton planning à la Nuba est publié :\n' else E'Ton planning à la Nuba a changé :\n' end || v_body
         || E'\n\n[[Voir mon planning|' || m.app_url || '#/planning]]'
         || E'\n\n' || m.signature) then
      v_sent := v_sent + 1;
    end if;
    if v_n > 0 then
      v_push := v_push + public._push_queue(p.id, 'planning',
        case when v_add = v_n then 'Ton planning est publié' else 'Ton planning a changé' end,
        case when v_add = v_n then v_n || ' service' || case when v_n > 1 then 's' else '' end || E' :\n' else '' end || v_short,
        '#/planning');
    end if;
    update public.shift_changes set emailed_at = p_now where profile_id = p.id and emailed_at is null and created_at <= p.last_at;
  end loop;
  if v_push > 0 or exists (select 1 from public.push_outbox where sent_at is null and claimed_at is null) then
    perform public._push_kick();
  end if;
  -- Ménage : les changements vus et envoyés de plus de 60 jours, les notifications de plus de 30 jours.
  delete from public.shift_changes where created_at < p_now - interval '60 days';
  delete from public.push_outbox where created_at < p_now - interval '30 days';
  return v_sent;
end $$;

-- L'avis de bulletin de paie aux salariés ne part plus : la case disparaît des réglages.
update public.email_settings set notify_payslips = false where true;

commit;
