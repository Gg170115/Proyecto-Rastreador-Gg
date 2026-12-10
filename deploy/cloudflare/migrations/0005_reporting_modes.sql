ALTER TABLE reporting ADD COLUMN desired_modes INTEGER NOT NULL DEFAULT 0 CHECK (desired_modes BETWEEN 0 AND 3);
ALTER TABLE reporting ADD COLUMN applied_modes INTEGER CHECK (applied_modes BETWEEN 0 AND 3);
ALTER TABLE reporting ADD COLUMN checked_at INTEGER;
