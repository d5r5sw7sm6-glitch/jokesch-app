-- Überstunden und Freizeit: Mitarbeiter tragen ein, berechtigte Personen geben frei.
-- Stand eines Mitarbeiters = Anfangsstand + freigegebene Überstunden − freigegebene Freizeit
ALTER TABLE users
  ADD COLUMN can_view_overtime     boolean NOT NULL DEFAULT false,  -- Übersicht aller Stundenkonten
  ADD COLUMN can_approve_overtime  boolean NOT NULL DEFAULT false,  -- Anträge freigeben und ablehnen
  ADD COLUMN can_book_time_off     boolean NOT NULL DEFAULT false,  -- Freizeit und Anfangsstand buchen
  ADD COLUMN notify_overtime       boolean NOT NULL DEFAULT false;  -- E-Mail bei neuen Anträgen (an users.email)

CREATE TABLE overtime (
  id             uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id        uuid NOT NULL REFERENCES users(id),
  kind           text NOT NULL CHECK (kind IN ('ueberstunden', 'freizeit', 'anfangsstand')),
  work_date      date NOT NULL,
  minutes        integer NOT NULL CHECK (kind = 'anfangsstand' OR minutes BETWEEN 1 AND 1440),
  customer_name  text,                 -- freiwillig: Name aus HIW oder frei eingetippt
  hiw_kundnr     integer,              -- nur gesetzt, wenn der Kunde aus HIW gewählt wurde
  note           text,
  status         text NOT NULL DEFAULT 'offen' CHECK (status IN ('offen', 'freigegeben', 'abgelehnt')),
  created_by     uuid NOT NULL REFERENCES users(id),  -- anders als user_id: vom Büro gebucht
  decided_by     uuid REFERENCES users(id),
  decided_at     timestamptz,
  reject_reason  text,
  -- Zählt bei jeder Änderung hoch, damit niemand einen inzwischen geänderten Eintrag freigibt
  version        integer NOT NULL DEFAULT 1,
  created_at     timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX overtime_user_date_idx ON overtime(user_id, work_date);
CREATE INDEX overtime_date_idx ON overtime(work_date);
CREATE INDEX overtime_open_idx ON overtime(status) WHERE status = 'offen';
CREATE UNIQUE INDEX overtime_one_start_idx ON overtime(user_id) WHERE kind = 'anfangsstand';
