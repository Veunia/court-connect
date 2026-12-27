-- upsertProfile (src/lib/basket.ts) envoie { id, ... } en upsert : PostgREST met alors à jour
-- toutes les colonnes envoyées, id compris. La migration 20260915162654 n'accorde pas UPDATE
-- sur id : enregistrer un profil existant échoue avec « permission denied for table profiles ».
-- L'app n'envoie plus email : l'upsert exigerait le droit de le lire, ce qui montrerait les
-- emails aux membres du même club. handle_new_user() l'enregistre déjà à l'inscription.
-- Sans risque : profiles_update_own (WITH CHECK auth.uid() = id) interdit de changer d'id.
-- Contrairement au fichier précédent, celui-ci modifie la base en ligne si on l'y applique.
GRANT UPDATE (id) ON public.profiles TO authenticated;
