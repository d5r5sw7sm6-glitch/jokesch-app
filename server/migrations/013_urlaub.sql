-- Urlaub: Konten, Anträge, Betriebsferien und Sperrzeiten, Verlauf.
-- Resturlaub = Anspruch + Übertrag + Korrekturen − genommen − geplant (einschließlich Betriebsferien)
ALTER TABLE users
  ADD COLUMN can_approve_leave boolean NOT NULL DEFAULT false,  -- Stellvertreter des Chefs: Urlaub entscheiden
  ADD COLUMN can_manage_leave  boolean NOT NULL DEFAULT false,  -- Buchhaltung: Urlaubskonten pflegen
  ADD COLUMN entry_date        date,
  ADD COLUMN exit_date         date,
  ADD CHECK (exit_date >= entry_date);

-- Anspruch je Jahr. Fehlt ein Jahr, gilt der letzte Anspruch weiter; carry NULL = Rest des Vorjahres
CREATE TABLE leave_years (
  user_id  uuid NOT NULL REFERENCES users(id),
  year     integer NOT NULL CHECK (year BETWEEN 2000 AND 2100),
  claim    numeric(5, 1) NOT NULL CHECK (claim BETWEEN 0 AND 100),
  carry    numeric(5, 1) CHECK (carry BETWEEN -100 AND 200),
  PRIMARY KEY (user_id, year)
);

-- Arbeitstage ab einem Datum (1 = Montag … 7 = Sonntag); ohne Eintrag Montag bis Freitag
CREATE TABLE leave_workdays (
  user_id     uuid NOT NULL REFERENCES users(id),
  valid_from  date NOT NULL,
  days        integer[] NOT NULL CHECK (cardinality(days) BETWEEN 1 AND 7 AND days <@ ARRAY[1, 2, 3, 4, 5, 6, 7]),
  PRIMARY KEY (user_id, valid_from)
);

CREATE TABLE leave_corrections (
  id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id     uuid NOT NULL REFERENCES users(id),
  year        integer NOT NULL,
  days        numeric(5, 1) NOT NULL CHECK (days <> 0),
  reason      text NOT NULL,
  created_by  uuid NOT NULL REFERENCES users(id),
  created_at  timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX leave_corrections_user_idx ON leave_corrections(user_id, year);

CREATE TABLE leave_requests (
  id                 uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id            uuid NOT NULL REFERENCES users(id),
  kind               text NOT NULL CHECK (kind IN ('urlaub', 'ueberstunden', 'sonderurlaub', 'unbezahlt')),
  from_date          date NOT NULL,
  to_date            date NOT NULL,
  -- einzelner Tag: ganz, vormittag, nachmittag oder (nur Überstunden) stunden; mehrere Tage: ganz
  portion            text NOT NULL DEFAULT 'ganz' CHECK (portion IN ('ganz', 'vormittag', 'nachmittag', 'stunden')),
  minutes            integer CHECK (minutes BETWEEN 15 AND 480),
  first_half         boolean NOT NULL DEFAULT false,   -- mehrere Tage: erster Tag nur nachmittags frei
  last_half          boolean NOT NULL DEFAULT false,   -- mehrere Tage: letzter Tag nur vormittags frei
  note               text,
  status             text NOT NULL DEFAULT 'offen' CHECK (status IN ('offen', 'genehmigt', 'abgelehnt', 'storniert')),
  cancel_requested   boolean NOT NULL DEFAULT false,   -- genehmigt, der Mitarbeiter möchte stornieren
  reject_reason      text,
  created_by         uuid NOT NULL REFERENCES users(id),
  created_at         timestamptz NOT NULL DEFAULT now(),
  decided_by         uuid REFERENCES users(id),
  decided_at         timestamptz,
  calendar_event_id  text,                             -- Termin im Firmenkalender
  version            integer NOT NULL DEFAULT 1,
  CHECK (to_date >= from_date),
  CHECK (portion = 'ganz' OR from_date = to_date),
  CHECK ((portion = 'stunden') = (minutes IS NOT NULL)),
  CHECK (portion <> 'stunden' OR kind = 'ueberstunden'),
  CHECK (NOT cancel_requested OR status = 'genehmigt')
);
CREATE INDEX leave_requests_user_idx ON leave_requests(user_id, from_date);
CREATE INDEX leave_requests_open_idx ON leave_requests(from_date) WHERE status = 'offen' OR cancel_requested;
CREATE INDEX leave_requests_event_idx ON leave_requests(calendar_event_id) WHERE calendar_event_id IS NOT NULL;

-- Genehmigter Überstundenabbau steht als Freizeit auf dem Stundenkonto, ein Eintrag je Tag
ALTER TABLE overtime ADD COLUMN leave_request_id uuid REFERENCES leave_requests(id);
CREATE INDEX overtime_leave_idx ON overtime(leave_request_id) WHERE leave_request_id IS NOT NULL;

-- Betriebsferien gehen bei allen vom Konto ab, in Sperrzeiten sind keine Anträge möglich
CREATE TABLE leave_blocks (
  id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  kind        text NOT NULL CHECK (kind IN ('ferien', 'sperre')),
  name        text NOT NULL,
  from_date   date NOT NULL,
  to_date     date NOT NULL,
  created_by  uuid NOT NULL REFERENCES users(id),
  CHECK (to_date >= from_date)
);

-- Verlauf: wer hat wann was geändert. Die App löscht hier nie etwas.
CREATE TABLE leave_log (
  id          bigserial PRIMARY KEY,
  user_id     uuid REFERENCES users(id),           -- Konto; NULL = Regeln für alle
  request_id  uuid REFERENCES leave_requests(id),
  actor_id    uuid REFERENCES users(id),           -- NULL = App-Server
  text        text NOT NULL,
  created_at  timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX leave_log_user_idx ON leave_log(user_id, id);
CREATE INDEX leave_log_request_idx ON leave_log(request_id, id);

-- Hinweis auf den Resturlaub im Herbst, einmal je Jahr
CREATE TABLE leave_reminders (
  user_id  uuid NOT NULL REFERENCES users(id),
  year     integer NOT NULL,
  days     numeric(5, 1) NOT NULL,
  sent_at  timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (user_id, year)
);

ALTER TABLE news DROP CONSTRAINT news_kind_check;
ALTER TABLE news ADD CONSTRAINT news_kind_check CHECK (kind IN ('termin', 'projekt', 'ueberstunden', 'sicherheit', 'urlaub'));
