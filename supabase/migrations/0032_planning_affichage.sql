-- 0032 · Planning : choisir qui apparaît sur le planning.
-- Une personne masquée n'a plus de ligne dans le planning (vue de la semaine, services du jour,
-- heures planifiées, « Qui est là aujourd'hui »). Ses services restent en base : ceux de l'onglet
-- « Planning équipe » continuent d'arriver, elle les voit sur son écran Aujourd'hui et reçoit
-- toujours les e-mails de changement. Rien n'est supprimé : on la réaffiche d'une touche.
-- Réglé par le gérant ou un responsable qui a la zone « planning », jamais avec un code PIN.

alter table public.profiles add column if not exists on_planning boolean not null default true;

create or replace function public.set_on_planning(p_id uuid, p_show boolean) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if not public.can('planning') then
    raise exception 'Seul le gérant ou un responsable du planning choisit qui apparaît sur le planning.' using errcode = '42501';
  end if;
  update public.profiles set on_planning = coalesce(p_show, true) where id = p_id;
  if not found then raise exception 'Personne introuvable.' using errcode = 'P0002'; end if;
end $$;

revoke all on function public.set_on_planning(uuid, boolean) from public, anon, authenticated;
grant execute on function public.set_on_planning(uuid, boolean) to authenticated;
