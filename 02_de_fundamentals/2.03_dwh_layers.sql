-- =====================================================================
-- 2.03 lecke – Az adattárház rétegei
-- Rétegsémák (stg, dwh, mart), staging betöltés metaadatokkal,
-- idempotens teljes újratöltés, alapvető adatminőség-ellenőrzés
-- Adatbázis: Neon (PostgreSQL)
--
-- Rétegeink a Neonban:
--   src   – a forrásrendszer (MES/CMMS/ERP) – a valóságban ez egy MÁSIK
--           adatbázis lenne; nálunk szimulált
--   stg   – staging: a forrás 1:1 másolata, egységesítve + betöltési metaadat
--   dwh   – core: a dimenzionális modell (dim_*, fact_*) – 2.04–2.07 lecke
--   mart  – riportolásra kész, üzleti nézetek – 2.07 lecke
-- =====================================================================


-- ---------------------------------------------------------------------
-- 1. A rétegsémák létrehozása
-- ---------------------------------------------------------------------
CREATE SCHEMA IF NOT EXISTS stg;
CREATE SCHEMA IF NOT EXISTS dwh;
CREATE SCHEMA IF NOT EXISTS mart;

-- A séma "dokumentációja" magában az adatbázisban él:
COMMENT ON SCHEMA src  IS 'Forrásrendszer (szimulált MES/CMMS/ERP) – csak olvasható';
COMMENT ON SCHEMA stg  IS 'Staging: a forrás 1:1 másolata, egységesítve, betöltési metaadatokkal';
COMMENT ON SCHEMA dwh  IS 'Core: dimenzionális modell (dim_*, fact_*)';
COMMENT ON SCHEMA mart IS 'Riportolásra kész, üzleti nézetek';

SELECT nspname AS schema_name, obj_description(oid, 'pg_namespace') AS description
FROM pg_namespace
WHERE nspname IN ('src', 'stg', 'dwh', 'mart', 'analytics')
ORDER BY nspname;


-- ---------------------------------------------------------------------
-- 2. Staging betöltés
-- ---------------------------------------------------------------------
-- A staging réteg szabályai:
--   * 1 forrástábla = 1 staging tábla, ugyanazzal a szemcsézettséggel (grain)
--   * NINCS üzleti logika (nincs összevonás, nincs JOIN, nincs szűrés)
--   * VAN technikai egységesítés: típusok, szóközök, kis/nagybetű, nevek
--   * VAN betöltési metaadat: mikor és honnan jött a sor (_loaded_at, _source)
--   * NINCS megszorítás (PK/FK): a stagingbe a "rossz" adat is bekerül –
--     itt mérjük és jelezzük a hibákat, nem itt utasítjuk el őket
--
-- Betöltési mód: teljes újratöltés (full reload): DROP + CREATE TABLE AS.
-- Ez IDEMPOTENS: akárhányszor futtatod, ugyanaz az eredmény. Kis tábláknál
-- ez a legegyszerűbb és legbiztosabb; nagy tábláknál inkrementális
-- betöltés kell (2.07 lecke).
--
-- Az egész betöltést EGY tranzakcióba tesszük: vagy minden tábla frissül,
-- vagy egyik sem – az olvasók soha nem látnak félig frissített stagingot.
-- (Jelöld ki a BEGIN-től a COMMIT-ig, és futtasd egyben.)

BEGIN;

-- 2a) Törzsadatok
DROP TABLE IF EXISTS stg.production_lines;
CREATE TABLE stg.production_lines AS
SELECT
    TRIM(line_id)                 AS line_id,
    TRIM(line_name)               AS line_name,
    TRIM(area)                    AS area,
    now()                         AS _loaded_at,
    'MES'::text                   AS _source
FROM src.production_lines;

DROP TABLE IF EXISTS stg.machines;
CREATE TABLE stg.machines AS
SELECT
    UPPER(TRIM(machine_id))       AS machine_id,
    TRIM(machine_name)            AS machine_name,
    TRIM(machine_type)            AS machine_type,
    -- Csábító lenne az INITCAP('REFLOW OVEN') → 'Reflow Oven' egységesítés,
    -- de vigyázat: INITCAP('Pick and Place') = 'Pick And Place',
    -- INITCAP('AOI') = 'Aoi'! A kis/nagybetűs eltéréseket inkább egy
    -- leképező táblával (mapping) kezeljük – erről a capstone-ban.
    TRIM(manufacturer)            AS manufacturer,
    UPPER(TRIM(line_id))          AS line_id,
    install_date::date            AS install_date,
    UPPER(TRIM(criticality))      AS criticality,
    now()                         AS _loaded_at,
    'CMMS'::text                  AS _source
FROM src.machines;

DROP TABLE IF EXISTS stg.machine_moves;
CREATE TABLE stg.machine_moves AS
SELECT
    move_id,
    UPPER(TRIM(machine_id))       AS machine_id,
    move_date::date               AS move_date,
    UPPER(TRIM(from_line_id))     AS from_line_id,
    UPPER(TRIM(to_line_id))       AS to_line_id,
    now()                         AS _loaded_at,
    'CMMS'::text                  AS _source
FROM src.machine_moves;

DROP TABLE IF EXISTS stg.products;
CREATE TABLE stg.products AS
SELECT
    UPPER(TRIM(product_id))       AS product_id,
    TRIM(product_name)            AS product_name,
    TRIM(product_family)          AS product_family,
    std_cycle_time_sec::int       AS std_cycle_time_sec,
    now()                         AS _loaded_at,
    'ERP'::text                   AS _source
FROM src.products;

DROP TABLE IF EXISTS stg.technicians;
CREATE TABLE stg.technicians AS
SELECT
    UPPER(TRIM(technician_id))    AS technician_id,
    TRIM(technician_name)         AS technician_name,
    UPPER(TRIM(shift))            AS shift,
    TRIM(skill)                   AS skill,
    now()                         AS _loaded_at,
    'CMMS'::text                  AS _source
FROM src.technicians;

DROP TABLE IF EXISTS stg.spare_parts;
CREATE TABLE stg.spare_parts AS
SELECT
    UPPER(TRIM(part_id))          AS part_id,
    TRIM(part_name)               AS part_name,
    TRIM(category)                AS category,
    unit_cost_eur::numeric(10, 2) AS unit_cost_eur,
    now()                         AS _loaded_at,
    'ERP'::text                   AS _source
FROM src.spare_parts;

-- 2b) Mozgásadatok
DROP TABLE IF EXISTS stg.production_orders;
CREATE TABLE stg.production_orders AS
SELECT
    TRIM(order_id)                AS order_id,
    UPPER(TRIM(line_id))          AS line_id,
    UPPER(TRIM(product_id))       AS product_id,
    planned_qty::int              AS planned_qty,
    produced_qty::int             AS produced_qty,
    scrap_qty::int                AS scrap_qty,
    planned_start_ts::timestamp   AS planned_start_ts,
    actual_start_ts::timestamp    AS actual_start_ts,
    actual_end_ts::timestamp      AS actual_end_ts,
    TRIM(status)                  AS status,
    now()                         AS _loaded_at,
    'ERP'::text                   AS _source
FROM src.production_orders;

DROP TABLE IF EXISTS stg.downtime_events;
CREATE TABLE stg.downtime_events AS
SELECT
    event_id,
    UPPER(TRIM(machine_id))       AS machine_id,
    start_ts::timestamp           AS start_ts,
    end_ts::timestamp             AS end_ts,
    UPPER(TRIM(reason_code))      AS reason_code,
    TRIM(reason_description)      AS reason_description,
    TRIM(category)                AS category,
    now()                         AS _loaded_at,
    'MES'::text                   AS _source
FROM src.downtime_events;

DROP TABLE IF EXISTS stg.maintenance_orders;
CREATE TABLE stg.maintenance_orders AS
SELECT
    TRIM(wo_id)                   AS wo_id,
    UPPER(TRIM(machine_id))       AS machine_id,
    TRIM(wo_type)                 AS wo_type,
    TRIM(priority)                AS priority,
    created_ts::timestamp         AS created_ts,
    started_ts::timestamp         AS started_ts,
    completed_ts::timestamp       AS completed_ts,
    UPPER(TRIM(technician_id))    AS technician_id,
    labor_hours::numeric(6, 1)    AS labor_hours,
    downtime_event_id,
    TRIM(description)             AS description,
    now()                         AS _loaded_at,
    'CMMS'::text                  AS _source
FROM src.maintenance_orders;

-- A maintenance_part_usage staging betöltése az 1. feladat!

COMMIT;


-- ---------------------------------------------------------------------
-- 3. Ellenőrzés: sorszámok forrás és staging között
-- ---------------------------------------------------------------------
-- A betöltés utáni első ellenőrzés mindig: annyi sor jött-e át, amennyi kellett?
SELECT 'production_lines'  AS table_name, (SELECT COUNT(*) FROM src.production_lines)  AS src_rows, (SELECT COUNT(*) FROM stg.production_lines)  AS stg_rows
UNION ALL SELECT 'machines',           (SELECT COUNT(*) FROM src.machines),           (SELECT COUNT(*) FROM stg.machines)
UNION ALL SELECT 'machine_moves',      (SELECT COUNT(*) FROM src.machine_moves),      (SELECT COUNT(*) FROM stg.machine_moves)
UNION ALL SELECT 'products',           (SELECT COUNT(*) FROM src.products),           (SELECT COUNT(*) FROM stg.products)
UNION ALL SELECT 'technicians',        (SELECT COUNT(*) FROM src.technicians),        (SELECT COUNT(*) FROM stg.technicians)
UNION ALL SELECT 'spare_parts',        (SELECT COUNT(*) FROM src.spare_parts),        (SELECT COUNT(*) FROM stg.spare_parts)
UNION ALL SELECT 'production_orders',  (SELECT COUNT(*) FROM src.production_orders),  (SELECT COUNT(*) FROM stg.production_orders)
UNION ALL SELECT 'downtime_events',    (SELECT COUNT(*) FROM src.downtime_events),    (SELECT COUNT(*) FROM stg.downtime_events)
UNION ALL SELECT 'maintenance_orders', (SELECT COUNT(*) FROM src.maintenance_orders), (SELECT COUNT(*) FROM stg.maintenance_orders);

-- A metaadat-oszlopok: mikor és honnan
SELECT _source, MIN(_loaded_at) AS loaded_at, COUNT(*) AS rows
FROM (
    SELECT _source, _loaded_at FROM stg.downtime_events
    UNION ALL SELECT _source, _loaded_at FROM stg.production_orders
    UNION ALL SELECT _source, _loaded_at FROM stg.maintenance_orders
) AS t
GROUP BY _source
ORDER BY _source;
-- Egy tranzakción belül a now() mindig ugyanazt az időt adja (a tranzakció
-- kezdetét) – így az egész betöltés egyetlen, egyértelmű időbélyeget kap.


-- ---------------------------------------------------------------------
-- 4. Alapvető adatminőség-ellenőrzések (data quality checks) a stagingen
-- ---------------------------------------------------------------------
-- A staging nem utasít el semmit – ezért ITT kell mérni, hogy jó-e az adat,
-- MIELŐTT a dwh rétegbe töltjük. Egy ellenőrzés = egy lekérdezés, amelynek
-- eredménye 0, ha minden rendben.

SELECT 'downtime: duplikált event_id'        AS check_name,
       COUNT(*) - COUNT(DISTINCT event_id)    AS failed_rows
FROM stg.downtime_events
UNION ALL
SELECT 'downtime: vége a kezdés előtt',
       COUNT(*) FILTER (WHERE end_ts < start_ts)
FROM stg.downtime_events
UNION ALL
SELECT 'downtime: ismeretlen gép',
       COUNT(*)
FROM stg.downtime_events AS d
WHERE NOT EXISTS (SELECT 1 FROM stg.machines AS m WHERE m.machine_id = d.machine_id)
UNION ALL
SELECT 'orders: hiányzó termék',
       COUNT(*) FILTER (WHERE product_id IS NULL)
FROM stg.production_orders
UNION ALL
SELECT 'orders: negatív selejt',
       COUNT(*) FILTER (WHERE scrap_qty < 0)
FROM stg.production_orders
UNION ALL
SELECT 'work orders: hiányzó technikus',
       COUNT(*) FILTER (WHERE technician_id IS NULL)
FROM stg.maintenance_orders;
-- A mi "src" adataink tiszták, ezért itt minden 0. A capstone-ban a "piszkos"
-- változattal (generate_data.py --dirty) ugyanezek az ellenőrzések már
-- találatot adnak – és PySparkban írjuk meg őket.


-- ---------------------------------------------------------------------
-- 5. Áttekintés: melyik rétegben mi van?
-- ---------------------------------------------------------------------
SELECT table_schema, table_type, COUNT(*) AS objects
FROM information_schema.tables
WHERE table_schema IN ('src', 'stg', 'dwh', 'mart', 'analytics')
GROUP BY table_schema, table_type
ORDER BY table_schema, table_type;


-- =====================================================================
-- FELADATOK  (megoldások: 2.03_dwh_layers_solution.sql)
-- =====================================================================
-- 1. Írd meg a stg.maintenance_part_usage betöltését a többi minta
--    alapján (DROP + CREATE TABLE AS, egységesítés, _loaded_at, _source),
--    és ellenőrizd a sorszámot.
--
-- 2. Írj két további adatminőség-ellenőrzést a staginghez:
--    a) a maintenance_part_usage-ben van-e olyan wo_id, amely nem létezik a
--       stg.maintenance_orders táblában ("árva" sor),
--    b) a stg.machines-ben van-e olyan criticality, ami nem 'A', 'B' vagy 'C'.
--
-- 3. Idempotencia-próba: futtasd le a 2. részt (BEGIN … COMMIT) még egyszer.
--    Változtak a sorszámok? Mi változott? (Tipp: _loaded_at)
--
-- 4. Gondolkodtató – melyik rétegbe (stg, dwh vagy mart) tennéd:
--    a) a gépnevek végéről a felesleges szóközök levágását,
--    b) azt, hogy egy gép az esemény idején melyik soron volt (SCD 2),
--    c) a havi OEE-mutatót gyártósoronként a vezetői riporthoz,
--    d) a forintos alkatrészárak euróra váltását,
--    e) a tesztrendszerből véletlenül bekerült "TEST" munkalapok kiszűrését?
-- =====================================================================
