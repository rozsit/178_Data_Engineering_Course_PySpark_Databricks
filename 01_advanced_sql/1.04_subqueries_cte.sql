-- =====================================================================
-- 1.04 lecke – Subquery-k és CTE-k (Common Table Expressions)
-- Skalár subquery, IN / EXISTS, korrelált subquery, derived table,
-- WITH (CTE), több lépcsős CTE, rekurzív CTE
-- Adatbázis: Neon (PostgreSQL), séma: src
-- =====================================================================

SET search_path TO src;


-- ---------------------------------------------------------------------
-- 1. Skalár subquery – egyetlen értéket ad vissza
-- ---------------------------------------------------------------------
-- Bárhol használható, ahol egy érték állhat: SELECT-ben, WHERE-ben.
-- Ha több sort adna vissza, hibát kapunk.

-- 1a) Mely gépeknek volt az átlagnál több nem tervezett állása?
SELECT machine_id, COUNT(*) AS unplanned_events
FROM downtime_events
WHERE category = 'Unplanned'
GROUP BY machine_id
HAVING COUNT(*) > (
    SELECT COUNT(*)::numeric / COUNT(DISTINCT machine_id)    -- átlag gépenként
    FROM downtime_events
    WHERE category = 'Unplanned'
)
ORDER BY unplanned_events DESC;

-- 1b) Skalár subquery a SELECT-ben: minden rendelés mellé az összes átlaga
SELECT
    order_id,
    planned_qty,
    (SELECT ROUND(AVG(planned_qty), 1) FROM production_orders) AS avg_planned_qty
FROM production_orders
LIMIT 5;
-- (Ugyanezt elegánsabban window function-nel is meg lehet oldani – 1.05 lecke.)


-- ---------------------------------------------------------------------
-- 2. Subquery a WHERE-ben: IN, NOT IN, EXISTS, NOT EXISTS
-- ---------------------------------------------------------------------

-- 2a) IN: azok a gépek, amelyeken volt 4 óránál hosszabb állás
SELECT machine_id, machine_type
FROM machines
WHERE machine_id IN (
    SELECT machine_id
    FROM downtime_events
    WHERE end_ts - start_ts > INTERVAL '4 hours'
)
ORDER BY machine_id;

-- 2b) EXISTS: "van-e legalább egy illeszkedő sor?" – ugyanaz az eredmény.
--     A belső lekérdezés a KÜLSŐ sorra hivatkozik (korrelált – lásd 3. rész).
SELECT m.machine_id, m.machine_type
FROM machines AS m
WHERE EXISTS (
    SELECT 1                              -- mindegy, mit adunk vissza, csak a létezés számít
    FROM downtime_events AS d
    WHERE d.machine_id = m.machine_id
      AND d.end_ts - d.start_ts > INTERVAL '4 hours'
)
ORDER BY m.machine_id;

-- 2c) NOT EXISTS: anti-join harmadik módon (1.01: LEFT JOIN + IS NULL, 1.03: EXCEPT)
SELECT l.line_id, l.line_name
FROM production_lines AS l
WHERE NOT EXISTS (
    SELECT 1 FROM machine_moves AS mv WHERE mv.to_line_id = l.line_id
);

-- 2d) A NOT IN csapdája: ha a belső lista tartalmaz NULL-t, az eredmény ÜRES!
--     Oka: x NOT IN (1, NULL)  =  x <> 1 AND x <> NULL  =  ... AND NULL  →  soha nem TRUE.
SELECT 'találat' AS result
WHERE 3 NOT IN (1, 2);              -- 1 sor

SELECT 'találat' AS result
WHERE 3 NOT IN (1, 2, NULL);        -- 0 sor!

-- Valós példa: a downtime_event_id a megelőző munkalapoknál NULL.
-- Mely állásidőkhöz NEM tartozik munkalap?
SELECT COUNT(*) AS not_in_result         -- 0 – hibás!
FROM downtime_events
WHERE event_id NOT IN (SELECT downtime_event_id FROM maintenance_orders);

SELECT COUNT(*) AS not_exists_result     -- a helyes szám
FROM downtime_events AS d
WHERE NOT EXISTS (
    SELECT 1 FROM maintenance_orders AS w WHERE w.downtime_event_id = d.event_id
);
-- Szabály: "nincs benne" vizsgálatra NOT EXISTS-et használj, ne NOT IN-t.


-- ---------------------------------------------------------------------
-- 3. Korrelált subquery
-- ---------------------------------------------------------------------
-- A belső lekérdezés a külső lekérdezés aktuális sorára hivatkozik, ezért
-- (logikailag) soronként újra lefut. Kis adatnál kényelmes, nagy adatnál
-- lassú lehet – ilyenkor JOIN-nal vagy window function-nel érdemes kiváltani.

-- Minden géphez az utolsó hibajavító munkalap időpontja
SELECT
    m.machine_id,
    m.machine_type,
    (SELECT MAX(w.created_ts)
     FROM maintenance_orders AS w
     WHERE w.machine_id = m.machine_id
       AND w.wo_type = 'Corrective') AS last_repair_ts
FROM machines AS m
ORDER BY m.machine_id;


-- ---------------------------------------------------------------------
-- 4. Derived table – subquery a FROM-ban
-- ---------------------------------------------------------------------
-- Egy lekérdezés eredményét táblaként használjuk. Kötelező aliast adni.
-- Két lépcsős összesítés: előbb gépenként, aztán géptípusonként átlagolunk.
SELECT
    machine_type,
    ROUND(AVG(events), 1) AS avg_events_per_machine
FROM (
    SELECT d.machine_id, m.machine_type, COUNT(*) AS events
    FROM downtime_events AS d
    JOIN machines AS m ON m.machine_id = d.machine_id
    GROUP BY d.machine_id, m.machine_type
) AS per_machine
GROUP BY machine_type
ORDER BY avg_events_per_machine DESC;


-- ---------------------------------------------------------------------
-- 5. CTE – WITH
-- ---------------------------------------------------------------------
-- A CTE egy elnevezett, ideiglenes eredményhalmaz, ami csak az adott
-- lekérdezésen belül él. Előnyei a derived table-lel szemben:
--   * felülről lefelé olvasható, mint egy recept (lépésről lépésre),
--   * minden lépésnek beszédes neve van,
--   * egy CTE-re többször is hivatkozhatunk,
--   * külön-külön tesztelhető (csak a CTE-t kijelölve és futtatva).
-- Az adatmérnöki SQL (és a dbt is) erősen épít a CTE-kre.

-- 5a) A fenti derived table CTE-vel
WITH per_machine AS (
    SELECT d.machine_id, m.machine_type, COUNT(*) AS events
    FROM downtime_events AS d
    JOIN machines AS m ON m.machine_id = d.machine_id
    GROUP BY d.machine_id, m.machine_type
)
SELECT
    machine_type,
    ROUND(AVG(events), 1) AS avg_events_per_machine
FROM per_machine
GROUP BY machine_type
ORDER BY avg_events_per_machine DESC;

-- 5b) Több lépcsős CTE: rendelkezésre állás (availability) gépenként
--     Availability = (teljes idő - nem tervezett állás) / teljes idő
--     Ez az OEE (Overall Equipment Effectiveness) egyik összetevője.
WITH unplanned AS (                                -- 1. lépés: nem tervezett állás órában
    SELECT
        machine_id,
        SUM(EXTRACT(EPOCH FROM end_ts - start_ts)) / 3600 AS unplanned_h
    FROM downtime_events
    WHERE category = 'Unplanned'
    GROUP BY machine_id
),
availability AS (                                  -- 2. lépés: arány számítása
    SELECT
        machine_id,
        unplanned_h,
        1 - unplanned_h / (365 * 24) AS availability
    FROM unplanned
)
SELECT                                             -- 3. lépés: gépadatokkal kiegészítés
    m.machine_id,
    m.machine_type,
    m.criticality,
    ROUND(a.unplanned_h, 1)            AS unplanned_h,
    ROUND(100 * a.availability, 2)     AS availability_pct
FROM availability AS a
JOIN machines AS m ON m.machine_id = a.machine_id
ORDER BY availability_pct
LIMIT 10;

-- 5c) Egy CTE többszöri felhasználása: havi termelés és az éves átlaghoz viszonyítva
WITH monthly AS (
    SELECT
        date_trunc('month', actual_start_ts)::date AS month,
        SUM(produced_qty)                          AS produced
    FROM production_orders
    WHERE status = 'Completed'
    GROUP BY month
)
SELECT
    month,
    produced,
    ROUND(100.0 * produced / (SELECT AVG(produced) FROM monthly), 1) AS pct_of_avg
FROM monthly
ORDER BY month;


-- ---------------------------------------------------------------------
-- 6. Rekurzív CTE
-- ---------------------------------------------------------------------
-- Önmagára hivatkozó CTE: egy kiinduló sorból (anchor) lépésenként újabb
-- sorokat állít elő, amíg a feltétel engedi. Hierarchiákhoz (szervezeti fa,
-- darabjegyzék / BOM) és sorozatok generálásához használjuk.

-- 6a) A felépítése egy egyszerű példán: számok 1-től 5-ig
WITH RECURSIVE numbers AS (
    SELECT 1 AS n                 -- anchor: a kiinduló sor
    UNION ALL
    SELECT n + 1 FROM numbers     -- rekurzív rész: az előző lépés eredményéből
    WHERE n < 5                   -- leállási feltétel – NÉLKÜLE végtelen ciklus!
)
SELECT n FROM numbers;

-- 6b) Darabjegyzék (BOM) – egy kis, beégetett hierarchián (VALUES = ideiglenes tábla).
--     Melyik alkatrész hányadik szinten van az "ECU A" termékben, és összesen hány darab kell?
WITH RECURSIVE bom(parent, child, qty) AS (
    VALUES
        ('ECU A',       'PCB Assembly', 1),
        ('ECU A',       'Housing',      1),
        ('ECU A',       'Screw M3',     4),
        ('PCB Assembly','PCB',          1),
        ('PCB Assembly','Microcontroller', 1),
        ('PCB Assembly','Capacitor',    12),
        ('Housing',     'Cover',        1),
        ('Housing',     'Screw M3',     2)
),
explode AS (
    SELECT child, qty, 1 AS level, parent || ' > ' || child AS path
    FROM bom
    WHERE parent = 'ECU A'                          -- anchor: a termék közvetlen elemei
    UNION ALL
    SELECT b.child, e.qty * b.qty, e.level + 1, e.path || ' > ' || b.child
    FROM bom AS b
    JOIN explode AS e ON b.parent = e.child         -- rekurzió: az elemek elemei
)
SELECT level, path, qty
FROM explode
ORDER BY path;
-- Figyeld meg: a "Screw M3" két ágon is előfordul (4 + 2 = 6 db kell összesen).


-- =====================================================================
-- FELADATOK  (megoldások: 1.04_subqueries_cte_solution.sql)
-- =====================================================================
-- 1. Mely termékek selejtaránya (%) magasabb a teljes gyártás átlagos
--    selejtarányánál? (Completed rendelések; skalár subquery.)
--
-- 2. Mely gépeken NEM volt szoftverhiba (reason_code = 'SF') az első
--    negyedévben? (NOT EXISTS)
--
-- 3. Gépenként mi volt a LEGHOSSZABB állásidő oka és hossza percben?
--    (Korrelált subquery-vel vagy CTE + JOIN-nal; a következő leckében
--    window function-nel még egyszerűbb lesz.)
--
-- 4. CTE-kkel: számold ki soronként (line_id) a havi gyártott mennyiséget,
--    majd add meg azokat a hónapokat, amikor a sor az ÉVES SAJÁT
--    átlagánál többet termelt.
--
-- 5. Írd át az 1.03 lecke 4. feladatát (gépek korkategóriák szerint) CTE-vel.
--
-- 6. A BOM példát kiindulásként használva: az összesítő lekérdezés adja meg
--    alkatrészenként (child), hány darab kell összesen egy "ECU A"-hoz –
--    de csak a legalsó szintű elemeket (amelyeknek nincs további bontása).
-- =====================================================================
