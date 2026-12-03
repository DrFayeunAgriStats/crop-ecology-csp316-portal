-- Keep internal attendance tables private and require a fresh prefix every class.
ALTER TABLE ecology_internal.student_roster ENABLE ROW LEVEL SECURITY;
ALTER TABLE ecology_internal.attendance_sessions
  ADD CONSTRAINT attendance_sessions_prefix_key UNIQUE (prefix);