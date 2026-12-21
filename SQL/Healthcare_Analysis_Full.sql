-- Healthcare_Analysis_Full.sql
-- Healthcare Patient Analysis: the full PostgreSQL workflow in one file.
-- Tools: PostgreSQL 18, pgAdmin 4.
--
-- How to run: on an EMPTY database, top to bottom, one query at a time
-- (pgAdmin's Query Tool shows only the last result grid).
-- Section 1 ends with the CSV import (steps are described there); sections 2 onward need it.
--
-- Definitions used throughout
--   Visit          = one row in encounters (all classes)
--   Stay (days)    = inpatient visits only: (stop_time - start_time) in days
--   Readmission    = an inpatient visit that starts 0 to 30 days after the SAME patient's
--                    previous inpatient visit ended (overlapping visits are excluded)
--   Visit cost     = total_claim_cost
--   Coverage %     = SUM(payer_coverage) / SUM(total_claim_cost) * 100
--   Patient-paid   = SUM(total_claim_cost) - SUM(payer_coverage)
--   Procedure cost = procedures.base_cost (separate measure; never added to visit cost)
--
-- Contents
--   1  Raw tables (all TEXT) and the CSV import
--   2  Validate the raw import
--   3  Typed clean tables (keys, rules, cleaning steps)
--   4  Data-quality checks (measured, nothing deleted)
--   5  Analysis: 5.1 stays and readmissions | 5.2 visit cost | 5.3 who pays
--               5.4 cost concentration | 5.5 procedures and age groups
--   6  Validation: two independent ways to get each total must agree (PASS / FAIL)
--
-- ============================================================
-- 1. RAW TABLES (all TEXT, so the load can never fail on a bad value)
-- ============================================================
-- Column order = column order in the CSV files. Typing happens in section 3.

CREATE TABLE raw_payers (
    id                  TEXT,
    name                TEXT,
    address             TEXT,
    city                TEXT,
    state_headquartered TEXT,
    zip                 TEXT,
    phone               TEXT
);

CREATE TABLE raw_patients (
    id         TEXT,
    birthdate  TEXT,
    deathdate  TEXT,
    prefix     TEXT,
    first      TEXT,
    last       TEXT,
    suffix     TEXT,
    maiden     TEXT,
    marital    TEXT,
    race       TEXT,
    ethnicity  TEXT,
    gender     TEXT,
    birthplace TEXT,
    address    TEXT,
    city       TEXT,
    state      TEXT,
    county     TEXT,
    zip        TEXT,
    lat        TEXT,
    lon        TEXT
);

CREATE TABLE raw_encounters (
    id                  TEXT,
    start               TEXT,
    stop                TEXT,
    patient             TEXT,
    organization        TEXT,
    payer               TEXT,
    encounterclass      TEXT,
    code                TEXT,
    description         TEXT,
    base_encounter_cost TEXT,
    total_claim_cost    TEXT,
    payer_coverage      TEXT,
    reasoncode          TEXT,
    reasondescription   TEXT
);

CREATE TABLE raw_procedures (
    start             TEXT,
    stop              TEXT,
    patient           TEXT,
    encounter         TEXT,
    code              TEXT,
    description       TEXT,
    base_cost         TEXT,
    reasoncode        TEXT,
    reasondescription TEXT
);

-- >>> IMPORT THE 4 CSV FILES NOW (pgAdmin: right-click the table > Import/Export Data)
--     Import | csv | Encoding UTF8 | Header ON | Delimiter , | Quote " | Escape "
--     payers.csv -> raw_payers        patients.csv   -> raw_patients
--     encounters.csv -> raw_encounters  procedures.csv -> raw_procedures
-- >>> Then continue with section 2.

-- ============================================================
-- 2. VALIDATE THE RAW IMPORT
-- ============================================================
-- Expected: raw_payers 10 / blank 1, raw_patients 974 / 820,
--           raw_encounters 27891 / 19541, raw_procedures 47701 / 36945
SELECT 'raw_payers'     AS tbl, count(*) AS row_count,
       count(*) FILTER (WHERE COALESCE(address,'')='')           AS blank_check FROM raw_payers
UNION ALL
SELECT 'raw_patients',   count(*),
       count(*) FILTER (WHERE COALESCE(deathdate,'')='')         FROM raw_patients
UNION ALL
SELECT 'raw_encounters', count(*),
       count(*) FILTER (WHERE COALESCE(reasoncode,'')='')        FROM raw_encounters
UNION ALL
SELECT 'raw_procedures', count(*),
       count(*) FILTER (WHERE COALESCE(reasoncode,'')='')        FROM raw_procedures;

-- ============================================================
-- 3. TYPED CLEAN TABLES (raw_* tables are never changed)
-- ============================================================
-- Cleaning steps (what was done and why):
--  1. TRIM every text value and turn empty strings into NULL (NULLIF).
--  2. Cast ids to UUID, birth/death dates to DATE, visit times to TIMESTAMP (UTC),
--     and money columns to NUMERIC(12,2).
--  3. Payer ZIP codes lost their leading zero in the CSV (6156 -> 06156): LPAD to 5.
--  4. Keep only the columns the 5 business questions need. Names, street addresses,
--     lat/lon, phone numbers and the one-row organizations table are left out.
--  5. Add primary keys, foreign keys and CHECK rules so bad data cannot get in.
--  6. procedures has no key in the CSV: add a surrogate key (procedure_id).
--  7. Add indexes on the join and filter columns.

CREATE TABLE payers (
    payer_id            UUID PRIMARY KEY,
    payer_name          TEXT NOT NULL,
    city                TEXT,
    state_headquartered TEXT,
    zip                 TEXT
);

CREATE TABLE patients (
    patient_id     UUID PRIMARY KEY,
    birth_date     DATE NOT NULL,
    death_date     DATE,
    gender         CHAR(1) NOT NULL CHECK (gender IN ('M','F')),
    marital_status CHAR(1) CHECK (marital_status IN ('M','S')),
    race           TEXT,
    ethnicity      TEXT,
    city           TEXT,
    county         TEXT,
    state          TEXT,
    zip            TEXT,
    CHECK (death_date IS NULL OR death_date >= birth_date)
);

CREATE TABLE encounters (
    encounter_id        UUID PRIMARY KEY,
    patient_id          UUID NOT NULL REFERENCES patients(patient_id),
    payer_id            UUID NOT NULL REFERENCES payers(payer_id),
    start_time          TIMESTAMP NOT NULL,
    stop_time           TIMESTAMP NOT NULL,
    encounter_class     TEXT NOT NULL CHECK (encounter_class IN
                        ('ambulatory','outpatient','wellness','urgentcare','emergency','inpatient')),
    code                TEXT,
    description         TEXT,
    base_encounter_cost NUMERIC(12,2) NOT NULL CHECK (base_encounter_cost >= 0),
    total_claim_cost    NUMERIC(12,2) NOT NULL CHECK (total_claim_cost >= 0),
    payer_coverage      NUMERIC(12,2) NOT NULL CHECK (payer_coverage >= 0),
    reason_code         TEXT,
    reason_description  TEXT,
    CHECK (stop_time >= start_time),
    CHECK (payer_coverage <= total_claim_cost)
);

CREATE TABLE procedures (
    procedure_id       BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    encounter_id       UUID NOT NULL REFERENCES encounters(encounter_id),
    patient_id         UUID NOT NULL REFERENCES patients(patient_id),
    start_time         TIMESTAMP NOT NULL,
    stop_time          TIMESTAMP NOT NULL,
    code               TEXT NOT NULL,
    description        TEXT,
    base_cost          NUMERIC(12,2) NOT NULL CHECK (base_cost >= 0),
    reason_code        TEXT,
    reason_description TEXT,
    CHECK (stop_time >= start_time),
    UNIQUE (encounter_id, code, start_time)
);

INSERT INTO payers
SELECT NULLIF(TRIM(id),'')::UUID,
       TRIM(name),
       NULLIF(TRIM(city),''),
       NULLIF(TRIM(state_headquartered),''),
       LPAD(NULLIF(TRIM(zip),''), 5, '0')          -- step 3
FROM raw_payers;

INSERT INTO patients
SELECT TRIM(id)::UUID,
       TRIM(birthdate)::DATE,
       NULLIF(TRIM(deathdate),'')::DATE,
       TRIM(gender),
       NULLIF(TRIM(marital),''),
       NULLIF(TRIM(race),''),
       NULLIF(TRIM(ethnicity),''),
       NULLIF(TRIM(city),''),
       NULLIF(TRIM(county),''),
       NULLIF(TRIM(state),''),
       NULLIF(TRIM(zip),'')
FROM raw_patients;

INSERT INTO encounters
SELECT TRIM(id)::UUID,
       TRIM(patient)::UUID,
       TRIM(payer)::UUID,
       TRIM(start)::TIMESTAMPTZ AT TIME ZONE 'UTC',   -- times in the file end in Z (UTC)
       TRIM(stop)::TIMESTAMPTZ  AT TIME ZONE 'UTC',
       LOWER(TRIM(encounterclass)),
       NULLIF(TRIM(code),''),
       NULLIF(TRIM(description),''),
       TRIM(base_encounter_cost)::NUMERIC(12,2),
       TRIM(total_claim_cost)::NUMERIC(12,2),
       TRIM(payer_coverage)::NUMERIC(12,2),
       NULLIF(TRIM(reasoncode),''),
       NULLIF(TRIM(reasondescription),'')
FROM raw_encounters;

INSERT INTO procedures (encounter_id, patient_id, start_time, stop_time, code, description,
                        base_cost, reason_code, reason_description)
SELECT TRIM(encounter)::UUID,
       TRIM(patient)::UUID,
       TRIM(start)::TIMESTAMPTZ AT TIME ZONE 'UTC',
       TRIM(stop)::TIMESTAMPTZ  AT TIME ZONE 'UTC',
       TRIM(code),
       NULLIF(TRIM(description),''),
       TRIM(base_cost)::NUMERIC(12,2),
       NULLIF(TRIM(reasoncode),''),
       NULLIF(TRIM(reasondescription),'')
FROM raw_procedures
ORDER BY TRIM(start)::TIMESTAMPTZ, TRIM(encounter), TRIM(code);   -- fixed order = repeatable ids

CREATE INDEX ix_encounters_patient ON encounters(patient_id);
CREATE INDEX ix_encounters_payer   ON encounters(payer_id);
CREATE INDEX ix_encounters_start   ON encounters(start_time);
CREATE INDEX ix_procedures_enc     ON procedures(encounter_id);
CREATE INDEX ix_procedures_patient ON procedures(patient_id);

-- 3 check: one result grid. Expected: 10 / 974 / 27891 / 47701 rows, claim 101514375.52,
-- coverage 31097506.99, base cost 3240421.40, procedure cost 105517711.00, Aetna zip 06156,
-- 142 patients without ZIP, 4 foreign keys, 4 primary keys.
SELECT metric, value FROM (
  SELECT 1 AS o, 'payers rows' AS metric, count(*)::TEXT AS value FROM payers
  UNION ALL SELECT 2, 'patients rows',   count(*)::TEXT FROM patients
  UNION ALL SELECT 3, 'encounters rows', count(*)::TEXT FROM encounters
  UNION ALL SELECT 4, 'procedures rows', count(*)::TEXT FROM procedures
  UNION ALL SELECT 5, 'sum total_claim_cost', SUM(total_claim_cost)::TEXT FROM encounters
  UNION ALL SELECT 6, 'sum payer_coverage',   SUM(payer_coverage)::TEXT   FROM encounters
  UNION ALL SELECT 7, 'sum base_encounter_cost', SUM(base_encounter_cost)::TEXT FROM encounters
  UNION ALL SELECT 8, 'sum procedures base_cost', SUM(base_cost)::TEXT    FROM procedures
  UNION ALL SELECT 9, 'first / last visit', MIN(start_time)::TEXT || ' / ' || MAX(start_time)::TEXT FROM encounters
  UNION ALL SELECT 10,'Aetna zip', zip FROM payers WHERE payer_name = 'Aetna'
  UNION ALL SELECT 11,'patients with NULL zip', count(*)::TEXT FROM patients WHERE zip IS NULL
  UNION ALL SELECT 12,'foreign keys', count(*)::TEXT FROM information_schema.table_constraints
        WHERE table_schema='public' AND constraint_type='FOREIGN KEY'
  UNION ALL SELECT 13,'primary keys', count(*)::TEXT FROM information_schema.table_constraints
        WHERE table_schema='public' AND constraint_type='PRIMARY KEY'
) t ORDER BY o;

-- ============================================================
-- 4. DATA-QUALITY CHECKS (measured and reported; nothing is deleted)
-- ============================================================
SELECT check_name, rows_found, what_it_means FROM (
  SELECT 1 AS o, 'Visits ending before they start' AS check_name, COUNT(*) AS rows_found,
         'Should be 0 (also blocked by a CHECK rule)' AS what_it_means
    FROM encounters WHERE stop_time < start_time
  UNION ALL
  SELECT 2, 'Payer coverage above total claim', COUNT(*),
         'Should be 0 (also blocked by a CHECK rule)'
    FROM encounters WHERE payer_coverage > total_claim_cost
  UNION ALL
  SELECT 3, 'Duplicate procedure rows (same visit, code, start)', COUNT(*) - COUNT(DISTINCT (encounter_id, code, start_time)),
         'Should be 0 (also blocked by a UNIQUE rule)'
    FROM procedures
  UNION ALL
  SELECT 4, 'Inpatient stays longer than 24 hours', COUNT(*),
         'Real long stays; the median is shown next to the average for this reason'
    FROM encounters WHERE encounter_class = 'inpatient' AND stop_time - start_time > INTERVAL '24 hours'
  UNION ALL
  SELECT 5, 'Inpatient stays that overlap the same patient''s previous stay', COUNT(*),
         'Treated as the same stay, so they are not counted as readmissions'
    FROM (SELECT start_time,
                 LAG(stop_time) OVER (PARTITION BY patient_id ORDER BY start_time, encounter_id) AS prev_stop
          FROM encounters WHERE encounter_class = 'inpatient') s
    WHERE start_time < prev_stop
  UNION ALL
  SELECT 6, 'Zero-coverage visits that have a real insurer', COUNT(*),
         'Zero coverage is not the same as no insurance (for example Anthem pays nothing)'
    FROM encounters e JOIN payers p ON p.payer_id = e.payer_id
    WHERE e.payer_coverage = 0 AND p.payer_name <> 'NO_INSURANCE'
  UNION ALL
  SELECT 7, 'Visits in the partial year 2022', COUNT(*),
         'Data ends 2022-02-05, so yearly trends stop at 2021'
    FROM encounters WHERE start_time >= DATE '2022-01-01'
  UNION ALL
  SELECT 8, 'Patients with no ZIP code', COUNT(*),
         'Missing in the source file; ZIP is not used in any question'
    FROM patients WHERE zip IS NULL
) q ORDER BY o;

-- ============================================================
-- 5. ANALYSIS: ONE SECTION PER BUSINESS QUESTION
-- ============================================================
-- Definitions used throughout
--   Visit            = one row in encounters (all classes)
--   Stay (days)      = inpatient visits only: (stop_time - start_time) in days
--   Readmission      = an inpatient visit that starts 0 to 30 days after the SAME
--                      patient's previous inpatient visit ended (overlaps excluded)
--   Visit cost       = total_claim_cost
--   Coverage %       = SUM(payer_coverage) / SUM(total_claim_cost) * 100
--   Patient-paid     = SUM(total_claim_cost) - SUM(payer_coverage)
--   Procedure cost   = procedures.base_cost (a separate measure; never added to visit cost)
--   Age group        = age in whole years on the visit date
-- 2022 holds only 220 visits (data ends 2022-02-05): yearly trends use 2011 to 2021.

-- ------------------------------------------------------------
-- 5.1 HOW LONG DO PATIENTS STAY, AND HOW MANY COME BACK WITHIN 30 DAYS?
-- ------------------------------------------------------------
-- 5.1a Length of stay (inpatient). Average is pulled up by a few long stays, so the median is shown too.
SELECT COUNT(*)                                                         AS inpatient_stays,
       ROUND(AVG(EXTRACT(EPOCH FROM stop_time - start_time) / 86400)::NUMERIC, 3) AS avg_stay_days,
       ROUND((PERCENTILE_CONT(0.5) WITHIN GROUP
             (ORDER BY EXTRACT(EPOCH FROM stop_time - start_time) / 86400))::NUMERIC, 3) AS median_stay_days,
       ROUND(MAX(EXTRACT(EPOCH FROM stop_time - start_time) / 86400)::NUMERIC, 1) AS longest_stay_days,
       COUNT(*) FILTER (WHERE stop_time - start_time > INTERVAL '24 hours')       AS stays_over_24h
FROM encounters
WHERE encounter_class = 'inpatient';

-- 5.1b Readmissions. LAG() looks at the same patient's previous inpatient stay.
WITH stays AS (
    SELECT patient_id, start_time,
           LAG(stop_time) OVER (PARTITION BY patient_id ORDER BY start_time, encounter_id) AS prev_stop
    FROM encounters
    WHERE encounter_class = 'inpatient'
), gaps AS (
    SELECT patient_id,
           EXTRACT(EPOCH FROM start_time - prev_stop) / 86400 AS gap_days   -- NULL for a first stay
    FROM stays
)
SELECT COUNT(*)                                                   AS inpatient_stays,
       COUNT(*) FILTER (WHERE gap_days BETWEEN 0 AND 30)          AS readmissions,
       ROUND(100.0 * COUNT(*) FILTER (WHERE gap_days BETWEEN 0 AND 30) / COUNT(*), 2) AS readmission_pct_of_stays,
       COUNT(DISTINCT patient_id)                                 AS inpatient_patients,
       COUNT(DISTINCT patient_id) FILTER (WHERE gap_days BETWEEN 0 AND 30)            AS readmitted_patients,
       ROUND(100.0 * COUNT(DISTINCT patient_id) FILTER (WHERE gap_days BETWEEN 0 AND 30)
             / COUNT(DISTINCT patient_id), 2)                     AS readmitted_patient_pct,
       COUNT(*) FILTER (WHERE gap_days < 0)                       AS overlapping_excluded
FROM gaps;

-- 5.1c Patients with the most readmissions (RANK keeps ties together)
WITH stays AS (
    SELECT patient_id,
           start_time,
           LAG(stop_time) OVER (PARTITION BY patient_id ORDER BY start_time, encounter_id) AS prev_stop
    FROM encounters
    WHERE encounter_class = 'inpatient'
), per_patient AS (
    SELECT patient_id,
           COUNT(*) AS inpatient_stays,
           COUNT(*) FILTER (WHERE EXTRACT(EPOCH FROM start_time - prev_stop) / 86400 BETWEEN 0 AND 30) AS readmissions
    FROM stays
    GROUP BY patient_id
), ranked AS (
    SELECT RANK() OVER (ORDER BY readmissions DESC) AS readmission_rank,
           patient_id, inpatient_stays, readmissions
    FROM per_patient
    WHERE readmissions > 0
)
SELECT * FROM ranked
WHERE readmission_rank <= 10
ORDER BY readmission_rank, patient_id;

-- ------------------------------------------------------------
-- 5.2 WHAT DOES A VISIT COST, AND WHICH VISIT TYPES COST THE MOST?
-- ------------------------------------------------------------
-- 5.2a Overall cost per visit (median shown because a few very large claims lift the average)
SELECT COUNT(*)                                   AS visits,
       ROUND(AVG(total_claim_cost), 2)            AS avg_cost_per_visit,
       ROUND((PERCENTILE_CONT(0.5) WITHIN GROUP (ORDER BY total_claim_cost))::NUMERIC, 2) AS median_cost_per_visit,
       SUM(total_claim_cost)                      AS total_claim_cost
FROM encounters;

-- 5.2b By visit type: share of visits vs share of cost, ranked by average cost
SELECT RANK() OVER (ORDER BY AVG(total_claim_cost) DESC)                       AS avg_cost_rank,
       encounter_class,
       COUNT(*)                                                                AS visits,
       ROUND(100.0 * COUNT(*) / SUM(COUNT(*)) OVER (), 2)                      AS pct_of_visits,
       ROUND(AVG(total_claim_cost), 2)                                         AS avg_cost_per_visit,
       SUM(total_claim_cost)                                                   AS total_claim_cost,
       ROUND(100.0 * SUM(total_claim_cost) / SUM(SUM(total_claim_cost)) OVER (), 2) AS pct_of_cost
FROM encounters
GROUP BY encounter_class
ORDER BY avg_cost_rank;

-- 5.2c Cost by year with year-on-year change (LAG). 2022 is a partial year, so it is left out.
WITH yearly AS (
    SELECT EXTRACT(YEAR FROM start_time)::INT AS visit_year,
           COUNT(*)                           AS visits,
           SUM(total_claim_cost)              AS total_claim_cost,
           ROUND(AVG(total_claim_cost), 2)    AS avg_cost_per_visit
    FROM encounters
    WHERE start_time < DATE '2022-01-01'
    GROUP BY 1
)
SELECT visit_year, visits, total_claim_cost, avg_cost_per_visit,
       ROUND(100.0 * (total_claim_cost - LAG(total_claim_cost) OVER (ORDER BY visit_year))
             / LAG(total_claim_cost) OVER (ORDER BY visit_year), 2) AS cost_change_vs_prev_year_pct
FROM yearly
ORDER BY visit_year;

-- ------------------------------------------------------------
-- 5.3 WHO PAYS? HOW MUCH IS COVERED BY INSURANCE?
-- ------------------------------------------------------------
-- 5.3a Overall coverage
SELECT SUM(total_claim_cost)                                          AS total_claim_cost,
       SUM(payer_coverage)                                            AS covered_by_insurance,
       SUM(total_claim_cost) - SUM(payer_coverage)                    AS paid_by_patient,
       ROUND(100.0 * SUM(payer_coverage) / SUM(total_claim_cost), 2)  AS coverage_pct,
       COUNT(*) FILTER (WHERE payer_coverage = 0)                     AS zero_coverage_visits,
       ROUND(100.0 * COUNT(*) FILTER (WHERE payer_coverage = 0) / COUNT(*), 2) AS zero_coverage_pct
FROM encounters;

-- 5.3b By payer (joined to payers), ranked by total cost
SELECT RANK() OVER (ORDER BY SUM(e.total_claim_cost) DESC)                  AS cost_rank,
       p.payer_name,
       COUNT(*)                                                             AS visits,
       ROUND(AVG(e.total_claim_cost), 2)                                    AS avg_cost_per_visit,
       SUM(e.total_claim_cost)                                              AS total_claim_cost,
       ROUND(100.0 * SUM(e.total_claim_cost) / SUM(SUM(e.total_claim_cost)) OVER (), 2) AS pct_of_cost,
       SUM(e.payer_coverage)                                                AS covered_by_insurance,
       ROUND(100.0 * SUM(e.payer_coverage) / SUM(e.total_claim_cost), 2)    AS coverage_pct
FROM encounters e
JOIN payers p ON p.payer_id = e.payer_id
GROUP BY p.payer_name
ORDER BY cost_rank;

-- ------------------------------------------------------------
-- 5.4 IS COST CONCENTRATED IN A FEW PATIENTS?
-- ------------------------------------------------------------
-- 5.4a Share of all cost held by the top 1%, 5%, 10% and 20% of patients
WITH patient_cost AS (
    SELECT patient_id, SUM(total_claim_cost) AS patient_total
    FROM encounters
    GROUP BY patient_id
), ranked AS (
    SELECT patient_total,
           ROW_NUMBER() OVER (ORDER BY patient_total DESC, patient_id) AS rn,
           COUNT(*) OVER ()                                             AS n_patients,
           SUM(patient_total) OVER ()                                   AS all_cost
    FROM patient_cost
), tiers(tier_pct) AS (
    VALUES (1), (5), (10), (20)
)
SELECT t.tier_pct || '% of patients'                                        AS patient_group,
       COUNT(*)                                                             AS patients_in_group,
       SUM(r.patient_total)                                                 AS group_cost,
       ROUND(100.0 * SUM(r.patient_total) / MAX(r.all_cost), 2)             AS pct_of_all_cost
FROM tiers t
JOIN ranked r ON r.rn <= ROUND(r.n_patients * t.tier_pct / 100.0)
GROUP BY t.tier_pct
ORDER BY t.tier_pct;

-- 5.4b The 10 most expensive patients
WITH patient_cost AS (
    SELECT patient_id, COUNT(*) AS visits, SUM(total_claim_cost) AS patient_total
    FROM encounters
    GROUP BY patient_id
)
SELECT RANK() OVER (ORDER BY patient_total DESC)                         AS cost_rank,
       patient_id,
       visits,
       patient_total,
       ROUND(100.0 * patient_total / SUM(patient_total) OVER (), 2)      AS pct_of_all_cost
FROM patient_cost
ORDER BY cost_rank
LIMIT 10;

-- ------------------------------------------------------------
-- 5.5 WHICH PROCEDURES AND AGE GROUPS DRIVE COST?
-- ------------------------------------------------------------
-- 5.5a Top 10 procedures by total base cost
SELECT RANK() OVER (ORDER BY SUM(base_cost) DESC)                    AS cost_rank,
       description,
       COUNT(*)                                                      AS times_performed,
       ROUND(AVG(base_cost), 2)                                      AS avg_base_cost,
       SUM(base_cost)                                                AS total_base_cost,
       ROUND(100.0 * SUM(base_cost) / SUM(SUM(base_cost)) OVER (), 2) AS pct_of_procedure_cost
FROM procedures
GROUP BY description
ORDER BY cost_rank
LIMIT 10;

-- 5.5b Top 10 most frequent procedures and their average base cost
WITH counted AS (
    SELECT description, COUNT(*) AS times_performed, ROUND(AVG(base_cost), 2) AS avg_base_cost
    FROM procedures
    GROUP BY description
), ranked AS (
    SELECT RANK() OVER (ORDER BY times_performed DESC) AS frequency_rank, *
    FROM counted
)
SELECT * FROM ranked
WHERE frequency_rank <= 10
ORDER BY frequency_rank, description;

-- 5.5c Cost by patient age group (age on the visit date)
WITH visit_age AS (
    SELECT e.patient_id, e.total_claim_cost,
           DATE_PART('year', AGE(e.start_time::DATE, p.birth_date))::INT AS age_years
    FROM encounters e
    JOIN patients p ON p.patient_id = e.patient_id
)
SELECT CASE WHEN age_years < 40 THEN '18-39'
            WHEN age_years < 65 THEN '40-64'
            ELSE '65+' END                                           AS age_group,
       COUNT(*)                                                      AS visits,
       COUNT(DISTINCT patient_id)                                    AS patients,
       ROUND(AVG(total_claim_cost), 2)                               AS avg_cost_per_visit,
       SUM(total_claim_cost)                                         AS total_claim_cost,
       ROUND(100.0 * SUM(total_claim_cost) / SUM(SUM(total_claim_cost)) OVER (), 2) AS pct_of_cost
FROM visit_age
GROUP BY 1
ORDER BY 1;

-- ============================================================
-- 6. VALIDATION: two independent ways to get the same total must agree
-- ============================================================
WITH t AS (
    SELECT COUNT(*) AS visits, SUM(total_claim_cost) AS claim, SUM(payer_coverage) AS cov FROM encounters
), checks AS (
  SELECT 1 AS o, 'Visits: by class = all visits' AS check_name,
         (SELECT SUM(n) FROM (SELECT COUNT(*) AS n FROM encounters GROUP BY encounter_class) x)::NUMERIC AS value_a,
         (SELECT visits FROM t)::NUMERIC AS value_b
  UNION ALL SELECT 2, 'Visits: by payer = all visits',
         (SELECT SUM(n) FROM (SELECT COUNT(*) AS n FROM encounters e JOIN payers p USING (payer_id) GROUP BY p.payer_name) x)::NUMERIC,
         (SELECT visits FROM t)::NUMERIC
  UNION ALL SELECT 3, 'Cost: by class = total claim cost',
         (SELECT SUM(c) FROM (SELECT SUM(total_claim_cost) AS c FROM encounters GROUP BY encounter_class) x),
         (SELECT claim FROM t)
  UNION ALL SELECT 4, 'Cost: by payer = total claim cost',
         (SELECT SUM(c) FROM (SELECT SUM(total_claim_cost) AS c FROM encounters e JOIN payers p USING (payer_id) GROUP BY p.payer_name) x),
         (SELECT claim FROM t)
  UNION ALL SELECT 5, 'Cost: by patient = total claim cost',
         (SELECT SUM(c) FROM (SELECT SUM(total_claim_cost) AS c FROM encounters GROUP BY patient_id) x),
         (SELECT claim FROM t)
  UNION ALL SELECT 6, 'Cost: by year (2011 to 2022) = total claim cost',
         (SELECT SUM(c) FROM (SELECT SUM(total_claim_cost) AS c FROM encounters GROUP BY EXTRACT(YEAR FROM start_time)) x),
         (SELECT claim FROM t)
  UNION ALL SELECT 7, 'Cost: by age group = total claim cost',
         (SELECT SUM(c) FROM (
              SELECT SUM(e.total_claim_cost) AS c
              FROM encounters e JOIN patients p USING (patient_id)
              GROUP BY CASE WHEN DATE_PART('year', AGE(e.start_time::DATE, p.birth_date)) < 40 THEN 1
                            WHEN DATE_PART('year', AGE(e.start_time::DATE, p.birth_date)) < 65 THEN 2 ELSE 3 END) x),
         (SELECT claim FROM t)
  UNION ALL SELECT 8, 'Coverage: by payer = total coverage',
         (SELECT SUM(c) FROM (SELECT SUM(payer_coverage) AS c FROM encounters e JOIN payers p USING (payer_id) GROUP BY p.payer_name) x),
         (SELECT cov FROM t)
  UNION ALL SELECT 9, 'Procedure cost: by procedure = all procedures',
         (SELECT SUM(c) FROM (SELECT SUM(base_cost) AS c FROM procedures GROUP BY description) x),
         (SELECT SUM(base_cost) FROM procedures)
  UNION ALL SELECT 10, 'Readmissions: LAG method = ROW_NUMBER self-join method',
         (SELECT COUNT(*) FROM (
              SELECT start_time, LAG(stop_time) OVER (PARTITION BY patient_id ORDER BY start_time, encounter_id) AS prev_stop
              FROM encounters WHERE encounter_class = 'inpatient') s
          WHERE start_time - prev_stop BETWEEN INTERVAL '0' AND INTERVAL '30 days')::NUMERIC,
         (SELECT COUNT(*) FROM (
              SELECT patient_id, start_time, stop_time,
                     ROW_NUMBER() OVER (PARTITION BY patient_id ORDER BY start_time, encounter_id) AS rn
              FROM encounters WHERE encounter_class = 'inpatient') a
          JOIN (
              SELECT patient_id, stop_time,
                     ROW_NUMBER() OVER (PARTITION BY patient_id ORDER BY start_time, encounter_id) AS rn
              FROM encounters WHERE encounter_class = 'inpatient') b
            ON b.patient_id = a.patient_id AND b.rn = a.rn - 1
          WHERE a.start_time - b.stop_time BETWEEN INTERVAL '0' AND INTERVAL '30 days')::NUMERIC
  UNION ALL SELECT 11, 'Clean encounters rows = raw encounters rows',
         (SELECT COUNT(*) FROM encounters)::NUMERIC, (SELECT COUNT(*) FROM raw_encounters)::NUMERIC
  UNION ALL SELECT 12, 'Clean claim total = raw claim total (re-added from the TEXT column)',
         (SELECT claim FROM t), (SELECT SUM(total_claim_cost::NUMERIC) FROM raw_encounters)
  UNION ALL SELECT 13, 'Clean procedure rows = raw procedure rows',
         (SELECT COUNT(*) FROM procedures)::NUMERIC, (SELECT COUNT(*) FROM raw_procedures)::NUMERIC
  UNION ALL SELECT 14, 'Orphan rows (no matching patient, payer or visit) = 0',
         ((SELECT COUNT(*) FROM encounters e WHERE NOT EXISTS (SELECT 1 FROM patients p WHERE p.patient_id = e.patient_id))
        + (SELECT COUNT(*) FROM encounters e WHERE NOT EXISTS (SELECT 1 FROM payers p WHERE p.payer_id = e.payer_id))
        + (SELECT COUNT(*) FROM procedures r WHERE NOT EXISTS (SELECT 1 FROM encounters e WHERE e.encounter_id = r.encounter_id)))::NUMERIC,
         0::NUMERIC
)
SELECT check_name, value_a, value_b,
       CASE WHEN value_a = value_b THEN 'PASS' ELSE 'FAIL' END AS result
FROM checks
ORDER BY o;
