-- Ecology class attendance: one account-bound class number and short-lived lecture prefix.
ALTER TABLE ecology_internal.student_roster ADD COLUMN class_number text;
WITH ranked AS (
  SELECT email, lpad(row_number() over (order by lower(full_name), matric_number)::text, 3, '0') AS class_number
  FROM ecology_internal.student_roster
)
UPDATE ecology_internal.student_roster r
SET class_number = ranked.class_number
FROM ranked
WHERE ranked.email = r.email;
ALTER TABLE ecology_internal.student_roster
  ALTER COLUMN class_number SET NOT NULL,
  ADD CONSTRAINT student_roster_class_number_key UNIQUE (class_number);

CREATE TABLE ecology_internal.attendance_sessions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  prefix text NOT NULL,
  created_by uuid NOT NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
  created_at timestamptz NOT NULL DEFAULT now(),
  expires_at timestamptz NOT NULL,
  closed_at timestamptz
);
CREATE INDEX attendance_sessions_active_idx
  ON ecology_internal.attendance_sessions (expires_at DESC)
  WHERE closed_at IS NULL;

CREATE TABLE ecology_internal.attendance_records (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  session_id uuid NOT NULL REFERENCES ecology_internal.attendance_sessions(id) ON DELETE CASCADE,
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  class_number text NOT NULL REFERENCES ecology_internal.student_roster(class_number),
  checked_in_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (session_id, user_id),
  UNIQUE (session_id, class_number)
);

ALTER TABLE ecology_internal.attendance_sessions ENABLE ROW LEVEL SECURITY;
ALTER TABLE ecology_internal.attendance_records ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON ALL TABLES IN SCHEMA ecology_internal FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.ecology_attendance_context()
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_class_number text;
  v_session jsonb := NULL;
BEGIN
  IF v_uid IS NULL THEN
    RETURN jsonb_build_object('class_number', NULL, 'session', NULL);
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM public.ecology_enrollments e
    WHERE e.user_id = v_uid AND e.status = 'approved'
  ) THEN
    RETURN jsonb_build_object('class_number', NULL, 'session', NULL);
  END IF;
  SELECT r.class_number INTO v_class_number
  FROM auth.users u
  JOIN public.profiles p ON p.id = u.id
  JOIN ecology_internal.student_roster r
    ON lower(r.email) = lower(u.email)
   AND upper(regexp_replace(btrim(r.matric_number), '[[:space:]]+', '', 'g'))
       = upper(regexp_replace(btrim(p.matric_number), '[[:space:]]+', '', 'g'))
  WHERE u.id = v_uid;
  IF v_class_number IS NULL THEN
    RETURN jsonb_build_object('class_number', NULL, 'session', NULL);
  END IF;
  SELECT jsonb_build_object('id', s.id, 'prefix', s.prefix, 'expires_at', s.expires_at)
    INTO v_session
  FROM ecology_internal.attendance_sessions s
  WHERE s.closed_at IS NULL AND s.expires_at > now()
  ORDER BY s.created_at DESC
  LIMIT 1;
  RETURN jsonb_build_object('class_number', v_class_number, 'session', v_session);
END;
$$;

CREATE OR REPLACE FUNCTION public.ecology_attendance_mark(p_class_number text, p_prefix text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_expected_class text;
  v_session_id uuid;
  v_rows integer;
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION 'Sign in before checking in.'; END IF;
  IF NOT EXISTS (
    SELECT 1 FROM public.ecology_enrollments e
    WHERE e.user_id = v_uid AND e.status = 'approved'
  ) THEN RAISE EXCEPTION 'Ecology course access is required to mark attendance.'; END IF;
  SELECT r.class_number INTO v_expected_class
  FROM auth.users u
  JOIN public.profiles p ON p.id = u.id
  JOIN ecology_internal.student_roster r
    ON lower(r.email) = lower(u.email)
   AND upper(regexp_replace(btrim(r.matric_number), '[[:space:]]+', '', 'g'))
       = upper(regexp_replace(btrim(p.matric_number), '[[:space:]]+', '', 'g'))
  WHERE u.id = v_uid;
  IF v_expected_class IS NULL OR upper(btrim(p_class_number)) <> upper(v_expected_class) THEN
    RAISE EXCEPTION 'Class number does not match your Ecology account.';
  END IF;
  SELECT s.id INTO v_session_id
  FROM ecology_internal.attendance_sessions s
  WHERE s.closed_at IS NULL AND s.expires_at > now()
    AND upper(s.prefix) = upper(btrim(p_prefix))
  ORDER BY s.created_at DESC
  LIMIT 1;
  IF v_session_id IS NULL THEN
    RAISE EXCEPTION 'The attendance prefix is invalid or the check-in window has closed.';
  END IF;
  INSERT INTO ecology_internal.attendance_records(session_id, user_id, class_number)
  VALUES (v_session_id, v_uid, v_expected_class)
  ON CONFLICT (session_id, user_id) DO NOTHING;
  GET DIAGNOSTICS v_rows = ROW_COUNT;
  IF v_rows = 0 THEN RETURN jsonb_build_object('status', 'already_marked'); END IF;
  RETURN jsonb_build_object('status', 'marked', 'checked_in_at', now());
END;
$$;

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
  IF v_prefix IS NULL OR v_prefix !~ '^[A-Z0-9_, -]{2,24} THEN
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

CREATE OR REPLACE FUNCTION public.ecology_attendance_close()
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE v_uid uuid := auth.uid();
BEGIN
  IF v_uid IS NULL OR NOT EXISTS (
    SELECT 1 FROM public.user_roles r
    WHERE r.user_id = v_uid AND r.role = 'admin'
  ) THEN RAISE EXCEPTION 'Course administrator access is required.'; END IF;
  UPDATE ecology_internal.attendance_sessions
  SET closed_at = now()
  WHERE closed_at IS NULL AND expires_at > now();
  RETURN true;
END;
$$;

CREATE OR REPLACE FUNCTION public.ecology_attendance_admin_state()
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_session_id uuid;
  v_session jsonb;
  v_roster jsonb;
  v_records jsonb;
BEGIN
  IF v_uid IS NULL OR NOT EXISTS (
    SELECT 1 FROM public.user_roles r
    WHERE r.user_id = v_uid AND r.role = 'admin'
  ) THEN RAISE EXCEPTION 'Course administrator access is required.'; END IF;
  SELECT s.id, jsonb_build_object('id', s.id, 'prefix', s.prefix,
      'created_at', s.created_at, 'expires_at', s.expires_at, 'closed_at', s.closed_at,
      'is_open', (s.closed_at IS NULL AND s.expires_at > now()))
  INTO v_session_id, v_session
  FROM ecology_internal.attendance_sessions s
  ORDER BY s.created_at DESC LIMIT 1;
  SELECT coalesce(jsonb_agg(jsonb_build_object('class_number', r.class_number,
      'full_name', r.full_name, 'matric_number', r.matric_number) ORDER BY r.class_number), '[]'::jsonb)
  INTO v_roster
  FROM ecology_internal.student_roster r;
  IF v_session_id IS NOT NULL THEN
    SELECT coalesce(jsonb_agg(jsonb_build_object('class_number', a.class_number,
        'full_name', r.full_name, 'matric_number', r.matric_number,
        'checked_in_at', a.checked_in_at) ORDER BY a.class_number), '[]'::jsonb)
    INTO v_records
    FROM ecology_internal.attendance_records a
    JOIN ecology_internal.student_roster r USING (class_number)
    WHERE a.session_id = v_session_id;
  ELSE
    v_records := '[]'::jsonb;
  END IF;
  RETURN jsonb_build_object('session', v_session, 'roster', v_roster,
      'records', coalesce(v_records, '[]'::jsonb));
END;
$$;

REVOKE ALL ON FUNCTION public.ecology_attendance_context() FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.ecology_attendance_mark(text,text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.ecology_attendance_open(text,integer) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.ecology_attendance_close() FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.ecology_attendance_admin_state() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.ecology_attendance_context() TO authenticated;
GRANT EXECUTE ON FUNCTION public.ecology_attendance_mark(text,text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.ecology_attendance_open(text,integer) TO authenticated;
GRANT EXECUTE ON FUNCTION public.ecology_attendance_close() TO authenticated;
GRANT EXECUTE ON FUNCTION public.ecology_attendance_admin_state() TO authenticated;
 THEN
    RAISE EXCEPTION 'Enter a prefix using 2–24 letters, numbers, dashes or underscores.';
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

CREATE OR REPLACE FUNCTION public.ecology_attendance_close()
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE v_uid uuid := auth.uid();
BEGIN
  IF v_uid IS NULL OR NOT EXISTS (
    SELECT 1 FROM public.user_roles r
    WHERE r.user_id = v_uid AND r.role = 'admin'
  ) THEN RAISE EXCEPTION 'Course administrator access is required.'; END IF;
  UPDATE ecology_internal.attendance_sessions
  SET closed_at = now()
  WHERE closed_at IS NULL AND expires_at > now();
  RETURN true;
END;
$$;

CREATE OR REPLACE FUNCTION public.ecology_attendance_admin_state()
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_session_id uuid;
  v_session jsonb;
  v_roster jsonb;
  v_records jsonb;
BEGIN
  IF v_uid IS NULL OR NOT EXISTS (
    SELECT 1 FROM public.user_roles r
    WHERE r.user_id = v_uid AND r.role = 'admin'
  ) THEN RAISE EXCEPTION 'Course administrator access is required.'; END IF;
  SELECT s.id, jsonb_build_object('id', s.id, 'prefix', s.prefix,
      'created_at', s.created_at, 'expires_at', s.expires_at, 'closed_at', s.closed_at,
      'is_open', (s.closed_at IS NULL AND s.expires_at > now()))
  INTO v_session_id, v_session
  FROM ecology_internal.attendance_sessions s
  ORDER BY s.created_at DESC LIMIT 1;
  SELECT coalesce(jsonb_agg(jsonb_build_object('class_number', r.class_number,
      'full_name', r.full_name, 'matric_number', r.matric_number) ORDER BY r.class_number), '[]'::jsonb)
  INTO v_roster
  FROM ecology_internal.student_roster r;
  IF v_session_id IS NOT NULL THEN
    SELECT coalesce(jsonb_agg(jsonb_build_object('class_number', a.class_number,
        'full_name', r.full_name, 'matric_number', r.matric_number,
        'checked_in_at', a.checked_in_at) ORDER BY a.class_number), '[]'::jsonb)
    INTO v_records
    FROM ecology_internal.attendance_records a
    JOIN ecology_internal.student_roster r USING (class_number)
    WHERE a.session_id = v_session_id;
  ELSE
    v_records := '[]'::jsonb;
  END IF;
  RETURN jsonb_build_object('session', v_session, 'roster', v_roster,
      'records', coalesce(v_records, '[]'::jsonb));
END;
$$;

REVOKE ALL ON FUNCTION public.ecology_attendance_context() FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.ecology_attendance_mark(text,text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.ecology_attendance_open(text,integer) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.ecology_attendance_close() FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.ecology_attendance_admin_state() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.ecology_attendance_context() TO authenticated;
GRANT EXECUTE ON FUNCTION public.ecology_attendance_mark(text,text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.ecology_attendance_open(text,integer) TO authenticated;
GRANT EXECUTE ON FUNCTION public.ecology_attendance_close() TO authenticated;
GRANT EXECUTE ON FUNCTION public.ecology_attendance_admin_state() TO authenticated;
