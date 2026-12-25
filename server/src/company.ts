/** Angaben der Firma für Lieferscheine und E-Mails an Kunden, wie im Impressum auf https://jokesch.de/impressum */
export const COMPANY = {
  name: "Jokesch GmbH",
  street: "Hansaallee 14-16",
  city: "40547 Düsseldorf",
  phone: "0211 55022622",
  email: "info@jokesch.de",
  website: "jokesch.de",
  manager: "Sebastian Boss",
  vatId: "DE119269666",
  /** Amtsgericht und Nummer, aus den Einkaufs-AGB auf der Impressum-Seite; null = steht nicht auf dem Lieferschein */
  register: "Amtsgericht Düsseldorf, HRB 14566" as string | null,
  /** AGB für Kunden (PDF), verlinkt auf der Impressum-Seite */
  termsUrl: "https://jokesch.de/@/file/dJ69iIg8sx5obmDJ",
};

/** Büro: bekommt auf Wunsch eine Kopie jedes Lieferscheins und die Antworten der Kunden */
export const OFFICE_EMAIL = COMPANY.email;
