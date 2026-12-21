-- 14_data_quality_check.sql
-- Creates fn_data_quality(): one row per check, with PASS or FAIL.
-- It only READS. It never changes data. Safe to run at any time:
--     SELECT * FROM fn_data_quality();
-- The refresh function (15_refresh_all.sql) calls it and stops if any row says FAIL.
-- Repeatable, NOT scheduled.
--
-- Checks 1 to 10 look at the clean tables. Checks 11 to 14 compare the clean tables with the
-- raw_* tables they were built from (nothing lost, nothing changed in the totals).

CREATE OR REPLACE FUNCTION fn_data_quality()
RETURNS TABLE (check_no INT, check_name TEXT, result TEXT, rows_found BIGINT, rule TEXT)
LANGUAGE sql STABLE
AS $dq$
    SELECT c.n, c.name,
           CASE WHEN c.ok THEN 'PASS' ELSE 'FAIL' END,
           c.found, c.rule
    FROM (
        -- 1
        SELECT 1 AS n, 'Visits ending before they start' AS name,
               COUNT(*) AS found, (COUNT(*) = 0) AS ok, 'Must be 0' AS rule
        FROM encounters WHERE stop_time < start_time
        UNION ALL
        -- 2
        SELECT 2, 'Payer coverage above the total claim', COUNT(*), COUNT(*) = 0, 'Must be 0'
        FROM encounters WHERE payer_coverage > total_claim_cost
        UNION ALL
        -- 3
        SELECT 3, 'Duplicate procedure rows (same visit, code, start)',
               COUNT(*) - COUNT(DISTINCT (encounter_id, code, start_time)),
               COUNT(*) = COUNT(DISTINCT (encounter_id, code, start_time)), 'Must be 0'
        FROM procedures
        UNION ALL
        -- 4
        SELECT 4, 'Duplicate visit ids', COUNT(*) - COUNT(DISTINCT encounter_id),
               COUNT(*) = COUNT(DISTINCT encounter_id), 'Must be 0'
        FROM encounters
        UNION ALL
        -- 5
        SELECT 5, 'Visits with an unknown patient or payer', COUNT(*), COUNT(*) = 0, 'Must be 0'
        FROM encounters e
        WHERE NOT EXISTS (SELECT 1 FROM patients p WHERE p.patient_id = e.patient_id)
           OR NOT EXISTS (SELECT 1 FROM payers   y WHERE y.payer_id   = e.payer_id)
        UNION ALL
        -- 6
        SELECT 6, 'Procedures with an unknown visit', COUNT(*), COUNT(*) = 0, 'Must be 0'
        FROM procedures pr
        WHERE NOT EXISTS (SELECT 1 FROM encounters e WHERE e.encounter_id = pr.encounter_id)
        UNION ALL
        -- 7
        SELECT 7, 'Visit types the report does not know', COUNT(*), COUNT(*) = 0,
               'Must be 0 (ambulatory, outpatient, wellness, urgentcare, emergency, inpatient)'
        FROM encounters
        WHERE encounter_class NOT IN ('ambulatory','outpatient','wellness','urgentcare','emergency','inpatient')
        UNION ALL
        -- 8
        SELECT 8, 'Visits before the patient was born', COUNT(*), COUNT(*) = 0, 'Must be 0'
        FROM encounters e JOIN patients p ON p.patient_id = e.patient_id
        WHERE e.start_time::DATE < p.birth_date
        UNION ALL
        -- 9
        SELECT 9, 'Visits with a patient under 18 (no age group for them)', COUNT(*), COUNT(*) = 0,
               'Must be 0 (age groups start at 18)'
        FROM encounters e JOIN patients p ON p.patient_id = e.patient_id
        WHERE DATE_PART('year', AGE(e.start_time::DATE, p.birth_date)) < 18
        UNION ALL
        -- 10
        SELECT 10, 'Empty clean tables', COUNT(*) FILTER (WHERE n = 0), COUNT(*) FILTER (WHERE n = 0) = 0,
               'Must be 0'
        FROM (SELECT COUNT(*) AS n FROM payers
              UNION ALL SELECT COUNT(*) FROM patients
              UNION ALL SELECT COUNT(*) FROM encounters
              UNION ALL SELECT COUNT(*) FROM procedures) t
        UNION ALL
        -- 11
        SELECT 11, 'Raw rows minus clean rows (all four tables)',
               ABS((SELECT COUNT(*) FROM raw_payers)     - (SELECT COUNT(*) FROM payers))
             + ABS((SELECT COUNT(*) FROM raw_patients)   - (SELECT COUNT(*) FROM patients))
             + ABS((SELECT COUNT(*) FROM raw_encounters) - (SELECT COUNT(*) FROM encounters))
             + ABS((SELECT COUNT(*) FROM raw_procedures) - (SELECT COUNT(*) FROM procedures)),
               ABS((SELECT COUNT(*) FROM raw_payers)     - (SELECT COUNT(*) FROM payers))
             + ABS((SELECT COUNT(*) FROM raw_patients)   - (SELECT COUNT(*) FROM patients))
             + ABS((SELECT COUNT(*) FROM raw_encounters) - (SELECT COUNT(*) FROM encounters))
             + ABS((SELECT COUNT(*) FROM raw_procedures) - (SELECT COUNT(*) FROM procedures)) = 0,
               'Must be 0 (no row lost, none added)'
        UNION ALL
        -- 12
        SELECT 12, 'Raw total claim cost minus clean total claim cost',
               ROUND(ABS((SELECT SUM(TRIM(total_claim_cost)::NUMERIC) FROM raw_encounters)
                       - (SELECT SUM(total_claim_cost) FROM encounters)))::BIGINT,
               ABS((SELECT SUM(TRIM(total_claim_cost)::NUMERIC) FROM raw_encounters)
                 - (SELECT SUM(total_claim_cost) FROM encounters)) < 0.005,
               'Must be 0'
        UNION ALL
        -- 13
        SELECT 13, 'Raw total payer coverage minus clean total payer coverage',
               ROUND(ABS((SELECT SUM(TRIM(payer_coverage)::NUMERIC) FROM raw_encounters)
                       - (SELECT SUM(payer_coverage) FROM encounters)))::BIGINT,
               ABS((SELECT SUM(TRIM(payer_coverage)::NUMERIC) FROM raw_encounters)
                 - (SELECT SUM(payer_coverage) FROM encounters)) < 0.005,
               'Must be 0'
        UNION ALL
        -- 14
        SELECT 14, 'Raw total procedure base cost minus clean total procedure base cost',
               ROUND(ABS((SELECT SUM(TRIM(base_cost)::NUMERIC) FROM raw_procedures)
                       - (SELECT SUM(base_cost) FROM procedures)))::BIGINT,
               ABS((SELECT SUM(TRIM(base_cost)::NUMERIC) FROM raw_procedures)
                 - (SELECT SUM(base_cost) FROM procedures)) < 0.005,
               'Must be 0'
    ) c
    ORDER BY c.n;
$dq$;
