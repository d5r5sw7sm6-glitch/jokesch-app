-- Chat (Phase 3): Anhänge, Standort, Reaktionen und Lesestand
ALTER TABLE messages ADD COLUMN latitude double precision;
ALTER TABLE messages ADD COLUMN longitude double precision;
ALTER TABLE messages ADD COLUMN address text;
ALTER TABLE messages ALTER COLUMN body SET DEFAULT '';

-- Anhänge werden zuerst hochgeladen (message_id leer) und beim Senden der Nachricht zugeordnet
CREATE TABLE chat_attachments (
  id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  chat_id     uuid NOT NULL REFERENCES chats(id) ON DELETE CASCADE,
  message_id  uuid REFERENCES messages(id) ON DELETE CASCADE,
  user_id     uuid NOT NULL REFERENCES users(id),
  kind        text NOT NULL CHECK (kind IN ('image', 'file')),
  file_name   text NOT NULL,
  size        integer NOT NULL,
  data        bytea NOT NULL,
  created_at  timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX chat_attachments_message_idx ON chat_attachments(message_id);

CREATE TABLE message_reactions (
  message_id  uuid NOT NULL REFERENCES messages(id) ON DELETE CASCADE,
  user_id     uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  emoji       text NOT NULL,
  PRIMARY KEY (message_id, user_id, emoji)
);

CREATE TABLE chat_reads (
  chat_id       uuid NOT NULL REFERENCES chats(id) ON DELETE CASCADE,
  user_id       uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  last_read_at  timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (chat_id, user_id)
);
