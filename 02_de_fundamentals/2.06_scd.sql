-- =====================================================================
-- 2.06 lecke – Slowly Changing Dimensions (SCD)
-- dim_machine SCD 2-vel: történet visszaépítése, időponthoz kötött
-- keresés, inkrementális SCD 2 + SCD 1 frissítés
-- Adatbázis: Neon (PostgreSQL), forrás: stg → cél: dwh.dim_machine
-- =====================================================================
--
-- Ha a leckét elölről akarod kezdeni:
--   DROP TABLE IF EXISTS dwh.dim_machine CASCADE;


-- ---------------------------------------------------------------------
-- 1. A dim_machine tábla
-- ---------------------------------------------------------------------
-- SCD 2 oszlopok:
--   valid_from  – a verzió érvényességének kezdete (benne van)
--   valid_to    – a vége (NINCS benne: félig nyitott intervallum [from, to))
--   is_current  – a jelenleg érvényes verzió jelzője (gyors szűréshez)
-- Az első verzió valid_from-ja '1900-01-01', a jelenlegié valid_to = '9999-12-31':
-- így minden időpont pontosan EGY verzióba esik, NULL-ok nélkül.
--
-- Attribútumok kezelése:
--   SCD 2 (történet): line_id, line_name, area, criticality
--   SCD 1 (felülírás): machine_name, machine_type, manufacturer, install_date
--
-- ▶ FUTTATÁS: jelöld ki a BEGIN-től a COMMIT-ig, és futtasd EGYBEN.

BEGIN;

CREATE TABLE IF NOT EXISTS dwh.dim_machine (
    machine_key   INTEGER GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    machine_id    VARCHAR(10) NOT NULL,                 -- natural key (verziónként ismétlődik!)
    machine_name  VARCHAR(60) NOT NULL,
    machine_type  VARCHAR(40) NOT NULL,
    manufacturer  VARCHAR(40),
    install_date  DATE,
    criticality   CHAR(1),
    line_id       VARCHAR(10) NOT NULL,                 -- denormalizálva (csillagséma!)
    line_name     VARCHAR(50) NOT NULL,
    area          VARCHAR(20) NOT NULL,
    valid_from    DATE        NOT NULL,
    valid_to      DATE        NOT NULL,
    is_current    BOOLEAN     NOT NULL,
    _updated_at   TIMESTAMPTZ NOT NULL DEFAULT now(),
    UNIQUE (machine_id, valid_from),                    -- egy gépnek egy napon egy verziója kezdődhet
    CHECK (valid_from < valid_to)
);

INSERT INTO dwh.dim_machine (machine_key, machine_id, machine_name, machine_type,
                             line_id, line_name, area, valid_from, valid_to, is_current)
OVERRIDING SYSTEM VALUE
VALUES (-1, 'N/A', 'Ismeretlen', 'Ismeretlen', 'N/A', 'Ismeretlen', 'Ismeretlen',
        DATE '1900-01-01', DATE '9999-12-31', TRUE)
ON CONFLICT DO NOTHING;

COMMIT;


-- ---------------------------------------------------------------------
-- 2. Kezdeti betöltés: a történet visszaépítése (backfill)
-- ---------------------------------------------------------------------
-- A forrás (stg.machines) csak a MAI állapotot ismeri, a történetet a
-- költözési napló (stg.machine_moves) adja. Gépenként verziókat építünk:
--   * az 1. verzió: '1900-01-01'-től, az ELSŐ költözés előtti soron
--     (ha nem költözött: a mai soron)
--   * minden költözés: új verzió a move_date-től, a célsoron
--   * valid_to = a következő verzió kezdete (LEAD), az utolsónál '9999-12-31'
--
-- Csak akkor fut, ha a dimenzió még üres (a -1 tagon kívül): így
-- véletlen újrafuttatásnál sem duplikál.
--
-- ▶ FUTTATÁS: jelöld ki a BEGIN-től a COMMIT-ig, és futtasd EGYBEN.
-- ✔ VÁRT EREDMÉNY: "COMMIT".

BEGIN;

WITH first_move AS (
    SELECT DISTINCT ON (machine_id) machine_id, from_line_id
    FROM stg.machine_moves
    ORDER BY machine_id, move_date
),
versions AS (
    -- az első verzió minden gépnek
    SELECT m.machine_id,
           DATE '1900-01-01'                     AS valid_from,
           COALESCE(f.from_line_id, m.line_id)   AS line_id
    FROM stg.machines AS m
    LEFT JOIN first_move AS f ON f.machine_id = m.machine_id
    UNION ALL
    -- költözésenként egy új verzió
    SELECT machine_id, move_date, to_line_id
    FROM stg.machine_moves
),
versions_with_end AS (
    SELECT
        machine_id,
        valid_from,
        line_id,
        COALESCE(LEAD(valid_from) OVER (PARTITION BY machine_id ORDER BY valid_from),
                 DATE '9999-12-31') AS valid_to
    FROM versions
)
INSERT INTO dwh.dim_machine (machine_id, machine_name, machine_type, manufacturer,
                             install_date, criticality, line_id, line_name, area,
                             valid_from, valid_to, is_current)
SELECT
    v.machine_id, m.machine_name, m.machine_type, m.manufacturer,
    m.install_date, m.criticality, v.line_id, l.line_name, l.area,
    v.valid_from, v.valid_to,
    v.valid_to = DATE '9999-12-31' AS is_current
FROM versions_with_end AS v
JOIN stg.machines         AS m ON m.machine_id = v.machine_id
JOIN stg.production_lines AS l ON l.line_id    = v.line_id
WHERE NOT EXISTS (SELECT 1 FROM dwh.dim_machine WHERE machine_key > 0)
ORDER BY v.machine_id, v.valid_from;

COMMIT;


-- ---------------------------------------------------------------------
-- 3. Ellenőrzés
-- ---------------------------------------------------------------------
-- ✔ VÁRT EREDMÉNY: rows = 30 (25 gép + 4 költözés + 1 ismeretlen tag),
--   current_rows = 26 és machines = 26 (mindkettőben benne van az ismeretlen tag).
SELECT COUNT(*)                              AS rows,
       COUNT(*) FILTER (WHERE is_current)    AS current_rows,
       COUNT(DISTINCT machine_id)            AS machines
FROM dwh.dim_machine;

-- A költözött gépek története
-- ✔ VÁRT EREDMÉNY: 8 sor (4 gép × 2 verzió).
SELECT machine_key, machine_id, machine_type, line_id, line_name,
       valid_from, valid_to, is_current
FROM dwh.dim_machine
WHERE machine_id IN (SELECT machine_id FROM stg.machine_moves)
ORDER BY machine_id, valid_from;

-- Integritás 1: egy gép verziói között nem lehet rés vagy átfedés –
-- minden verzió vége pontosan a következő kezdete.
-- ✔ VÁRT EREDMÉNY: 0 sor.
WITH v AS (
    SELECT machine_id, valid_from, valid_to,
           LEAD(valid_from) OVER (PARTITION BY machine_id ORDER BY valid_from) AS next_from
    FROM dwh.dim_machine
    WHERE machine_key > 0
)
SELECT *
FROM v
WHERE next_from IS NOT NULL
  AND next_from <> valid_to;

-- Integritás 2: minden gépnek pontosan EGY aktuális verziója van.
-- ✔ VÁRT EREDMÉNY: 0 sor.
SELECT machine_id, COUNT(*) FILTER (WHERE is_current) AS current_versions
FROM dwh.dim_machine
WHERE machine_key > 0
GROUP BY machine_id
HAVING COUNT(*) FILTER (WHERE is_current) <> 1;


-- ---------------------------------------------------------------------
-- 4. Időponthoz kötött keresés (point-in-time lookup)
-- ---------------------------------------------------------------------
-- A fact sorhoz azt a verziót keressük, amelynek érvényességi idejébe
-- az esemény időpontja esik:  valid_from <= esemény < valid_to
--
-- A 2.01 lecke kérdése – most helyesen, egy egyszerű JOIN-nal:
-- "Mennyi volt a nem tervezett állásidő gyártósoronként?"
-- ✔ VÁRT EREDMÉNY: L01 360.5, L02 502.5, L03 429.5, L04 398.8, L05 400.1
--   – pontosan a 2.01 lecke bonyolult, "helyes" lekérdezésének eredménye.
SELECT
    dm.line_id,
    ROUND(SUM(EXTRACT(EPOCH FROM d.end_ts - d.start_ts)) / 3600, 1) AS unplanned_h
FROM stg.downtime_events AS d
JOIN dwh.dim_machine     AS dm
  ON dm.machine_id = d.machine_id
 AND d.start_ts >= dm.valid_from
 AND d.start_ts <  dm.valid_to
WHERE d.category = 'Unplanned'
GROUP BY dm.line_id
ORDER BY dm.line_id;
-- A bonyolultság (melyik soron volt a gép?) EGYSZER, a dimenzió építésekor
-- lett megoldva. Ezt a JOIN-t a 2.07-ben a fact tábla betöltésekor futtatjuk,
-- és a fact sorba már a helyes machine_key kerül.


-- ---------------------------------------------------------------------
-- 5. Inkrementális frissítés: SCD 2 + SCD 1
-- ---------------------------------------------------------------------
-- Holnap új staging érkezik. Két dolgot kell kezelni:
--   SCD 2: ha egy gép sora vagy kritikussága változott → a régi verzió
--          lezárása + új verzió nyitása
--   SCD 1: ha a neve, gyártója stb. változott → felülírás MINDEN verzióban
--
-- Szimuláció: 2026. január 15-én az M005 átkerül az L01-ről az L02-re,
-- és a M001 gyártójának neve javítva lesz. Az egészet tranzakcióban
-- futtatjuk, megnézzük, majd VISSZAVONJUK (ROLLBACK), hogy a dimenzió
-- eredeti maradjon a 2.07 leckéhez.
--
-- ▶ FUTTATÁS: jelöld ki a BEGIN-től a ROLLBACK-ig, és futtasd EGYBEN.
-- ✔ VÁRT EREDMÉNY: a két ellenőrző SELECT eredménye (az eredménypanel
--   füleit nézd), majd "ROLLBACK".

BEGIN;

-- 5a) A "holnapi" forrásállapot szimulálása a stagingben
UPDATE stg.machines SET line_id = 'L02'             WHERE machine_id = 'M005';
UPDATE stg.machines SET manufacturer = 'EKRA GmbH'  WHERE machine_id = 'M001';

-- 5b) SCD 2 – 1. lépés: a megváltozott gépek jelenlegi verziójának lezárása
UPDATE dwh.dim_machine AS dm
SET valid_to    = DATE '2026-01-15',
    is_current  = FALSE,
    _updated_at = now()
FROM stg.machines AS s
WHERE dm.machine_id = s.machine_id
  AND dm.is_current
  AND (dm.line_id     IS DISTINCT FROM s.line_id
    OR dm.criticality IS DISTINCT FROM s.criticality);
-- IS DISTINCT FROM: mint a <>, de a NULL-t is helyesen kezeli
-- (NULL <> 'A' eredménye NULL lenne, NULL IS DISTINCT FROM 'A' viszont TRUE).

-- 5c) SCD 2 – 2. lépés: új verzió azoknak a gépeknek, amelyeknek nincs
--     (már) aktuális verziója – ez lefedi a most lezártakat ÉS a teljesen új gépeket
INSERT INTO dwh.dim_machine (machine_id, machine_name, machine_type, manufacturer,
                             install_date, criticality, line_id, line_name, area,
                             valid_from, valid_to, is_current)
SELECT
    s.machine_id, s.machine_name, s.machine_type, s.manufacturer,
    s.install_date, s.criticality, s.line_id, l.line_name, l.area,
    CASE WHEN EXISTS (SELECT 1 FROM dwh.dim_machine x WHERE x.machine_id = s.machine_id)
         THEN DATE '2026-01-15'             -- meglévő gép: az új verzió a változás napjától
         ELSE DATE '1900-01-01' END,        -- új gép: az első verziója
    DATE '9999-12-31',
    TRUE
FROM stg.machines AS s
JOIN stg.production_lines AS l ON l.line_id = s.line_id
WHERE NOT EXISTS (
    SELECT 1 FROM dwh.dim_machine dm
    WHERE dm.machine_id = s.machine_id AND dm.is_current
);

-- 5d) SCD 1: felülírás minden verzióban
UPDATE dwh.dim_machine AS dm
SET machine_name = s.machine_name,
    machine_type = s.machine_type,
    manufacturer = s.manufacturer,
    install_date = s.install_date,
    _updated_at  = now()
FROM stg.machines AS s
WHERE dm.machine_id = s.machine_id
  AND (dm.machine_name, dm.machine_type, dm.manufacturer, dm.install_date)
      IS DISTINCT FROM (s.machine_name, s.machine_type, s.manufacturer, s.install_date);

-- 5e) Ellenőrzés a tranzakción belül
SELECT machine_key, machine_id, manufacturer, line_id, valid_from, valid_to, is_current
FROM dwh.dim_machine
WHERE machine_id IN ('M001', 'M005')
ORDER BY machine_id, valid_from;

ROLLBACK;   -- a staging és a dimenzió is visszaáll az eredeti állapotra

-- Ellenőrzés: tényleg visszaállt?
-- ✔ VÁRT EREDMÉNY: M005 egy verzióval (L01), M001 gyártója az eredeti.
SELECT machine_id, manufacturer, line_id, valid_from, valid_to
FROM dwh.dim_machine
WHERE machine_id IN ('M001', 'M005')
ORDER BY machine_id, valid_from;


-- =====================================================================
-- FELADATOK  (megoldások: 2.06_scd_solution.sql)
-- =====================================================================
-- 1. Point-in-time: melyik gyártósoron volt az M007 2025. június 15-én és
--    2025. december 1-jén? (Egy lekérdezés, két sor.)
--
-- 2. Írj lekérdezést, amely gépenként megmutatja a verziók számát, és
--    csak azokat listázza, amelyeknek egynél több verziója van.
--
-- 3. Mennyi volt a nem tervezett állásidő GÉPTÍPUS és GYÁRTÓSOR szerint
--    (az esemény idején érvényes soron)? Használd a dim_machine-t.
--
-- 4. SCD 2 a kritikusságra: szimuláld (BEGIN … ROLLBACK), hogy az M010
--    kritikussága 2026. február 1-jétől 'A' lesz. Ellenőrizd a verziókat
--    a ROLLBACK előtt.
--
-- 5. Gondolkodtató – milyen SCD típust választanál, és miért?
--    a) egy gép nevében elírást javítanak,
--    b) egy gép másik gyártósorra kerül,
--    c) a gép telepítési dátumát egyszer rögzítették, soha nem változik,
--    d) egy technikus műszakot vált (A → B), és a riportokban látni kell,
--       hogy a korábbi munkalapjait melyik műszakban végezte.
--
-- 6. Gondolkodtató: ma derül ki, hogy az M013 valójában nem szeptember 5-én,
--    hanem augusztus 20-án költözött ("későn érkező változás"). Mit kell
--    javítani a dim_machine-ban, és mi lesz a már betöltött fact sorokkal?
-- =====================================================================
