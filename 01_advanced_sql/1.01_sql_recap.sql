-- =====================================================================
-- 1.01 lecke – SQL ismétlés
-- SELECT, WHERE, DISTINCT, ORDER BY, GROUP BY / HAVING, JOIN-ok
-- Adatbázis: Neon (PostgreSQL), séma: src
--
-- Futtatás: jelölj ki EGY lekérdezést, és futtasd (Ctrl+Shift+E
-- vagy a jobb felső ▶ gomb). Minden lekérdezés ;-vel zárul.
-- =====================================================================


-- ---------------------------------------------------------------------
-- 0. Alapértelmezett séma beállítása
-- ---------------------------------------------------------------------
-- A search_path megmondja, melyik sémában keresse a PostgreSQL a
-- táblákat. Így "src.machines" helyett elég "machines"-t írni.
-- A beállítás csak az aktuális kapcsolatra (session) érvényes.

SET search_path TO src;


-- ---------------------------------------------------------------------
-- 1. SELECT – oszlopok kiválasztása
-- ---------------------------------------------------------------------

-- 1a) Minden oszlop. Felfedezéshez jó, éles kódba ne írj SELECT *-ot:
--     ha a tábla szerkezete változik, a lekérdezés eredménye is változik.
SELECT *
FROM machines
LIMIT 5;

-- 1b) Konkrét oszlopok, oszlop-alias (AS) és számított oszlop
SELECT
    product_id,
    product_name,
    std_cycle_time_sec,
    std_cycle_time_sec / 60.0      AS std_cycle_time_min,  -- 60.0: tizedes osztás!
    3600 / std_cycle_time_sec      AS pcs_per_hour         -- egész osztás: lefelé kerekít
FROM products;


-- ---------------------------------------------------------------------
-- 2. WHERE – sorok szűrése
-- ---------------------------------------------------------------------

-- 2a) Összehasonlítás és logikai operátorok (AND, OR, NOT)
SELECT machine_id, machine_type, line_id, criticality
FROM machines
WHERE criticality = 'A'
  AND line_id <> 'L05';

-- 2b) IN – egy listából bármelyik
SELECT machine_id, machine_type, manufacturer
FROM machines
WHERE machine_type IN ('Reflow Oven', 'Wave Soldering', 'Selective Soldering');

-- 2c) BETWEEN – zárt intervallum (mindkét határ beleértve)
SELECT order_id, product_id, planned_qty, planned_start_ts
FROM production_orders
WHERE planned_qty BETWEEN 800 AND 1000
  AND planned_start_ts >= '2025-06-01'
  AND planned_start_ts <  '2025-07-01';      -- időnél a [kezdet, vég) forma a biztos!

-- 2d) LIKE / ILIKE – mintakeresés.  % = bármennyi karakter, _ = pontosan egy
--     ILIKE: PostgreSQL-specifikus, kis- és nagybetűt nem különböztet meg
SELECT part_id, part_name, category
FROM spare_parts
WHERE part_name ILIKE '%motor%';

-- 2e) NULL vizsgálata: IS NULL / IS NOT NULL  (= NULL SOHA nem igaz!)
SELECT wo_id, wo_type, downtime_event_id
FROM maintenance_orders
WHERE downtime_event_id IS NULL
LIMIT 5;

-- Próbáld ki: ez 0 sort ad, mert NULL = NULL eredménye NULL (nem TRUE)
SELECT COUNT(*) AS rossz_szures
FROM maintenance_orders
WHERE downtime_event_id = NULL;


-- ---------------------------------------------------------------------
-- 3. DISTINCT – ismétlődések kiszűrése
-- ---------------------------------------------------------------------

-- 3a) Milyen géptípusok vannak?
SELECT DISTINCT machine_type
FROM machines
ORDER BY machine_type;

-- 3b) DISTINCT több oszlopra: az oszlopok KOMBINÁCIÓJA lesz egyedi
SELECT DISTINCT category, reason_code, reason_description
FROM downtime_events
ORDER BY category, reason_code;


-- ---------------------------------------------------------------------
-- 4. ORDER BY – rendezés
-- ---------------------------------------------------------------------

-- Több szempont szerint; DESC = csökkenő.
-- NULLS LAST: a NULL értékek a végére kerüljenek (PostgreSQL-ben
-- csökkenő rendezésnél alapból elöl lennének).
SELECT wo_id, machine_id, wo_type, completed_ts
FROM maintenance_orders
ORDER BY completed_ts DESC NULLS LAST, wo_id
LIMIT 10;


-- ---------------------------------------------------------------------
-- 5. Aggregálás – GROUP BY és HAVING
-- ---------------------------------------------------------------------

-- 5a) Összesítő függvények az egész táblára
SELECT
    COUNT(*)                    AS orders,
    COUNT(actual_start_ts)      AS started_orders,   -- COUNT(oszlop): a NULL-t nem számolja!
    SUM(produced_qty)           AS total_produced,
    ROUND(AVG(planned_qty), 1)  AS avg_planned_qty,
    MIN(planned_start_ts)       AS first_order,
    MAX(planned_start_ts)       AS last_order
FROM production_orders;

-- 5b) GROUP BY – csoportonkénti összesítés
--     Szabály: a SELECT-ben minden nem összesített oszlopnak a GROUP BY-ban is szerepelnie kell.
SELECT
    status,
    COUNT(*)           AS orders,
    SUM(produced_qty)  AS produced
FROM production_orders
GROUP BY status
ORDER BY orders DESC;

-- 5c) Selejtarány termékenként.
--     100.0: tizedes szám, különben egész osztás lenne.
--     NULLIF(x, 0): ha x = 0, NULL-t ad – így nincs nullával osztás hiba.
SELECT
    product_id,
    SUM(produced_qty)                                              AS produced,
    SUM(scrap_qty)                                                 AS scrap,
    ROUND(100.0 * SUM(scrap_qty) / NULLIF(SUM(produced_qty), 0), 2) AS scrap_pct
FROM production_orders
WHERE status = 'Completed'
GROUP BY product_id
ORDER BY scrap_pct DESC;

-- 5d) HAVING – szűrés az összesítés UTÁN (WHERE: előtte, soronként)
--     Mely gépeknek volt 100-nál több nem tervezett állásuk?
SELECT
    machine_id,
    COUNT(*) AS unplanned_events
FROM downtime_events
WHERE category = 'Unplanned'          -- 1. lépés: soronkénti szűrés
GROUP BY machine_id                   -- 2. lépés: csoportosítás
HAVING COUNT(*) > 100                 -- 3. lépés: csoportok szűrése
ORDER BY unplanned_events DESC;

-- A lekérdezés LOGIKAI végrehajtási sorrendje (nem az írási sorrend!):
--   FROM → WHERE → GROUP BY → HAVING → SELECT → DISTINCT → ORDER BY → LIMIT
-- Ezért nem lehet a WHERE-ben a SELECT-ben adott aliasra hivatkozni,
-- az ORDER BY-ban viszont igen.


-- ---------------------------------------------------------------------
-- 6. JOIN-ok – táblák összekapcsolása
-- ---------------------------------------------------------------------

-- 6a) INNER JOIN – csak az illeszkedő sorok
--     Gépek a gyártósoruk nevével. A tábla-alias (m, l) rövidíti a kódot.
SELECT m.machine_id, m.machine_type, l.line_name, l.area
FROM machines AS m
INNER JOIN production_lines AS l
    ON l.line_id = m.line_id
ORDER BY m.machine_id;

-- 6b) Több JOIN egymás után: munkalap + gép + technikus
SELECT
    w.wo_id,
    w.wo_type,
    m.machine_type,
    t.technician_name,
    w.labor_hours
FROM maintenance_orders AS w
JOIN machines    AS m ON m.machine_id    = w.machine_id     -- a JOIN = INNER JOIN
JOIN technicians AS t ON t.technician_id = w.technician_id
ORDER BY w.created_ts
LIMIT 10;

-- 6c) LEFT JOIN – a bal tábla MINDEN sora megmarad,
--     ahol nincs párja, ott a jobb oldali oszlopok NULL-ok.
--     Munkalapok a kiváltó állásidővel (a megelőzőknél nincs ilyen).
SELECT
    w.wo_id,
    w.wo_type,
    d.event_id,
    d.reason_description
FROM maintenance_orders AS w
LEFT JOIN downtime_events AS d
    ON d.event_id = w.downtime_event_id
ORDER BY w.created_ts
LIMIT 10;

-- 6d) "Anti-join": LEFT JOIN + IS NULL = azok a sorok, amelyeknek NINCS párjuk.
--     Melyik gyártósorra NEM költözött át egyetlen gép sem az év során?
SELECT l.line_id, l.line_name
FROM production_lines AS l
LEFT JOIN machine_moves AS mv
    ON mv.to_line_id = l.line_id
WHERE mv.move_id IS NULL;

-- 6e) Ugyanazt a táblát kétszer is JOIN-olhatjuk, más-más szerepben.
--     Géppel költözések: honnan hova (mindkét sor nevével).
SELECT
    mv.machine_id,
    mv.move_date,
    l_from.line_name AS from_line,
    l_to.line_name   AS to_line
FROM machine_moves AS mv
JOIN production_lines AS l_from ON l_from.line_id = mv.from_line_id
JOIN production_lines AS l_to   ON l_to.line_id   = mv.to_line_id
ORDER BY mv.move_date;

-- 6f) FULL OUTER JOIN – mindkét oldal minden sora megmarad.
--     Ritkábban kell; jellemzően két forrás összevetésére (mi van csak
--     az egyikben, mi csak a másikban). Itt: gépek és állásidős gépek.
SELECT
    m.machine_id AS machine_in_master,
    d.machine_id AS machine_in_downtime
FROM machines AS m
FULL OUTER JOIN (SELECT DISTINCT machine_id FROM downtime_events) AS d
    ON d.machine_id = m.machine_id
WHERE m.machine_id IS NULL OR d.machine_id IS NULL;   -- 0 sor = minden rendben

-- A RIGHT JOIN a LEFT JOIN tükörképe. A gyakorlatban ritkán használjuk:
-- a táblák sorrendjének felcserélésével mindig LEFT JOIN-ná írható.


-- =====================================================================
-- FELADATOK  (megoldások: 1.01_sql_recap_solution.sql)
-- =====================================================================
-- 1. Listázd a 2015 előtt telepített gépeket (azonosító, típus, gyártó,
--    telepítés dátuma), a legrégebbivel kezdve.
--
-- 2. Hány különböző gyártótól vannak gépeink?
--
-- 3. Állásidő-okonként (reason_description) hány esemény volt, és mennyi
--    volt az átlagos időtartam percben? Csak a 400-nál több eseményes
--    okokat mutasd, csökkenő eseményszám szerint.
--    Tipp: EXTRACT(EPOCH FROM end_ts - start_ts) / 60
--
-- 4. Gyártósoronként (line_name) mennyi volt a gyártott és a selejt
--    darabszám a teljesített (Completed) rendelésekben?
--
-- 5. Technikusonként: hány munkalapon dolgoztak, és összesen hány
--    munkaórát? Azok a technikusok is szerepeljenek, akiknek nincs
--    munkalapjuk (0-val).  Tipp: LEFT JOIN + COUNT(oszlop)
--
-- 6. Mennyibe kerültek (EUR) a felhasznált alkatrészek géptípusonként?
--    (maintenance_part_usage → maintenance_orders → machines, és spare_parts)
--    A legdrágább géptípussal kezdd.
-- =====================================================================
