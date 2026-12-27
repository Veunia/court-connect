-- À appliquer APRÈS la publication du front qui appelle join_space_by_code_safe :
-- l'ancienne version de l'application ne pourrait plus rejoindre un espace.
--
-- Tant que l'ancienne fonction reste appelable via l'API, il suffit de l'appeler
-- directement pour contourner la limite de 5 codes erronés en 10 minutes.
REVOKE ALL ON FUNCTION public.join_space_by_code(text) FROM PUBLIC, anon, authenticated;
