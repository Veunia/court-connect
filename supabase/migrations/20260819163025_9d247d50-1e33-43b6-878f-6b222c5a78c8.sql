-- 1) Quotas atomiques : verrou par (utilisateur, type) avant le comptage.
CREATE OR REPLACE FUNCTION public.consume_quota(_kind text, _limit integer, _window_seconds integer)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_user uuid := auth.uid(); c integer;
BEGIN
  IF v_user IS NULL THEN RETURN false; END IF;
  IF _kind IS NULL OR length(_kind) > 40 THEN RETURN false; END IF;
  _limit := least(greatest(coalesce(_limit, 1), 1), 10000);
  _window_seconds := least(greatest(coalesce(_window_seconds, 60), 1), 86400);
  PERFORM pg_advisory_xact_lock(hashtextextended(v_user::text || ':' || _kind, 0));
  DELETE FROM public.rate_events WHERE created_at < now() - interval '7 days';
  SELECT count(*) INTO c FROM public.rate_events
   WHERE user_id = v_user AND kind = _kind
     AND created_at > now() - make_interval(secs => _window_seconds);
  IF c >= _limit THEN RETURN false; END IF;
  INSERT INTO public.rate_events (user_id, kind) VALUES (v_user, _kind);
  RETURN true;
END $$;

-- 2) Adhésion par code : même sérialisation du compteur d'échecs.
CREATE OR REPLACE FUNCTION public.join_space_by_code(_code text)
RETURNS spaces LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE s public.spaces; v_user uuid := auth.uid(); v_fails integer;
BEGIN
  IF v_user IS NULL THEN RAISE EXCEPTION 'Non connecté'; END IF;
  IF NOT public.email_confirmed() THEN RAISE EXCEPTION 'Confirme ton email avant de rejoindre un espace.'; END IF;

  PERFORM pg_advisory_xact_lock(hashtextextended(v_user::text || ':join_code', 0));

  SELECT count(*) INTO v_fails FROM public.rate_events
   WHERE user_id = v_user AND kind = 'join_code' AND NOT success
     AND created_at > now() - interval '10 minutes';
  IF v_fails >= 5 THEN
    RAISE EXCEPTION 'Trop de tentatives. Réessaie dans quelques minutes.';
  END IF;

  SELECT * INTO s FROM public.spaces
   WHERE upper(replace(invite_code, '-', '')) = upper(replace(coalesce(_code, ''), '-', ''));

  IF s.id IS NULL OR NOT s.invite_code_active THEN
    INSERT INTO public.rate_events (user_id, kind, success) VALUES (v_user, 'join_code', false);
    RAISE EXCEPTION 'Code invalide ou expiré.';
  END IF;

  INSERT INTO public.rate_events (user_id, kind, success) VALUES (v_user, 'join_code', true);
  INSERT INTO public.space_members (space_id, user_id, role)
  VALUES (s.id, v_user, 'member') ON CONFLICT DO NOTHING;
  DELETE FROM public.space_invites WHERE space_id = s.id AND lower(email) IN (
    SELECT lower(email) FROM auth.users WHERE id = v_user
  );
  RETURN s;
END $$;

-- 3) Suppression de compte : promotion déterministe puis transfert puis retrait.
CREATE OR REPLACE FUNCTION public.purge_my_account_data()
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_user uuid := auth.uid();
  v_email text;
  s record;
  sp record;
  v_new_owner uuid;
  v_transferred integer := 0;
  v_cancelled integer := 0;
  v_promoted integer := 0;
BEGIN
  IF v_user IS NULL THEN RAISE EXCEPTION 'Non connecté'; END IF;
  SELECT lower(email) INTO v_email FROM auth.users WHERE id = v_user;

  -- a) Espaces où l'appelant est seul admin mais pas seul membre : promouvoir le
  -- membre le plus ancien (id en second critère pour un choix déterministe).
  FOR sp IN
    SELECT m.space_id
      FROM public.space_members m
     WHERE m.user_id = v_user AND m.role = 'admin'
       AND (SELECT count(*) FROM public.space_members x WHERE x.space_id = m.space_id AND x.role = 'admin') = 1
       AND (SELECT count(*) FROM public.space_members x WHERE x.space_id = m.space_id) > 1
     ORDER BY m.space_id
  LOOP
    UPDATE public.space_members
       SET role = 'admin'
     WHERE id = (SELECT x.id FROM public.space_members x
                  WHERE x.space_id = sp.space_id AND x.user_id <> v_user
                  ORDER BY x.created_at ASC, x.id ASC LIMIT 1);
    v_promoted := v_promoted + 1;
  END LOOP;

  -- b) Sessions organisées : transfert vers un autre admin, sinon suppression.
  FOR s IN SELECT id, space_id FROM public.game_sessions WHERE organizer_id = v_user ORDER BY id LOOP
    SELECT m.user_id INTO v_new_owner
      FROM public.space_members m
     WHERE m.space_id = s.space_id AND m.role = 'admin' AND m.user_id <> v_user
     ORDER BY m.created_at ASC, m.id ASC LIMIT 1;
    IF v_new_owner IS NOT NULL THEN
      UPDATE public.game_sessions SET organizer_id = v_new_owner WHERE id = s.id;
      v_transferred := v_transferred + 1;
    ELSE
      DELETE FROM public.game_sessions WHERE id = s.id;
      v_cancelled := v_cancelled + 1;
    END IF;
    v_new_owner := NULL;
  END LOOP;

  DELETE FROM public.session_signups WHERE user_id = v_user;
  DELETE FROM public.session_waitlist WHERE user_id = v_user;
  IF v_email IS NOT NULL THEN
    DELETE FROM public.space_invites WHERE lower(email) = v_email;
  END IF;
  DELETE FROM public.space_invites WHERE invited_by = v_user;

  -- c) Espaces dont l'appelant est le seul membre : suppression (sessions en cascade).
  DELETE FROM public.spaces sp2
   WHERE EXISTS (SELECT 1 FROM public.space_members m WHERE m.space_id = sp2.id AND m.user_id = v_user)
     AND (SELECT count(*) FROM public.space_members m WHERE m.space_id = sp2.id) = 1;

  -- d) Enfin les adhésions : le garde-fou dernier admin reste actif ailleurs.
  DELETE FROM public.space_members WHERE user_id = v_user;
  DELETE FROM public.rate_events WHERE user_id = v_user;
  DELETE FROM public.profiles WHERE id = v_user;

  RETURN jsonb_build_object(
    'transferred', v_transferred,
    'deleted_sessions', v_cancelled,
    'promoted_admins', v_promoted
  );
END $$;