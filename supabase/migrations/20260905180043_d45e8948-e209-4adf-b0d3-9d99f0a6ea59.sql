ALTER TABLE public.profiles ADD COLUMN IF NOT EXISTS avatar_url text;
GRANT SELECT (avatar_url), INSERT (avatar_url), UPDATE (avatar_url) ON public.profiles TO authenticated;

REVOKE ALL ON FUNCTION public.has_role(uuid, public.app_role) FROM authenticated;