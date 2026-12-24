-- ProMap (iPad-App für Projektmappen): Dateien liegen im Ordner „ProMap“ der Freigabe, hier steht nur das Verzeichnis
-- dazu, damit der Abgleich nicht jedes Mal die Platte durchsuchen muss.
ALTER TABLE users
  ADD COLUMN can_edit_promap boolean NOT NULL DEFAULT false;  -- Mappen anlegen, ändern, löschen; gilt auch für Admins nur, wenn gesetzt

CREATE TABLE promap_files (
  path      text PRIMARY KEY,                   -- <Mappe>/mappe.json, <Mappe>/seiten/<Seite>/…
  size      bigint NOT NULL,
  sha256    text NOT NULL,
  modified  timestamptz NOT NULL DEFAULT clock_timestamp(),  -- Zeit des Servers, auch beim Löschen
  deleted   boolean NOT NULL DEFAULT false,     -- bleibt stehen, damit andere Geräte vom Löschen erfahren
  content   json                                -- nur bei mappe.json, für die Übersicht
);
CREATE INDEX promap_files_modified_idx ON promap_files(modified);
