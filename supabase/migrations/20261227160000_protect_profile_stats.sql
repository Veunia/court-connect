-- Un joueur ne peut plus modifier ses propres statistiques.
--
-- La politique profiles_update_own limite les écritures à sa propre ligne, mais
-- le GRANT portait sur toutes les colonnes : matches_played et cancellations
-- étaient donc modifiables via l'API. On n'accorde plus que les colonnes que
-- l'application écrit (upsertProfile), à l'insertion comme à la mise à jour.
--
-- Les autres écritures continuent de fonctionner : service_role garde tous ses
-- droits, les fonctions SECURITY DEFINER s'exécutent avec ceux de leur
-- propriétaire, et le trigger profiles_touch peut toujours fixer updated_at.

-- Retirer le droit au niveau table retire aussi les éventuels droits par colonne.
REVOKE INSERT, UPDATE ON public.profiles FROM PUBLIC, anon, authenticated;

-- id est nécessaire : l'upsert de PostgREST le réécrit avec sa propre valeur,
-- et la politique RLS impose qu'il reste égal à auth.uid().
GRANT INSERT (id, email, full_name, position, avatar_url),
      UPDATE (id, email, full_name, position, avatar_url)
  ON public.profiles TO authenticated;

-- avatar_path existe en base mais dans aucune migration du dépôt.
DO $$
BEGIN
  IF EXISTS (
    SELECT 1 FROM information_schema.columns
     WHERE table_schema = 'public' AND table_name = 'profiles' AND column_name = 'avatar_path'
  ) THEN
    GRANT INSERT (avatar_path), UPDATE (avatar_path) ON public.profiles TO authenticated;
  END IF;
END $$;
