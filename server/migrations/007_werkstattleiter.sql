-- Rolle „Werkstattleiter“: wie ein Admin, aber jede Funktion einzeln abschaltbar.
-- Die Spalten gelten nur für diese Rolle; die Rechte für Überstunden stehen schon in 005.
ALTER TABLE users DROP CONSTRAINT users_role_check;
ALTER TABLE users ADD CONSTRAINT users_role_check
  CHECK (role IN ('admin', 'werkstattleiter', 'projektleiter', 'mitarbeiter'));
ALTER TABLE users
  ADD COLUMN can_see_all_projects  boolean NOT NULL DEFAULT false,  -- auch Projekte ohne Mitgliedschaft
  ADD COLUMN can_manage_projects   boolean NOT NULL DEFAULT false,  -- Kunden, Projekte, Mitglieder, Kunden-Links, Löschen
  ADD COLUMN can_edit_calendar     boolean NOT NULL DEFAULT false,  -- alle Termine ändern und löschen
  ADD COLUMN can_manage_users      boolean NOT NULL DEFAULT false;  -- Konten verwalten (außer Admins und Werkstattleiter)
