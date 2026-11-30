-- Petit Ponton : le classement départage les joueurs au poids.
-- Score = (rareté + 1) × 1e9 + poids du plus gros poisson de cette rareté en grammes × 100 + n° de l'espèce.
-- Les anciens scores (≤ 600) sont recalculés par le jeu à la prochaine sauvegarde.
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
    else null
  end;
  if sc is not null and (sc <= 0 or (new.game_id = 'ntd' and sc > 100000000) or (new.game_id = 'slime' and sc > 100000)
     or (new.game_id = 'ponton' and (sc < 1000000000 or sc >= 6000000000))) then
    sc := null;
  end if;
  if sc is null then
    delete from public.scores where user_id = new.user_id and game_id = new.game_id;
    return new;
  end if;
  -- bond maximal crédible entre deux sauvegardes (ponton : plus de deux raretés d'un coup)
  jump_max := case new.game_id when 'ntd' then 5000 when 'slime' then 1500 when 'ponton' then 2100000000 else null end;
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

-- l'ancien score (format court) est retiré : il revient au nouveau format dès la prochaine sauvegarde du jeu
delete from public.scores where game_id = 'ponton' and score < 1000000000;
