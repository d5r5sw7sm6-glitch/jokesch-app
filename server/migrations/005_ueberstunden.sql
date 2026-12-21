-- Überstunden: Mitarbeiter tragen ein, Freigeber oder Admins geben frei
ALTER TABLE users ADD COLUMN can_approve_overtime boolean NOT NULL DEFAULT false;

CREATE TABLE overtime (
  id             uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id        uuid NOT NULL REFERENCES users(id),
  work_date      date NOT NULL,
  minutes        integer NOT NULL CHECK (minutes BETWEEN 1 AND 1440),
  customer_name  text,                 -- freiwillig: Name aus HIW oder frei eingetippt
  hiw_kundnr     integer,              -- nur gesetzt, wenn der Kunde aus HIW gewählt wurde
  note           text,
  status         text NOT NULL DEFAULT 'offen' CHECK (status IN ('offen', 'freigegeben', 'abgelehnt')),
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
