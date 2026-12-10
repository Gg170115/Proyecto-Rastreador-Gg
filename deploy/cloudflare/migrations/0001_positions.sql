CREATE TABLE IF NOT EXISTS sync_state (
  singleton INTEGER PRIMARY KEY CHECK (singleton = 1),
  epoch TEXT NOT NULL,
  revision INTEGER NOT NULL DEFAULT 0
);
INSERT OR IGNORE INTO sync_state(singleton, epoch, revision)
VALUES (1, lower(hex(randomblob(16))), 0);

CREATE TABLE IF NOT EXISTS positions (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  device_id TEXT NOT NULL,
  recorded_at TEXT NOT NULL,
  latitude REAL NOT NULL,
  longitude REAL NOT NULL,
  speed_kmh REAL NOT NULL DEFAULT 0,
  altitude_m REAL,
  battery_percent REAL,
  signal_dbm REAL,
  satellites INTEGER,
  revision INTEGER NOT NULL,
  UNIQUE(device_id, recorded_at)
);
CREATE INDEX IF NOT EXISTS positions_device_revision ON positions(device_id, revision);
CREATE INDEX IF NOT EXISTS positions_retention ON positions(recorded_at);
