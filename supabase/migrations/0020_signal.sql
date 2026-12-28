-- Good Signal : nouveau jeu du store, en bêta (affiché « Bêta » par le store), sans classement.
-- Sa ligne dans games permet les sauvegardes, les avis et la mesure d'audience.
insert into public.games (id, name, status, sort_order)
values ('signal', 'Good Signal', 'jouable', 5)
on conflict (id) do update set name = excluded.name, status = excluded.status;
