-- P0 — Avatars stockés par chemin + suppression de compte.

-- 1) Avatars : on stocke un chemin d'objet, plus une URL signée 10 ans.
ALTER TABLE public.profiles DROP COLUMN IF EXISTS avatar_url;
ALTER TABLE public.profiles ADD COLUMN IF NOT EXISTS avatar_path text;
GRANT SELECT (avatar_path), INSERT (avatar_path), UPDATE (avatar_path) ON public.profiles TO authenticated;

-- Un joueur ne peut référencer qu'un fichier de son propre dossier.
CREATE OR REPLACE FUNCTION public.check_avatar_path()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NEW.avatar_path IS NOT NULL
     AND NEW.avatar_path NOT LIKE (NEW.id::text || '/%') THEN
    RAISE EXCEPTION 'Chemin d''avatar invalide';
  END IF;
  RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION public.check_avatar_path() FROM PUBLIC, anon, authenticated;
DROP TRIGGER IF EXISTS profiles_check_avatar_path ON public.profiles;
CREATE TRIGGER profiles_check_avatar_path
  BEFORE INSERT OR UPDATE OF avatar_path ON public.profiles
  FOR EACH ROW EXECUTE FUNCTION public.check_avatar_path();

-- 2) Suppression de compte : purge des données métier de l'appelant.
-- Les sessions organisées sont transférées à un autre administrateur de
-- l'espace si possible, sinon supprimées (les inscriptions suivent en cascade).
CREATE OR REPLACE FUNCTION public.purge_my_account_data()
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_user uuid := auth.uid();
  v_email text;
  s record;
  v_new_owner uuid;
  v_transferred integer := 0;
  v_cancelled integer := 0;
BEGIN
  IF v_user IS NULL THEN RAISE EXCEPTION 'Non connecté'; END IF;
  SELECT lower(email) INTO v_email FROM auth.users WHERE id = v_user;

  FOR s IN SELECT id, space_id FROM public.game_sessions WHERE organizer_id = v_user LOOP
    SELECT m.user_id INTO v_new_owner
      FROM public.space_members m
     WHERE m.space_id = s.space_id AND m.role = 'admin' AND m.user_id <> v_user
     ORDER BY m.created_at ASC LIMIT 1;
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
  -- Espaces dont l'appelant est le seul membre : ils disparaissent avec lui.
  DELETE FROM public.spaces sp
   WHERE EXISTS (SELECT 1 FROM public.space_members m WHERE m.space_id = sp.id AND m.user_id = v_user)
     AND (SELECT count(*) FROM public.space_members m WHERE m.space_id = sp.id) = 1;
  DELETE FROM public.space_members WHERE user_id = v_user;
  DELETE FROM public.rate_events WHERE user_id = v_user;
  DELETE FROM public.profiles WHERE id = v_user;

  RETURN jsonb_build_object('transferred', v_transferred, 'deleted_sessions', v_cancelled);
END $$;
REVOKE ALL ON FUNCTION public.purge_my_account_data() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.purge_my_account_data() TO authenticated;

-- 3) Export des données personnelles de l'appelant (RGPD).
CREATE OR REPLACE FUNCTION public.export_my_data()
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_user uuid := auth.uid(); v_email text;
BEGIN
  IF v_user IS NULL THEN RAISE EXCEPTION 'Non connecté'; END IF;
  SELECT email INTO v_email FROM auth.users WHERE id = v_user;
  RETURN jsonb_build_object(
    'exported_at', now(),
    'account', jsonb_build_object('id', v_user, 'email', v_email),
    'profile', (SELECT to_jsonb(p) - 'email' FROM public.profiles p WHERE p.id = v_user),
    'spaces', COALESCE((SELECT jsonb_agg(jsonb_build_object('name', sp.name, 'role', m.role, 'joined_at', m.created_at))
                          FROM public.space_members m JOIN public.spaces sp ON sp.id = m.space_id
                         WHERE m.user_id = v_user), '[]'::jsonb),
    'organized_sessions', COALESCE((SELECT jsonb_agg(to_jsonb(g)) FROM public.game_sessions g
                                     WHERE g.organizer_id = v_user), '[]'::jsonb),
    'signups', COALESCE((SELECT jsonb_agg(jsonb_build_object('session_id', ss.session_id, 'created_at', ss.created_at))
                           FROM public.session_signups ss WHERE ss.user_id = v_user), '[]'::jsonb),
    'waitlist', COALESCE((SELECT jsonb_agg(jsonb_build_object('session_id', sw.session_id, 'created_at', sw.created_at))
                           FROM public.session_waitlist sw WHERE sw.user_id = v_user), '[]'::jsonb)
  );
END $$;
REVOKE ALL ON FUNCTION public.export_my_data() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.export_my_data() TO authenticated;