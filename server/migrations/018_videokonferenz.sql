-- Beratungstermine auch als Videokonferenz; den Link schickt der Mitarbeiter
ALTER TABLE booking_offers DROP CONSTRAINT booking_offers_places_check;
ALTER TABLE booking_offers ADD CONSTRAINT booking_offers_places_check
  CHECK (cardinality(places) > 0 AND places <@ '{showroom,vorort,telefon,video}'::text[]);
