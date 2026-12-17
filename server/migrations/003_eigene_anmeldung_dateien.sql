-- Unabhängig von OpenCloud: eigene Konten, Sitzungen, Projektordner auf dem Server, Kunden-Freigaben
ALTER TABLE users ALTER COLUMN opencloud_id DROP NOT NULL;
ALTER TABLE users ADD COLUMN password_hash text;
CREATE UNIQUE INDEX users_username_lower_idx ON users (lower(username));

CREATE TABLE sessions (
  token_hash    text PRIMARY KEY,
  user_id       uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  created_at    timestamptz NOT NULL DEFAULT now(),
  expires_at    timestamptz NOT NULL
);
CREATE INDEX sessions_user_idx ON sessions(user_id);

-- Ordner des Projekts relativ zum Speicherort (z. B. "Familie K/Heimkino")
ALTER TABLE projects ADD COLUMN folder text UNIQUE;

CREATE TABLE shares (
  id             uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  token          text NOT NULL UNIQUE,
  project_id     uuid NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
  folder         text NOT NULL,
  password_hash  text,
  expires_at     timestamptz,
  created_by     uuid REFERENCES users(id),
  created_at     timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX shares_project_idx ON shares(project_id);
