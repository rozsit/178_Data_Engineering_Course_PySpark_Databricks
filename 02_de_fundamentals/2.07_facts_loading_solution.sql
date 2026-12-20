-- =====================================================================
-- 2.07 lecke – Fact táblák, betöltés, riportok – MEGOLDÁSOK
-- =====================================================================


-- 1. Idempotencia
--    A sorok száma NEM változik (3254 / 2777 / 1405):
--      * 2b): a watermark miatt nincs új sor, a lekérdezés 0 sort szúr be,
--      * 3.: minden sor ütközik a PRIMARY KEY-en → UPDATE lesz belőle
--        (csak a _loaded_at frissül).
--    ON CONFLICT nélkül a 3. rész hibát dobna (duplicate key value violates
--    unique constraint) – a PRIMARY KEY megvéd a duplikációtól. PRIMARY KEY
--    NÉLKÜL viszont csendben megduplázná a factet, és minden összeg a
--    kétszeresére nőne! Ezért kell a fact táblának is kulcs.
SELECT 'fact_downtime' AS fact, COUNT(*) FROM dwh.fact_downtime
UNION ALL SELECT 'fact_production', COUNT(*) FROM dwh.fact_production
UNION ALL SELECT 'fact_maintenance', COUNT(*) FROM dwh.fact_maintenance;


-- 2. TOP 5 gép, aktuális adatokkal
--    A trükk: a fact a verzió kulcsára mutat; a verzión át eljutunk a
--    natural key-hez (machine_id), és azzal az AKTUÁLIS verzióhoz.
SELECT
    cur.machine_id,
    cur.machine_type,
    cur.line_id                               AS current_line,
    ROUND(SUM(f.duration_min) / 60, 1)        AS unplanned_h
FROM dwh.fact_downtime AS f
JOIN dwh.dim_reason  AS r   ON r.reason_key  = f.reason_key
JOIN dwh.dim_machine AS ver ON ver.machine_key = f.machine_key          -- az esemény-kori verzió
JOIN dwh.dim_machine AS cur ON cur.machine_id  = ver.machine_id          -- ugyanannak a gépnek
                           AND cur.is_current                            -- a mai verziója
WHERE r.category = 'Unplanned'
GROUP BY cur.machine_id, cur.machine_type, cur.line_id
ORDER BY unplanned_h DESC
LIMIT 5;
-- Ha machine_key szerint csoportosítanánk, az M003 és M007 két sorban, két
-- részre bontva jelenne meg. "Mai szemmel" (type 1 nézet) vs "akkori szemmel"
-- (type 2 nézet): ugyanabból a dimenzióból mindkettő lekérdezhető.


-- 3. Technikusonkénti karbantartási mutatók
SELECT
    t.technician_name,
    t.shift,
    t.skill,
    COUNT(*)                         AS corrective_orders,
    ROUND(AVG(f.repair_hours), 2)    AS avg_repair_hours,
    SUM(f.parts_cost_eur)            AS parts_cost_eur
FROM dwh.fact_maintenance AS f
JOIN dwh.dim_technician AS t ON t.technician_key = f.technician_key
WHERE f.wo_type = 'Corrective'
GROUP BY t.technician_name, t.shift, t.skill
ORDER BY corrective_orders DESC;


-- 4. Lefúrás a legrosszabb hónapba
--    a) A legrosszabb sor–hónap:
SELECT line_id, year_month, availability_pct, unplanned_h
FROM mart.v_line_monthly_kpi
ORDER BY availability_pct
LIMIT 1;

--    b) Ott géptípusonként (a CTE automatikusan az a) eredményét használja):
WITH worst AS (
    SELECT line_id, year_month
    FROM mart.v_line_monthly_kpi
    ORDER BY availability_pct
    LIMIT 1
)
SELECT
    m.machine_type,
    m.machine_id,
    SUM(f.event_count)                   AS events,
    ROUND(SUM(f.duration_min) / 60, 1)   AS unplanned_h
FROM dwh.fact_downtime AS f
JOIN dwh.dim_line    AS l ON l.line_key    = f.line_key
JOIN dwh.dim_date    AS d ON d.date_key    = f.date_key
JOIN dwh.dim_machine AS m ON m.machine_key = f.machine_key
JOIN dwh.dim_reason  AS r ON r.reason_key  = f.reason_key
JOIN worst AS w ON w.line_id = l.line_id AND w.year_month = d.year_month
WHERE r.category = 'Unplanned'
GROUP BY m.machine_type, m.machine_id
ORDER BY unplanned_h DESC;
-- Ez a "drill-down": a mart szintű összesítőből a fact és a dimenziók
-- segítségével lefúrunk a részletekig – ugyanazokon a kulcsokon.


-- 5. Késve érkező sor
--    ▶ A BEGIN-től a ROLLBACK-ig egyben.
BEGIN;

INSERT INTO stg.downtime_events (event_id, machine_id, start_ts, end_ts, reason_code,
                                 reason_description, category, _loaded_at, _source)
VALUES (99999, 'M001', '2025-03-03 10:00', '2025-03-03 11:00', 'MF',
        'Mechanical failure', 'Unplanned', now(), 'MES');

-- (a 2b) betöltés tömörítve)
INSERT INTO dwh.fact_downtime (event_id, date_key, machine_key, line_key, reason_key,
                               start_ts, end_ts, duration_min)
SELECT d.event_id, COALESCE(dd.date_key, -1), COALESCE(dm.machine_key, -1),
       COALESCE(dl.line_key, -1), COALESCE(dr.reason_key, -1),
       d.start_ts, d.end_ts, ROUND(EXTRACT(EPOCH FROM d.end_ts - d.start_ts) / 60, 2)
FROM stg.downtime_events AS d
LEFT JOIN dwh.dim_date    AS dd ON dd.full_date = d.start_ts::date
LEFT JOIN dwh.dim_machine AS dm ON dm.machine_id = d.machine_id
                               AND d.start_ts >= dm.valid_from AND d.start_ts < dm.valid_to
LEFT JOIN dwh.dim_line    AS dl ON dl.line_id = dm.line_id
LEFT JOIN dwh.dim_reason  AS dr ON dr.reason_code = d.reason_code
WHERE d.start_ts > (SELECT last_loaded_ts FROM dwh.etl_watermark WHERE table_name = 'fact_downtime')
ON CONFLICT (event_id) DO NOTHING;

SELECT COUNT(*) AS late_row_in_fact FROM dwh.fact_downtime WHERE event_id = 99999;   -- 0!

ROLLBACK;
-- NEM kerül be: a watermark a december végi időpont, a sor március 3-i –
-- a "start_ts > watermark" feltétel kiszűri. A késve érkező adat így
-- CSENDBEN elveszne.
-- Megoldások:
--   * a watermarkot ne az ÜZLETI időre (start_ts), hanem a BETÖLTÉSI időre
--     (_loaded_at, vagy a forrás "módosítás ideje" oszlopára) tegyük:
--     "mi érkezett a legutóbbi betöltés óta?" – ez a robusztus megoldás,
--   * vagy visszatekintő ablak: mindig az utolsó N nap sorait is újratöltjük
--     (az upsert miatt ez nem duplikál),
--   * plusz egy rendszeres egyeztetés (reconciliation): staging vs fact
--     sorszám / összeg – ez fogja meg, ha mégis elveszne valami.
