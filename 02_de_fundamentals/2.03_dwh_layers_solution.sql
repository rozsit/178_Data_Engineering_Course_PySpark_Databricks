-- =====================================================================
-- 2.03 lecke – Az adattárház rétegei – MEGOLDÁSOK
-- =====================================================================


-- 1. stg.maintenance_part_usage betöltése
BEGIN;

DROP TABLE IF EXISTS stg.maintenance_part_usage;
CREATE TABLE stg.maintenance_part_usage AS
SELECT
    usage_id,
    TRIM(wo_id)                   AS wo_id,
    UPPER(TRIM(part_id))          AS part_id,
    quantity::int                 AS quantity,
    now()                         AS _loaded_at,
    'CMMS'::text                  AS _source
FROM src.maintenance_part_usage;

COMMIT;

SELECT (SELECT COUNT(*) FROM src.maintenance_part_usage) AS src_rows,
       (SELECT COUNT(*) FROM stg.maintenance_part_usage) AS stg_rows;


-- 2. További adatminőség-ellenőrzések
SELECT 'part usage: árva wo_id' AS check_name,
       COUNT(*)                 AS failed_rows
FROM stg.maintenance_part_usage AS u
WHERE NOT EXISTS (SELECT 1 FROM stg.maintenance_orders AS w WHERE w.wo_id = u.wo_id)
UNION ALL
SELECT 'machines: érvénytelen criticality',
       COUNT(*)
FROM stg.machines
WHERE criticality IS NULL OR criticality NOT IN ('A', 'B', 'C');
-- A NOT IN itt biztonságos, mert a lista konstans (nincs benne NULL),
-- a NULL értékű criticality-t pedig külön vizsgáljuk.


-- 3. Idempotencia
--    A sorszámok NEM változnak – ugyanazt a forrást töltjük be ugyanúgy.
--    Csak a _loaded_at lesz új (a második futás időpontja).
--    Ez az idempotencia lényege: az ismételt futtatás nem okoz duplikációt
--    vagy "elcsúszást". Egy rosszul megírt betöltés (pl. INSERT DROP nélkül)
--    minden futtatáskor megduplázná a sorokat.


-- 4. Melyik réteg?
--    a) stg  – technikai egységesítés (TRIM), nem üzleti logika
--    b) dwh  – történet kezelése (SCD 2) a core réteg feladata
--    c) mart – üzleti mutató egy konkrét riporthoz / közönséghez
--    d) dwh  – üzleti szabály (árfolyam!) – egységes, mindenkinek ugyanúgy;
--             a nyers forintos ár a stagingben megmarad. (Vitatható: van, aki
--             a "silver" rétegbe teszi – a lényeg, hogy egy helyen legyen.)
--    e) dwh  – üzleti szűrés. A stagingben a TEST sorok is megmaradnak (ott
--             minden bekerül, amit a forrás küld), így később is ellenőrizhető,
--             mit szűrtünk ki.
