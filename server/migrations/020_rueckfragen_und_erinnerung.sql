-- Rückfragen je Angebot: [{"frage": "Wie groß ist der Raum?", "antworten": ["Bis 20 m²", "Größer"]}], ohne Antworten = freier Text
ALTER TABLE booking_offers ADD COLUMN questions jsonb NOT NULL DEFAULT '[]';

ALTER TABLE booking_settings
  -- hier dürfen Kunden Fotos und Pläne mitschicken
  ADD COLUMN file_places text[] NOT NULL DEFAULT '{}' CHECK (file_places <@ '{showroom,vorort,telefon,video}'::text[]),
  -- hier geht am Tag vorher eine Erinnerung raus
  ADD COLUMN reminder_places text[] NOT NULL DEFAULT '{}' CHECK (reminder_places <@ '{showroom,vorort,telefon,video}'::text[]),
  -- Hinweise in Bestätigung und Erinnerung: {"showroom": {"anfahrt": "…", "vorbereitung": "…"}}
  ADD COLUMN notes jsonb NOT NULL DEFAULT '{}',
  -- Bitte um eine Bewertung am Tag danach, nur mit Einwilligung des Kunden; ohne Link aus
  ADD COLUMN review_url text,
  ADD COLUMN review_places text[] NOT NULL DEFAULT '{}' CHECK (review_places <@ '{showroom,vorort,telefon,video}'::text[]);

ALTER TABLE bookings
  ADD COLUMN answers jsonb NOT NULL DEFAULT '[]',    -- [{"frage": "…", "antwort": "…"}]
  ADD COLUMN files_folder text,                      -- Ordner mit Fotos und Plänen des Kunden
  ADD COLUMN review_ok boolean NOT NULL DEFAULT false,
  ADD COLUMN reminder_token_hash text UNIQUE,        -- eigener Link zum Absagen in der Erinnerung
  ADD COLUMN reminded_at timestamptz,
  ADD COLUMN review_asked_at timestamptz;

ALTER TABLE booking_requests
  ADD COLUMN answers jsonb NOT NULL DEFAULT '[]',
  ADD COLUMN files_folder text,
  ADD COLUMN review_ok boolean NOT NULL DEFAULT false;
