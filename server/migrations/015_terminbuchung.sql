-- Online-Terminbuchung auf der Website. Aus, bis sie unter /terminbuchung eingeschaltet wird.
CREATE TABLE booking_settings (
  only_row         boolean PRIMARY KEY DEFAULT true CHECK (only_row),
  enabled          boolean NOT NULL DEFAULT false,
  horizon_days     integer NOT NULL DEFAULT 21 CHECK (horizon_days BETWEEN 1 AND 60),    -- so weit voraus buchbar
  lead_hours       integer NOT NULL DEFAULT 14 CHECK (lead_hours BETWEEN 0 AND 336),     -- frühestens so viele Stunden ab jetzt
  cancel_hours     integer NOT NULL DEFAULT 1 CHECK (cancel_hours BETWEEN 0 AND 336),    -- Absage bis so viele Stunden vorher
  step_minutes     integer NOT NULL DEFAULT 60 CHECK (step_minutes IN (15, 30, 60)),     -- Abstand der angebotenen Zeiten
  block_unassigned boolean NOT NULL DEFAULT true,   -- Termine mit Uhrzeit, die niemandem zugeordnet sind, sperren alle
  -- abends auf Anfrage: Kunden wünschen sich eine Zeit, ein Mitarbeiter sagt zu oder ab; leere Tage = aus
  evening_from     text NOT NULL DEFAULT '18:00',
  evening_to       text NOT NULL DEFAULT '20:00',
  evening_days     integer[] NOT NULL DEFAULT '{1,2,3,4,5}' CHECK (evening_days <@ ARRAY[1, 2, 3, 4, 5, 6, 7]),
  mail_to          text                             -- zusätzlicher Empfänger für Buchungen und Absagen
);
INSERT INTO booking_settings DEFAULT VALUES;

-- Wer gebucht werden kann. hours: {"1": {"vormittag": ["09:00", "13:00"], "abend": …}, …}, 1 = Montag … 7 = Sonntag
CREATE TABLE booking_staff (
  user_id      uuid PRIMARY KEY REFERENCES users(id),
  public_name  text NOT NULL,                       -- so heißt „Ihr Fachplaner“ für Kunden
  hours        jsonb NOT NULL DEFAULT '{}'
);

-- Zeiten, in denen jemand nicht buchbar ist. Genehmigter Urlaub aus der App (leave_requests) zählt zusätzlich.
CREATE TABLE booking_absences (
  id           uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id      uuid NOT NULL REFERENCES booking_staff(user_id) ON DELETE CASCADE,
  from_date    date NOT NULL,
  to_date      date NOT NULL,
  from_minute  integer NOT NULL DEFAULT 0 CHECK (from_minute BETWEEN 0 AND 1439),    -- an jedem Tag des Zeitraums, in Minuten ab 0 Uhr
  to_minute    integer NOT NULL DEFAULT 1440 CHECK (to_minute BETWEEN 1 AND 1440),
  note         text,
  CHECK (to_date >= from_date),
  CHECK (to_minute > from_minute)
);

CREATE TABLE booking_offers (
  id              uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  position        integer NOT NULL DEFAULT 0,
  title           text NOT NULL,
  description     text NOT NULL DEFAULT '',
  minutes         integer NOT NULL CHECK (minutes BETWEEN 5 AND 480),
  buffer_minutes  integer NOT NULL DEFAULT 0 CHECK (buffer_minutes BETWEEN 0 AND 240),   -- Abstand davor und danach, z. B. Anfahrt
  place           text NOT NULL CHECK (place IN ('showroom', 'vorort', 'telefon')),
  parts           text[] NOT NULL DEFAULT '{vormittag,nachmittag,abend}' CHECK (parts <@ '{vormittag,nachmittag,abend}'::text[]),
  active          boolean NOT NULL DEFAULT true
);

CREATE TABLE booking_offer_staff (
  offer_id  uuid NOT NULL REFERENCES booking_offers(id) ON DELETE CASCADE,
  user_id   uuid NOT NULL REFERENCES booking_staff(user_id) ON DELETE CASCADE,
  PRIMARY KEY (offer_id, user_id)
);

-- Buchungen. 90 Tage nach dem Termin löscht der Server sie (Datenschutz).
CREATE TABLE bookings (
  id                 uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  token_hash         text NOT NULL UNIQUE,          -- Link zum Absagen in der E-Mail
  offer_id           uuid REFERENCES booking_offers(id) ON DELETE SET NULL,
  offer_title        text NOT NULL,
  place              text NOT NULL,
  buffer_minutes     integer NOT NULL,
  user_id            uuid NOT NULL REFERENCES users(id),
  staff_name         text NOT NULL,
  starts_at          timestamptz NOT NULL,
  ends_at            timestamptz NOT NULL,
  name               text NOT NULL,
  email              text NOT NULL,
  phone              text NOT NULL,
  address            text,
  message            text,
  calendar_event_id  text NOT NULL,
  created_at         timestamptz NOT NULL DEFAULT now(),
  cancelled_at       timestamptz,
  cancelled_by       text CHECK (cancelled_by IN ('kunde', 'firma')),
  CHECK (ends_at > starts_at)
);
CREATE INDEX bookings_start_idx ON bookings(starts_at);
CREATE INDEX bookings_event_idx ON bookings(calendar_event_id);

-- Anfragen für den Abend; 90 Tage nach dem Wunschtermin löscht der Server sie
CREATE TABLE booking_requests (
  id           uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  offer_id     uuid REFERENCES booking_offers(id) ON DELETE SET NULL,
  offer_title  text NOT NULL,
  place        text NOT NULL,
  starts_at    timestamptz NOT NULL,
  ends_at      timestamptz NOT NULL,
  name         text NOT NULL,
  email        text NOT NULL,
  phone        text NOT NULL,
  address      text,
  message      text,
  status       text NOT NULL DEFAULT 'offen' CHECK (status IN ('offen', 'zugesagt', 'abgelehnt')),
  created_at   timestamptz NOT NULL DEFAULT now(),
  CHECK (ends_at > starts_at)
);
CREATE INDEX booking_requests_open_idx ON booking_requests(starts_at) WHERE status = 'offen';

INSERT INTO booking_offers (position, title, description, minutes, buffer_minutes, place) VALUES
  (10, 'Termin vor Ort', 'Wir kommen zu Ihnen nach Hause oder auf Ihre Baustelle, im Umkreis von 100 km um Düsseldorf. Für andere Orte rufen Sie uns bitte an.', 60, 30, 'vorort'),
  (20, 'Besuch im Showroom', 'Wir nehmen uns Zeit für Sie in unserem Showroom in Düsseldorf-Oberkassel.', 60, 0, 'showroom'),
  (30, 'Rückruf', 'Sie interessieren sich für unsere Produkte oder eine Planung? Wir rufen Sie zur gewünschten Zeit an.', 20, 0, 'telefon'),
  (40, 'Canvas HiFi Vorführung', 'Das Design-Soundsystem für Ihren Fernseher, bei uns planen und testen.', 15, 0, 'showroom'),
  (50, 'Devialet Dione oder Phantom Vorführung', 'Erleben Sie die Soundbar Dione oder den Streaming-Lautsprecher Phantom live.', 30, 0, 'showroom'),
  (60, 'Laser-TV Beratung', 'Großes Kino im Wohnzimmer, unsichtbar verstaut: Wir planen Ihren Kurzdistanzbeamer mit passendem Möbel.', 30, 0, 'showroom'),
  (70, 'TV & Audio Beratung', 'Sie suchen einen neuen Fernseher oder eine Audiolösung? Beschreiben Sie uns kurz Ihr Projekt.', 30, 0, 'showroom'),
  (80, 'E-Kamin Beratung', 'Besuchen Sie unsere Ausstellung und lassen Sie sich zu elektrischen Kaminen beraten.', 30, 0, 'showroom'),
  (90, 'WLAN im ganzen Haus', 'Für guten Empfang in jedem Raum. Bitte nennen Sie uns die ungefähre Wohnfläche und Ihren Internetanbieter.', 20, 30, 'vorort'),
  (100, 'Individuelle Beratung zu Hause', 'Beschreiben Sie uns kurz, worum es bei Ihrem Projekt geht.', 60, 30, 'vorort');
