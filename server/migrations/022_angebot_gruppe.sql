-- Überschrift, unter der das Angebot auf der Website steht; leer = ohne Überschrift
ALTER TABLE booking_offers ADD COLUMN group_title text NOT NULL DEFAULT '';
