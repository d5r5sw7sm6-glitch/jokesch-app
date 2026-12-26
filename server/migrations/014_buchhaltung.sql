-- Rolle „Buchhaltung“: startet mit „Übersicht sehen“, „Freizeit buchen“ und „Urlaubskonten pflegen“ (Rechte aus 005 und 013).
ALTER TABLE users DROP CONSTRAINT users_role_check;
ALTER TABLE users ADD CONSTRAINT users_role_check
  CHECK (role IN ('admin', 'werkstattleiter', 'buchhaltung', 'projektleiter', 'mitarbeiter'));
