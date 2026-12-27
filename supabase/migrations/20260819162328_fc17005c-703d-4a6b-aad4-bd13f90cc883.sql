-- P0 — La purge de compte ne doit pas être bloquée par le garde-fou "dernier admin" :
-- on promeut le plus ancien membre restant avant de retirer l'appelant.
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

  -- Espaces où l'appelant est le seul admin mais pas le seul membre :
  -- le plus ancien membre restant devient administrateur.
  FOR sp IN
    SELECT m.space_id
      FROM public.space_members m
     WHERE m.user_id = v_user AND m.role = 'admin'
       AND (SELECT count(*) FROM public.space_members x WHERE x.space_id = m.space_id AND x.role = 'admin') = 1
       AND (SELECT count(*) FROM public.space_members x WHERE x.space_id = m.space_id) > 1
  LOOP
    UPDATE public.space_members
       SET role = 'admin'
     WHERE id = (SELECT x.id FROM public.space_members x
                  WHERE x.space_id = sp.space_id AND x.user_id <> v_user
                  ORDER BY x.created_at ASC LIMIT 1);
    v_promoted := v_promoted + 1;
  END LOOP;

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
  DELETE FROM public.spaces sp2
   WHERE EXISTS (SELECT 1 FROM public.space_members m WHERE m.space_id = sp2.id AND m.user_id = v_user)
     AND (SELECT count(*) FROM public.space_members m WHERE m.space_id = sp2.id) = 1;
  DELETE FROM public.space_members WHERE user_id = v_user;
  DELETE FROM public.rate_events WHERE user_id = v_user;
  DELETE FROM public.profiles WHERE id = v_user;

  RETURN jsonb_build_object(
    'transferred', v_transferred,
    'deleted_sessions', v_cancelled,
    'promoted_admins', v_promoted
  );
END $$;
REVOKE ALL ON FUNCTION public.purge_my_account_data() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.purge_my_account_data() TO authenticated;