-- Les fonctions de trigger ne doivent pas être appelables via l'API.
REVOKE ALL ON FUNCTION public.cleanup_member_signups() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.guard_last_admin() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.reject_waitlist_if_signed_up() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.promote_from_waitlist() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.enforce_session_capacity() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.generate_invite_code() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.create_space(text, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.create_space(text, text) TO authenticated;
REVOKE ALL ON FUNCTION public.join_space_by_code(text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.join_space_by_code(text) TO authenticated;
REVOKE ALL ON FUNCTION public.accept_pending_invites() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.accept_pending_invites() TO authenticated;