-- Good Signal : classement.
-- Score = objets déterrés (634 au plus) × 1000 + trouvailles bonus (12 au plus) × 10 + lieux fouillés (1 à 4).
-- Calculé ici depuis la sauvegarde : liste « slh-lieux2 » de chaque lieu (n0 à n3), sans se fier au total envoyé par le jeu.
create or replace function private.signal_score(d jsonb)
returns numeric
language plpgsql
immutable
set search_path = ''
as $$
declare
  maxi constant int[] := array[184, 147, 160, 143];
  t text; l jsonb; o int; b int;
  objets int := 0; bonus int := 0; lieux int := 0;
begin
  for i in 0..3 loop
    t := d->('n' || i)->'k'->>'slh-lieux2';
    continue when t is null or length(t) > 20000;
    begin
      l := t::jsonb;
    exception when others then
      continue;
    end;
    continue when jsonb_typeof(l) <> 'array';
    select count(distinct x) filter (where x ~ '^[a-z]+[0-9]+$' and x !~ '^(art|bte|fin)'),
           count(distinct x) filter (where x ~ '^art[0-2]$')
      into o, b from jsonb_array_elements_text(l) as e(x);
    objets := objets + least(o, maxi[i + 1]);
    bonus := bonus + b;
    if o > 0 then lieux := lieux + 1; end if;
  end loop;
  if objets = 0 then return null; end if;
  return objets * 1000 + bonus * 10 + lieux;
end;
$$;
revoke execute on function private.signal_score(jsonb) from public, anon, authenticated;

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
    when 'signal' then private.signal_score(d)
    else null
  end;
  -- Good Signal : on garde le record, même si le joueur recommence une partie
  if new.game_id = 'signal' then
    sc := greatest(sc, (select s.score from public.scores s where s.user_id = new.user_id and s.game_id = 'signal'));
  end if;
  if sc is not null and (sc <= 0 or (new.game_id = 'ntd' and sc > 100000000) or (new.game_id = 'slime' and sc > 100000)
     or (new.game_id = 'ponton' and (sc < 1000000000 or sc >= 6000000000))
     or (new.game_id = 'alchimiste' and sc >= 1000000000000)
     or (new.game_id = 'signal' and sc >= 635000)) then
    sc := null;
  end if;
  if sc is null then
    delete from public.scores where user_id = new.user_id and game_id = new.game_id;
    return new;
  end if;
  -- bond maximal crédible entre deux sauvegardes (ponton : plus de deux raretés d'un coup)
  jump_max := case new.game_id when 'ntd' then 5000 when 'slime' then 1500 when 'ponton' then 2100000000 when 'alchimiste' then 15000000000 when 'signal' then 150000 else null end;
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
select s.user_id, s.game_id, private.signal_score(s.data), s.updated_at
from public.saves s
where s.game_id = 'signal' and private.signal_score(s.data) > 0
  and not exists (select 1 from public.score_bans b where b.user_id = s.user_id and b.game_id = s.game_id)
on conflict (user_id, game_id) do update set score = excluded.score;
