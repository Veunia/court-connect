-- Rattrape les changements faits sur la base en ligne après le 15 septembre 2026, hors de ce
-- dossier (drizzle/migrations 0000 et 0001 côté Lovable, et le bucket « avatars »).
-- Définitions copiées de la base en ligne le 27 décembre 2026 : aucune n'est supposée.
--
-- Sans effet là où ces changements existent déjà : tout le bloc 1 est ignoré si
-- get_space_invite_code() est présente, et le bucket n'est jamais modifié.
--
-- Volontairement absent : la base en ligne retire aussi aux membres la lecture de
-- spaces.invite_code (drizzle 0003). Le code de ce dépôt lit encore cette colonne
-- (SPACE_COLUMNS, src/lib/spaces.ts) ; l'appliquer ici casserait la page des clubs.
-- À ajouter quand le code récent de Lovable sera dans ce dépôt.

-- 1) Fonctions
DO $do$
BEGIN
IF to_regprocedure('public.get_space_invite_code(uuid)') IS NOT NULL THEN
  RETURN;
END IF;

CREATE SCHEMA IF NOT EXISTS extensions;
CREATE EXTENSION IF NOT EXISTS pgcrypto WITH SCHEMA extensions;

CREATE OR REPLACE FUNCTION public.generate_invite_code()
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
DECLARE alphabet text := 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789'; code text; b bytea; i int;
BEGIN
  LOOP
    b := extensions.gen_random_bytes(10);
    code := '';
    FOR i IN 0..9 LOOP
      code := code || substr(alphabet, 1 + (get_byte(b, i) % 32), 1);
    END LOOP;
    EXIT WHEN NOT EXISTS (SELECT 1 FROM public.spaces WHERE invite_code = code);
  END LOOP;
  RETURN code;
END $function$;

CREATE OR REPLACE FUNCTION public.get_space_invite_code(_space uuid)
 RETURNS text
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE v_code text;
BEGIN
  IF auth.uid() IS NULL OR NOT public.is_space_admin(_space, auth.uid()) THEN
    RAISE EXCEPTION 'Réservé aux admins';
  END IF;
  SELECT invite_code INTO v_code FROM public.spaces WHERE id = _space;
  RETURN v_code;
END $function$;

CREATE OR REPLACE FUNCTION public.join_space_by_code_safe(_code text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE s public.spaces; v_user uuid := auth.uid(); v_fails integer;
BEGIN
  IF v_user IS NULL THEN RETURN jsonb_build_object('status', 'unauthenticated'); END IF;
  IF NOT public.email_confirmed() THEN RETURN jsonb_build_object('status', 'email_unconfirmed'); END IF;

  PERFORM pg_advisory_xact_lock(hashtextextended(v_user::text || ':join_code', 0));

  SELECT count(*) INTO v_fails FROM public.rate_events
   WHERE user_id = v_user AND kind = 'join_code' AND NOT success
     AND created_at > now() - interval '10 minutes';
  IF v_fails >= 5 THEN RETURN jsonb_build_object('status', 'rate_limited'); END IF;

  SELECT * INTO s FROM public.spaces
   WHERE upper(replace(invite_code, '-', '')) = upper(replace(coalesce(_code, ''), '-', ''));

  IF s.id IS NULL OR NOT s.invite_code_active THEN
    INSERT INTO public.rate_events (user_id, kind, success) VALUES (v_user, 'join_code', false);
    RETURN jsonb_build_object('status', 'invalid_code');
  END IF;

  INSERT INTO public.rate_events (user_id, kind, success) VALUES (v_user, 'join_code', true);
  INSERT INTO public.space_members (space_id, user_id, role)
  VALUES (s.id, v_user, 'member') ON CONFLICT DO NOTHING;
  DELETE FROM public.space_invites WHERE space_id = s.id AND lower(email) IN (
    SELECT lower(email) FROM auth.users WHERE id = v_user
  );
  RETURN jsonb_build_object('status', 'joined', 'space', to_jsonb(s) - 'invite_code');
END $function$;

CREATE OR REPLACE FUNCTION public.accept_pending_invites()
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE v_email text; n integer := 0;
BEGIN
  IF auth.uid() IS NULL THEN RETURN 0; END IF;
  SELECT lower(email) INTO v_email FROM auth.users WHERE id = auth.uid();
  IF v_email IS NULL THEN RETURN 0; END IF;
  INSERT INTO public.space_members (space_id, user_id, role)
    SELECT space_id, auth.uid(), 'member' FROM public.space_invites
     WHERE lower(email) = v_email AND expires_at > now()
    ON CONFLICT DO NOTHING;
  DELETE FROM public.space_invites WHERE lower(email) = v_email;
  GET DIAGNOSTICS n = ROW_COUNT;
  RETURN n;
END $function$;

CREATE OR REPLACE FUNCTION public.consume_quota(_kind text, _limit integer, _window_seconds integer)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE v_user uuid := auth.uid(); c integer;
BEGIN
  IF v_user IS NULL THEN RETURN false; END IF;
  IF _kind IS NULL OR length(_kind) > 40 THEN RETURN false; END IF;
  _limit := least(greatest(coalesce(_limit, 1), 1), 10000);
  _window_seconds := least(greatest(coalesce(_window_seconds, 60), 1), 86400);
  PERFORM pg_advisory_xact_lock(hashtextextended(v_user::text || ':' || _kind, 0));
  DELETE FROM public.rate_events
   WHERE user_id = v_user AND created_at < now() - interval '7 days';
  SELECT count(*) INTO c FROM public.rate_events
   WHERE user_id = v_user AND kind = _kind
     AND created_at > now() - make_interval(secs => _window_seconds);
  IF c >= _limit THEN RETURN false; END IF;
  INSERT INTO public.rate_events (user_id, kind) VALUES (v_user, _kind);
  RETURN true;
END $function$;

REVOKE ALL ON FUNCTION public.generate_invite_code() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.get_space_invite_code(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_space_invite_code(uuid) TO authenticated, service_role;
END
$do$;

-- 2) Bucket des photos de profil : les politiques existent (20260816174347), pas le bucket.
INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
VALUES ('avatars', 'avatars', false, 5242880, ARRAY['image/jpeg', 'image/png', 'image/webp'])
ON CONFLICT (id) DO NOTHING;
