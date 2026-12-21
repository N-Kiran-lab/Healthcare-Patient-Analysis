-- 15_refresh_all.sql
-- Creates fn_refresh_all(): rebuilds payers, patients, encounters and procedures from the
-- raw_* tables, with the same cleaning as section 3 of Healthcare_Analysis_Full.sql.
-- Keeps the tables' keys, rules and indexes, and the reporting views (13_reporting_views.sql).
-- The whole function is ONE transaction: if any check fails, EVERYTHING is rolled back
-- and the old clean tables stay exactly as they were.
-- Repeatable manual refresh, NOT scheduled. Power BI is refreshed separately, by you.
--
-- Before running:  TRUNCATE raw_payers, raw_patients, raw_encounters, raw_procedures;
--                  then import the four new CSV files into them (same steps as section 1).
-- Run it:          SELECT fn_refresh_all();
--                  or with what you expect from the new files (NULL = skip that check):
--                  SELECT fn_refresh_all(10, 974, 27891, 47701, 101514375.52);
--                  (the five numbers are the Healthcare baseline)
-- You will see one line:  REFRESH OK: ...   or an error that starts with  STOP:
-- After REFRESH OK, run:   ANALYZE;   then read the views and refresh Power BI.

CREATE OR REPLACE FUNCTION fn_refresh_all(
    exp_payers     BIGINT  DEFAULT NULL,
    exp_patients   BIGINT  DEFAULT NULL,
    exp_encounters BIGINT  DEFAULT NULL,
    exp_procedures BIGINT  DEFAULT NULL,
    exp_claim_cost NUMERIC DEFAULT NULL
) RETURNS TEXT
LANGUAGE plpgsql
AS $refresh$
DECLARE
    r_payers BIGINT;  r_patients BIGINT;  r_enc BIGINT;  r_proc BIGINT;
    r_claim  NUMERIC;
    n_payers BIGINT;  n_patients BIGINT;  n_enc BIGINT;  n_proc BIGINT;
    n_claim  NUMERIC; n_ids BIGINT;
    unknown_class BIGINT;  failed TEXT;  through DATE;  msg TEXT;
BEGIN
    -- Step 1: look at the raw tables BEFORE changing anything
    SELECT COUNT(*) INTO r_payers   FROM raw_payers;
    SELECT COUNT(*) INTO r_patients FROM raw_patients;
    SELECT COUNT(*), SUM(TRIM(total_claim_cost)::NUMERIC) INTO r_enc, r_claim FROM raw_encounters;
    SELECT COUNT(*) INTO r_proc     FROM raw_procedures;
    IF r_payers = 0 OR r_patients = 0 OR r_enc = 0 OR r_proc = 0 THEN
        RAISE EXCEPTION 'STOP: a raw table is empty (payers %, patients %, encounters %, procedures %). Import the CSV files first.',
            r_payers, r_patients, r_enc, r_proc;
    END IF;

    SELECT COUNT(*) INTO unknown_class
    FROM raw_encounters
    WHERE LOWER(TRIM(encounterclass)) NOT IN
          ('ambulatory','outpatient','wellness','urgentcare','emergency','inpatient')
       OR encounterclass IS NULL;
    IF unknown_class > 0 THEN
        RAISE EXCEPTION 'STOP: % visits have a visit type the report does not know. Review before reporting.', unknown_class;
    END IF;

    -- Step 2: rebuild (same expressions and column order as section 3 of Healthcare_Analysis_Full.sql)
    TRUNCATE procedures, encounters, patients, payers RESTART IDENTITY;

    INSERT INTO payers
    SELECT NULLIF(TRIM(id),'')::UUID, TRIM(name), NULLIF(TRIM(city),''),
           NULLIF(TRIM(state_headquartered),''), LPAD(NULLIF(TRIM(zip),''), 5, '0')
    FROM raw_payers;

    INSERT INTO patients
    SELECT TRIM(id)::UUID, TRIM(birthdate)::DATE, NULLIF(TRIM(deathdate),'')::DATE, TRIM(gender),
           NULLIF(TRIM(marital),''), NULLIF(TRIM(race),''), NULLIF(TRIM(ethnicity),''),
           NULLIF(TRIM(city),''), NULLIF(TRIM(county),''), NULLIF(TRIM(state),''), NULLIF(TRIM(zip),'')
    FROM raw_patients;

    INSERT INTO encounters
    SELECT TRIM(id)::UUID, TRIM(patient)::UUID, TRIM(payer)::UUID,
           TRIM(start)::TIMESTAMPTZ AT TIME ZONE 'UTC', TRIM(stop)::TIMESTAMPTZ AT TIME ZONE 'UTC',
           LOWER(TRIM(encounterclass)), NULLIF(TRIM(code),''), NULLIF(TRIM(description),''),
           TRIM(base_encounter_cost)::NUMERIC(12,2), TRIM(total_claim_cost)::NUMERIC(12,2),
           TRIM(payer_coverage)::NUMERIC(12,2), NULLIF(TRIM(reasoncode),''), NULLIF(TRIM(reasondescription),'')
    FROM raw_encounters;

    INSERT INTO procedures (encounter_id, patient_id, start_time, stop_time, code, description,
                            base_cost, reason_code, reason_description)
    SELECT TRIM(encounter)::UUID, TRIM(patient)::UUID,
           TRIM(start)::TIMESTAMPTZ AT TIME ZONE 'UTC', TRIM(stop)::TIMESTAMPTZ AT TIME ZONE 'UTC',
           TRIM(code), NULLIF(TRIM(description),''), TRIM(base_cost)::NUMERIC(12,2),
           NULLIF(TRIM(reasoncode),''), NULLIF(TRIM(reasondescription),'')
    FROM raw_procedures
    ORDER BY TRIM(start)::TIMESTAMPTZ, TRIM(encounter), TRIM(code);   -- fixed order = repeatable ids

    -- Step 3: row-count gate on the rebuilt tables
    SELECT COUNT(*) INTO n_payers   FROM payers;
    SELECT COUNT(*) INTO n_patients FROM patients;
    SELECT COUNT(*), COUNT(DISTINCT encounter_id), SUM(total_claim_cost)
      INTO n_enc, n_ids, n_claim FROM encounters;
    SELECT COUNT(*) INTO n_proc     FROM procedures;

    IF n_payers <> r_payers OR n_patients <> r_patients OR n_enc <> r_enc OR n_proc <> r_proc THEN
        RAISE EXCEPTION 'STOP: clean rows (payers %, patients %, encounters %, procedures %) <> raw rows (%, %, %, %)',
            n_payers, n_patients, n_enc, n_proc, r_payers, r_patients, r_enc, r_proc;
    END IF;
    IF n_ids <> n_enc THEN
        RAISE EXCEPTION 'STOP: duplicate visit ids (% distinct of % rows)', n_ids, n_enc;
    END IF;
    IF n_claim <> r_claim THEN
        RAISE EXCEPTION 'STOP: clean claim cost % <> raw claim cost %', n_claim, r_claim;
    END IF;

    -- Step 4: all data-quality checks must pass
    SELECT STRING_AGG(check_no || ' ' || check_name || ' (found ' || rows_found || ')', '; ' ORDER BY check_no)
      INTO failed
    FROM fn_data_quality() WHERE result = 'FAIL';
    IF failed IS NOT NULL THEN
        RAISE EXCEPTION 'STOP: data-quality check failed: %', failed;
    END IF;

    -- Step 5: what you said you expect from the new files (NULL = skip)
    IF exp_payers     IS NOT NULL AND n_payers   <> exp_payers     THEN RAISE EXCEPTION 'STOP: payers % <> expected %',     n_payers,   exp_payers;     END IF;
    IF exp_patients   IS NOT NULL AND n_patients <> exp_patients   THEN RAISE EXCEPTION 'STOP: patients % <> expected %',   n_patients, exp_patients;   END IF;
    IF exp_encounters IS NOT NULL AND n_enc      <> exp_encounters THEN RAISE EXCEPTION 'STOP: encounters % <> expected %', n_enc,      exp_encounters; END IF;
    IF exp_procedures IS NOT NULL AND n_proc     <> exp_procedures THEN RAISE EXCEPTION 'STOP: procedures % <> expected %', n_proc,     exp_procedures; END IF;
    IF exp_claim_cost IS NOT NULL AND n_claim    <> exp_claim_cost THEN RAISE EXCEPTION 'STOP: claim cost % <> expected %', n_claim,    exp_claim_cost; END IF;

    SELECT MAX(start_time)::DATE INTO through FROM encounters;
    msg := FORMAT('REFRESH OK: rows payers %s, patients %s, encounters %s, procedures %s, claim cost %s, data through %s',
                  n_payers, n_patients, n_enc, n_proc, n_claim, through);
    RAISE NOTICE '%', msg;
    RETURN msg;

EXCEPTION
    WHEN OTHERS THEN
        -- Our own STOP messages pass through. Anything else (a bad date, a broken key) is turned
        -- into a STOP too, so you always see the same kind of message. Either way, nothing is saved.
        IF SQLERRM LIKE 'STOP:%' THEN
            RAISE EXCEPTION '%', SQLERRM;
        ELSE
            RAISE EXCEPTION 'STOP: the new files could not be loaded cleanly: %', SQLERRM;
        END IF;
END
$refresh$;
