-- =====================================================================
-- 1.06 lecke – Végrehajtási terv, indexek és view-k – MEGOLDÁSOK
-- =====================================================================

SET search_path TO src;


-- 1. Index a technician_id-ra
EXPLAIN ANALYZE SELECT * FROM maintenance_orders WHERE technician_id = 'T05';   -- Seq Scan

CREATE INDEX IF NOT EXISTS ix_wo_technician ON maintenance_orders (technician_id);
ANALYZE maintenance_orders;

EXPLAIN ANALYZE SELECT * FROM maintenance_orders WHERE technician_id = 'T05';
-- Valószínűleg "Bitmap Index Scan" lesz: a T05 kb. 120 sor a 1405-ből (~8%),
-- ez elég szelektív ahhoz, hogy megérje az index. Ha egy technikus a sorok
-- felét adná, a planner maradna a Seq Scan-nél.
-- Az időben a különbség itt elhanyagolható – a költségbecslést (cost) figyeld.


-- 2. Index az idegen kulcsra (wo_id)
SELECT indexname, indexdef
FROM pg_indexes
WHERE schemaname = 'src' AND tablename = 'maintenance_part_usage';
-- Csak a PK indexe (usage_id) van – a wo_id idegen kulcsra nincs.

EXPLAIN SELECT * FROM maintenance_part_usage WHERE wo_id = 'WO2025-00010';      -- Seq Scan

CREATE INDEX IF NOT EXISTS ix_part_usage_wo ON maintenance_part_usage (wo_id);
ANALYZE maintenance_part_usage;

EXPLAIN SELECT * FROM maintenance_part_usage WHERE wo_id = 'WO2025-00010';      -- Index Scan
-- Gyakorlati szabály: a JOIN-okban gyakran használt idegen kulcsokra
-- érdemes indexet tenni PostgreSQL-ben.


-- 3. Sargable átírás
EXPLAIN SELECT * FROM downtime_events WHERE EXTRACT(month FROM start_ts) = 3;   -- Seq Scan

EXPLAIN SELECT * FROM downtime_events
WHERE start_ts >= '2025-03-01' AND start_ts < '2025-04-01';
-- Az ix_downtime_start indexet (a leckéből) használhatja – bár egy teljes
-- hónap a tábla ~8%-a, így a planner dönthet a Seq Scan mellett is.
-- Megjegyzés: a két lekérdezés csak egyetlen év adatainál egyenértékű!
-- Az EXTRACT(month ...) = 3 minden év márciusát visszaadná.


-- 4. Rendelkezésre állás view
CREATE OR REPLACE VIEW analytics.v_machine_availability AS
WITH unplanned AS (
    SELECT
        machine_id,
        SUM(EXTRACT(EPOCH FROM end_ts - start_ts)) / 3600 AS unplanned_h
    FROM src.downtime_events
    WHERE category = 'Unplanned'
    GROUP BY machine_id
)
SELECT
    m.machine_id,
    m.machine_type,
    m.criticality,
    ROUND(COALESCE(u.unplanned_h, 0), 1)                     AS unplanned_h,
    ROUND(100 * (1 - COALESCE(u.unplanned_h, 0) / (365 * 24)), 2) AS availability_pct
FROM src.machines AS m
LEFT JOIN unplanned AS u ON u.machine_id = m.machine_id;
-- LEFT JOIN + COALESCE: egy állás nélküli gép is megjelenne 100%-kal.

SELECT *
FROM analytics.v_machine_availability
ORDER BY availability_pct
LIMIT 5;


-- 5. Napi állásidő materialized view
CREATE MATERIALIZED VIEW IF NOT EXISTS analytics.mv_daily_downtime AS
SELECT
    start_ts::date                                               AS day,
    category,
    COUNT(*)                                                     AS events,
    ROUND(SUM(EXTRACT(EPOCH FROM end_ts - start_ts)) / 3600, 2)  AS downtime_h
FROM src.downtime_events
GROUP BY day, category;

-- a) Márciusi napok
SELECT *
FROM analytics.mv_daily_downtime
WHERE day >= '2025-03-01' AND day < '2025-04-01'
ORDER BY day, category;

-- b) REFRESH előtt a materialized view a RÉGI állapotot mutatja (az új
--    állásidők nem látszanak benne), REFRESH után az újat. Ezért a betöltő
--    folyamat utolsó lépése általában a REFRESH MATERIALIZED VIEW.
--    (Itt a start_ts::date nem gond: a GROUP BY-ban van, nem a WHERE-ben.)


-- 6. Takarítás
DROP INDEX IF EXISTS src.ix_wo_technician;
