-- =====================================================================
-- 1.03 lecke – Halmazműveletek, CASE WHEN, COALESCE
-- UNION / UNION ALL, INTERSECT, EXCEPT, CASE, feltételes aggregálás,
-- COALESCE, NULLIF, GREATEST / LEAST
-- Adatbázis: Neon (PostgreSQL), séma: src
-- =====================================================================

SET search_path TO src;


-- ---------------------------------------------------------------------
-- 1. UNION ALL és UNION – eredmények egymás alá fűzése
-- ---------------------------------------------------------------------
-- Szabályok:
--   * mindkét lekérdezésnek ugyanannyi oszlopa legyen,
--   * az egymás alatti oszlopok típusa legyen kompatibilis,
--   * az oszlopneveket az ELSŐ lekérdezés adja,
--   * ORDER BY csak egyszer, a legvégén (az egész eredményre vonatkozik).
--
-- UNION ALL: mindent megtart (gyors).
-- UNION:     kiszűri az ismétlődéseket (lassabb: rendeznie / hash-elnie kell).
-- Alapszabály: UNION ALL, hacsak nem kell kifejezetten a duplikátumszűrés.

-- 1a) Gép-idővonal: állásidők és karbantartási munkalapok egy listában.
--     Ilyen "eseménynapló" tábla az adattárházakban is gyakori.
SELECT
    machine_id,
    start_ts                AS event_ts,
    'Downtime'              AS event_source,
    reason_description      AS details
FROM downtime_events
WHERE machine_id = 'M001'

UNION ALL

SELECT
    machine_id,
    created_ts,
    'Work order',
    wo_type || ': ' || description      -- || = szövegösszefűzés
FROM maintenance_orders
WHERE machine_id = 'M001'

ORDER BY event_ts
LIMIT 20;

-- 1b) UNION vs UNION ALL különbsége számokban
SELECT COUNT(*) AS union_all_rows
FROM (
    SELECT machine_id FROM downtime_events
    UNION ALL
    SELECT machine_id FROM maintenance_orders
) AS t;

SELECT COUNT(*) AS union_rows       -- csak az egyedi machine_id-k maradnak
FROM (
    SELECT machine_id FROM downtime_events
    UNION
    SELECT machine_id FROM maintenance_orders
) AS t;


-- ---------------------------------------------------------------------
-- 2. INTERSECT és EXCEPT
-- ---------------------------------------------------------------------
-- INTERSECT: ami MINDKÉT eredményben benne van (metszet)
-- EXCEPT:    ami az elsőben benne van, a másodikban NINCS (különbség)
-- Mindkettő alapból kiszűri az ismétlődéseket.

-- 2a) Mely gépeken volt januárban mechanikai ÉS elektromos hiba is?
SELECT machine_id FROM downtime_events
WHERE reason_code = 'MF' AND start_ts >= '2025-01-01' AND start_ts < '2025-02-01'
INTERSECT
SELECT machine_id FROM downtime_events
WHERE reason_code = 'EF' AND start_ts >= '2025-01-01' AND start_ts < '2025-02-01'
ORDER BY machine_id;

-- 2b) Melyik gyártósorra nem költözött gép? (Az 1.01-ben ezt anti-join-nal oldottuk meg.)
SELECT line_id FROM production_lines
EXCEPT
SELECT to_line_id FROM machine_moves;
-- Az EXCEPT olvashatóbb, de csak az összehasonlított oszlopokat adja vissza.
-- Ha a sor többi adata is kell (pl. line_name), az anti-join vagy a
-- NOT EXISTS (1.04 lecke) a jobb választás.


-- ---------------------------------------------------------------------
-- 3. CASE WHEN – feltételes érték
-- ---------------------------------------------------------------------
-- Az SQL "if-then-else"-e. Az ágakat sorban értékeli ki, az ELSŐ igaz
-- ágnál megáll. ELSE nélkül a nem illeszkedő sorok NULL-t kapnak.

-- 3a) "Searched" CASE: tetszőleges feltételek
--     Műszakbesorolás az állásidő kezdete alapján (A: 6–14, B: 14–22, C: 22–6)
SELECT
    event_id,
    start_ts,
    CASE
        WHEN EXTRACT(hour FROM start_ts) >= 6  AND EXTRACT(hour FROM start_ts) < 14 THEN 'A'
        WHEN EXTRACT(hour FROM start_ts) >= 14 AND EXTRACT(hour FROM start_ts) < 22 THEN 'B'
        ELSE 'C'
    END AS shift
FROM downtime_events
LIMIT 10;

-- 3b) "Simple" CASE: egy kifejezés értékeinek "lefordítása"
SELECT
    machine_id,
    criticality,
    CASE criticality
        WHEN 'A' THEN 'Kritikus'
        WHEN 'B' THEN 'Fontos'
        WHEN 'C' THEN 'Normál'
        ELSE 'Ismeretlen'
    END AS criticality_hu
FROM machines
ORDER BY machine_id;

-- 3c) Kategóriákba sorolás ("bucketing") és csoportosítás
--     Figyelj a határokra: a sorrend miatt elég a felső határt vizsgálni.
SELECT
    CASE
        WHEN EXTRACT(EPOCH FROM end_ts - start_ts) / 60 < 15  THEN '1: < 15 perc'
        WHEN EXTRACT(EPOCH FROM end_ts - start_ts) / 60 < 60  THEN '2: 15–60 perc'
        WHEN EXTRACT(EPOCH FROM end_ts - start_ts) / 60 < 240 THEN '3: 1–4 óra'
        ELSE                                                       '4: > 4 óra'
    END        AS duration_bucket,
    COUNT(*)   AS events
FROM downtime_events
GROUP BY duration_bucket
ORDER BY duration_bucket;
-- A címkék elé tett sorszám trükk: így a szöveges rendezés is jó sorrendet ad.


-- ---------------------------------------------------------------------
-- 4. Feltételes aggregálás – "pivot" SQL-ben
-- ---------------------------------------------------------------------
-- CASE egy összesítő függvényen BELÜL: sorokból oszlopokat csinálunk.

-- 4a) Gépenként a tervezett és a nem tervezett állásidő órában, egymás mellett
SELECT
    machine_id,
    ROUND(SUM(CASE WHEN category = 'Planned'
                   THEN EXTRACT(EPOCH FROM end_ts - start_ts) / 3600 ELSE 0 END), 1) AS planned_h,
    ROUND(SUM(CASE WHEN category = 'Unplanned'
                   THEN EXTRACT(EPOCH FROM end_ts - start_ts) / 3600 ELSE 0 END), 1) AS unplanned_h
FROM downtime_events
GROUP BY machine_id
ORDER BY unplanned_h DESC
LIMIT 10;

-- 4b) Ugyanez a PostgreSQL FILTER záradékával – rövidebb és olvashatóbb.
--     (Szabványos SQL, de nem minden adatbázis ismeri; a Spark SQL igen.)
SELECT
    machine_id,
    COUNT(*)                                        AS all_events,
    COUNT(*) FILTER (WHERE reason_code = 'MF')      AS mechanical,
    COUNT(*) FILTER (WHERE reason_code = 'EF')      AS electrical,
    COUNT(*) FILTER (WHERE reason_code = 'SF')      AS software
FROM downtime_events
GROUP BY machine_id
ORDER BY machine_id
LIMIT 10;


-- ---------------------------------------------------------------------
-- 5. NULL-kezelés: COALESCE, NULLIF
-- ---------------------------------------------------------------------

-- 5a) COALESCE(a, b, c, ...) – az első nem NULL értéket adja vissza.
--     Tipikus használat: alapértelmezett érték NULL helyett.
SELECT
    order_id,
    status,
    actual_end_ts,
    COALESCE(actual_end_ts, actual_start_ts, planned_start_ts) AS best_known_ts,
    COALESCE(to_char(actual_end_ts, 'YYYY-MM-DD HH24:MI'), 'nincs befejezve') AS end_display
FROM production_orders
WHERE status <> 'Completed'
LIMIT 10;
-- A COALESCE minden argumentumának azonos (kompatibilis) típusúnak kell lennie:
-- ezért kellett a dátumot to_char-ral szöveggé alakítani a 'nincs befejezve' mellé.

-- 5b) NULLIF(a, b) – NULL-t ad, ha a = b, egyébként a-t.
--     Fő felhasználás: nullával osztás elkerülése (1.01 leckében már láttuk).
SELECT
    order_id,
    produced_qty,
    scrap_qty,
    ROUND(100.0 * scrap_qty / NULLIF(produced_qty, 0), 2) AS scrap_pct   -- törölt rendelésnél NULL
FROM production_orders
WHERE status = 'Cancelled'
LIMIT 5;

-- 5c) NULL az aritmetikában és a szövegekben: "fertőz"
SELECT
    1 + NULL                    AS plus_null,       -- NULL
    'abc' || NULL               AS concat_null,     -- NULL
    concat('abc', NULL, 'def')  AS concat_func;     -- 'abcdef' – a concat() kihagyja a NULL-t


-- ---------------------------------------------------------------------
-- 6. GREATEST és LEAST
-- ---------------------------------------------------------------------
-- Soron BELÜL, több érték közül a legnagyobb / legkisebb
-- (a MAX/MIN ezzel szemben sorok KÖZÖTT, csoporton belül dolgozik).
-- PostgreSQL-ben a NULL-okat figyelmen kívül hagyják.

-- Állásidő "levágása" a hónap határára: a márciusba eső rész percben
SELECT
    event_id,
    start_ts,
    end_ts,
    GREATEST(start_ts, '2025-03-01'::timestamp)  AS clipped_start,
    LEAST(end_ts,     '2025-04-01'::timestamp)   AS clipped_end
FROM downtime_events
WHERE start_ts < '2025-04-01'
  AND end_ts   > '2025-03-01'
ORDER BY start_ts
LIMIT 5;


-- =====================================================================
-- FELADATOK  (megoldások: 1.03_union_case_coalesce_solution.sql)
-- =====================================================================
-- 1. Készíts egy listát az összes "személyről/erőforrásról" egy oszlopban:
--    a technikusok nevei és a gyártósorok nevei, mellette egy 'Technician'
--    vagy 'Line' típusjelzés. Rendezd típus, majd név szerint.
--
-- 2. Műszakonként (A: 6–14, B: 14–22, C: 22–6) hány nem tervezett állásidő
--    kezdődött, és mennyi volt az összes időtartam órában?
--
-- 3. "Pivot": gyártósoronként hány rendelés van az egyes státuszokban
--    (Completed, Cancelled, In Progress) – a státuszok külön oszlopokban.
--
-- 4. Sorold a gépeket kor szerint kategóriákba 2025-12-31-hez képest:
--    'Új' (< 5 év), 'Közepes' (5–10 év), 'Régi' (> 10 év). Kategóriánként
--    hány gép van, és mennyi volt az átlagos nem tervezett állásuk száma?
--    Tipp: előbb gépenként számolj, a következő leckében ezt CTE-vel
--    elegánsabban is meg tudod majd oldani.
--
-- 5. Listázd a munkalapokat (wo_id, wo_type) a kiváltó állásidő okával;
--    ahol nincs kiváltó állásidő, ott 'Tervezett karbantartás' szerepeljen.
--
-- 6. Mely alkatrészeket NEM használták soha az M001-es gépen? (EXCEPT,
--    majd JOIN-old hozzá az alkatrész nevét.)
-- =====================================================================
