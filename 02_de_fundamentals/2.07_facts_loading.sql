-- =====================================================================
-- 2.07 lecke – Fact táblák, betöltés, riportok a csillagsémán
-- fact_downtime (inkrementális, watermark), fact_production és
-- fact_maintenance (idempotens upsert), mart view-k, riportok
-- Adatbázis: Neon (PostgreSQL), forrás: stg + dwh dimenziók → dwh fact-ek, mart
-- =====================================================================
--
-- Ha a leckét elölről akarod kezdeni:
--   DROP TABLE IF EXISTS dwh.fact_downtime, dwh.fact_production,
--                        dwh.fact_maintenance, dwh.etl_watermark CASCADE;


-- ---------------------------------------------------------------------
-- 1. A fact táblák létrehozása
-- ---------------------------------------------------------------------
-- Minden fact táblában:
--   * a degenerált dimenzió (a forrás azonosítója) a PRIMARY KEY – ez teszi
--     lehetővé az upsertet és az újrafuttathatóságot,
--   * az idegen kulcsok NOT NULL-ok: hiányzó érték helyett -1 (ismeretlen tag),
--   * csak ADDITÍV mérőszámok (arányt nem tárolunk).
--
-- ▶ FUTTATÁS: jelöld ki a BEGIN-től a COMMIT-ig, és futtasd EGYBEN.

BEGIN;

CREATE TABLE IF NOT EXISTS dwh.fact_downtime (
    event_id      INTEGER       PRIMARY KEY,                               -- degenerált dimenzió
    date_key      INTEGER       NOT NULL REFERENCES dwh.dim_date (date_key),
    machine_key   INTEGER       NOT NULL REFERENCES dwh.dim_machine (machine_key),
    line_key      INTEGER       NOT NULL REFERENCES dwh.dim_line (line_key),
    reason_key    INTEGER       NOT NULL REFERENCES dwh.dim_reason (reason_key),
    start_ts      TIMESTAMP     NOT NULL,
    end_ts        TIMESTAMP,
    duration_min  NUMERIC(10,2),
    event_count   SMALLINT      NOT NULL DEFAULT 1,                        -- COUNT helyett SUM-olható
    _loaded_at    TIMESTAMPTZ   NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS dwh.fact_production (
    order_id      VARCHAR(20)   PRIMARY KEY,
    date_key      INTEGER       NOT NULL REFERENCES dwh.dim_date (date_key),
    line_key      INTEGER       NOT NULL REFERENCES dwh.dim_line (line_key),
    product_key   INTEGER       NOT NULL REFERENCES dwh.dim_product (product_key),
    status        VARCHAR(20)   NOT NULL,
    planned_qty   INTEGER       NOT NULL,
    produced_qty  INTEGER       NOT NULL,
    scrap_qty     INTEGER       NOT NULL,
    run_minutes   NUMERIC(10,2),                                           -- NULL, ha még fut / törölt
    _loaded_at    TIMESTAMPTZ   NOT NULL DEFAULT now()
);

-- Halmozott pillanatkép (accumulating snapshot): egy munkalap teljes
-- életútja egy sorban, három dátum-szereppel.
CREATE TABLE IF NOT EXISTS dwh.fact_maintenance (
    wo_id               VARCHAR(20)  PRIMARY KEY,
    created_date_key    INTEGER      NOT NULL REFERENCES dwh.dim_date (date_key),
    started_date_key    INTEGER      NOT NULL REFERENCES dwh.dim_date (date_key),
    completed_date_key  INTEGER      NOT NULL REFERENCES dwh.dim_date (date_key),
    machine_key         INTEGER      NOT NULL REFERENCES dwh.dim_machine (machine_key),
    technician_key      INTEGER      NOT NULL REFERENCES dwh.dim_technician (technician_key),
    reason_key          INTEGER      NOT NULL REFERENCES dwh.dim_reason (reason_key),
    downtime_event_id   INTEGER,                                           -- degenerált, a fact_downtime felé
    wo_type             VARCHAR(20)  NOT NULL,
    priority            VARCHAR(10),
    labor_hours         NUMERIC(6,1),
    response_minutes    NUMERIC(10,2),                                     -- létrehozás → kezdés
    repair_hours        NUMERIC(10,2),                                     -- kezdés → befejezés
    parts_cost_eur      NUMERIC(12,2) NOT NULL DEFAULT 0,
    _loaded_at          TIMESTAMPTZ  NOT NULL DEFAULT now()
);

-- A betöltés vezérlőtáblája: meddig töltöttük már be az adatokat?
CREATE TABLE IF NOT EXISTS dwh.etl_watermark (
    table_name      VARCHAR(50) PRIMARY KEY,
    last_loaded_ts  TIMESTAMP   NOT NULL,
    _updated_at     TIMESTAMPTZ NOT NULL DEFAULT now()
);

INSERT INTO dwh.etl_watermark (table_name, last_loaded_ts)
VALUES ('fact_downtime', TIMESTAMP '1900-01-01')
ON CONFLICT DO NOTHING;

COMMIT;


-- ---------------------------------------------------------------------
-- 2. fact_downtime – inkrementális betöltés watermarkkal
-- ---------------------------------------------------------------------
-- Ahelyett, hogy minden nap az egész évet újratöltenénk, csak az ÚJ sorokat
-- töltjük be: azokat, amelyek a legutóbbi betöltés óta keletkeztek.
-- A "meddig jutottunk" értéket (watermark) a vezérlőtábla tárolja.
--
-- A szimulációhoz a forrást két részletben "engedjük be":
--   1. futás: csak az első félév (mintha június 30-án futna a betöltés)
--   2. futás: a maradék (mintha az év végén futna)
--
-- ▶ FUTTATÁS (2a): jelöld ki a BEGIN-től a COMMIT-ig, és futtasd EGYBEN.
-- ✔ VÁRT EREDMÉNY: "COMMIT".

-- 2a) Első futás – a forrás "látható" része: 2025-07-01 előtt
BEGIN;

INSERT INTO dwh.fact_downtime (event_id, date_key, machine_key, line_key, reason_key,
                               start_ts, end_ts, duration_min)
SELECT
    d.event_id,
    COALESCE(dd.date_key, -1),
    COALESCE(dm.machine_key, -1),
    COALESCE(dl.line_key, -1),
    COALESCE(dr.reason_key, -1),
    d.start_ts,
    d.end_ts,
    ROUND(EXTRACT(EPOCH FROM d.end_ts - d.start_ts) / 60, 2)
FROM stg.downtime_events AS d
LEFT JOIN dwh.dim_date    AS dd ON dd.full_date = d.start_ts::date
LEFT JOIN dwh.dim_machine AS dm ON dm.machine_id = d.machine_id                 -- SCD 2 lookup:
                               AND d.start_ts >= dm.valid_from                  -- az esemény idején
                               AND d.start_ts <  dm.valid_to                    -- érvényes verzió
LEFT JOIN dwh.dim_line    AS dl ON dl.line_id = dm.line_id                      -- a gép AKKORI sora
LEFT JOIN dwh.dim_reason  AS dr ON dr.reason_code = d.reason_code
WHERE d.start_ts >  (SELECT last_loaded_ts FROM dwh.etl_watermark WHERE table_name = 'fact_downtime')
  AND d.start_ts <  TIMESTAMP '2025-07-01'                                      -- csak a szimulációhoz!
ON CONFLICT (event_id) DO UPDATE                                                -- újrafuttatásra biztonságos
SET date_key = EXCLUDED.date_key, machine_key = EXCLUDED.machine_key,
    line_key = EXCLUDED.line_key, reason_key = EXCLUDED.reason_key,
    start_ts = EXCLUDED.start_ts, end_ts = EXCLUDED.end_ts,
    duration_min = EXCLUDED.duration_min, _loaded_at = now();

UPDATE dwh.etl_watermark
SET last_loaded_ts = (SELECT MAX(start_ts) FROM dwh.fact_downtime), _updated_at = now()
WHERE table_name = 'fact_downtime';

COMMIT;

-- ✔ VÁRT EREDMÉNY: 1579 sor, a watermark 2025-06-30 23:51:00.
SELECT COUNT(*) AS rows_loaded, MAX(start_ts) AS max_start,
       (SELECT last_loaded_ts FROM dwh.etl_watermark WHERE table_name = 'fact_downtime') AS watermark
FROM dwh.fact_downtime;


-- 2b) Második futás – most már az egész forrás "látható".
--     Ugyanaz a lekérdezés, csak a szimulációs felső határ nélkül:
--     a watermark miatt CSAK az új (július utáni) sorokat tölti be.
-- ▶ FUTTATÁS: jelöld ki a BEGIN-től a COMMIT-ig, és futtasd EGYBEN.
BEGIN;

INSERT INTO dwh.fact_downtime (event_id, date_key, machine_key, line_key, reason_key,
                               start_ts, end_ts, duration_min)
SELECT
    d.event_id,
    COALESCE(dd.date_key, -1),
    COALESCE(dm.machine_key, -1),
    COALESCE(dl.line_key, -1),
    COALESCE(dr.reason_key, -1),
    d.start_ts,
    d.end_ts,
    ROUND(EXTRACT(EPOCH FROM d.end_ts - d.start_ts) / 60, 2)
FROM stg.downtime_events AS d
LEFT JOIN dwh.dim_date    AS dd ON dd.full_date = d.start_ts::date
LEFT JOIN dwh.dim_machine AS dm ON dm.machine_id = d.machine_id
                               AND d.start_ts >= dm.valid_from
                               AND d.start_ts <  dm.valid_to
LEFT JOIN dwh.dim_line    AS dl ON dl.line_id = dm.line_id
LEFT JOIN dwh.dim_reason  AS dr ON dr.reason_code = d.reason_code
WHERE d.start_ts > (SELECT last_loaded_ts FROM dwh.etl_watermark WHERE table_name = 'fact_downtime')
ON CONFLICT (event_id) DO UPDATE
SET date_key = EXCLUDED.date_key, machine_key = EXCLUDED.machine_key,
    line_key = EXCLUDED.line_key, reason_key = EXCLUDED.reason_key,
    start_ts = EXCLUDED.start_ts, end_ts = EXCLUDED.end_ts,
    duration_min = EXCLUDED.duration_min, _loaded_at = now();

UPDATE dwh.etl_watermark
SET last_loaded_ts = (SELECT MAX(start_ts) FROM dwh.fact_downtime), _updated_at = now()
WHERE table_name = 'fact_downtime';

COMMIT;

-- ✔ VÁRT EREDMÉNY: 3254 sor (= stg.downtime_events), 0 ismeretlen kulcs.
SELECT
    COUNT(*)                                        AS rows_loaded,
    (SELECT COUNT(*) FROM stg.downtime_events)      AS rows_in_staging,
    COUNT(*) FILTER (WHERE machine_key = -1 OR line_key = -1
                        OR reason_key = -1 OR date_key = -1) AS unknown_keys
FROM dwh.fact_downtime;


-- ---------------------------------------------------------------------
-- 3. fact_production és fact_maintenance – idempotens upsert
-- ---------------------------------------------------------------------
-- Ezeknél a sorok utólag VÁLTOZHATNAK (egy "In Progress" rendelés később
-- befejeződik, egy munkalap lezárul), ezért egyszerű "csak az újakat"
-- watermark nem elég. Kis adatmennyiségnél a legegyszerűbb: mindig a
-- teljes forrást upsertelni. (Nagy tábláknál: egy visszatekintő ablakot,
-- pl. "az elmúlt 30 nap" sorait töltjük újra.)
--
-- ▶ FUTTATÁS: jelöld ki a BEGIN-től a COMMIT-ig, és futtasd EGYBEN.
-- ✔ VÁRT EREDMÉNY: "COMMIT".

BEGIN;

INSERT INTO dwh.fact_production (order_id, date_key, line_key, product_key, status,
                                 planned_qty, produced_qty, scrap_qty, run_minutes)
SELECT
    o.order_id,
    COALESCE(dd.date_key, -1),
    COALESCE(dl.line_key, -1),
    COALESCE(dp.product_key, -1),
    o.status,
    o.planned_qty,
    COALESCE(o.produced_qty, 0),
    COALESCE(o.scrap_qty, 0),
    ROUND(EXTRACT(EPOCH FROM o.actual_end_ts - o.actual_start_ts) / 60, 2)
FROM stg.production_orders AS o
LEFT JOIN dwh.dim_date    AS dd ON dd.full_date  = COALESCE(o.actual_start_ts, o.planned_start_ts)::date
LEFT JOIN dwh.dim_line    AS dl ON dl.line_id    = o.line_id
LEFT JOIN dwh.dim_product AS dp ON dp.product_id = o.product_id
ON CONFLICT (order_id) DO UPDATE
SET date_key = EXCLUDED.date_key, line_key = EXCLUDED.line_key,
    product_key = EXCLUDED.product_key, status = EXCLUDED.status,
    planned_qty = EXCLUDED.planned_qty, produced_qty = EXCLUDED.produced_qty,
    scrap_qty = EXCLUDED.scrap_qty, run_minutes = EXCLUDED.run_minutes,
    _loaded_at = now();

INSERT INTO dwh.fact_maintenance (wo_id, created_date_key, started_date_key, completed_date_key,
                                  machine_key, technician_key, reason_key, downtime_event_id,
                                  wo_type, priority, labor_hours, response_minutes,
                                  repair_hours, parts_cost_eur)
WITH parts AS (                                     -- alkatrészköltség munkalaponként
    SELECT u.wo_id, SUM(u.quantity * p.unit_cost_eur) AS parts_cost_eur
    FROM stg.maintenance_part_usage AS u
    JOIN stg.spare_parts AS p ON p.part_id = u.part_id
    GROUP BY u.wo_id
)
SELECT
    w.wo_id,
    COALESCE(d_cr.date_key, -1),
    COALESCE(d_st.date_key, -1),
    COALESCE(d_co.date_key, -1),                    -- még nyitott munkalap → -1
    COALESCE(dm.machine_key, -1),
    COALESCE(dt.technician_key, -1),
    COALESCE(dr.reason_key, -1),                    -- megelőző karbantartás → -1
    w.downtime_event_id,
    w.wo_type,
    w.priority,
    w.labor_hours,
    ROUND(EXTRACT(EPOCH FROM w.started_ts   - w.created_ts) / 60,   2),
    ROUND(EXTRACT(EPOCH FROM w.completed_ts - w.started_ts) / 3600, 2),
    COALESCE(pc.parts_cost_eur, 0)
FROM stg.maintenance_orders AS w
LEFT JOIN dwh.dim_date       AS d_cr ON d_cr.full_date = w.created_ts::date    -- szerepjátszó
LEFT JOIN dwh.dim_date       AS d_st ON d_st.full_date = w.started_ts::date    -- dátum-
LEFT JOIN dwh.dim_date       AS d_co ON d_co.full_date = w.completed_ts::date  -- dimenzió
LEFT JOIN dwh.dim_machine    AS dm   ON dm.machine_id = w.machine_id
                                    AND w.created_ts >= dm.valid_from
                                    AND w.created_ts <  dm.valid_to
LEFT JOIN dwh.dim_technician AS dt   ON dt.technician_id = w.technician_id
LEFT JOIN stg.downtime_events AS de  ON de.event_id = w.downtime_event_id
LEFT JOIN dwh.dim_reason     AS dr   ON dr.reason_code = de.reason_code
LEFT JOIN parts              AS pc   ON pc.wo_id = w.wo_id
ON CONFLICT (wo_id) DO UPDATE
SET created_date_key = EXCLUDED.created_date_key, started_date_key = EXCLUDED.started_date_key,
    completed_date_key = EXCLUDED.completed_date_key, machine_key = EXCLUDED.machine_key,
    technician_key = EXCLUDED.technician_key, reason_key = EXCLUDED.reason_key,
    downtime_event_id = EXCLUDED.downtime_event_id, wo_type = EXCLUDED.wo_type,
    priority = EXCLUDED.priority, labor_hours = EXCLUDED.labor_hours,
    response_minutes = EXCLUDED.response_minutes, repair_hours = EXCLUDED.repair_hours,
    parts_cost_eur = EXCLUDED.parts_cost_eur, _loaded_at = now();

COMMIT;

-- ✔ VÁRT EREDMÉNY: fact_production 2777, fact_maintenance 1405 sor;
--   "unknown" csak a jogos esetekben (megelőző munkalapok oka, nyitott munkalapok).
SELECT 'fact_production' AS fact, COUNT(*) AS rows,
       COUNT(*) FILTER (WHERE date_key = -1 OR line_key = -1 OR product_key = -1) AS unknown_keys
FROM dwh.fact_production
UNION ALL
SELECT 'fact_maintenance', COUNT(*),
       COUNT(*) FILTER (WHERE machine_key = -1 OR technician_key = -1)
FROM dwh.fact_maintenance
UNION ALL
SELECT 'fact_maintenance: reason = -1 (megelőző)', COUNT(*) FILTER (WHERE reason_key = -1), NULL
FROM dwh.fact_maintenance
UNION ALL
SELECT 'fact_maintenance: még nyitott', COUNT(*) FILTER (WHERE completed_date_key = -1), NULL
FROM dwh.fact_maintenance;


-- ---------------------------------------------------------------------
-- 4. Riportok a csillagsémán
-- ---------------------------------------------------------------------
-- A minta mindig ugyanaz: fact + a szükséges dimenziók kulccsal JOIN-olva,
-- szűrés és csoportosítás a dimenziók attribútumai szerint.

-- 4a) A 2.01 lecke kérdése – most egy egyszerű csillagséma-lekérdezés.
-- ✔ VÁRT EREDMÉNY: soronként ugyanaz, mint a 2.01/2.06-ban (L01 360.5 ...).
SELECT
    l.line_name,
    ROUND(SUM(f.duration_min) / 60, 1) AS unplanned_h
FROM dwh.fact_downtime AS f
JOIN dwh.dim_line   AS l ON l.line_key   = f.line_key
JOIN dwh.dim_reason AS r ON r.reason_key = f.reason_key
WHERE r.category = 'Unplanned'
GROUP BY l.line_name
ORDER BY l.line_name;

-- 4b) Állásidő munkanapokon vs. szabadnapokon – a dim_date "ingyen" adja
SELECT
    d.is_working_day,
    SUM(f.event_count)                              AS events,
    ROUND(SUM(f.duration_min) / 60, 1)              AS downtime_h,
    COUNT(DISTINCT d.date_key)                      AS days,
    ROUND(SUM(f.duration_min) / 60 / COUNT(DISTINCT d.date_key), 2) AS downtime_h_per_day
FROM dwh.fact_downtime AS f
JOIN dwh.dim_date AS d ON d.date_key = f.date_key
GROUP BY d.is_working_day;

-- 4c) Selejtarány termékcsaládonként és negyedévenként (arány a végén!)
SELECT
    p.product_family,
    d.year_quarter,
    SUM(f.produced_qty)                                              AS produced,
    ROUND(100.0 * SUM(f.scrap_qty) / NULLIF(SUM(f.produced_qty), 0), 2) AS scrap_pct
FROM dwh.fact_production AS f
JOIN dwh.dim_product AS p ON p.product_key = f.product_key
JOIN dwh.dim_date    AS d ON d.date_key    = f.date_key
WHERE f.status = 'Completed'
GROUP BY p.product_family, d.year_quarter
ORDER BY p.product_family, d.year_quarter;


-- ---------------------------------------------------------------------
-- 5. A mart réteg: riportolásra kész view-k
-- ---------------------------------------------------------------------
-- A BI-eszköz (pl. Power BI) vagy a vezetői riport ezeket használja –
-- nem kell tudnia, hogyan épül fel alatta a csillagséma.
--
-- ▶ FUTTATÁS: mindkét CREATE OR REPLACE VIEW-t külön-külön (vagy együtt).

-- 5a) Havi gyártósor-KPI: termelés, selejt, nem tervezett állásidő, rendelkezésre állás
CREATE OR REPLACE VIEW mart.v_line_monthly_kpi AS
WITH prod AS (
    SELECT f.line_key, d.year_month,
           SUM(f.produced_qty) AS produced_qty,
           SUM(f.scrap_qty)    AS scrap_qty
    FROM dwh.fact_production AS f
    JOIN dwh.dim_date AS d ON d.date_key = f.date_key
    WHERE f.status = 'Completed'
    GROUP BY f.line_key, d.year_month
),
dt AS (
    SELECT f.line_key, d.year_month,
           SUM(f.duration_min) FILTER (WHERE r.category = 'Unplanned') / 60 AS unplanned_h,
           SUM(f.duration_min) FILTER (WHERE r.category = 'Planned')   / 60 AS planned_h
    FROM dwh.fact_downtime AS f
    JOIN dwh.dim_date   AS d ON d.date_key   = f.date_key
    JOIN dwh.dim_reason AS r ON r.reason_key = f.reason_key
    GROUP BY f.line_key, d.year_month
),
hours_in_month AS (
    SELECT year_month, COUNT(*) * 24 AS calendar_h
    FROM dwh.dim_date
    WHERE date_key > 0
    GROUP BY year_month
)
SELECT
    l.line_id,
    l.line_name,
    p.year_month,
    p.produced_qty,
    p.scrap_qty,
    ROUND(100.0 * p.scrap_qty / NULLIF(p.produced_qty, 0), 2)              AS scrap_pct,
    ROUND(COALESCE(dt.unplanned_h, 0), 1)                                   AS unplanned_h,
    ROUND(COALESCE(dt.planned_h, 0), 1)                                     AS planned_h,
    h.calendar_h,
    -- Gyártósor szintű rendelkezésre állás: a soron lévő 5 gép állásidejét
    -- gépóránként vetjük össze (5 gép × naptári órák)
    ROUND(100 * (1 - COALESCE(dt.unplanned_h, 0) / (5 * h.calendar_h)), 2) AS availability_pct
FROM prod AS p
JOIN dwh.dim_line      AS l  ON l.line_key = p.line_key
JOIN hours_in_month    AS h  ON h.year_month = p.year_month
LEFT JOIN dt                 ON dt.line_key = p.line_key AND dt.year_month = p.year_month;

-- 5b) Karbantartási KPI géptípusonként
CREATE OR REPLACE VIEW mart.v_maintenance_kpi AS
SELECT
    m.machine_type,
    COUNT(*)                                                   AS work_orders,
    COUNT(*) FILTER (WHERE f.wo_type = 'Corrective')           AS corrective,
    ROUND(AVG(f.repair_hours) FILTER (WHERE f.wo_type = 'Corrective'), 2)     AS mttr_hours,
    ROUND(AVG(f.response_minutes) FILTER (WHERE f.wo_type = 'Corrective'), 1) AS avg_response_min,
    SUM(f.labor_hours)                                         AS labor_hours,
    SUM(f.parts_cost_eur)                                      AS parts_cost_eur
FROM dwh.fact_maintenance AS f
JOIN dwh.dim_machine AS m ON m.machine_key = f.machine_key
GROUP BY m.machine_type;

-- Használat:
-- ✔ VÁRT EREDMÉNY: 60 sor (5 sor × 12 hónap); rendelkezésre állás 98,0–99,7%.
SELECT * FROM mart.v_line_monthly_kpi ORDER BY line_id, year_month;

-- ✔ VÁRT EREDMÉNY: 15 géptípus.
SELECT * FROM mart.v_maintenance_kpi ORDER BY parts_cost_eur DESC;


-- =====================================================================
-- FELADATOK  (megoldások: 2.07_facts_loading_solution.sql)
-- =====================================================================
-- 1. Idempotencia: futtasd le újra a 2b) és a 3. részt. Változott a sorok
--    száma? Mi változott? Mi történne, ha az ON CONFLICT részt kihagynánk?
--
-- 2. A gépek TOP 5-je a nem tervezett állásidő szerint, a gép AKTUÁLIS
--    adataival (típus, mai sor) – a fact_downtime-ból. Figyelj: egy
--    költözött gépnek két machine_key-e van, mégis egy sorban kell megjelennie!
--
-- 3. Technikusonként: hány hibajavító munkalap, átlagos javítási idő (óra)
--    és összes alkatrészköltség – a fact_maintenance és a dim_technician
--    alapján, a technikus műszakjával együtt.
--
-- 4. Fúrj le a mart.v_line_monthly_kpi legrosszabb rendelkezésre állású
--    hónapjába: melyik géptípus okozta a legtöbb nem tervezett állást
--    abban a hónapban azon a soron? (fact_downtime + dimenziók)
--
-- 5. Késve érkező sor: szimuláld (BEGIN … ROLLBACK), hogy a stagingbe
--    bekerül egy 2025. március 3-i állásidő (event_id = 99999, M001,
--    reason 'MF'). Futtasd a 2b) betöltést. Bekerül a factbe? Miért nem?
--    Mi lenne a megoldás?
-- =====================================================================
