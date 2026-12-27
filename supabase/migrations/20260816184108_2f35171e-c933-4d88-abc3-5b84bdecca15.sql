-- Démo : ne crée « Club Test » que si le compte fred@basket.app existe.
-- (Sur une base neuve, l'ancienne version insérait created_by = NULL et bloquait toutes les migrations suivantes.)
INSERT INTO public.spaces (id, name, description, invite_code, invite_code_active, created_by)
SELECT 'a3b5b64b-b59e-4bfb-a30f-97c3c4652a39', 'Club Test', NULL, public.generate_invite_code(), true, u.id
  FROM auth.users u WHERE u.email = 'fred@basket.app' LIMIT 1
ON CONFLICT (id) DO NOTHING;
