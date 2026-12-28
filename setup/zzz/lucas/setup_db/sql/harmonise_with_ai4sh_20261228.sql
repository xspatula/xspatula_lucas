-- Harmonise an existing LUCAS-repo database (lucas, synthetic) with the ai4sh table definitions.
-- 2026-12-28. Run as the table owner (karttur):
--   psql -h localhost -U karttur -d lucas     -v ON_ERROR_STOP=1 -f harmonise_with_ai4sh_20261228.sql
--   psql -h localhost -U karttur -d synthetic -v ON_ERROR_STOP=1 -f harmonise_with_ai4sh_20261228.sql
-- Idempotent: safe to run twice. Afterwards re-run setup_db.ipynb (main pass + audit cell)
-- to create the tables that are missing here and re-apply grants and audit triggers.

BEGIN;

-- 1. observation_measurement: detection-limit and uncertainty flags (constant default: no table rewrite).
ALTER TABLE observation.observation_measurement
    ADD COLUMN IF NOT EXISTS below_dl  BOOLEAN DEFAULT false,
    ADD COLUMN IF NOT EXISTS uncertain BOOLEAN DEFAULT false;

-- 2. Old Beerkan layout (observation_id + infiltration_beerkan_time) -> ai4sh layout.
--    Dropped only if empty; setup_db.ipynb recreates infiltration_beerkan in the new layout.
DO $$
BEGIN
    IF to_regclass('observation.infiltration_beerkan_time') IS NOT NULL THEN
        IF EXISTS (SELECT 1 FROM observation.infiltration_beerkan_time) THEN
            RAISE EXCEPTION 'observation.infiltration_beerkan_time has rows - not dropped';
        END IF;
        DROP TABLE observation.infiltration_beerkan_time;
    END IF;
    -- the old layout is recognised by its observation_id column
    IF EXISTS (SELECT 1 FROM information_schema.columns
               WHERE table_schema = 'observation' AND table_name = 'infiltration_beerkan'
                 AND column_name = 'observation_id') THEN
        IF EXISTS (SELECT 1 FROM observation.infiltration_beerkan) THEN
            RAISE EXCEPTION 'observation.infiltration_beerkan (old layout) has rows - not dropped';
        END IF;
        DROP TABLE observation.infiltration_beerkan;
    END IF;
END $$;

-- 3. observation_provision_serial_nr.provision_serial_nr_id -> FK (fails if orphan ids exist).
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint
                   WHERE conrelid = 'observation.observation_provision_serial_nr'::regclass
                     AND contype = 'f'
                     AND confrelid = 'observation_utility.provision_serial_nr'::regclass) THEN
        ALTER TABLE observation.observation_provision_serial_nr
            ADD CONSTRAINT observation_provision_serial_nr_provision_serial_nr_id_fkey
            FOREIGN KEY (provision_serial_nr_id) REFERENCES observation_utility.provision_serial_nr (id);
    END IF;
END $$;

COMMIT;

-- Missing tables (created by re-running setup_db.ipynb, not here):
--   observation.campaign_provision_depth_limit, observation.observation_log_algorithm,
--   observation_utility.detection_limit_solve, observation_utility.detection_limit,
--   observation.infiltration_beerkan (new layout).
--
-- For the ai4sh database only step 3 applies:
--   psql -h localhost -U karttur -d ai4sh -v ON_ERROR_STOP=1 -c "ALTER TABLE observation.observation_provision_serial_nr ADD CONSTRAINT observation_provision_serial_nr_provision_serial_nr_id_fkey FOREIGN KEY (provision_serial_nr_id) REFERENCES observation_utility.provision_serial_nr (id);"
