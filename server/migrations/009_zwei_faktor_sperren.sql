-- Zwei-Faktor-Anmeldung (Einmal-Codes aus einer Authenticator-App) und Sperre von Adressen nach falschen Anmeldungen

-- Eigener Schlüssel je Administrator; *_pending gilt erst nach der Bestätigung mit einem Code
CREATE TABLE totp_secrets (
  scope       text PRIMARY KEY,                 -- Benutzer-ID eines Administrators oder 'mitarbeiter' (gemeinsamer Schlüssel)
  secret      text,
  pending     text,
  created_by  uuid REFERENCES users(id) ON DELETE SET NULL,
  created_at  timestamptz NOT NULL DEFAULT now()
);
-- Jeder Code gilt nur einmal (step = Zeitfenster von 30 Sekunden)
CREATE TABLE totp_used (
  scope    text NOT NULL,
  step     bigint NOT NULL,
  used_at  timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (scope, step)
);
-- Notfall-Codes der Administratoren, jeder einmal gültig
CREATE TABLE recovery_codes (
  user_id    uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  code_hash  text NOT NULL,
  PRIMARY KEY (user_id, code_hash)
);
CREATE TABLE security_settings (
  only_row       boolean PRIMARY KEY DEFAULT true CHECK (only_row),
  code_required  boolean NOT NULL DEFAULT false  -- true: jede neue Anmeldung braucht einen Code
);
INSERT INTO security_settings DEFAULT VALUES;

-- Anmeldeversuche je Adresse; richtige verschwinden wieder, falsche nach 24 Stunden
CREATE TABLE login_attempts (
  id       bigserial PRIMARY KEY,
  address  text NOT NULL,
  subject  text NOT NULL,                       -- Prüfsumme des Kontos bzw. Kunden-Links, nie der eingegebene Text
  failed   boolean NOT NULL DEFAULT false,      -- false: wird gerade geprüft
  at       timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX login_attempts_address_idx ON login_attempts(address, at);
CREATE INDEX login_attempts_at_idx ON login_attempts(at);

CREATE TABLE blocked_addresses (
  address     text PRIMARY KEY,
  reason      text NOT NULL,                    -- zuletzt betroffenes Konto bzw. Kunden-Link
  blocked_at  timestamptz NOT NULL DEFAULT now(),
  until       timestamptz NOT NULL
);

ALTER TABLE news DROP CONSTRAINT news_kind_check;
ALTER TABLE news ADD CONSTRAINT news_kind_check CHECK (kind IN ('termin', 'projekt', 'ueberstunden', 'sicherheit'));
