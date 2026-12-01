-- Keep the roster-enrollment RPC limited to signed-in students.
REVOKE EXECUTE ON FUNCTION public.ecology_enroll_from_roster() FROM anon;

-- Account creation happens through Supabase Auth. Course access is checked
-- after sign-in, so an anonymous lookup function is unnecessary.
REVOKE EXECUTE ON FUNCTION public.ecology_validate_registration(text,text,text) FROM anon;
DROP FUNCTION public.ecology_validate_registration(text,text,text);