-- P0 — Inscriptions atomiques, intégrité des membres, invitations et quotas.

-- 1) Email confirmé : garde-fou serveur réutilisable ------------------------
CREATE OR REPLACE FUNCTION public.email_confirmed()
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT EXISTS (
    SELECT 1 FROM auth.users u
    WHERE u.id = auth.uid() AND u.email_confirmed_at IS NOT NULL
  );
$$;
REVOKE ALL ON FUNCTION public.email_confirmed() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.email_confirmed() TO authenticated;

-- 2) Journal de limitation de débit (aucun accès direct au client) ---------
CREATE TABLE IF NOT EXISTS public.rate_events (
  id bigserial PRIMARY KEY,
  user_id uuid NOT NULL,
  kind text NOT NULL,
  success boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS rate_events_lookup ON public.rate_events (user_id, kind, created_at DESC);
GRANT ALL ON public.rate_events TO service_role;
GRANT USAGE, SELECT ON SEQUENCE public.rate_events_id_seq TO service_role;
ALTER TABLE public.rate_events ENABLE ROW LEVEL SECURITY;
-- Aucune politique : la table n'est lisible/écrivable que par les fonctions SECURITY DEFINER.

-- Consomme un quota pour l'utilisateur courant. false = quota dépassé.
CREATE OR REPLACE FUNCTION public.consume_quota(_kind text, _limit integer, _window_seconds integer)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_user uuid := auth.uid(); c integer;
BEGIN
  IF v_user IS NULL THEN RETURN false; END IF;
  IF _kind IS NULL OR length(_kind) > 40 THEN RETURN false; END IF;
  _limit := least(greatest(coalesce(_limit, 1), 1), 10000);
  _window_seconds := least(greatest(coalesce(_window_seconds, 60), 1), 86400);
  DELETE FROM public.rate_events WHERE created_at < now() - interval '7 days';
  SELECT count(*) INTO c FROM public.rate_events
   WHERE user_id = v_user AND kind = _kind
     AND created_at > now() - make_interval(secs => _window_seconds);
  IF c >= _limit THEN RETURN false; END IF;
  INSERT INTO public.rate_events (user_id, kind) VALUES (v_user, _kind);
  RETURN true;
END $$;
REVOKE ALL ON FUNCTION public.consume_quota(text, integer, integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.consume_quota(text, integer, integer) TO authenticated;

-- 3) Inscriptions et liste d'attente atomiques -----------------------------
-- Verrou transactionnel par session : impossible de dépasser max_players même
-- avec deux inscriptions simultanées.
CREATE OR REPLACE FUNCTION public.join_session(_session uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE s public.game_sessions; c integer; v_user uuid := auth.uid();
BEGIN
  IF v_user IS NULL THEN RETURN jsonb_build_object('status', 'unauthenticated'); END IF;
  IF NOT public.email_confirmed() THEN RETURN jsonb_build_object('status', 'email_unconfirmed'); END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended(_session::text, 0));
  SELECT * INTO s FROM public.game_sessions WHERE id = _session FOR UPDATE;
  IF s.id IS NULL THEN RETURN jsonb_build_object('status', 'not_found'); END IF;
  IF NOT public.is_space_member(s.space_id, v_user) THEN RETURN jsonb_build_object('status', 'forbidden'); END IF;
  IF s.status <> 'active' THEN RETURN jsonb_build_object('status', 'cancelled'); END IF;
  IF EXISTS (SELECT 1 FROM public.session_signups WHERE session_id = _session AND user_id = v_user) THEN
    SELECT count(*) INTO c FROM public.session_signups WHERE session_id = _session;
    RETURN jsonb_build_object('status', 'joined', 'count', c);
  END IF;
  SELECT count(*) INTO c FROM public.session_signups WHERE session_id = _session;
  IF c >= s.max_players THEN RETURN jsonb_build_object('status', 'full', 'count', c); END IF;
  INSERT INTO public.session_signups (session_id, user_id) VALUES (_session, v_user);
  DELETE FROM public.session_waitlist WHERE session_id = _session AND user_id = v_user;
  RETURN jsonb_build_object('status', 'joined', 'count', c + 1);
END $$;
REVOKE ALL ON FUNCTION public.join_session(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.join_session(uuid) TO authenticated;

CREATE OR REPLACE FUNCTION public.join_waitlist(_session uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE s public.game_sessions; c integer; v_user uuid := auth.uid(); v_pos integer;
BEGIN
  IF v_user IS NULL THEN RETURN jsonb_build_object('status', 'unauthenticated'); END IF;
  IF NOT public.email_confirmed() THEN RETURN jsonb_build_object('status', 'email_unconfirmed'); END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended(_session::text, 0));
  SELECT * INTO s FROM public.game_sessions WHERE id = _session FOR UPDATE;
  IF s.id IS NULL THEN RETURN jsonb_build_object('status', 'not_found'); END IF;
  IF NOT public.is_space_member(s.space_id, v_user) THEN RETURN jsonb_build_object('status', 'forbidden'); END IF;
  IF s.status <> 'active' THEN RETURN jsonb_build_object('status', 'cancelled'); END IF;
  IF EXISTS (SELECT 1 FROM public.session_signups WHERE session_id = _session AND user_id = v_user) THEN
    RETURN jsonb_build_object('status', 'already_signed_up');
  END IF;
  SELECT count(*) INTO c FROM public.session_signups WHERE session_id = _session;
  -- Une place est libre : inutile d'attendre.
  IF c < s.max_players THEN
    INSERT INTO public.session_signups (session_id, user_id) VALUES (_session, v_user);
    DELETE FROM public.session_waitlist WHERE session_id = _session AND user_id = v_user;
    RETURN jsonb_build_object('status', 'joined', 'count', c + 1);
  END IF;
  INSERT INTO public.session_waitlist (session_id, user_id) VALUES (_session, v_user)
    ON CONFLICT (session_id, user_id) DO NOTHING;
  SELECT count(*) INTO v_pos FROM public.session_waitlist w
   WHERE w.session_id = _session
     AND w.created_at <= (SELECT created_at FROM public.session_waitlist
                           WHERE session_id = _session AND user_id = v_user);
  RETURN jsonb_build_object('status', 'waitlisted', 'position', v_pos);
END $$;
REVOKE ALL ON FUNCTION public.join_waitlist(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.join_waitlist(uuid) TO authenticated;

-- Désinscription : libère la place et promeut le premier de la liste dans la
-- même transaction (via le trigger promote_from_waitlist, lui aussi verrouillé).
CREATE OR REPLACE FUNCTION public.leave_session(_session uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_user uuid := auth.uid();
BEGIN
  IF v_user IS NULL THEN RETURN jsonb_build_object('status', 'unauthenticated'); END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended(_session::text, 0));
  DELETE FROM public.session_signups WHERE session_id = _session AND user_id = v_user;
  DELETE FROM public.session_waitlist WHERE session_id = _session AND user_id = v_user;
  RETURN jsonb_build_object('status', 'left');
END $$;
REVOKE ALL ON FUNCTION public.leave_session(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.leave_session(uuid) TO authenticated;

CREATE OR REPLACE FUNCTION public.leave_waitlist(_session uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_user uuid := auth.uid();
BEGIN
  IF v_user IS NULL THEN RETURN jsonb_build_object('status', 'unauthenticated'); END IF;
  DELETE FROM public.session_waitlist WHERE session_id = _session AND user_id = v_user;
  RETURN jsonb_build_object('status', 'left');
END $$;
REVOKE ALL ON FUNCTION public.leave_waitlist(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.leave_waitlist(uuid) TO authenticated;

-- Promotion protégée contre les courses concurrentes.
CREATE OR REPLACE FUNCTION public.promote_from_waitlist()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE s public.game_sessions; c integer; v_user uuid;
BEGIN
  PERFORM pg_advisory_xact_lock(hashtextextended(OLD.session_id::text, 0));
  SELECT * INTO s FROM public.game_sessions WHERE id = OLD.session_id FOR UPDATE;
  IF s.id IS NULL OR s.status <> 'active' THEN RETURN OLD; END IF;
  SELECT count(*) INTO c FROM public.session_signups WHERE session_id = OLD.session_id;
  IF c >= s.max_players THEN RETURN OLD; END IF;
  SELECT user_id INTO v_user FROM public.session_waitlist
    WHERE session_id = OLD.session_id ORDER BY created_at ASC LIMIT 1;
  IF v_user IS NULL THEN RETURN OLD; END IF;
  DELETE FROM public.session_waitlist WHERE session_id = OLD.session_id AND user_id = v_user;
  INSERT INTO public.session_signups (session_id, user_id) VALUES (OLD.session_id, v_user)
    ON CONFLICT (session_id, user_id) DO NOTHING;
  RETURN OLD;
END $$;

-- Capacité : défense en profondeur pour toute écriture directe résiduelle.
CREATE OR REPLACE FUNCTION public.enforce_session_capacity()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE s public.game_sessions; c integer;
BEGIN
  PERFORM pg_advisory_xact_lock(hashtextextended(NEW.session_id::text, 0));
  SELECT * INTO s FROM public.game_sessions WHERE id = NEW.session_id FOR UPDATE;
  IF s.id IS NULL THEN RAISE EXCEPTION 'Session inconnue'; END IF;
  IF s.status <> 'active' THEN RAISE EXCEPTION 'Session annulée'; END IF;
  SELECT count(*) INTO c FROM public.session_signups WHERE session_id = NEW.session_id;
  IF c >= s.max_players THEN RAISE EXCEPTION 'Session complète'; END IF;
  RETURN NEW;
END $$;

-- Un joueur ne peut pas être inscrit et en attente en même temps.
CREATE OR REPLACE FUNCTION public.reject_waitlist_if_signed_up()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF EXISTS (SELECT 1 FROM public.session_signups
              WHERE session_id = NEW.session_id AND user_id = NEW.user_id) THEN
    RAISE EXCEPTION 'Déjà inscrit à cette session';
  END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS session_waitlist_not_signed_up ON public.session_waitlist;
CREATE TRIGGER session_waitlist_not_signed_up
  BEFORE INSERT ON public.session_waitlist
  FOR EACH ROW EXECUTE FUNCTION public.reject_waitlist_if_signed_up();

-- Les écritures passent désormais exclusivement par les RPC ci-dessus.
REVOKE INSERT ON public.session_signups FROM authenticated;
REVOKE INSERT ON public.session_waitlist FROM authenticated;

-- Écriture métier réservée aux comptes dont l'email est confirmé.
DROP POLICY IF EXISTS sessions_insert_space_member ON public.game_sessions;
CREATE POLICY sessions_insert_space_member ON public.game_sessions
  FOR INSERT TO authenticated
  WITH CHECK (auth.uid() = organizer_id
              AND public.is_space_member(space_id, auth.uid())
              AND public.email_confirmed());

-- 4) Intégrité des membres ------------------------------------------------
-- Départ d'un espace : nettoyage des inscriptions et attentes de cet espace.
CREATE OR REPLACE FUNCTION public.cleanup_member_signups()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  DELETE FROM public.session_signups ss
   USING public.game_sessions g
   WHERE ss.session_id = g.id AND g.space_id = OLD.space_id AND ss.user_id = OLD.user_id;
  DELETE FROM public.session_waitlist sw
   USING public.game_sessions g
   WHERE sw.session_id = g.id AND g.space_id = OLD.space_id AND sw.user_id = OLD.user_id;
  RETURN OLD;
END $$;
DROP TRIGGER IF EXISTS space_members_cleanup ON public.space_members;
CREATE TRIGGER space_members_cleanup
  AFTER DELETE ON public.space_members
  FOR EACH ROW EXECUTE FUNCTION public.cleanup_member_signups();

-- Le dernier admin d'un espace encore peuplé ne peut ni partir ni être rétrogradé.
CREATE OR REPLACE FUNCTION public.guard_last_admin()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_space uuid; v_admins integer; v_members integer; v_loses_admin boolean;
BEGIN
  IF TG_OP = 'DELETE' THEN
    v_space := OLD.space_id;
    v_loses_admin := OLD.role = 'admin';
  ELSE
    v_space := NEW.space_id;
    v_loses_admin := OLD.role = 'admin' AND NEW.role <> 'admin';
  END IF;
  IF NOT v_loses_admin THEN RETURN COALESCE(NEW, OLD); END IF;
  -- Espace en cours de suppression (cascade) : rien à protéger.
  IF NOT EXISTS (SELECT 1 FROM public.spaces WHERE id = v_space) THEN RETURN COALESCE(NEW, OLD); END IF;
  SELECT count(*) FILTER (WHERE role = 'admin'), count(*)
    INTO v_admins, v_members
    FROM public.space_members WHERE space_id = v_space;
  IF v_admins <= 1 AND v_members > 1 THEN
    RAISE EXCEPTION 'Nomme un autre administrateur avant de quitter cet espace.';
  END IF;
  RETURN COALESCE(NEW, OLD);
END $$;
DROP TRIGGER IF EXISTS space_members_guard_admin ON public.space_members;
CREATE TRIGGER space_members_guard_admin
  BEFORE DELETE OR UPDATE OF role ON public.space_members
  FOR EACH ROW EXECUTE FUNCTION public.guard_last_admin();

-- 5) Invitations ----------------------------------------------------------
-- Codes à 10 caractères, alphabet sans caractères ambigus.
CREATE OR REPLACE FUNCTION public.generate_invite_code()
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE alphabet text := 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789'; code text; i int;
BEGIN
  LOOP
    code := '';
    FOR i IN 1..10 LOOP
      code := code || substr(alphabet, 1 + floor(random() * length(alphabet))::int, 1);
    END LOOP;
    EXIT WHEN NOT EXISTS (SELECT 1 FROM public.spaces WHERE invite_code = code);
  END LOOP;
  RETURN code;
END $$;

ALTER TABLE public.space_invites
  ADD COLUMN IF NOT EXISTS expires_at timestamptz NOT NULL DEFAULT (now() + interval '30 days');

DROP POLICY IF EXISTS invites_select_admin_or_invitee ON public.space_invites;
CREATE POLICY invites_select_admin_or_invitee ON public.space_invites
  FOR SELECT TO authenticated
  USING (expires_at > now()
         AND (public.is_space_admin(space_id, auth.uid())
              OR lower(email) = lower(COALESCE(auth.jwt() ->> 'email', ''))));

-- Invitations expirées ignorées puis purgées.
CREATE OR REPLACE FUNCTION public.accept_pending_invites()
RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_email text; n integer := 0;
BEGIN
  IF auth.uid() IS NULL THEN RETURN 0; END IF;
  DELETE FROM public.space_invites WHERE expires_at <= now();
  SELECT lower(email) INTO v_email FROM auth.users WHERE id = auth.uid();
  IF v_email IS NULL THEN RETURN 0; END IF;
  INSERT INTO public.space_members (space_id, user_id, role)
    SELECT space_id, auth.uid(), 'member' FROM public.space_invites
     WHERE lower(email) = v_email AND expires_at > now()
    ON CONFLICT DO NOTHING;
  DELETE FROM public.space_invites WHERE lower(email) = v_email;
  GET DIAGNOSTICS n = ROW_COUNT;
  RETURN n;
END $$;

-- Adhésion par code : 5 échecs / 10 minutes par utilisateur, message générique.
CREATE OR REPLACE FUNCTION public.join_space_by_code(_code text)
RETURNS spaces LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE s public.spaces; v_user uuid := auth.uid(); v_fails integer;
BEGIN
  IF v_user IS NULL THEN RAISE EXCEPTION 'Non connecté'; END IF;
  IF NOT public.email_confirmed() THEN RAISE EXCEPTION 'Confirme ton email avant de rejoindre un espace.'; END IF;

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

-- Création d'espace : email confirmé requis.
CREATE OR REPLACE FUNCTION public.create_space(_name text, _description text)
RETURNS spaces LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE s public.spaces;
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Non connecté'; END IF;
  IF NOT public.email_confirmed() THEN RAISE EXCEPTION 'Confirme ton email avant de créer un espace.'; END IF;
  IF coalesce(trim(_name), '') = '' THEN RAISE EXCEPTION 'Nom requis'; END IF;
  INSERT INTO public.spaces (name, description, invite_code, created_by)
  VALUES (trim(_name), nullif(trim(coalesce(_description, '')), ''), public.generate_invite_code(), auth.uid())
  RETURNING * INTO s;
  RETURN s;
END $$;

-- 6) Index d'accès manquants ----------------------------------------------
CREATE INDEX IF NOT EXISTS space_members_user_idx ON public.space_members (user_id);
CREATE INDEX IF NOT EXISTS game_sessions_space_date_idx ON public.game_sessions (space_id, session_date, start_time);
CREATE INDEX IF NOT EXISTS session_signups_session_idx ON public.session_signups (session_id);
CREATE INDEX IF NOT EXISTS session_waitlist_session_idx ON public.session_waitlist (session_id, created_at);