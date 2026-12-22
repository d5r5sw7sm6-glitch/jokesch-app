-- Farbe im HIW-Kalender je Benutzer: die HIW-Unterkategorie, die neue Termine dieses Benutzers bekommen.
-- Name und Farbe werden mitgespeichert, damit ein Termin auch ohne Abfrage bei HIW das richtige „[Name]“ bekommt.
ALTER TABLE users
  ADD COLUMN hiw_kategorie        integer,
  ADD COLUMN hiw_kategorie_name   text,
  ADD COLUMN hiw_kategorie_farbe  text;   -- „#RRGGBB“ oder NULL
