REVOKE UPDATE ON public.profiles FROM authenticated;
GRANT UPDATE (full_name, position, avatar_url, avatar_path, email, updated_at) ON public.profiles TO authenticated;
GRANT ALL ON public.profiles TO service_role;