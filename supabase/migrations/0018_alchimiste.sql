-- Alchimiste, dés et cartes : nouveau jeu du store, en bêta (affiché « Bêta » par le store).
-- Pas de classement pendant la bêta : sync_score ignore les jeux qu'il ne connaît pas.
insert into public.games (id, name, status, sort_order)
values ('alchimiste', 'Alchimiste, dés et cartes', 'jouable', 4)
on conflict (id) do update set name = excluded.name, status = excluded.status;
