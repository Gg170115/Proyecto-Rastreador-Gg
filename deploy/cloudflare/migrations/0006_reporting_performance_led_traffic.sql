CREATE TABLE reporting_v3 (
  device_id TEXT PRIMARY KEY,
  desired INTEGER NOT NULL DEFAULT 120 CHECK (desired IN (30,60,120,300)),
  applied INTEGER CHECK (applied IN (30,60,120,300)),
  desired_modes INTEGER NOT NULL DEFAULT 0 CHECK (desired_modes BETWEEN 0 AND 15),
  applied_modes INTEGER CHECK (applied_modes BETWEEN 0 AND 15),
  checked_at INTEGER,
  traffic_bytes INTEGER CHECK (traffic_bytes BETWEEN 0 AND 9007199254740991)
);
INSERT INTO reporting_v3(device_id, desired, applied, desired_modes, applied_modes, checked_at)
SELECT device_id, desired, applied, desired_modes, applied_modes, checked_at FROM reporting;
DROP TABLE reporting;
ALTER TABLE reporting_v3 RENAME TO reporting;
