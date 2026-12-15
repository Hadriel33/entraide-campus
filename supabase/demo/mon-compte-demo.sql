-- ============================================================================
-- MON COMPTE DE DÉMO (15/12/2026) : tout ce que l'appli sait faire, visible depuis le compte de Hadriel.
-- À lancer dans l'éditeur SQL APRÈS rafraichir-demo.sql (les post-its de démo doivent être en ligne).
-- Ajoute, sans rien effacer, et relançable sans doublon :
--   3 post-its de Hadriel : un covoit, un post-it photo de groupe (avec Léa et Tom), une aide à la soutenance,
--   des demandes reçues (2 à accepter en direct) et envoyées (1 en attente),
--   des discussions avec messages, stickers et un post-it partagé, dont une discussion de groupe à 4,
--   le suivi façon colis à toutes les étapes (dont un « c'est livré » qui attend ton « Bien reçu »),
--   des avis donnés et reçus, des réactions, commentaires et @mentions, des soutiens, des favoris,
--   des messages dans les salons, et l'invitation au groupe de Chloé laissée en attente (« Je rejoins »).
-- Chaque action est jouée sous l'identité de son auteur : les règles de la base (RLS, triggers) s'appliquent.
-- Les photos ne peuvent pas venir d'un script (il faut un vrai fichier dans le stockage) : on les ajoute
-- depuis l'appli, sur ses propres post-its (Modifier > Photo).
-- Les données des comptes de démo s'effacent avec nettoyage-demo.sql ; les post-its de Hadriel restent.
-- ============================================================================

create or replace function pg_temp.id_de(p text) returns uuid language sql as
$$ select id from public.profils where pseudo = p $$;

create or replace function pg_temp.en_tant_que(u uuid) returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims', json_build_object('sub', u, 'role', 'authenticated')::text, true);
end $$;

create or replace function pg_temp.en_service() returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
end $$;

create or replace function pg_temp.annonce_de(auteur uuid, t text) returns uuid language sql as
$$ select id from public.annonces where auteur_id = auteur and titre = t order by cree_le desc limit 1 $$;

-- Un post-it publié et déjà relu (comme après la relecture de Colette), daté de quelques heures.
create or replace function pg_temp.publier(auteur uuid, p_type text, p_cat text, p_titre text, p_desc text,
                                           p_contrepartie text, p_quartier text, p_tram text, heures int)
returns uuid language plpgsql as $$
declare v uuid := pg_temp.annonce_de(auteur, p_titre);
begin
  if v is null then
    perform pg_temp.en_tant_que(auteur);
    insert into public.annonces (auteur_id, type, categorie, titre, description, contrepartie, quartier, tram)
    values (auteur, p_type, p_cat, p_titre, p_desc, p_contrepartie, p_quartier, p_tram) returning id into v;
  end if;
  perform pg_temp.en_service();
  update public.annonces set moderation = 'ok', cree_le = now() - make_interval(hours => heures)
  where id = v and (moderation is distinct from 'ok' or cree_le > now() - interval '1 hour');
  return v;
end $$;

-- Une demande de contact (ou celle qui existe déjà).
create or replace function pg_temp.demander(qui uuid, annonce uuid, mot text) returns uuid language plpgsql as $$
declare v uuid;
begin
  select id into v from public.demandes_contact where annonce_id = annonce and demandeur_id = qui order by cree_le desc limit 1;
  if v is null then
    perform pg_temp.en_tant_que(qui);
    insert into public.demandes_contact (annonce_id, destinataire_id, message)
    values (annonce, (select auteur_id from public.annonces where id = annonce), mot) returning id into v;
  end if;
  return v;
end $$;

create or replace function pg_temp.accepter(demande uuid, qui uuid) returns void language plpgsql as $$
begin
  if (select statut from public.demandes_contact where id = demande) = 'en_attente' then
    perform pg_temp.en_tant_que(qui);
    perform public.repondre_demande(demande, true);
  end if;
end $$;

-- Un message dans une discussion, daté « il y a N minutes » (un sticker = '[colette:code]').
create or replace function pg_temp.ecrire(demande uuid, qui uuid, texte text, minutes int, partage uuid default null)
returns void language plpgsql as $$
declare v uuid;
begin
  if exists (select 1 from public.messages where demande_id = demande and auteur_id = qui and contenu = texte) then
    return;
  end if;
  perform pg_temp.en_tant_que(qui);
  insert into public.messages (demande_id, contenu, annonce_id) values (demande, texte, partage) returning id into v;
  perform pg_temp.en_service();
  update public.messages set cree_le = now() - make_interval(mins => minutes) where id = v;
end $$;

create or replace function pg_temp.avancer(demande uuid, qui uuid, p_etape text, p_mot text) returns void language plpgsql as $$
declare ordre text[] := array['parti', 'en_cours', 'presque', 'livre', 'recu'];
begin
  if array_position(ordre, (select etape from public.suivis_entraide where demande_id = demande)) >= array_position(ordre, p_etape) then
    return; -- déjà à cette étape ou plus loin
  end if;
  perform pg_temp.en_tant_que(qui);
  perform public.avancer_entraide(demande, p_etape, p_mot);
exception when others then null; -- déjà à cette étape ou plus loin : on ne revient pas en arrière
end $$;

create or replace function pg_temp.commenter(qui uuid, p_type text, cible uuid, texte text) returns void language plpgsql as $$
begin
  if cible is null or exists (select 1 from public.commentaires where cible_id = cible and auteur_id = qui and contenu = texte) then
    return;
  end if;
  perform pg_temp.en_tant_que(qui);
  insert into public.commentaires (cible_type, cible_id, contenu) values (p_type, cible, texte);
exception when others then raise notice 'commentaire ignoré : %', sqlerrm;
end $$;

create or replace function pg_temp.reagir(qui uuid, p_type text, cible uuid, reaction text) returns void language plpgsql as $$
begin
  if cible is null or exists (select 1 from public.reactions where cible_id = cible and auteur_id = qui and type = reaction) then
    return;
  end if;
  perform pg_temp.en_tant_que(qui);
  insert into public.reactions (cible_type, cible_id, type) values (p_type, cible, reaction);
exception when others then raise notice 'réaction ignorée : %', sqlerrm;
end $$;

create or replace function pg_temp.salon(qui uuid, p_salon text, texte text, minutes int, partage uuid default null)
returns void language plpgsql as $$
declare v uuid;
begin
  if exists (select 1 from public.salon_messages where auteur_id = qui and contenu = texte) then
    return;
  end if;
  perform pg_temp.en_tant_que(qui);
  insert into public.salon_messages (salon, contenu, annonce_id) values (p_salon, texte, partage) returning id into v;
  perform pg_temp.en_service();
  update public.salon_messages set cree_le = now() - make_interval(mins => minutes) where id = v;
exception when others then raise notice 'message de salon ignoré (%) : %', p_salon, sqlerrm;
end $$;

do $moncompte$
declare
  moi uuid := (select id from auth.users where email like 'hadriel.die@%' limit 1);
  mon_pseudo text;
  a_data uuid; a_video uuid; a_code uuid;            -- mes post-its
  d_karim uuid; d_leo uuid; d_sam uuid; d_hugo uuid; -- demandes reçues
  e_sam uuid; e_maya uuid; e_jade uuid;              -- demandes envoyées
  v uuid; r record;
begin
  if moi is null then
    raise exception 'Compte de Hadriel introuvable (email hadriel.die@...) : connecte-toi une fois à l''appli, puis relance.';
  end if;
  if pg_temp.id_de('sam.photo') is null then
    raise exception 'Comptes de démo absents : lance d''abord campus-demo.sql puis campus-vivant.sql.';
  end if;
  select p.pseudo into mon_pseudo from public.profils p where p.id = moi;

  -- Mes entraides apparaissent dans le fil du campus (réglage que chacun peut changer dans Réglages),
  -- comme celles de mes partenaires de démo.
  update public.profils set fil_public = true where id = moi or pseudo in ('sam.photo', 'maya.da', 'karim.python', 'leo.photo');

  -- 1. Mes 3 post-its ---------------------------------------------------------------------------
  a_data := pg_temp.publier(moi, 'propose', 'covoiturage', 'Covoit Bordeaux centre → campus le jeudi',
    'Trois places, départ 8 h devant l''arrêt Victoire. On partage l''essence, la playlist se vote.',
    'partage_frais', 'centre', 'B', 30);
  a_video := pg_temp.publier(moi, 'cherche', 'photo', 'Des photos du campus pour lancer notre appli',
    'On lance une appli d''entraide : il nous faut une dizaine de photos d''étudiants au campus, dans une ambiance naturelle.',
    'troc', 'victor_hugo', 'B', 54);
  a_code := pg_temp.publier(moi, 'propose', 'coup_de_main', 'Je t''aide à préparer ta soutenance',
    'Je te fais répéter ta présentation, chrono en main, et je te pose les questions du jury. Au campus ou en visio.',
    'gratuit', 'victor_hugo', 'B', 76);

  -- 2. Le post-it photo devient un post-it de groupe : Léa et Tom ont dit oui -----------------------
  begin
    for r in select pg_temp.id_de(x) as membre from unnest(array['lea.gala', 'tom.dev']) as x loop
      if not exists (select 1 from public.annonce_membres where annonce_id = a_video and membre_id = r.membre) then
        perform pg_temp.en_tant_que(moi);
        insert into public.annonce_membres (annonce_id, membre_id) values (a_video, r.membre);
      end if;
      perform pg_temp.en_tant_que(r.membre);
      update public.annonce_membres set statut = 'accepte' where annonce_id = a_video and membre_id = r.membre and statut = 'invite';
    end loop;
  exception when others then raise notice 'groupe : %', sqlerrm;
  end;

  -- 3. Demandes reçues ------------------------------------------------------------------------------
  -- Karim (covoit) : acceptée, discussion, le trajet est en cours.
  d_karim := pg_temp.demander(pg_temp.id_de('karim.python'), a_data,
    'Salut ! Je suis aux Chartrons, je peux te rejoindre à Victoire jeudi ?');
  perform pg_temp.accepter(d_karim, moi);
  perform pg_temp.ecrire(d_karim, pg_temp.id_de('karim.python'), 'Merci d''avoir accepté ! Je serai là à 7 h 55', 300);
  perform pg_temp.ecrire(d_karim, moi, 'Parfait, je t''attends devant la boulangerie', 290);
  perform pg_temp.ecrire(d_karim, pg_temp.id_de('karim.python'), 'Je ramène les croissants', 280);
  perform pg_temp.ecrire(d_karim, moi, '[colette:ok]', 275);
  perform pg_temp.avancer(d_karim, moi, 'parti', 'rendez-vous jeudi 8 h à Victoire');
  perform pg_temp.avancer(d_karim, moi, 'en_cours', 'on roule, arrivée 8 h 25');

  -- Léo (photos, post-it de groupe) : acceptée, discussion à 4, il a livré : à moi de dire « Bien reçu ».
  d_leo := pg_temp.demander(pg_temp.id_de('leo.photo'), a_video,
    'Je peux faire ça jeudi au campus, j''ai mon réflex et un réflecteur.');
  perform pg_temp.accepter(d_leo, moi);
  perform pg_temp.ecrire(d_leo, pg_temp.id_de('leo.photo'), 'Hello l''équipe ! Vous voulez quel style de photos ?', 1500);
  perform pg_temp.ecrire(d_leo, moi, 'Naturel : des étudiants, des post-its partout, du jaune', 1490);
  perform pg_temp.ecrire(d_leo, pg_temp.id_de('lea.gala'), 'Je peux ramener des copines de ma promo pour poser', 1480);
  perform pg_temp.ecrire(d_leo, pg_temp.id_de('tom.dev'), 'Et moi je montre l''appli sur mon téléphone dans le cadre', 1470);
  perform pg_temp.ecrire(d_leo, pg_temp.id_de('lea.gala'), '[colette:bravo]', 1465);
  perform pg_temp.ecrire(d_leo, pg_temp.id_de('leo.photo'), 'Regardez, je m''inspire de ce post-it pour les poses',
    1400, pg_temp.annonce_de(pg_temp.id_de('lina.modele'), 'Modèle dispo pour vos shootings mode ou portrait'));
  perform pg_temp.ecrire(d_leo, pg_temp.id_de('leo.photo'), 'Shooting fini, je retouche ce soir', 200);
  perform pg_temp.ecrire(d_leo, pg_temp.id_de('leo.photo'), 'C''est livré, la galerie est dans votre boîte !', 30);
  perform pg_temp.ecrire(d_leo, pg_temp.id_de('tom.dev'), '[colette:merci]', 20);
  perform pg_temp.avancer(d_leo, pg_temp.id_de('leo.photo'), 'parti', 'shooting jeudi au campus');
  perform pg_temp.avancer(d_leo, pg_temp.id_de('leo.photo'), 'en_cours', 'je retouche ce soir');
  perform pg_temp.avancer(d_leo, pg_temp.id_de('leo.photo'), 'livre', 'la galerie est dans votre boîte');

  -- Sam et Hugo : en attente, pour accepter ou refuser en direct.
  d_sam := pg_temp.demander(pg_temp.id_de('sam.photo'), a_code,
    'Ma soutenance est vendredi, tu peux me faire répéter jeudi ?');
  d_hugo := pg_temp.demander(pg_temp.id_de('hugo.data'), a_data,
    'Il te reste une place jeudi prochain ?');

  -- 4. Demandes envoyées ----------------------------------------------------------------------------
  -- Chez Sam (portraits) : acceptée, livrée, bien reçue, avis des deux côtés.
  v := pg_temp.annonce_de(pg_temp.id_de('sam.photo'), 'Portraits pro pour ton LinkedIn');
  if v is not null then
    e_sam := pg_temp.demander(moi, v, 'Salut Sam ! Il me faut un portrait pour mon profil avant la soutenance.');
    perform pg_temp.accepter(e_sam, pg_temp.id_de('sam.photo'));
    perform pg_temp.ecrire(e_sam, pg_temp.id_de('sam.photo'), 'Avec plaisir ! Mardi 13 h devant l''entrée ?', 4000);
    perform pg_temp.ecrire(e_sam, moi, 'Top, j''y serai', 3990);
    perform pg_temp.ecrire(e_sam, pg_temp.id_de('sam.photo'), '[colette:jarrive]', 3700);
    perform pg_temp.ecrire(e_sam, pg_temp.id_de('sam.photo'), 'Les 3 photos retouchées sont livrées', 2000);
    perform pg_temp.ecrire(e_sam, moi, 'Elles sont superbes, merci !', 1950);
    perform pg_temp.avancer(e_sam, pg_temp.id_de('sam.photo'), 'parti', 'mardi 13 h devant l''entrée');
    perform pg_temp.avancer(e_sam, pg_temp.id_de('sam.photo'), 'livre', 'les 3 photos sont livrées');
    begin
      perform pg_temp.en_tant_que(moi);
      perform public.confirmer_entraide(e_sam);
    exception when others then null; -- déjà confirmé
    end;
    begin
      if not exists (select 1 from public.avis where demande_id = e_sam and auteur_id = moi) then
        perform pg_temp.en_tant_que(moi);
        insert into public.avis (demande_id, cible_id, note, commentaire)
        values (e_sam, pg_temp.id_de('sam.photo'), 5, 'Photos superbes, livrées en deux jours. Je recommande !');
      end if;
      if not exists (select 1 from public.avis where demande_id = e_sam and auteur_id = pg_temp.id_de('sam.photo')) then
        perform pg_temp.en_tant_que(pg_temp.id_de('sam.photo'));
        insert into public.avis (demande_id, cible_id, note, commentaire)
        values (e_sam, moi, 5, 'Ponctuel, à l''aise devant l''objectif, un plaisir.');
      end if;
    exception when others then raise notice 'avis : %', sqlerrm;
    end;
  end if;

  -- Chez Maya (logo) : acceptée, presque fini.
  v := pg_temp.annonce_de(pg_temp.id_de('maya.da'), 'Je refais le logo de ton asso');
  if v is not null then
    e_maya := pg_temp.demander(moi, v, 'Hello Maya, tu pourrais retravailler le logo de notre appli ?');
    perform pg_temp.accepter(e_maya, pg_temp.id_de('maya.da'));
    perform pg_temp.ecrire(e_maya, pg_temp.id_de('maya.da'), 'Carrément ! Tu as des références ?', 900);
    perform pg_temp.ecrire(e_maya, moi, 'Un post-it, une punaise rouge, et du jaune', 880);
    perform pg_temp.ecrire(e_maya, pg_temp.id_de('maya.da'), '[colette:reflechit]', 870);
    perform pg_temp.avancer(e_maya, pg_temp.id_de('maya.da'), 'en_cours', 'trois pistes en cours');
    perform pg_temp.avancer(e_maya, pg_temp.id_de('maya.da'), 'presque', 'dernière retouche sur les couleurs');
  end if;

  -- Chez Jade (coloc) : en attente de sa réponse.
  v := pg_temp.annonce_de(pg_temp.id_de('jade.event'), 'Une chambre se libère à la Bastide');
  if v is not null then
    e_jade := pg_temp.demander(moi, v, 'Bonjour Jade, la chambre est toujours dispo pour janvier ?');
  end if;

  -- 5. Le groupe de Chloé : l'invitation reste en attente, pour cliquer « Je rejoins » en direct.
  begin
    v := pg_temp.annonce_de(pg_temp.id_de('chloe.uxui'), 'Photographe pour notre soirée d''asso');
    if v is not null and not exists (select 1 from public.annonce_membres where annonce_id = v and membre_id = moi) then
      perform pg_temp.en_tant_que(pg_temp.id_de('chloe.uxui'));
      insert into public.annonce_membres (annonce_id, membre_id) values (v, moi);
    end if;
  exception when others then raise notice 'invitation de Chloé : %', sqlerrm;
  end;

  -- 6. Commentaires, @mentions, réactions sur mes post-its, et les miens chez les autres ---------------
  perform pg_temp.commenter(pg_temp.id_de('emma.chef'), 'annonce', a_data, 'Trop bien, je cherchais justement pour jeudi');
  perform pg_temp.commenter(pg_temp.id_de('adam.web'), 'annonce', a_data, '@' || mon_pseudo || ' tu passes par la Victoire à quelle heure ?');
  perform pg_temp.commenter(pg_temp.id_de('clara.asso'), 'annonce', a_video, 'Le BDE en a besoin aussi, on peut se greffer ?');
  perform pg_temp.commenter(pg_temp.id_de('theo.react'), 'annonce', a_code, 'Je confirme, @' || mon_pseudo || ' m''a fait répéter la veille, ça m''a sauvé');
  perform pg_temp.commenter(moi, 'annonce', pg_temp.annonce_de(pg_temp.id_de('sam.photo'), 'Portraits pro pour ton LinkedIn'),
    'Validé, les photos sont top');
  perform pg_temp.commenter(moi, 'annonce', pg_temp.annonce_de(pg_temp.id_de('hugo.data'), 'Binôme pour le hackathon data du campus'),
    'Partant pour la partie data !');
  if e_sam is not null then
    perform pg_temp.commenter(pg_temp.id_de('lea.gala'), 'entraide', e_sam, 'Bravo à vous deux !');
    perform pg_temp.reagir(pg_temp.id_de('lea.gala'), 'entraide', e_sam, 'bravo');
    perform pg_temp.reagir(pg_temp.id_de('enzo.covoit'), 'entraide', e_sam, 'feu');
    perform pg_temp.reagir(pg_temp.id_de('maya.da'), 'entraide', e_sam, 'merci');
  end if;

  for r in
    select x.qui, x.cible, x.type from (values
      ('emma.chef', a_data, 'feu'), ('adam.web', a_data, 'bravo'), ('karim.python', a_data, 'merci'),
      ('oceane.brand', a_data, 'feu'), ('nina.style', a_video, 'mdr'), ('clara.asso', a_video, 'bravo'),
      ('raphael.ia', a_video, 'feu'), ('theo.react', a_code, 'merci'), ('enzo.covoit', a_code, 'bravo'),
      ('yanis.growth', a_code, 'feu'), ('julie.motion', a_video, 'merci'), ('hugo.data', a_data, 'bravo')
    ) as x(qui, cible, type)
  loop
    perform pg_temp.reagir(pg_temp.id_de(r.qui), 'annonce', r.cible, r.type);
  end loop;
  perform pg_temp.reagir(moi, 'annonce', pg_temp.annonce_de(pg_temp.id_de('louis.video'), 'Je prête mon Sony A7 III et deux optiques'), 'feu');
  perform pg_temp.reagir(moi, 'annonce', pg_temp.annonce_de(pg_temp.id_de('hugo.data'), 'Binôme pour le hackathon data du campus'), 'bravo');

  -- 7. Soutiens (« Je soutiens ») sur mon post-it de groupe, et les miens ; mes favoris --------------
  for r in select pg_temp.id_de(x) as qui from unnest(array['enzo.covoit', 'yanis.growth', 'oceane.brand', 'nina.style']) as x loop
    begin
      if r.qui is not null and not exists (select 1 from public.soutiens where annonce_id = a_video and auteur_id = r.qui) then
        perform pg_temp.en_tant_que(r.qui);
        insert into public.soutiens (annonce_id) values (a_video);
      end if;
    exception when others then raise notice 'soutien : %', sqlerrm;
    end;
  end loop;
  for r in select v2 as cible from (values
      (pg_temp.annonce_de(pg_temp.id_de('hugo.data'), 'Binôme pour le hackathon data du campus')),
      (pg_temp.annonce_de(pg_temp.id_de('lucas.nocode'), 'Besoin d''un trépied et d''un micro-cravate vendredi'))) as t(v2)
  loop
    begin
      if r.cible is not null and not exists (select 1 from public.soutiens where annonce_id = r.cible and auteur_id = moi) then
        perform pg_temp.en_tant_que(moi);
        insert into public.soutiens (annonce_id) values (r.cible);
      end if;
    exception when others then raise notice 'soutien : %', sqlerrm;
    end;
  end loop;
  perform pg_temp.en_tant_que(moi);
  insert into public.favoris (profil_id, annonce_id)
  select moi, x from unnest(array[
    pg_temp.annonce_de(pg_temp.id_de('louis.video'), 'Je prête mon Sony A7 III et deux optiques'),
    pg_temp.annonce_de(pg_temp.id_de('jade.event'), 'Une chambre se libère à la Bastide'),
    pg_temp.annonce_de(pg_temp.id_de('hugo.data'), 'Binôme pour le hackathon data du campus')]) as x
  where x is not null
  on conflict do nothing;

  -- 8. Les salons : général, campus de Bordeaux (avec mon post-it partagé), thème dev -----------------
  perform pg_temp.salon(moi, 'general', 'Post-it campus est en ligne : publiez vos post-its, Colette vous attend !', 240);
  perform pg_temp.salon(pg_temp.id_de('lea.gala'), 'general', 'Déjà trois entraides pour moi cette semaine, merci tout le monde', 200);
  perform pg_temp.salon(pg_temp.id_de('lea.gala'), 'campus:Bordeaux', 'On cherche des volontaires pour des photos du campus, qui est chaud ?', 120, a_video);
  perform pg_temp.salon(pg_temp.id_de('leo.photo'), 'campus:Bordeaux', 'Moi ! Je ramène mon réflex', 110);
  perform pg_temp.salon(moi, 'theme:dev', 'Quelqu''un a déjà branché Supabase avec Next.js 16 ?', 90);
  perform pg_temp.salon(pg_temp.id_de('theo.react'), 'theme:dev', '@' || mon_pseudo || ' oui, je t''explique jeudi au campus', 80);
  perform pg_temp.salon(pg_temp.id_de('maya.da'), 'theme:design', 'Je partage mes pistes de logo jeudi, venez voter', 60);

  perform set_config('request.jwt.claims', '', true);
  raise notice 'Compte de % prêt.', mon_pseudo;
end $moncompte$;

-- Ce que voit maintenant le compte de Hadriel.
select 'mes post-its' as quoi, count(*) as nombre from public.annonces
  where auteur_id = (select id from auth.users where email like 'hadriel.die@%' limit 1) and statut = 'publiee'
union all select 'demandes reçues en attente', count(*) from public.demandes_contact
  where destinataire_id = (select id from auth.users where email like 'hadriel.die@%' limit 1) and statut = 'en_attente'
union all select 'échanges acceptés', count(*) from public.demandes_contact d
  where d.statut = 'acceptee' and (select id from auth.users where email like 'hadriel.die@%' limit 1) in (d.demandeur_id, d.destinataire_id)
union all select 'messages dans mes discussions', count(*) from public.messages m join public.demandes_contact d on d.id = m.demande_id
  where (select id from auth.users where email like 'hadriel.die@%' limit 1) in (d.demandeur_id, d.destinataire_id)
union all select 'réactions reçues', count(*) from public.reactions r join public.annonces a on a.id = r.cible_id
  where a.auteur_id = (select id from auth.users where email like 'hadriel.die@%' limit 1)
union all select 'notifications', count(*) from public.notifications
  where destinataire_id = (select id from auth.users where email like 'hadriel.die@%' limit 1);
