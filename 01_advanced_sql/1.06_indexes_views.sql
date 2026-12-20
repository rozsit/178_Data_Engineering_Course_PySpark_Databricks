-- =====================================================================
-- 1.06 lecke – Végrehajtási terv, indexek és view-k
-- EXPLAIN / EXPLAIN ANALYZE, B-tree index, összetett index,
-- kifejezés- és részleges index, VIEW, MATERIALIZED VIEW
-- Adatbázis: Neon (PostgreSQL), séma: src (+ új séma: analytics)
-- =====================================================================

SET search_path TO src;


-- ---------------------------------------------------------------------
-- 1. EXPLAIN – hogyan hajtja végre a PostgreSQL a lekérdezést?
-- ---------------------------------------------------------------------
-- Az SQL deklaratív: azt mondjuk meg, MIT kérünk, nem azt, HOGYAN.
-- A "hogyan"-t a query planner (lekérdezés-tervező) dönti el a táblák
-- statisztikái alapján. Az EXPLAIN ezt a tervet mutatja meg.
--
--   EXPLAIN          – csak a terv, becsült költséggel (nem futtatja!)
--   EXPLAIN ANALYZE  – lefuttatja, és a valós időket és sorszámokat is mutatja
--
-- A terv olvasása: alulról felfelé / belülről kifelé.
--   cost=0.00..93.95   – becsült költség (indulás..teljes), relatív egység
--   rows=10            – becsült sorszám
--   actual time / rows – valós értékek (csak ANALYZE-nál)

-- Ha a leckét ÚJRA futtatod, az indexek már léteznek, és az 1a) is indexet
-- fog használni. Tiszta kiinduláshoz előbb futtasd ezt:
--   DROP INDEX IF EXISTS ix_downtime_machine_start, ix_downtime_start,
--                        ix_machines_type_lower, ix_downtime_unplanned_machine;

-- Frissítjük a statisztikákat (a betöltés után ez magától is megtörténik, de így biztos)
ANALYZE downtime_events;

-- 1a) Index nélkül: Seq Scan = a teljes tábla végigolvasása
EXPLAIN ANALYZE
SELECT *
FROM downtime_events
WHERE machine_id = 'M001'
  AND start_ts >= '2025-03-01'
  AND start_ts <  '2025-04-01';
-- Figyeld: "Rows Removed by Filter: 3244" – 3254 sort olvasott el 10-ért.


-- ---------------------------------------------------------------------
-- 2. Index létrehozása
-- ---------------------------------------------------------------------
-- Az index olyan, mint egy könyv tárgymutatója: rendezett "kereső"
-- struktúra (alapból B-tree), amely a sorok helyére mutat.
--
-- PostgreSQL-ben:
--   * a PRIMARY KEY és a UNIQUE megszorításhoz automatikusan készül index,
--   * az IDEGEN KULCSHOZ (FOREIGN KEY) NEM! – ezt nekünk kell létrehozni,
--     ha a JOIN-ok / szűrések igénylik.

-- 2a) Összetett (több oszlopos) index: gép + időpont
CREATE INDEX IF NOT EXISTS ix_downtime_machine_start
    ON downtime_events (machine_id, start_ts);

-- 2b) Ugyanaz a lekérdezés indexszel
EXPLAIN ANALYZE
SELECT *
FROM downtime_events
WHERE machine_id = 'M001'
  AND start_ts >= '2025-03-01'
  AND start_ts <  '2025-04-01';
-- Most "Bitmap Index Scan on ix_downtime_machine_start" – csak a 10 sort
-- olvassa el. A becsült költség ~94-ről ~27-re csökkent.
-- Az idő ennél a kis táblánál alig változik (ezredmásodpercek), de
-- milliós tábláknál ez a különbség másodpercek és percek között.

-- 2c) A "bal oldali előtag" szabály: az összetett index csak akkor
--     használható, ha a szűrés az ELSŐ oszlopával (is) dolgozik.
EXPLAIN SELECT * FROM downtime_events WHERE machine_id = 'M001';                -- index ✔
EXPLAIN SELECT * FROM downtime_events
WHERE start_ts >= '2025-03-01' AND start_ts < '2025-03-02';                     -- Seq Scan ✘
-- Olyan, mint a telefonkönyv: vezetéknév+keresztnév szerint rendezett,
-- így csak keresztnévre nem tudsz benne gyorsan keresni.

-- 2d) Alacsony szelektivitás: ha a sorok nagy részét kérjük, a planner
--     inkább végigolvas mindent (az olcsóbb, mint sokszor ugrálni).
EXPLAIN SELECT * FROM downtime_events WHERE category = 'Unplanned';             -- ~65% → Seq Scan


-- ---------------------------------------------------------------------
-- 3. Különleges indexek
-- ---------------------------------------------------------------------

-- 3a) Index csak időpontra – a 2c lekérdezéshez
CREATE INDEX IF NOT EXISTS ix_downtime_start ON downtime_events (start_ts);

EXPLAIN SELECT * FROM downtime_events
WHERE start_ts >= '2025-03-01' AND start_ts < '2025-03-02';                     -- index ✔

-- 3b) "Sargable" (index-barát) feltétel: ha az oszlopot függvénybe vagy
--     konverzióba "csomagoljuk", az oszlopra épített index NEM használható!
EXPLAIN SELECT * FROM downtime_events WHERE start_ts::date = '2025-03-01';      -- Seq Scan ✘
EXPLAIN SELECT * FROM downtime_events
WHERE start_ts >= '2025-03-01' AND start_ts < '2025-03-02';                     -- index ✔
-- Ez az 1.02 leckében említett ok, amiért a [kezdet, vég) formát javasoltuk.

-- 3c) Kifejezés-index: ha mégis a kifejezésre kell keresni (pl. kis- és
--     nagybetűtől független keresés), magára a kifejezésre is építhető index.
CREATE INDEX IF NOT EXISTS ix_machines_type_lower ON machines (lower(machine_type));
EXPLAIN SELECT * FROM machines WHERE lower(machine_type) = 'reflow oven';
-- (25 soros táblánál a planner valószínűleg így is Seq Scan-t választ –
--  az index ott használható, ahol megéri.)

-- 3d) Részleges index: csak a sorok egy részére épül, kisebb és gyorsabb.
--     Pl. ha a riportok szinte mindig csak a nem tervezett állásokat nézik:
CREATE INDEX IF NOT EXISTS ix_downtime_unplanned_machine
    ON downtime_events (machine_id)
    WHERE category = 'Unplanned';

-- 3e) Az indexek listája és mérete
SELECT
    indexname,
    tablename,
    pg_size_pretty(pg_relation_size((schemaname || '.' || indexname)::regclass)) AS index_size,
    indexdef
FROM pg_indexes
WHERE schemaname = 'src'
ORDER BY tablename, indexname;

-- Az indexeknek ÁRA van:
--   * minden INSERT / UPDATE / DELETE lassabb (az indexet is frissíteni kell),
--   * tárhelyet foglalnak.
-- Ezért nem "mindenre" teszünk indexet, hanem a gyakori szűrésekre és JOIN-okra.
-- Adattárházakban (Spark, Databricks, Snowflake) klasszikus index jellemzően
-- nincs – ott particionálás, fájlstatisztikák és klaszterezés veszi át a
-- szerepét (3. modul).


-- ---------------------------------------------------------------------
-- 4. VIEW – elmentett lekérdezés
-- ---------------------------------------------------------------------
-- A view egy névvel ellátott, eltárolt SELECT. Nem tárol adatot: minden
-- lekérdezéskor újra lefut. Előnyei:
--   * bonyolult JOIN-ok / számítások egyszer megírva, sokszor használva,
--   * a felhasználóknak egyszerű "táblát" mutat (absztrakció),
--   * jogosultság: a view-hoz adhatunk hozzáférést a táblák helyett.
--
-- A riport célú objektumokat külön sémába tesszük: analytics.
-- (Ez már az adattárház-rétegek előfutára – 2. modul.)

CREATE SCHEMA IF NOT EXISTS analytics;

-- 4a) "Dúsított" állásidő-view: gép, sor, műszak, időtartam egy helyen
CREATE OR REPLACE VIEW analytics.v_downtime_enriched AS
SELECT
    d.event_id,
    d.machine_id,
    m.machine_type,
    m.criticality,
    l.line_id,
    l.line_name,
    d.start_ts,
    d.end_ts,
    ROUND(EXTRACT(EPOCH FROM d.end_ts - d.start_ts) / 60, 1) AS duration_min,
    d.reason_code,
    d.reason_description,
    d.category,
    CASE
        WHEN EXTRACT(hour FROM d.start_ts) >= 6  AND EXTRACT(hour FROM d.start_ts) < 14 THEN 'A'
        WHEN EXTRACT(hour FROM d.start_ts) >= 14 AND EXTRACT(hour FROM d.start_ts) < 22 THEN 'B'
        ELSE 'C'
    END AS shift
FROM src.downtime_events  AS d
JOIN src.machines         AS m ON m.machine_id = d.machine_id
JOIN src.production_lines AS l ON l.line_id    = m.line_id;
-- Figyelem: a view a gép JELENLEGI sorát mutatja (machines.line_id).
-- Az év közben költözött gépek régebbi állásai így a "rossz" sorhoz
-- kerülnek – a 2. modulban az SCD-vel ezt javítjuk.

-- 4b) A view úgy használható, mint egy tábla
SELECT line_name, shift, COUNT(*) AS events, ROUND(SUM(duration_min) / 60, 1) AS hours
FROM analytics.v_downtime_enriched
WHERE category = 'Unplanned'
GROUP BY line_name, shift
ORDER BY line_name, shift;

-- 4c) A view-n át is az alatta lévő táblák indexei dolgoznak:
EXPLAIN
SELECT * FROM analytics.v_downtime_enriched
WHERE machine_id = 'M001' AND start_ts >= '2025-03-01' AND start_ts < '2025-04-01';


-- ---------------------------------------------------------------------
-- 5. MATERIALIZED VIEW – elmentett EREDMÉNY
-- ---------------------------------------------------------------------
-- A materialized view az eredményt fizikailag eltárolja, ezért a
-- lekérdezése gyors – de csak REFRESH-kor frissül!
--   VIEW:              mindig friss, minden lekérdezéskor számol
--   MATERIALIZED VIEW: gyors, de "pillanatfelvétel", frissíteni kell
-- Tipikus használat: drága, ritkán változó összesítések (napi riport).

CREATE MATERIALIZED VIEW IF NOT EXISTS analytics.mv_monthly_production AS
SELECT
    line_id,
    date_trunc('month', actual_start_ts)::date AS month,
    COUNT(*)                                   AS orders,
    SUM(produced_qty)                          AS produced,
    SUM(scrap_qty)                             AS scrap
FROM src.production_orders
WHERE status = 'Completed'
GROUP BY line_id, month;

SELECT * FROM analytics.mv_monthly_production ORDER BY line_id, month LIMIT 12;

-- Frissítés (pl. éjszakai betöltés után):
REFRESH MATERIALIZED VIEW analytics.mv_monthly_production;

-- A materialized view-ra index is tehető (a sima view-ra nem):
CREATE INDEX IF NOT EXISTS ix_mv_monthly_line ON analytics.mv_monthly_production (line_id, month);

-- A view-k listája
SELECT table_schema, table_name, 'VIEW' AS kind
FROM information_schema.views
WHERE table_schema = 'analytics'
UNION ALL
SELECT schemaname, matviewname, 'MATERIALIZED VIEW'
FROM pg_matviews
WHERE schemaname = 'analytics';


-- =====================================================================
-- FELADATOK  (megoldások: 1.06_indexes_views_solution.sql)
-- =====================================================================
-- 1. Nézd meg EXPLAIN ANALYZE-zal, hogyan fut ez a lekérdezés:
--      SELECT * FROM maintenance_orders WHERE technician_id = 'T05';
--    Hozz létre indexet a technician_id-ra, és nézd meg újra. Változott?
--    Miért (vagy miért nem)? Tipp: hány sort ad vissza az összesből?
--
-- 2. A maintenance_part_usage.wo_id idegen kulcs. Van rajta index?
--    (pg_indexes) Hozz létre egyet, és ellenőrizd EXPLAIN-nel egy
--    munkalap alkatrészeinek lekérdezésén (pl. WHERE wo_id = 'WO2025-00010').
--
-- 3. Írd át index-barátra (sargable), és ellenőrizd EXPLAIN-nel:
--      SELECT * FROM downtime_events WHERE EXTRACT(month FROM start_ts) = 3;
--
-- 4. Hozz létre egy analytics.v_machine_availability view-t, amely gépenként
--    megadja a nem tervezett állásidőt órában és a rendelkezésre állást
--    (%) – az 1.04 lecke 5b példája alapján. Kérdezd le a 5 legrosszabbat.
--
-- 5. Hozz létre egy analytics.mv_daily_downtime materialized view-t:
--    naponta és kategóriánként az állásidő órában. Utána:
--    a) kérdezd le a márciusi napokat,
--    b) gondold végig: ha holnap új állásidők töltődnek be, mit lát a
--       materialized view a REFRESH előtt és után?
--
-- 6. Takarítás-gyakorlat: töröld (DROP INDEX) az 1. feladatban létrehozott
--    indexet. Az analytics séma objektumait viszont HAGYD MEG – a következő
--    modulokban építünk rájuk.
-- =====================================================================
