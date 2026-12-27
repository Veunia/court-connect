CREATE OR REPLACE FUNCTION public.throttle_invites()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NOT public.consume_quota('invite', 30, 3600) THEN
    RAISE EXCEPTION 'Limite d''invitations atteinte. Réessaie dans une heure.';
  END IF;
  NEW.email := lower(trim(NEW.email));
  IF NEW.email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' THEN
    RAISE EXCEPTION 'Adresse email invalide.';
  END IF;
  RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION public.throttle_invites() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS space_invites_throttle ON public.space_invites;
CREATE TRIGGER space_invites_throttle
  BEFORE INSERT ON public.space_invites
  FOR EACH ROW EXECUTE FUNCTION public.throttle_invites();

DELETE FROM public.space_invites a
 USING public.space_invites b
 WHERE a.space_id = b.space_id AND lower(a.email) = lower(b.email) AND a.ctid > b.ctid;

CREATE UNIQUE INDEX IF NOT EXISTS space_invites_unique_email
  ON public.space_invites (space_id, lower(email));