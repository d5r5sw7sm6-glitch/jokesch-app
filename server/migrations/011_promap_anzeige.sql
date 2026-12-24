-- ProMap in der Jokesch-App: Häkchen „In der Jokesch-App zeigen“, Zuordnung zu einem Projekt und Suche.
CREATE TABLE promap_shown (
  journal     text PRIMARY KEY,                 -- UUID der Mappe; Zeile vorhanden = Häkchen gesetzt
  -- Zugeordnetes Projekt, NULL = eigener Eintrag für alle. Verschwindet das Projekt, geht auch das Häkchen aus,
  -- sonst wäre die Mappe danach für alle zu sehen.
  project_id  uuid REFERENCES projects(id) ON DELETE CASCADE,
  shown_at    timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX promap_shown_project_idx ON promap_shown (project_id);

-- Suchtext aus mappe.json bzw. erkannt.txt, klein geschrieben und ohne Akzente. Vorhandene Dateien trägt der Server
-- beim Start nach (NULL = noch nicht gelesen).
ALTER TABLE promap_files ADD COLUMN search text;
