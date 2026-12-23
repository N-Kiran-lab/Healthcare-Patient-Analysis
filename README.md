# Healthcare Patient Analysis: PostgreSQL, Excel and Power BI

**Who drives hospital cost? I analysed 27,891 patient visits from start to finish. The surprise: the top 20% of patients hold 84.02% of all cost.**

![Power BI overview page](Power%20BI/Screenshots/01_overview.png)

## The problem

A hospital wants to know how long patients stay, who comes back, what a visit costs and who pays, so it can plan care and budgets. Managers also want one place to check this, without asking an analyst every time.

## What I found

|Finding|Result|
|-|-|
|Patients / visits analysed|974 / 27,891 (2011 to 5 February 2022)|
|What a visit costs|$101.5M in total, $3,640 on average, but half of all visits cost $278.58 or less|
|Inpatient stays|1,135 stays, 1.54 days on average (median 1 day)|
|They come back|409 stays were followed by another inpatient stay within 30 days: 36.04%|
|Costliest visit types|Inpatient $7,761 per visit, urgent care $6,369. Outpatient is the cheapest at $2,237|
|Who pays|Insurance covered 30.63%. Patients paid $70.4M (69.37%)|
|The uninsured group|8,807 visits, $49.3M: 48.52% of all cost, with nothing covered|
|Coverage depends on the payer|Medicaid 94.01%, Dual Eligible 89.25%, Medicare 77.96%, Blue Cross Blue Shield 69.10%. Anthem, Aetna, Humana, Cigna and UnitedHealthcare: 0.00% to 0.15%|
|Cost is concentrated|Top 1% of patients hold 30.61% of cost, top 5% hold 55.00%, top 10% hold 70.25%, top 20% hold 84.02%|
|One procedure stands out|Electrical cardioversion: $35.8M, 33.95% of all procedure cost|
|Age 65+ drives cost|558 patients, $63.2M: 62.26% of all cost (18-39: 21.17%, 40-64: 16.58%)|

**What I'd do:** look first at the uninsured group and at the top 5% of patients, since together they point to where most of the cost sits, and find out why 36.04% of inpatient stays are followed by a return within 30 days.

## The dashboard

|Overview|Details|
|-|-|
|![Overview](Power%20BI/Screenshots/01_overview.png)|![Details](Power%20BI/Screenshots/02_details.png)|

## How I built it

Three tools, one pipeline: raw CSV to a checked dashboard.

1. **PostgreSQL:** loaded four raw CSV files into text-only staging tables, checked the import, then moved the data into typed clean tables with primary keys, foreign keys and CHECK rules. Then wrote the SQL for the five business questions (stays and readmissions, visit cost, who pays, cost concentration, procedures and age groups) and a validation section where two independent ways of getting each total must agree.
2. **Excel:** built a workbook with an interactive dashboard (four dropdown filters, six KPI cards, six charts), a KPI summary, SUMIFS and COUNTIFS analysis tables and a pivot table. A 28-point validation sheet compares Excel to PostgreSQL. All 28 matched.
3. **Power BI:** loaded the clean data, built a model with a date table and relationships, wrote DAX measures and made a two-page interactive dashboard with page buttons. Key figures were checked against the SQL results.

![Healthcare pipeline: raw CSV files to checked dashboards](Diagrams/healthcare_pipeline.png)

Each step feeds the next. The SQL checks and the two-way validation come before the dashboards, so the dashboards only show checked data.

### Behind the scenes

|Excel: interactive dashboard (dropdown filters)|Excel: validation check (all 28 checks pass)|
|-|-|
|![Excel dashboard](Excel/01_dashboard_excel.png)|![Excel validation check](Excel/02_validation_check_excel.png)|

## Skills I used

* **PostgreSQL:** table design, CSV import, validation and cleaning, primary and foreign keys, CHECK rules, joins, GROUP BY, CASE, CTEs, window functions (LAG, RANK), medians and percentiles, indexes.
* **Excel:** SUMIFS, COUNTIFS, AVERAGEIFS, dropdown filters (data validation), helper sheets, pivot tables, charts, conditional formatting, validation checks.
* **Power BI:** Power Query, data modelling (date table, relationships), DAX measures (coverage, readmission rate, top-patient shares, procedure ranking), KPI cards, slicers, page navigation buttons, custom theme and formatting.

## What is in this repository

```
Data/       the four raw CSV files (the starting point)
Clean/      the clean CSV files from the PostgreSQL cleaning step
SQL/        Healthcare_Analysis_Full.sql (the whole analysis, run top to bottom)
            13_reporting_views.sql, 14_data_quality_check.sql, 15_refresh_all.sql (reload new data, with built-in checks)
Excel/      Healthcare_Analysis.xlsx and its screenshots
Power BI/   Healthcare_Dashboard.pbix and Screenshots/
```

|Where|What it does|
|-|-|
|`Healthcare_Analysis_Full.sql`, section 1|Raw tables (all text) and the CSV import|
|Section 2|Validate the raw import|
|Section 3|Typed clean tables, keys and rules|
|Section 4|Data-quality checks|
|Section 5|The five business questions: 5.1 stays and readmissions, 5.2 visit cost, 5.3 who pays, 5.4 cost concentration, 5.5 procedures and age groups|
|Section 6|Validation: two independent ways to get each total must agree|
|`13_reporting_views.sql`|The 8 report views, plus 3 export views that rebuild the clean CSV files|
|`14_data_quality_check.sql`|`fn_data_quality()`: 14 checks, each one PASS or FAIL|
|`15_refresh_all.sql`|`fn_refresh_all()`: reloads the clean tables from new raw data and stops if a check fails (see below)|

## The data

**974 patients, 27,891 visits, 47,701 procedures and 10 payers**, covering visits from 2011 to 5 February 2022. It is stored in four tables:

* **Visits (encounters):** visit type, start and stop time, total claim cost, amount covered by the payer.
* **Patients:** gender, birth date, race and location (no names or street addresses).
* **Payers:** the insurer for each visit, including a group with no insurance.
* **Procedures:** what was done during a visit and its base cost.

I used it to answer how long patients stay, who comes back within 30 days, what visits cost, who pays and where the cost is concentrated. The original CSVs went into PostgreSQL for preparation and analysis. The cleaned data then fed Excel and Power BI for KPIs, validation and interactive reporting.

## How to refresh the report

New patient data arrives? You don't have to start over. Reload, check, read.

> **Repeatable, not scheduled.** You press the button yourself. Nothing runs on its own, and you refresh Power BI yourself too.

![Healthcare refresh flow](Diagrams/healthcare_refresh.png)

`fn_refresh_all()` checks the row counts, the claim cost total and 14 data-quality checks. If any fail, it stops and the old data stays. If all pass, it prints `REFRESH OK`.

1. **Empty and reload.** Run `TRUNCATE raw_procedures, raw_encounters, raw_patients, raw_payers;` then import the four new CSV files into those raw tables.
2. **Tell it what to expect.** Run `SELECT fn_refresh_all(10, 974, 27891, 47701, 101514375.52);` and type in the new files' counts: payers, patients, visits, procedures, then total claim cost. The numbers shown are for the original data.
3. **Read the answer.** If you see `REFRESH OK`, the numbers added up. If you see `STOP:`, something was off and your clean tables are left exactly as they were.
4. **Read the report.** Run `SELECT * FROM vw_rpt_kpi_summary;` and the other 7 report views.
5. **Refresh Power BI.** Download `vw_export_encounters_clean`, `vw_export_patients_clean` and `vw_export_procedures_clean` from pgAdmin as CSV (comma, quote `"`, quoting Strings, null shown as `NULL`), save them over the three files in `Clean/`, then click Refresh in Power BI Desktop.

### What the function is checking

It reloads the clean tables from the raw ones and then asks: do the row counts match, are any visit ids repeated, do the claim cost totals match, is there a visit type the report does not know, and do all 14 data-quality checks pass? One "no" and everything is put back as it was.

### The 8 report views

`vw_rpt_kpi_summary` (totals, latest month, previous month), `vw_rpt_visit_types`, `vw_rpt_yearly_trend`, `vw_rpt_readmissions_by_year`, `vw_rpt_payers`, `vw_rpt_concentration`, `vw_rpt_top_procedures`, `vw_rpt_age_groups`. They are built on one helper view, `vw_rpt_stays_base`.

### Does it work?

Yes. I tested it in a separate copy of the database so the real one stayed safe:

* **Data checks:** all 14 passed on the full data.
* **Older file:** loaded visits up to 2020 only. The refresh printed `REFRESH OK` and the latest month moved to December 2020 by itself.
* **Full files again:** reloaded everything and refreshed. The data was back to exactly the same as before (27,891 visits, claim cost 101,514,375.52).
* **Bad data:** a made-up visit type, a made-up date, a wrong expected row count and a visit dated before the patient was born each stopped the refresh with a `STOP:` message, and the clean tables stayed exactly as they were.
* **Power BI:** saved the three export views over the files in `Clean/` and refreshed the dashboard, with no errors. The Overview page matched the published numbers (27,891 visits, $101.5M, $3,640 per visit, 30.63% coverage, 1.54 days, 36.04% readmission).

A successful refresh on the original data:

![Refresh finished with REFRESH OK](Clean/Refresh.png)

## Contact

N Kiran | www.linkedin.com/in/n-kiran-81b9ba2ab | kirankandaalam@gmail.com
