-- 13_reporting_views.sql
-- Report tables as views, one per question, built on the clean tables from
-- Healthcare_Analysis_Full.sql (payers, patients, encounters, procedures).
-- Same definitions as the full analysis (see the header of Healthcare_Analysis_Full.sql).
-- Nothing is typed in by hand: "latest month" and "data through" come from the data itself,
-- so after a refresh the views move with the new data.
-- Safe to run again at any time (CREATE OR REPLACE). Repeatable, NOT scheduled.
--
-- Views
--   vw_rpt_stays_base         one row per inpatient stay with its readmission flag (helper view)
--   vw_rpt_kpi_summary        one row: totals, coverage, stays, readmissions, latest month
--   vw_rpt_visit_types        cost and visits by visit type
--   vw_rpt_yearly_trend       cost by year (the last year is flagged if it is partial)
--   vw_rpt_readmissions_by_year  stays and 30-day readmissions by year
--   vw_rpt_payers             cost, coverage and patient-paid by payer
--   vw_rpt_concentration      share of cost held by the top 1%, 5%, 10% and 20% of patients
--   vw_rpt_top_procedures     the 10 procedures with the highest total base cost
--   vw_rpt_age_groups         cost by age group (age on the visit date)
-- Read any of them with:  SELECT * FROM vw_rpt_kpi_summary;

-- ------------------------------------------------------------
-- Helper: inpatient stays and readmission flag
-- Readmission = starts 0 to 30 days after the SAME patient's previous inpatient stay ended.
-- Overlapping stays (negative gap) are not readmissions.
-- ------------------------------------------------------------
CREATE OR REPLACE VIEW vw_rpt_stays_base AS
WITH stays AS (
    SELECT encounter_id, patient_id, start_time, stop_time,
           LAG(stop_time) OVER (PARTITION BY patient_id ORDER BY start_time, encounter_id) AS prev_stop
    FROM encounters
    WHERE encounter_class = 'inpatient'
)
SELECT encounter_id, patient_id, start_time,
       EXTRACT(YEAR FROM start_time)::INT                              AS visit_year,
       EXTRACT(EPOCH FROM stop_time - start_time) / 86400              AS stay_days,
       EXTRACT(EPOCH FROM start_time - prev_stop) / 86400              AS gap_days,
       COALESCE(EXTRACT(EPOCH FROM start_time - prev_stop) / 86400 BETWEEN 0 AND 30, FALSE) AS is_readmission
FROM stays;

-- ------------------------------------------------------------
-- 1. KPI summary (one row)
-- ------------------------------------------------------------
CREATE OR REPLACE VIEW vw_rpt_kpi_summary AS
WITH v AS (
    SELECT COUNT(*)                                   AS visits,
           COUNT(DISTINCT patient_id)                 AS patients_with_visits,
           SUM(total_claim_cost)                      AS total_claim_cost,
           ROUND(AVG(total_claim_cost), 2)            AS avg_cost_per_visit,
           ROUND((PERCENTILE_CONT(0.5) WITHIN GROUP (ORDER BY total_claim_cost))::NUMERIC, 2) AS median_cost_per_visit,
           SUM(payer_coverage)                        AS covered_by_insurance,
           MIN(start_time)::DATE                      AS first_visit_date,
           MAX(start_time)::DATE                      AS data_through_date
    FROM encounters
), s AS (
    SELECT COUNT(*)                                                    AS inpatient_stays,
           ROUND(AVG(stay_days)::NUMERIC, 3)                           AS avg_stay_days,
           ROUND((PERCENTILE_CONT(0.5) WITHIN GROUP (ORDER BY stay_days))::NUMERIC, 3) AS median_stay_days,
           COUNT(*) FILTER (WHERE is_readmission)                      AS readmissions
    FROM vw_rpt_stays_base
), m AS (
    SELECT DATE_TRUNC('month', start_time)::DATE AS month_start,
           COUNT(*)                              AS visits,
           SUM(total_claim_cost)                 AS total_claim_cost
    FROM encounters
    GROUP BY 1
), lm AS (
    SELECT DATE_TRUNC('month', data_through_date)::DATE AS latest_month,
           (DATE_TRUNC('month', data_through_date) - INTERVAL '1 month')::DATE AS previous_month,
           (DATE_TRUNC('month', data_through_date) + INTERVAL '1 month' - INTERVAL '1 day')::DATE AS latest_month_end
    FROM v
)
SELECT v.visits,
       v.patients_with_visits,
       (SELECT COUNT(*) FROM patients)                                           AS patients_in_table,
       v.total_claim_cost,
       v.avg_cost_per_visit,
       v.median_cost_per_visit,
       v.covered_by_insurance,
       v.total_claim_cost - v.covered_by_insurance                               AS paid_by_patient,
       ROUND(100.0 * v.covered_by_insurance / v.total_claim_cost, 2)             AS coverage_pct,
       s.inpatient_stays,
       s.avg_stay_days,
       s.median_stay_days,
       s.readmissions,
       ROUND(100.0 * s.readmissions / s.inpatient_stays, 2)                      AS readmission_pct,
       v.first_visit_date,
       v.data_through_date,
       lm.latest_month,
       (v.data_through_date < lm.latest_month_end)                               AS latest_month_is_partial,
       cur.visits                                                                AS latest_month_visits,
       cur.total_claim_cost                                                      AS latest_month_cost,
       prev.visits                                                               AS previous_month_visits,
       prev.total_claim_cost                                                     AS previous_month_cost
FROM v
CROSS JOIN s
CROSS JOIN lm
LEFT JOIN m cur  ON cur.month_start  = lm.latest_month
LEFT JOIN m prev ON prev.month_start = lm.previous_month;

-- ------------------------------------------------------------
-- 2. Visit types (ranked by average cost)
-- ------------------------------------------------------------
CREATE OR REPLACE VIEW vw_rpt_visit_types AS
SELECT RANK() OVER (ORDER BY AVG(total_claim_cost) DESC)                       AS avg_cost_rank,
       encounter_class,
       COUNT(*)                                                                AS visits,
       ROUND(100.0 * COUNT(*) / SUM(COUNT(*)) OVER (), 2)                      AS pct_of_visits,
       ROUND(AVG(total_claim_cost), 2)                                         AS avg_cost_per_visit,
       SUM(total_claim_cost)                                                   AS total_claim_cost,
       ROUND(100.0 * SUM(total_claim_cost) / SUM(SUM(total_claim_cost)) OVER (), 2) AS pct_of_cost,
       SUM(payer_coverage)                                                     AS covered_by_insurance,
       ROUND(100.0 * SUM(payer_coverage) / SUM(total_claim_cost), 2)           AS coverage_pct
FROM encounters
GROUP BY encounter_class;

-- ------------------------------------------------------------
-- 3. Yearly trend. The last year is flagged when the data stops before 31 December.
-- ------------------------------------------------------------
CREATE OR REPLACE VIEW vw_rpt_yearly_trend AS
WITH yearly AS (
    SELECT EXTRACT(YEAR FROM start_time)::INT AS visit_year,
           COUNT(*)                           AS visits,
           SUM(total_claim_cost)              AS total_claim_cost,
           ROUND(AVG(total_claim_cost), 2)    AS avg_cost_per_visit
    FROM encounters
    GROUP BY 1
), edge AS (
    SELECT EXTRACT(YEAR FROM MAX(start_time))::INT AS last_year,
           MAX(start_time)::DATE                   AS data_through_date
    FROM encounters
)
SELECT y.visit_year, y.visits, y.total_claim_cost, y.avg_cost_per_visit,
       ROUND(100.0 * (y.total_claim_cost - LAG(y.total_claim_cost) OVER (ORDER BY y.visit_year))
             / LAG(y.total_claim_cost) OVER (ORDER BY y.visit_year), 2)       AS cost_change_vs_prev_year_pct,
       (y.visit_year = e.last_year
        AND e.data_through_date < MAKE_DATE(e.last_year, 12, 31))             AS is_partial_year
FROM yearly y CROSS JOIN edge e;

-- ------------------------------------------------------------
-- 4. Readmissions by year (year the returning stay started)
-- ------------------------------------------------------------
CREATE OR REPLACE VIEW vw_rpt_readmissions_by_year AS
SELECT visit_year,
       COUNT(*)                                             AS inpatient_stays,
       COUNT(*) FILTER (WHERE is_readmission)               AS readmissions,
       ROUND(100.0 * COUNT(*) FILTER (WHERE is_readmission) / COUNT(*), 2) AS readmission_pct
FROM vw_rpt_stays_base
GROUP BY visit_year;

-- ------------------------------------------------------------
-- 5. Payers (ranked by total cost)
-- ------------------------------------------------------------
CREATE OR REPLACE VIEW vw_rpt_payers AS
SELECT RANK() OVER (ORDER BY SUM(e.total_claim_cost) DESC)                  AS cost_rank,
       p.payer_name,
       COUNT(*)                                                             AS visits,
       ROUND(AVG(e.total_claim_cost), 2)                                    AS avg_cost_per_visit,
       SUM(e.total_claim_cost)                                              AS total_claim_cost,
       ROUND(100.0 * SUM(e.total_claim_cost) / SUM(SUM(e.total_claim_cost)) OVER (), 2) AS pct_of_cost,
       SUM(e.payer_coverage)                                                AS covered_by_insurance,
       SUM(e.total_claim_cost) - SUM(e.payer_coverage)                      AS paid_by_patient,
       ROUND(100.0 * SUM(e.payer_coverage) / SUM(e.total_claim_cost), 2)    AS coverage_pct
FROM encounters e
JOIN payers p ON p.payer_id = e.payer_id
GROUP BY p.payer_name;

-- ------------------------------------------------------------
-- 6. Cost concentration: top 1%, 5%, 10%, 20% of patients
-- ------------------------------------------------------------
CREATE OR REPLACE VIEW vw_rpt_concentration AS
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
SELECT t.tier_pct                                                           AS top_pct_of_patients,
       COUNT(*)                                                             AS patients_in_group,
       SUM(r.patient_total)                                                 AS group_cost,
       ROUND(100.0 * SUM(r.patient_total) / MAX(r.all_cost), 2)             AS pct_of_all_cost
FROM tiers t
JOIN ranked r ON r.rn <= ROUND(r.n_patients * t.tier_pct / 100.0)
GROUP BY t.tier_pct;

-- ------------------------------------------------------------
-- 7. Top 10 procedures by total base cost (separate measure; never added to visit cost)
-- ------------------------------------------------------------
CREATE OR REPLACE VIEW vw_rpt_top_procedures AS
WITH ranked AS (
    SELECT RANK() OVER (ORDER BY SUM(base_cost) DESC)                    AS cost_rank,
           description,
           COUNT(*)                                                      AS times_performed,
           ROUND(AVG(base_cost), 2)                                      AS avg_base_cost,
           SUM(base_cost)                                                AS total_base_cost,
           ROUND(100.0 * SUM(base_cost) / SUM(SUM(base_cost)) OVER (), 2) AS pct_of_procedure_cost
    FROM procedures
    GROUP BY description
)
SELECT * FROM ranked WHERE cost_rank <= 10;

-- ------------------------------------------------------------
-- 8. Age groups (age in whole years on the visit date)
-- ------------------------------------------------------------
CREATE OR REPLACE VIEW vw_rpt_age_groups AS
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
GROUP BY 1;

-- ------------------------------------------------------------
-- 9. Export views: the three files Power BI loads (Clean/ folder)
-- After a refresh, export each view to CSV in pgAdmin (right-click the view > Import/Export Data
-- > Export, Header ON, Format csv), save over the old file, then Refresh in Power BI.
-- ------------------------------------------------------------
CREATE OR REPLACE VIEW vw_export_encounters_clean AS
WITH visit AS (
    SELECT e.encounter_id, e.patient_id, e.start_time, e.encounter_class, y.payer_name, p.gender,
           DATE_PART('year', AGE(e.start_time::DATE, p.birth_date))::INT AS age_years,
           e.total_claim_cost, e.payer_coverage
    FROM encounters e
    JOIN payers   y ON y.payer_id   = e.payer_id
    JOIN patients p ON p.patient_id = e.patient_id
)
SELECT v.encounter_id,
       v.patient_id,
       v.start_time::DATE                                  AS visit_date,
       EXTRACT(YEAR FROM v.start_time)::INT                AS visit_year,
       v.encounter_class,
       v.payer_name,
       v.gender,
       CASE WHEN v.age_years < 40 THEN '18-39'
            WHEN v.age_years < 65 THEN '40-64'
            ELSE '65+' END                                 AS age_group,
       v.total_claim_cost,
       v.payer_coverage,
       ROUND(s.stay_days::NUMERIC, 6)                      AS stay_days,
       s.is_readmission::INT                               AS is_readmission
FROM visit v
LEFT JOIN vw_rpt_stays_base s ON s.encounter_id = v.encounter_id;

CREATE OR REPLACE VIEW vw_export_patients_clean AS
SELECT patient_id, gender FROM patients ORDER BY patient_id;

CREATE OR REPLACE VIEW vw_export_procedures_clean AS
SELECT procedure_id, encounter_id, description, base_cost FROM procedures;
