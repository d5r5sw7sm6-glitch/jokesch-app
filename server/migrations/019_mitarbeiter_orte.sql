-- Wo ein Mitarbeiter Termine übernimmt, z. B. nur im Haus und nicht beim Kunden. Bisherige bleiben überall buchbar.
ALTER TABLE booking_staff ADD COLUMN places text[] NOT NULL DEFAULT '{showroom,vorort,telefon,video}'
  CHECK (cardinality(places) > 0 AND places <@ '{showroom,vorort,telefon,video}'::text[]);
