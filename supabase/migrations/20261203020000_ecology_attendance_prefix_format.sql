CREATE OR REPLACE FUNCTION public.ecology_attendance_open(p_prefix text, p_minutes integer DEFAULT 5)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_prefix text := upper(btrim(p_prefix));
  v_session ecology_internal.attendance_sessions%ROWTYPE;
BEGIN
  IF v_uid IS NULL OR NOT EXISTS (
    SELECT 1 FROM public.user_roles r
    WHERE r.user_id = v_uid AND r.role = 'admin'
  ) THEN RAISE EXCEPTION 'Course administrator access is required.'; END IF;
  IF v_prefix IS NULL OR v_prefix !~ '^[A-Z0-9_, -]{2,24}$' THEN
    RAISE EXCEPTION 'Enter a prefix using 2–24 letters, numbers, commas, spaces, dashes or underscores.';
  END IF;
  IF p_minutes IS NULL OR p_minutes < 2 OR p_minutes > 15 THEN
    RAISE EXCEPTION 'Attendance window must be between 2 and 15 minutes.';
  END IF;
  UPDATE ecology_internal.attendance_sessions
  SET closed_at = now()
  WHERE closed_at IS NULL AND expires_at > now();
  INSERT INTO ecology_internal.attendance_sessions(prefix, created_by, expires_at)
  VALUES (v_prefix, v_uid, now() + make_interval(mins => p_minutes))
  RETURNING * INTO v_session;
  RETURN jsonb_build_object('id', v_session.id, 'prefix', v_session.prefix,
    'created_at', v_session.created_at, 'expires_at', v_session.expires_at);
END;
$$;
REVOKE ALL ON FUNCTION public.ecology_attendance_open(text,integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.ecology_attendance_open(text,integer) TO authenticated;