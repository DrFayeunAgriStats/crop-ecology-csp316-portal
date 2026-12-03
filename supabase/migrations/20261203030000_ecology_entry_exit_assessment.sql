-- Private Ecology entry/exit checks: five objective-aligned questions per phase.
-- Participation is recorded independently from score; answer keys stay in the private schema.
CREATE SCHEMA IF NOT EXISTS ecology_internal;

CREATE TABLE ecology_internal.entry_exit_questions (
  week_number smallint NOT NULL,
  phase text NOT NULL CHECK (phase IN ('entry','exit')),
  question_number smallint NOT NULL CHECK (question_number BETWEEN 1 AND 5),
  objective_number smallint NOT NULL CHECK (objective_number BETWEEN 1 AND 5),
  objective_label text NOT NULL,
  prompt text NOT NULL,
  options jsonb NOT NULL,
  correct_option text NOT NULL CHECK (correct_option IN ('A','B','C','D')),
  PRIMARY KEY (week_number, phase, question_number),
  UNIQUE (week_number, phase, objective_number)
);

CREATE TABLE ecology_internal.entry_exit_sessions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  week_number smallint NOT NULL REFERENCES public.ecology_weeks(week_number),
  opened_by uuid NOT NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
  opened_at timestamptz NOT NULL DEFAULT now(),
  on_time_cutoff_at timestamptz NOT NULL,
  entry_closes_at timestamptz NOT NULL,
  entry_closed_at timestamptz,
  exit_opened_at timestamptz,
  exit_closes_at timestamptz,
  closed_at timestamptz
);
CREATE INDEX entry_exit_sessions_recent_idx ON ecology_internal.entry_exit_sessions(opened_at DESC);

CREATE TABLE ecology_internal.entry_exit_responses (
  session_id uuid NOT NULL REFERENCES ecology_internal.entry_exit_sessions(id) ON DELETE CASCADE,
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  class_number text NOT NULL REFERENCES ecology_internal.student_roster(class_number),
  entry_answers jsonb,
  entry_submitted_at timestamptz,
  entry_score smallint,
  exit_answers jsonb,
  exit_submitted_at timestamptz,
  exit_score smallint,
  PRIMARY KEY (session_id,user_id),
  UNIQUE (session_id,class_number)
);

ALTER TABLE ecology_internal.entry_exit_questions ENABLE ROW LEVEL SECURITY;
ALTER TABLE ecology_internal.entry_exit_sessions ENABLE ROW LEVEL SECURITY;
ALTER TABLE ecology_internal.entry_exit_responses ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON ecology_internal.entry_exit_questions, ecology_internal.entry_exit_sessions, ecology_internal.entry_exit_responses FROM PUBLIC, anon, authenticated;

INSERT INTO ecology_internal.entry_exit_questions
  (week_number,phase,question_number,objective_number,objective_label,prompt,options,correct_option)
VALUES
(1,'entry',1,1,'Define plant interference and distinguish a community from a population','A maize plot contains only maize plants. In ecological organisation, this group is best described as:','{"A":"A population","B":"A community","C":"An ecosystem","D":"A biome"}'::jsonb,'A'),
(1,'entry',2,2,'Distinguish intraspecific from interspecific interactions','Competition among individual maize plants of the same species is:','{"A":"Intraspecific","B":"Interspecific","C":"Parasitism","D":"Neutral coexistence"}'::jsonb,'A'),
(1,'entry',3,3,'Classify plant effects as positive, negative or neutral','Young cocoa seedlings benefit from moderate plantain shade during field establishment. This is best classified as:','{"A":"Positive facilitation","B":"Negative competition","C":"Neutral interaction","D":"Parasitism"}'::jsonb,'A'),
(1,'entry',4,4,'Explain competition, amensalism and parasitism','When two plants are harmed because they use the same limited supply of light, water or nutrients, the interaction is:','{"A":"Competition","B":"Amensalism","C":"Parasitism","D":"Neutralism"}'::jsonb,'A'),
(1,'entry',5,5,'Apply interference concepts to weed management and crop choice','Weeds emerge before maize and begin shading the crop. Which response is most directly supported by this situation?','{"A":"Timely weed control during early crop establishment","B":"Allowing the weeds to mature before removal","C":"Increasing weed seed production","D":"Ignoring emergence time"}'::jsonb,'A'),
(1,'exit',1,1,'Define plant interference and distinguish a community from a population','A cocoa field contains cocoa, plantain and grass weeds interacting in one area. Together, these populations form:','{"A":"A single population","B":"An ecological community","C":"A single species","D":"A biome"}'::jsonb,'B'),
(1,'exit',2,2,'Distinguish intraspecific from interspecific interactions','Cowpea and a grass weed growing in the same field are involved in a(n):','{"A":"Intraspecific interaction","B":"Interspecific interaction","C":"Interaction within one population only","D":"Neutral interaction by definition"}'::jsonb,'B'),
(1,'exit',3,3,'Classify plant effects as positive, negative or neutral','A neighbouring weed has no detectable effect on a crop plant under the observed field conditions. The relationship is classified as:','{"A":"Positive","B":"Negative","C":"Neutral","D":"Parasitic"}'::jsonb,'C'),
(1,'exit',4,4,'Explain competition, amensalism and parasitism','Striga attaches to a host root and withdraws water and minerals. This is:','{"A":"Competition","B":"Amensalism","C":"Parasitism","D":"Neutralism"}'::jsonb,'C'),
(1,'exit',5,5,'Apply interference concepts to weed management and crop choice','A maize cultivar maintains its yield despite weed pressure. This describes the cultivar’s:','{"A":"Weed tolerance","B":"Weed seed production","C":"Intraspecific competition","D":"Parasitic ability"}'::jsonb,'A');

CREATE OR REPLACE FUNCTION public.ecology_entry_exit_admin_state()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_uid uuid := auth.uid();
  v_session ecology_internal.entry_exit_sessions%ROWTYPE;
  v_responses jsonb := '[]'::jsonb;
  v_objectives jsonb := '[]'::jsonb;
  v_roster jsonb := '[]'::jsonb;
BEGIN
  IF v_uid IS NULL OR NOT EXISTS (
    SELECT 1 FROM public.user_roles r WHERE r.user_id=v_uid AND r.role='admin'
  ) THEN RAISE EXCEPTION 'Course administrator access is required.'; END IF;
  SELECT * INTO v_session FROM ecology_internal.entry_exit_sessions s ORDER BY s.opened_at DESC LIMIT 1;
  IF v_session.id IS NOT NULL THEN
    SELECT coalesce(jsonb_agg(jsonb_build_object(
      'class_number',r.class_number,'full_name',r.full_name,'matric_number',r.matric_number,
      'entry_submitted_at',x.entry_submitted_at,'entry_score',x.entry_score,
      'exit_submitted_at',x.exit_submitted_at,'exit_score',x.exit_score,
      'arrival_status',CASE WHEN x.entry_submitted_at IS NULL THEN 'not_recorded' WHEN x.entry_submitted_at<=v_session.on_time_cutoff_at THEN 'on_time' ELSE 'late' END,
      'participation_status',CASE WHEN x.entry_submitted_at IS NOT NULL AND x.exit_submitted_at IS NOT NULL THEN 'entry_and_exit' WHEN x.entry_submitted_at IS NOT NULL THEN 'entry_only' WHEN x.exit_submitted_at IS NOT NULL THEN 'exit_only' ELSE 'no_submission' END
    ) ORDER BY r.class_number),'[]'::jsonb)
    INTO v_responses
    FROM ecology_internal.student_roster r
    LEFT JOIN auth.users u ON lower(u.email)=lower(r.email)
    LEFT JOIN public.profiles p ON p.id=u.id
      AND upper(regexp_replace(btrim(p.matric_number),'[[:space:]]+','','g'))=upper(regexp_replace(btrim(r.matric_number),'[[:space:]]+','','g'))
    LEFT JOIN ecology_internal.entry_exit_responses x ON x.session_id=v_session.id AND x.user_id=u.id AND x.class_number=r.class_number AND p.id IS NOT NULL
    ;
    SELECT coalesce(jsonb_agg(to_jsonb(t) ORDER BY t.objective_number),'[]'::jsonb)
    INTO v_objectives
    FROM (
      SELECT e.objective_number,e.objective_label,
        count(x.user_id) FILTER (WHERE x.entry_submitted_at IS NOT NULL) AS entry_attempts,
        count(x.user_id) FILTER (WHERE x.entry_submitted_at IS NOT NULL AND upper(x.entry_answers->>(e.question_number-1))=e.correct_option) AS entry_correct,
        count(x.user_id) FILTER (WHERE x.exit_submitted_at IS NOT NULL) AS exit_attempts,
        count(x.user_id) FILTER (WHERE x.exit_submitted_at IS NOT NULL AND upper(x.exit_answers->>(z.question_number-1))=z.correct_option) AS exit_correct,
        count(x.user_id) FILTER (WHERE x.entry_submitted_at IS NOT NULL AND x.exit_submitted_at IS NOT NULL) AS matched_students,
        round(avg(
          (CASE WHEN upper(x.exit_answers->>(z.question_number-1))=z.correct_option THEN 1.0 ELSE 0.0 END
           - CASE WHEN upper(x.entry_answers->>(e.question_number-1))=e.correct_option THEN 1.0 ELSE 0.0 END)*100
        ) FILTER (WHERE x.entry_submitted_at IS NOT NULL AND x.exit_submitted_at IS NOT NULL),1) AS matched_change_pp
      FROM ecology_internal.entry_exit_questions e
      JOIN ecology_internal.entry_exit_questions z
        ON z.week_number=e.week_number AND z.objective_number=e.objective_number AND z.phase='exit'
      LEFT JOIN ecology_internal.entry_exit_responses x ON x.session_id=v_session.id
      WHERE e.week_number=v_session.week_number AND e.phase='entry'
      GROUP BY e.objective_number,e.objective_label
    ) t;
  END IF;
  SELECT coalesce(jsonb_agg(jsonb_build_object(
    'class_number',r.class_number,'full_name',r.full_name,'matric_number',r.matric_number
  ) ORDER BY r.class_number),'[]'::jsonb)
  INTO v_roster FROM ecology_internal.student_roster r;
  RETURN jsonb_build_object(
    'session',CASE WHEN v_session.id IS NULL THEN NULL ELSE jsonb_build_object(
      'id',v_session.id,'week_number',v_session.week_number,'opened_at',v_session.opened_at,
      'on_time_cutoff_at',v_session.on_time_cutoff_at,'entry_closes_at',v_session.entry_closes_at,
      'entry_closed_at',v_session.entry_closed_at,'exit_opened_at',v_session.exit_opened_at,
      'exit_closes_at',v_session.exit_closes_at,'closed_at',v_session.closed_at,
      'entry_open',v_session.closed_at IS NULL AND v_session.entry_closed_at IS NULL AND v_session.entry_closes_at>now(),
      'exit_open',v_session.closed_at IS NULL AND v_session.exit_opened_at IS NOT NULL AND v_session.exit_closes_at>now()
    ) END,
    'roster',v_roster,'responses',v_responses,'objectives',v_objectives
  );
END;
$function$


CREATE OR REPLACE FUNCTION public.ecology_entry_exit_close()
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_uid uuid := auth.uid();
BEGIN
  IF v_uid IS NULL OR NOT EXISTS (
    SELECT 1 FROM public.user_roles r WHERE r.user_id=v_uid AND r.role='admin'
  ) THEN RAISE EXCEPTION 'Course administrator access is required.'; END IF;
  UPDATE ecology_internal.entry_exit_sessions
  SET closed_at=now()
  WHERE closed_at IS NULL;
  RETURN true;
END;
$function$


CREATE OR REPLACE FUNCTION public.ecology_entry_exit_context()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_uid uuid := auth.uid();
  v_class_number text;
  v_session ecology_internal.entry_exit_sessions%ROWTYPE;
  v_response ecology_internal.entry_exit_responses%ROWTYPE;
  v_phase text := NULL;
  v_questions jsonb := '[]'::jsonb;
BEGIN
  IF v_uid IS NULL OR NOT EXISTS (
    SELECT 1 FROM public.ecology_enrollments e
    WHERE e.user_id=v_uid AND e.status='approved'
  ) THEN
    RETURN jsonb_build_object('class_number',NULL,'session',NULL,'phase',NULL,'questions','[]'::jsonb);
  END IF;
  SELECT r.class_number INTO v_class_number
  FROM auth.users u
  JOIN public.profiles p ON p.id=u.id
  JOIN ecology_internal.student_roster r
    ON lower(r.email)=lower(u.email)
   AND upper(regexp_replace(btrim(r.matric_number),'[[:space:]]+','','g'))
       =upper(regexp_replace(btrim(p.matric_number),'[[:space:]]+','','g'))
  WHERE u.id=v_uid;
  IF v_class_number IS NULL THEN
    RETURN jsonb_build_object('class_number',NULL,'session',NULL,'phase',NULL,'questions','[]'::jsonb);
  END IF;
  SELECT * INTO v_session
  FROM ecology_internal.entry_exit_sessions s
  ORDER BY s.opened_at DESC LIMIT 1;
  IF v_session.id IS NULL THEN
    RETURN jsonb_build_object('class_number',v_class_number,'session',NULL,'phase',NULL,'questions','[]'::jsonb);
  END IF;
  SELECT * INTO v_response
  FROM ecology_internal.entry_exit_responses r
  WHERE r.session_id=v_session.id AND r.user_id=v_uid;
  IF v_session.closed_at IS NULL AND v_session.entry_closed_at IS NULL AND v_session.entry_closes_at>now() THEN
    v_phase := 'entry';
  ELSIF v_session.closed_at IS NULL AND v_session.exit_opened_at IS NOT NULL AND v_session.exit_closes_at>now() THEN
    v_phase := 'exit';
  END IF;
  IF v_phase IS NOT NULL THEN
    SELECT coalesce(jsonb_agg(jsonb_build_object(
      'question_number',q.question_number,
      'objective_number',q.objective_number,
      'objective_label',q.objective_label,
      'prompt',q.prompt,
      'options',q.options
    ) ORDER BY q.question_number),'[]'::jsonb)
    INTO v_questions
    FROM ecology_internal.entry_exit_questions q
    WHERE q.week_number=v_session.week_number AND q.phase=v_phase;
  END IF;
  RETURN jsonb_build_object(
    'class_number',v_class_number,
    'phase',v_phase,
    'questions',v_questions,
    'session',jsonb_build_object(
      'id',v_session.id,
      'week_number',v_session.week_number,
      'opened_at',v_session.opened_at,
      'on_time_cutoff_at',v_session.on_time_cutoff_at,
      'entry_closes_at',v_session.entry_closes_at,
      'entry_closed_at',v_session.entry_closed_at,
      'exit_opened_at',v_session.exit_opened_at,
      'exit_closes_at',v_session.exit_closes_at,
      'closed_at',v_session.closed_at,
      'entry_submitted_at',v_response.entry_submitted_at,
      'entry_score',v_response.entry_score,
      'exit_submitted_at',v_response.exit_submitted_at,
      'exit_score',v_response.exit_score
    )
  );
END;
$function$


CREATE OR REPLACE FUNCTION public.ecology_entry_exit_open_exit(p_minutes integer DEFAULT 10)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_uid uuid := auth.uid();
  v_session ecology_internal.entry_exit_sessions%ROWTYPE;
  v_now timestamptz := now();
BEGIN
  IF v_uid IS NULL OR NOT EXISTS (
    SELECT 1 FROM public.user_roles r WHERE r.user_id=v_uid AND r.role='admin'
  ) THEN RAISE EXCEPTION 'Course administrator access is required.'; END IF;
  IF p_minutes IS NULL OR p_minutes<5 OR p_minutes>15 THEN
    RAISE EXCEPTION 'Exit check duration must be between 5 and 15 minutes.';
  END IF;
  SELECT * INTO v_session
  FROM ecology_internal.entry_exit_sessions s
  WHERE s.closed_at IS NULL
  ORDER BY s.opened_at DESC LIMIT 1;
  IF v_session.id IS NULL THEN RAISE EXCEPTION 'Start a class session before opening the exit check.'; END IF;
  IF v_session.exit_opened_at IS NOT NULL THEN RAISE EXCEPTION 'The exit check has already been opened.'; END IF;
  UPDATE ecology_internal.entry_exit_sessions
  SET entry_closed_at=coalesce(entry_closed_at,v_now),
      exit_opened_at=v_now,
      exit_closes_at=v_now+make_interval(mins=>p_minutes)
  WHERE id=v_session.id
  RETURNING * INTO v_session;
  RETURN jsonb_build_object('id',v_session.id,'exit_opened_at',v_session.exit_opened_at,
    'exit_closes_at',v_session.exit_closes_at);
END;
$function$


CREATE OR REPLACE FUNCTION public.ecology_entry_exit_start(p_week_number smallint DEFAULT 1, p_on_time_minutes integer DEFAULT 5, p_entry_window_minutes integer DEFAULT 15)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_uid uuid := auth.uid();
  v_session ecology_internal.entry_exit_sessions%ROWTYPE;
  v_now timestamptz := now();
BEGIN
  IF v_uid IS NULL OR NOT EXISTS (
    SELECT 1 FROM public.user_roles r
    WHERE r.user_id=v_uid AND r.role='admin'
  ) THEN RAISE EXCEPTION 'Course administrator access is required.'; END IF;
  IF NOT EXISTS (SELECT 1 FROM public.ecology_weeks w WHERE w.week_number=p_week_number AND w.is_open) THEN
    RAISE EXCEPTION 'The selected Ecology week is not open.';
  END IF;
  IF (SELECT count(*) FROM ecology_internal.entry_exit_questions q WHERE q.week_number=p_week_number AND q.phase='entry')<>5
     OR (SELECT count(*) FROM ecology_internal.entry_exit_questions q WHERE q.week_number=p_week_number AND q.phase='exit')<>5 THEN
    RAISE EXCEPTION 'Five entry and exit questions must be configured for this week.';
  END IF;
  IF p_on_time_minutes IS NULL OR p_on_time_minutes < 1 OR p_on_time_minutes > 15
     OR p_entry_window_minutes IS NULL OR p_entry_window_minutes <= p_on_time_minutes OR p_entry_window_minutes > 30 THEN
    RAISE EXCEPTION 'Set an on-time window of 1–15 minutes and a longer entry window of up to 30 minutes.';
  END IF;
  UPDATE ecology_internal.entry_exit_sessions
  SET closed_at=v_now
  WHERE closed_at IS NULL
    AND ((exit_opened_at IS NOT NULL AND exit_closes_at<=v_now)
      OR (exit_opened_at IS NULL AND entry_closes_at<v_now-interval '6 hours'));
  IF EXISTS (SELECT 1 FROM ecology_internal.entry_exit_sessions s WHERE s.closed_at IS NULL) THEN
    RAISE EXCEPTION 'Close the previous class session before starting a new one.';
  END IF;
  INSERT INTO ecology_internal.entry_exit_sessions
    (week_number,opened_by,opened_at,on_time_cutoff_at,entry_closes_at)
  VALUES
    (p_week_number,v_uid,v_now,v_now+make_interval(mins=>p_on_time_minutes),v_now+make_interval(mins=>p_entry_window_minutes))
  RETURNING * INTO v_session;
  RETURN jsonb_build_object('id',v_session.id,'week_number',v_session.week_number,
    'opened_at',v_session.opened_at,'on_time_cutoff_at',v_session.on_time_cutoff_at,
    'entry_closes_at',v_session.entry_closes_at);
END;
$function$


CREATE OR REPLACE FUNCTION public.ecology_entry_exit_submit(p_phase text, p_answers jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_uid uuid := auth.uid();
  v_class_number text;
  v_session ecology_internal.entry_exit_sessions%ROWTYPE;
  v_score smallint;
  v_saved uuid;
  v_now timestamptz := now();
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION 'Sign in before submitting the check.'; END IF;
  IF p_phase IS NULL OR p_phase NOT IN ('entry','exit') THEN RAISE EXCEPTION 'Invalid check phase.'; END IF;
  IF NOT EXISTS (SELECT 1 FROM public.ecology_enrollments e WHERE e.user_id=v_uid AND e.status='approved') THEN
    RAISE EXCEPTION 'Approved Ecology access is required.';
  END IF;
  SELECT r.class_number INTO v_class_number
  FROM auth.users u
  JOIN public.profiles p ON p.id=u.id
  JOIN ecology_internal.student_roster r ON lower(r.email)=lower(u.email)
   AND upper(regexp_replace(btrim(r.matric_number),'[[:space:]]+','','g'))=upper(regexp_replace(btrim(p.matric_number),'[[:space:]]+','','g'))
  WHERE u.id=v_uid;
  IF v_class_number IS NULL THEN RAISE EXCEPTION 'Your Ecology class number was not found.'; END IF;
  IF p_answers IS NULL OR jsonb_typeof(p_answers) IS DISTINCT FROM 'array' THEN
    RAISE EXCEPTION 'Submit one answer for each of the five questions.';
  END IF;
  IF jsonb_array_length(p_answers)<>5 THEN RAISE EXCEPTION 'Submit one answer for each of the five questions.'; END IF;
  IF EXISTS (
    SELECT 1 FROM jsonb_array_elements(p_answers) a(value)
    WHERE jsonb_typeof(a.value) IS DISTINCT FROM 'string'
       OR upper(a.value #>> '{}') NOT IN ('A','B','C','D')
  ) THEN RAISE EXCEPTION 'Submit one answer for each of the five questions.'; END IF;
  SELECT * INTO v_session FROM ecology_internal.entry_exit_sessions s
  WHERE s.closed_at IS NULL ORDER BY s.opened_at DESC LIMIT 1;
  IF v_session.id IS NULL THEN RAISE EXCEPTION 'There is no open Ecology class check.'; END IF;
  IF p_phase='entry' AND (v_session.entry_closed_at IS NOT NULL OR v_session.entry_closes_at<=v_now) THEN
    RAISE EXCEPTION 'The entry check has closed.';
  END IF;
  IF p_phase='exit' AND (v_session.exit_opened_at IS NULL OR v_session.exit_closes_at<=v_now) THEN
    RAISE EXCEPTION 'The exit check is not open.';
  END IF;
  IF jsonb_array_length(p_answers)<>(SELECT count(*) FROM ecology_internal.entry_exit_questions q WHERE q.week_number=v_session.week_number AND q.phase=p_phase) THEN
    RAISE EXCEPTION 'The question set is unavailable.';
  END IF;
  SELECT count(*) FILTER (WHERE upper(a.value #>> '{}')=q.correct_option)::smallint INTO v_score
  FROM jsonb_array_elements(p_answers) WITH ORDINALITY a(value,ordinality)
  JOIN ecology_internal.entry_exit_questions q
    ON q.week_number=v_session.week_number AND q.phase=p_phase AND q.question_number=a.ordinality::smallint;
  IF p_phase='entry' THEN
    INSERT INTO ecology_internal.entry_exit_responses
      (session_id,user_id,class_number,entry_answers,entry_submitted_at,entry_score)
    VALUES (v_session.id,v_uid,v_class_number,p_answers,v_now,v_score)
    ON CONFLICT (session_id,user_id) DO UPDATE
      SET entry_answers=EXCLUDED.entry_answers,entry_submitted_at=EXCLUDED.entry_submitted_at,entry_score=EXCLUDED.entry_score
      WHERE ecology_internal.entry_exit_responses.entry_submitted_at IS NULL
    RETURNING user_id INTO v_saved;
  ELSE
    INSERT INTO ecology_internal.entry_exit_responses
      (session_id,user_id,class_number,exit_answers,exit_submitted_at,exit_score)
    VALUES (v_session.id,v_uid,v_class_number,p_answers,v_now,v_score)
    ON CONFLICT (session_id,user_id) DO UPDATE
      SET exit_answers=EXCLUDED.exit_answers,exit_submitted_at=EXCLUDED.exit_submitted_at,exit_score=EXCLUDED.exit_score
      WHERE ecology_internal.entry_exit_responses.exit_submitted_at IS NULL
    RETURNING user_id INTO v_saved;
  END IF;
  IF v_saved IS NULL THEN RETURN jsonb_build_object('status','already_submitted'); END IF;
  RETURN jsonb_build_object('status','submitted','phase',p_phase,'score',v_score,'submitted_at',v_now,
    'arrival_status',CASE WHEN p_phase='entry' AND v_now<=v_session.on_time_cutoff_at THEN 'on_time' WHEN p_phase='entry' THEN 'late' ELSE NULL END);
END;
$function$


REVOKE ALL ON FUNCTION public.ecology_entry_exit_context() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.ecology_entry_exit_context() TO authenticated;
REVOKE ALL ON FUNCTION public.ecology_entry_exit_start(smallint, integer, integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.ecology_entry_exit_start(smallint, integer, integer) TO authenticated;
REVOKE ALL ON FUNCTION public.ecology_entry_exit_open_exit(integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.ecology_entry_exit_open_exit(integer) TO authenticated;
REVOKE ALL ON FUNCTION public.ecology_entry_exit_close() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.ecology_entry_exit_close() TO authenticated;
REVOKE ALL ON FUNCTION public.ecology_entry_exit_submit(text, jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.ecology_entry_exit_submit(text, jsonb) TO authenticated;
REVOKE ALL ON FUNCTION public.ecology_entry_exit_admin_state() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.ecology_entry_exit_admin_state() TO authenticated;
