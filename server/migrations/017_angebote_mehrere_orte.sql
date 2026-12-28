-- Ein Beratungsangebot kann an mehreren Orten stattfinden (z. B. im Showroom oder am Telefon), der Kunde wählt einen davon.
ALTER TABLE booking_offers ADD COLUMN places text[];
UPDATE booking_offers SET places = ARRAY[place];
UPDATE booking_offers SET places = '{showroom,telefon}' WHERE title = 'TV & Audio Beratung' AND place = 'showroom';
ALTER TABLE booking_offers
  ALTER COLUMN places SET NOT NULL,
  ADD CHECK (cardinality(places) > 0 AND places <@ '{showroom,vorort,telefon}'::text[]),
  DROP COLUMN place;
