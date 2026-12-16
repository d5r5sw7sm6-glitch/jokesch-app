import { buildApp } from "./app.js";
import { loadConfig } from "./config.js";
import { createDb } from "./db.js";
import { migrate } from "./migrate.js";
import { HttpOpenCloud } from "./opencloud.js";

const config = loadConfig();
const db = createDb(config.DATABASE_URL);
await migrate(db);
const app = buildApp({ db, oc: new HttpOpenCloud(config.OPENCLOUD_URL), config, logger: true });
await app.listen({ port: config.PORT, host: "0.0.0.0" });
