-- Neuigkeiten je Benutzer (Termine, Projekte, Überstunden) und Geräte für Mitteilungen.
-- Ungelesene Chat-Nachrichten stehen nicht hier, sie ergeben sich aus messages und chat_reads.
CREATE TABLE news (
  id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id     uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,   -- Empfänger
  kind        text NOT NULL CHECK (kind IN ('termin', 'projekt', 'ueberstunden')),
  ref         text NOT NULL,                    -- Termin-, Projekt- bzw. Eintrags-ID
  personal    boolean NOT NULL,                 -- betrifft genau diesen Benutzer (sonst: Neues für alle)
  title       text NOT NULL,
  body        text NOT NULL,
  created_at  timestamptz NOT NULL DEFAULT now(),
  read_at     timestamptz
);
-- Je Termin/Projekt/Eintrag höchstens eine ungelesene Neuigkeit, sonst zählt jede kleine Änderung mit
CREATE UNIQUE INDEX news_unread_idx ON news(user_id, kind, ref) WHERE read_at IS NULL;
CREATE INDEX news_created_idx ON news(created_at);

-- iPhones und iPads; endet die Anmeldung, verschwindet auch das Gerät
CREATE TABLE devices (
  token         text PRIMARY KEY,
  user_id       uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  session_hash  text NOT NULL REFERENCES sessions(token_hash) ON DELETE CASCADE,
  sandbox       boolean NOT NULL,               -- aus Xcode installiert (Apples Testumgebung)
  updated_at    timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX devices_user_idx ON devices(user_id);
CREATE INDEX devices_session_idx ON devices(session_hash);

-- Zuletzt gesehener Stand der Termine, um neue, geänderte und abgesagte zu erkennen (auch aus HIW und Google)
CREATE TABLE calendar_seen (
  event_id    text PRIMARY KEY,
  event       jsonb NOT NULL,
  updated_at  timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE calendar_watch (
  only_row    boolean PRIMARY KEY DEFAULT true CHECK (only_row),
  seen_until  timestamptz NOT NULL              -- bis zu diesem Tag sind die Termine schon bekannt
);
