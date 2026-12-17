-- Kundenadresse aufteilen und Beteiligte (Architekt, Handwerker) pro Projekt
ALTER TABLE customers ADD COLUMN zip text, ADD COLUMN city text;

CREATE TABLE project_contacts (
  id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  project_id  uuid NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
  role        text NOT NULL CHECK (role IN ('architekt', 'bauleitung', 'elektriker', 'schreiner',
                'trockenbauer', 'maler', 'installateur', 'innenarchitekt', 'sonstige')),
  name        text NOT NULL,
  company     text,
  phone       text,
  email       text,
  notes       text,
  created_at  timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX project_contacts_project_idx ON project_contacts(project_id);
