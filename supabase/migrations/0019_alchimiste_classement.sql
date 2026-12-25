-- Alchimiste, dés et cartes : classement.
-- Score = cercles terminés × 1e10 + recettes découvertes (63 au plus) × 1e8 + meilleure fusion (99 999 999 au plus).
-- Calculé ici depuis la sauvegarde : meta.asc, meta.found, meta.top (record gardé) et run.best (partie en cours).
create or replace function private.alchimiste_score(d jsonb)
returns numeric
language sql
immutable
set search_path = ''
as $$
  select case when n.recettes = 0 then null
    else n.cercles * 10000000000 + n.recettes * 100000000 + n.fusion end
  from (select
    case when jsonb_typeof(d->'meta'->'asc') = 'number' then least(99, greatest(0, floor((d->'meta'->>'asc')::numeric))) else 0 end as cercles,
    case when jsonb_typeof(d->'meta'->'found') = 'object' then least(63, (select count(*) from jsonb_object_keys(d->'meta'->'found'))) else 0 end as recettes,
    least(99999999, greatest(0,
      case when jsonb_typeof(d->'meta'->'top') = 'number' then floor((d->'meta'->>'top')::numeric) else 0 end,
      case when jsonb_typeof(d->'run'->'best') = 'number' then floor((d->'run'->>'best')::numeric) else 0 end)) as fusion
  ) n;
$$;
revoke execute on function private.alchimiste_score(jsonb) from public, anon, authenticated;

create or replace function private.sync_score()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  sc numeric;
  old_sc numeric;
  jump_max numeric;
  d jsonb;
begin
  if tg_op = 'DELETE' then
    delete from public.scores where user_id = old.user_id and game_id = old.game_id;
    return old;
  end if;
  -- joueur retiré de ce classement par l'admin
  if exists (select 1 from public.score_bans b where b.user_id = new.user_id and b.game_id = new.game_id) then
    delete from public.scores where user_id = new.user_id and game_id = new.game_id;
    return new;
  end if;
  d := new.data;
  sc := case new.game_id
    when 'ntd' then
      case when coalesce(d->'M'->>'test', '0') in ('1', 'true') then null
           when jsonb_typeof(d->'M'->'xp') = 'number' then floor((d->'M'->>'xp')::numeric)
           else null end
    when 'slime' then
      case when jsonb_typeof(d->'best') = 'number' then round((d->>'best')::numeric, 1) else null end
    when 'ponton' then
      case when jsonb_typeof(d->'rare') = 'number' then floor((d->>'rare')::numeric) else null end
    when 'alchimiste' then private.alchimiste_score(d)
    else null
  end;
  if sc is not null and (sc <= 0 or (new.game_id = 'ntd' and sc > 100000000) or (new.game_id = 'slime' and sc > 100000)
     or (new.game_id = 'ponton' and (sc < 1000000000 or sc >= 6000000000))
     or (new.game_id = 'alchimiste' and sc >= 1000000000000)) then
    sc := null;
  end if;
  if sc is null then
    delete from public.scores where user_id = new.user_id and game_id = new.game_id;
    return new;
  end if;
  -- bond maximal crédible entre deux sauvegardes (ponton : plus de deux raretés d'un coup)
  jump_max := case new.game_id when 'ntd' then 5000 when 'slime' then 1500 when 'ponton' then 2100000000 when 'alchimiste' then 15000000000 else null end;
  select s.score into old_sc from public.scores s where s.user_id = new.user_id and s.game_id = new.game_id;
  if jump_max is not null and old_sc is not null and sc - old_sc > jump_max
     and not exists (select 1 from public.admin_actions a where a.action = 'score_suspect'
                     and a.target = 'score:' || new.game_id || ':' || new.user_id and a.created_at > now() - interval '1 day') then
    insert into public.admin_actions (admin_id, action, target, details)
    values (null, 'score_suspect', 'score:' || new.game_id || ':' || new.user_id,
            jsonb_build_object('game', new.game_id, 'user', new.user_id, 'avant', old_sc, 'apres', sc));
  end if;
  insert into public.scores (user_id, game_id, score, updated_at)
  values (new.user_id, new.game_id, sc, now())
  on conflict (user_id, game_id) do update
    set score = excluded.score,
        updated_at = case when public.scores.score is distinct from excluded.score then now() else public.scores.updated_at end;
  return new;
end;
$$;
revoke execute on function private.sync_score() from public, anon, authenticated;

-- joueurs qui ont déjà une sauvegarde : entrée directe au classement
insert into public.scores (user_id, game_id, score, updated_at)
select s.user_id, s.game_id, private.alchimiste_score(s.data), s.updated_at
from public.saves s
where s.game_id = 'alchimiste' and private.alchimiste_score(s.data) > 0
  and not exists (select 1 from public.score_bans b where b.user_id = s.user_id and b.game_id = s.game_id)
on conflict (user_id, game_id) do update set score = excluded.score;
