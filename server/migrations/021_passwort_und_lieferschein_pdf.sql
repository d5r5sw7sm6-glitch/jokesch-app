-- Wer das Passwort eines Kontos zuletzt gesetzt hat (er selbst oder jemand mit Benutzerverwaltung). NULL = vor dieser Änderung gesetzt.
ALTER TABLE users ADD COLUMN password_set_by uuid REFERENCES users(id) ON DELETE SET NULL;

-- Prüfsumme des unterschriebenen PDFs. NULL = vor dieser Änderung abgeschlossen, dann wird nicht verglichen.
ALTER TABLE delivery_notes ADD COLUMN file_sha256 text;
