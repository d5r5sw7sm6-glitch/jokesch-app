-- Lieferscheine vom iPad: Entwurf (Daten der App als JSON), nach der Unterschrift gesperrt und als PDF auf der Freigabe.
CREATE TABLE delivery_notes (
  id            uuid PRIMARY KEY,               -- vergibt die App, damit wiederholtes Senden nichts doppelt anlegt
  number        text UNIQUE,                    -- „LS-2027-0012“, erst ab dem Abgleich
  customer_name text NOT NULL,
  data          jsonb NOT NULL,                 -- Inhalt des Entwurfs, Aufbau bestimmt die App
  status        text NOT NULL DEFAULT 'entwurf' CHECK (status IN ('entwurf', 'fertig')),
  project_id    uuid REFERENCES projects(id) ON DELETE SET NULL,  -- NULL = Ablage unter „Daten“
  file_path     text,                           -- Pfad des PDFs im Projektordner bzw. unter „Daten“
  signed_by     text,                           -- NULL bei „fertig“ = Kunde war nicht da
  finished_at   timestamptz,
  mails         jsonb NOT NULL DEFAULT '[]',    -- verschickte E-Mails: an wen, wann, mit AGB?
  created_by    uuid REFERENCES users(id) ON DELETE SET NULL,
  created_at    timestamptz NOT NULL DEFAULT now(),
  updated_at    timestamptz NOT NULL DEFAULT now(),
  CHECK (status = 'entwurf' OR (number IS NOT NULL AND file_path IS NOT NULL AND finished_at IS NOT NULL))
);
CREATE INDEX delivery_notes_created_by_idx ON delivery_notes (created_by, updated_at DESC);

-- Fortlaufende Nummer je Jahr
CREATE TABLE delivery_note_numbers (
  year  integer PRIMARY KEY,
  last  integer NOT NULL
);
