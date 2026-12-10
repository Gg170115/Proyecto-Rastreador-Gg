CREATE TABLE reporting (
  device_id TEXT PRIMARY KEY,
  desired INTEGER NOT NULL DEFAULT 120 CHECK (desired IN (30,60,120,300)),
  applied INTEGER CHECK (applied IN (30,60,120,300))
);
