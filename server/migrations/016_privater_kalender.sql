-- Private Termine als „Termin privat“ im Firmenkalender. Das iPhone schickt nur die Zeiten, nie Titel, Ort oder Notizen.
CREATE TABLE private_calendars (
  user_id      uuid PRIMARY KEY REFERENCES users(id),
  device_id    uuid NOT NULL,                       -- nur dieses Gerät überträgt, sonst löschten sich zwei gegenseitig die Zeiten
  device_name  text NOT NULL,
  synced_at    timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE private_blocks (
  id                 uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id            uuid NOT NULL REFERENCES users(id),
  starts             text NOT NULL,                 -- Zeitpunkt (UTC) oder bei ganztägigen das Datum, wie im Kalender
  ends               text NOT NULL,                 -- ganztägig: Tag nach dem letzten Tag
  all_day            boolean NOT NULL,
  ends_at            timestamptz NOT NULL,
  removed            boolean NOT NULL DEFAULT false, -- privat gelöscht oder verschoben, muss noch aus dem Firmenkalender
  calendar_event_id  text,                          -- NULL = steht noch nicht im Firmenkalender
  UNIQUE (user_id, starts, ends, all_day)
);
CREATE INDEX private_blocks_event_idx ON private_blocks(calendar_event_id) WHERE calendar_event_id IS NOT NULL;
