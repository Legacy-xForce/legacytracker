import { Pool } from "pg";

const connectionString =
  process.env.DATABASE_URL || "postgres://localhost:5432/legacytracker";

const pool = new Pool({
  connectionString,
  max: 10,
});

// An idle client can fail (the database restarts, the network drops). Without
// a listener that error is unhandled and takes the whole process down; log it
// and let the pool discard the client instead.
pool.on("error", (error) => {
  console.error("[db] idle client error", error);
});

export default pool;
