-- Grundschema der Jokesch-App
CREATE TABLE users (
  id            uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  opencloud_id  text NOT NULL UNIQUE,
  username      text NOT NULL,
  display_name  text NOT NULL,
  email         text,
  role          text NOT NULL DEFAULT 'mitarbeiter'
                CHECK (role IN ('admin', 'projektleiter', 'mitarbeiter')),
  active        boolean NOT NULL DEFAULT true,
  created_at    timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE customers (
  id            uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  name          text NOT NULL,
  contact_name  text,
  email         text,
  phone         text,
  address       text,
  notes         text,
  hiw_id        text UNIQUE,          -- Kundennummer in der Warenwirtschaft HIW (später)
  created_at    timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE projects (
  id                  uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  customer_id         uuid NOT NULL REFERENCES customers(id) ON DELETE RESTRICT,
  name                text NOT NULL,
  description         text,
  status              text NOT NULL DEFAULT 'aktiv'
                      CHECK (status IN ('aktiv', 'pausiert', 'abgeschlossen')),
  all_members         boolean NOT NULL DEFAULT false,
  opencloud_drive_id  text UNIQUE,
  opencloud_web_url   text,
  created_by          uuid REFERENCES users(id),
  created_at          timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX projects_customer_idx ON projects(customer_id);

CREATE TABLE project_members (
  project_id  uuid NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
  user_id     uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  PRIMARY KEY (project_id, user_id)
);

-- Chats (Phase 3): ein globaler Chat und je ein Chat pro Projekt
CREATE TABLE chats (
  id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  kind        text NOT NULL CHECK (kind IN ('global', 'project')),
  project_id  uuid UNIQUE REFERENCES projects(id) ON DELETE CASCADE,
  CHECK ((kind = 'global') = (project_id IS NULL))
);
CREATE UNIQUE INDEX chats_one_global ON chats(kind) WHERE kind = 'global';
INSERT INTO chats (kind) VALUES ('global');

CREATE TABLE messages (
  id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  chat_id     uuid NOT NULL REFERENCES chats(id) ON DELETE CASCADE,
  user_id     uuid NOT NULL REFERENCES users(id),
  body        text NOT NULL,
  created_at  timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX messages_chat_time_idx ON messages(chat_id, created_at);
