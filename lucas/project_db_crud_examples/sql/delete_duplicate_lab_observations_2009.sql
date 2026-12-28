-- Delete the duplicate LUCAS 2009 lab observations (2026-12-28).
--
-- LUCAS.SOIL_corr.csv has 26 POINT_IDs with two rows: two spectra scans on different dates that repeat the same lab
-- values. The prepare script (lucas_2009_to_xspatula.py step6) wrote one lab observation per row, so these samples
-- have two identical lab observations in `lucas european union 2009@lucas wetlab 2009#ds2` that differ only in
-- observed_at. The prepare script now writes one per point (the earliest date). This script removes the later
-- duplicate from the database. The spectra (two real scans) are not touched.
--
-- Only duplicates whose scalar measurements are identical to the kept (earliest) observation are deleted.
-- Deletes are recorded by the audit triggers (observation: UPDATE/DELETE).
--
-- Run as the table owner, in two steps:
--   1. preview:  psql -h localhost -U karttur -d lucas -v ON_ERROR_STOP=1 -v apply=0 -f delete_duplicate_lab_observations_2009.sql
--   2. delete:   psql -h localhost -U karttur -d lucas -v ON_ERROR_STOP=1 -v apply=1 -f delete_duplicate_lab_observations_2009.sql

\if :{?apply}
\else
\set apply 0
\endif

BEGIN;

CREATE TEMP TABLE dup_obs ON COMMIT DROP AS
WITH lab AS (
    SELECT OO.id, OO.sample_id, OO.observed_at,
           row_number() OVER (PARTITION BY OO.observation_log_id, OO.sample_id, OO.subsample, OO.replicate
                              ORDER BY OO.observed_at, OO.id) AS rn,
           first_value(OO.id) OVER (PARTITION BY OO.observation_log_id, OO.sample_id, OO.subsample, OO.replicate
                                    ORDER BY OO.observed_at, OO.id) AS keep_id
    FROM observation.observation AS OO
    JOIN observation.observation_log AS OOL ON OOL.id = OO.observation_log_id
    JOIN observation_utility.provision AS OUP ON OUP.id = OOL.provision_id
    JOIN observation.sampling_log AS OSL ON OSL.id = OOL.sampling_log_id
    WHERE OUP.name = 'lucas wetlab 2009' AND OSL.tag = 'lucas_eu_2009'
)
SELECT L.id, L.keep_id, L.sample_id, L.observed_at
FROM lab AS L
WHERE L.rn > 1
  -- identical scalar measurements (same indicators, same values) as the kept observation
  AND NOT EXISTS (
      (SELECT indicator_id, value FROM observation.observation_measurement WHERE observation_id = L.id
       EXCEPT SELECT indicator_id, value FROM observation.observation_measurement WHERE observation_id = L.keep_id)
      UNION ALL
      (SELECT indicator_id, value FROM observation.observation_measurement WHERE observation_id = L.keep_id
       EXCEPT SELECT indicator_id, value FROM observation.observation_measurement WHERE observation_id = L.id));

-- Preview: expect 26 rows
SELECT count(*) AS n_duplicates FROM dup_obs;

SELECT OS.name AS sample, D.observed_at AS duplicate_observed_at, D.id AS duplicate_id, D.keep_id
FROM dup_obs AS D JOIN observation.sample AS OS ON OS.id = D.sample_id ORDER BY OS.name;

-- Duplicates whose values differ from the kept observation (not deleted; expect none)
WITH lab AS (
    SELECT OO.id, row_number() OVER (PARTITION BY OO.observation_log_id, OO.sample_id, OO.subsample, OO.replicate
                                     ORDER BY OO.observed_at, OO.id) AS rn
    FROM observation.observation AS OO
    JOIN observation.observation_log AS OOL ON OOL.id = OO.observation_log_id
    JOIN observation_utility.provision AS OUP ON OUP.id = OOL.provision_id
    JOIN observation.sampling_log AS OSL ON OSL.id = OOL.sampling_log_id
    WHERE OUP.name = 'lucas wetlab 2009' AND OSL.tag = 'lucas_eu_2009')
SELECT count(*) AS n_repeats_with_different_values
FROM lab WHERE rn > 1 AND id NOT IN (SELECT id FROM dup_obs);

\if :apply
-- Delete the child rows of every table that references observation.observation, then the observations
DO $$
DECLARE r record; n bigint;
BEGIN
    FOR r IN
        SELECT CN.nspname AS sch, CL.relname AS tbl, A.attname AS col
        FROM pg_constraint AS C
        JOIN pg_class AS CL ON CL.oid = C.conrelid
        JOIN pg_namespace AS CN ON CN.oid = CL.relnamespace
        JOIN pg_attribute AS A ON A.attrelid = C.conrelid AND A.attnum = C.conkey[1]
        WHERE C.contype = 'f' AND C.confrelid = 'observation.observation'::regclass
    LOOP
        EXECUTE format('DELETE FROM %I.%I WHERE %I IN (SELECT id FROM dup_obs)', r.sch, r.tbl, r.col);
        GET DIAGNOSTICS n = ROW_COUNT;
        RAISE NOTICE 'deleted % row(s) from %.%', n, r.sch, r.tbl;
    END LOOP;
    DELETE FROM observation.observation WHERE id IN (SELECT id FROM dup_obs);
    GET DIAGNOSTICS n = ROW_COUNT;
    RAISE NOTICE 'deleted % duplicate observation(s)', n;
END $$;
COMMIT;
\else
ROLLBACK;
\echo 'Preview only. Run again with -v apply=1 to delete.'
\endif
