CREATE OR REPLACE FUNCTION public.ecology_entry_exit_submit(p_phase text, p_answers jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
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
$function$;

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
;
