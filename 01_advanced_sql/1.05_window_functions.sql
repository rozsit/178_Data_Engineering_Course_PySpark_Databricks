-- =====================================================================
-- 1.05 lecke – Window function-ök (ablakfüggvények)
-- OVER, PARTITION BY, rangsorolás, LAG / LEAD, futó összeg,
-- mozgóátlag (frame), FIRST_VALUE, NTILE, deduplikálás
-- Adatbázis: Neon (PostgreSQL), séma: src
-- =====================================================================

SET search_path TO src;


-- ---------------------------------------------------------------------
-- 1. Az alapötlet: összesítés a sorok "összevonása" nélkül
-- ---------------------------------------------------------------------
-- GROUP BY:        sok sor → csoportonként EGY sor
-- Window function: minden sor MEGMARAD, és mellé kerül egy érték, amit
--                  a sor "ablakából" (kapcsolódó sorok halmazából) számolunk.
--
-- Szintaxis:  függvény(...) OVER ( [PARTITION BY ...] [ORDER BY ...] [frame] )

-- 1a) Üres OVER(): az ablak az egész eredményhalmaz
SELECT
    machine_id,
    machine_type,
    criticality,
    COUNT(*) OVER () AS all_machines          -- minden soron ugyanaz: 25
FROM machines
LIMIT 5;

-- 1b) PARTITION BY: az ablak a "csoport" – de a sorok megmaradnak!
--     Minden rendelés mellett a saját gyártósorának átlagos mennyisége.
SELECT
    order_id,
    line_id,
    planned_qty,
    ROUND(AVG(planned_qty) OVER (PARTITION BY line_id), 1)               AS line_avg_qty,
    planned_qty - ROUND(AVG(planned_qty) OVER (PARTITION BY line_id), 1) AS diff_from_avg
FROM production_orders
WHERE status = 'Completed'
ORDER BY order_id
LIMIT 10;

-- 1c) Részarány a csoporton belül – a leggyakoribb felhasználás
--     Gépenkénti állásidő és annak részesedése a gyártósor összes állásidejéből
WITH machine_dt AS (
    SELECT
        m.line_id,
        d.machine_id,
        SUM(EXTRACT(EPOCH FROM d.end_ts - d.start_ts)) / 3600 AS downtime_h
    FROM downtime_events AS d
    JOIN machines AS m ON m.machine_id = d.machine_id
    GROUP BY m.line_id, d.machine_id
)
SELECT
    line_id,
    machine_id,
    ROUND(downtime_h, 1)                                                  AS downtime_h,
    ROUND(100 * downtime_h / SUM(downtime_h) OVER (PARTITION BY line_id), 1) AS pct_of_line
FROM machine_dt
ORDER BY line_id, pct_of_line DESC;
-- Figyeld meg: a window function a GROUP BY UTÁN fut, így összesített
-- értékekre (downtime_h) is alkalmazható.


-- ---------------------------------------------------------------------
-- 2. Rangsoroló függvények
-- ---------------------------------------------------------------------
-- ROW_NUMBER(): 1, 2, 3, 4  – mindig egyedi, holtversenynél önkényes sorrend
-- RANK():       1, 2, 2, 4  – holtversenynél azonos rang, utána ugrás
-- DENSE_RANK(): 1, 2, 2, 3  – holtversenynél azonos rang, ugrás nélkül
-- Az ORDER BY az OVER-en belül kötelező: ez határozza meg a sorrendet.

-- Egy kis, beégetett példán, ahol van holtverseny (M02 és M03 egyaránt 8 hiba):
WITH failures(machine_id, failures) AS (
    VALUES ('M01', 10), ('M02', 8), ('M03', 8), ('M04', 5), ('M05', 3)
)
SELECT
    machine_id,
    failures,
    ROW_NUMBER() OVER (ORDER BY failures DESC) AS row_num,
    RANK()       OVER (ORDER BY failures DESC) AS rnk,
    DENSE_RANK() OVER (ORDER BY failures DESC) AS dense_rnk
FROM failures
ORDER BY failures DESC;

-- 2a) TOP-N csoportonként: a 3 leghosszabb állásidő géptípusonként.
--     A window function eredményére a WHERE-ben NEM lehet szűrni (a WHERE
--     előbb fut), ezért CTE-be tesszük, és kívül szűrünk.
WITH ranked AS (
    SELECT
        m.machine_type,
        d.event_id,
        d.machine_id,
        d.reason_description,
        ROUND(EXTRACT(EPOCH FROM d.end_ts - d.start_ts) / 60) AS duration_min,
        ROW_NUMBER() OVER (
            PARTITION BY m.machine_type
            ORDER BY d.end_ts - d.start_ts DESC
        ) AS rn
    FROM downtime_events AS d
    JOIN machines AS m ON m.machine_id = d.machine_id
)
SELECT machine_type, rn, machine_id, reason_description, duration_min
FROM ranked
WHERE rn <= 3
ORDER BY machine_type, rn;
-- (A Databricks SQL-ben erre van egy rövidítés: QUALIFY rn <= 3 – a 4. modulban látjuk.)


-- ---------------------------------------------------------------------
-- 3. LAG és LEAD – az előző / következő sor értéke
-- ---------------------------------------------------------------------
-- LAG(oszlop, n, alapérték)  – n sorral korábbi érték (alapból n = 1)
-- LEAD(oszlop, n, alapérték) – n sorral későbbi érték
-- Idősoroknál nélkülözhetetlen: változás, eltelt idő, trend.

-- 3a) Eltelt idő két hiba között gépenként (MTBF alapja)
SELECT
    machine_id,
    start_ts,
    reason_code,
    LAG(start_ts) OVER (PARTITION BY machine_id ORDER BY start_ts)            AS prev_failure_ts,
    start_ts - LAG(start_ts) OVER (PARTITION BY machine_id ORDER BY start_ts) AS time_since_prev
FROM downtime_events
WHERE reason_code IN ('MF', 'EF')
  AND machine_id = 'M001'
ORDER BY start_ts
LIMIT 10;
-- Az első sorban NULL: nincs előző hiba.

-- 3b) Havi változás az előző hónaphoz képest (month-over-month)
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
    LAG(produced) OVER (ORDER BY month)                         AS prev_month,
    produced - LAG(produced) OVER (ORDER BY month)              AS change,
    ROUND(100.0 * (produced - LAG(produced) OVER (ORDER BY month))
          / LAG(produced) OVER (ORDER BY month), 1)             AS change_pct
FROM monthly
ORDER BY month;


-- ---------------------------------------------------------------------
-- 4. Futó összeg és a WINDOW záradék
-- ---------------------------------------------------------------------
-- Ha az OVER-ben van ORDER BY, az összesítő függvények (SUM, AVG, COUNT)
-- "futó" értéket adnak: az elejétől az aktuális sorig.
-- Az ismétlődő ablakdefiníciót a WINDOW záradékkal egyszer kell megírni.

WITH monthly AS (
    SELECT
        line_id,
        date_trunc('month', actual_start_ts)::date AS month,
        SUM(produced_qty)                          AS produced
    FROM production_orders
    WHERE status = 'Completed'
    GROUP BY line_id, month
)
SELECT
    line_id,
    month,
    produced,
    SUM(produced) OVER w                                        AS ytd_produced,   -- year-to-date
    ROUND(100.0 * SUM(produced) OVER w
          / SUM(produced) OVER (PARTITION BY line_id), 1)       AS ytd_pct
FROM monthly
WINDOW w AS (PARTITION BY line_id ORDER BY month)
ORDER BY line_id, month;


-- ---------------------------------------------------------------------
-- 5. Frame (keret): mozgóátlag
-- ---------------------------------------------------------------------
-- A frame pontosan megadja, mely sorok tartoznak az ablakba:
--   ROWS BETWEEN 6 PRECEDING AND CURRENT ROW   – az aktuális és az előző 6 sor
--   ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW – az elejétől (futó összeg)
--   ROWS BETWEEN 1 PRECEDING AND 1 FOLLOWING   – előző, aktuális, következő
--
-- FIGYELEM: ORDER BY esetén az alapértelmezett frame
--   RANGE BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW,
-- ami az ORDER BY szerint AZONOS értékű sorokat együtt kezeli. Ha a rendezési
-- kulcs nem egyedi, ez meglepő eredményt adhat – ezért írd ki a ROWS-t!

-- 7 napos mozgóátlag a teljes gyár napi nem tervezett állásidejére.
-- A naptártábla (1.02 lecke) biztosítja, hogy minden nap szerepeljen,
-- különben a "6 PRECEDING" nem 6 napot, hanem 6 SORT jelentene.
WITH calendar AS (
    SELECT generate_series('2025-01-01'::date, '2025-12-31'::date, INTERVAL '1 day')::date AS day
),
daily AS (
    SELECT
        c.day,
        COALESCE(SUM(EXTRACT(EPOCH FROM d.end_ts - d.start_ts)) / 3600, 0) AS unplanned_h
    FROM calendar AS c
    LEFT JOIN downtime_events AS d
        ON d.start_ts >= c.day
       AND d.start_ts <  c.day + 1
       AND d.category = 'Unplanned'
    GROUP BY c.day
)
SELECT
    day,
    ROUND(unplanned_h, 1) AS unplanned_h,
    ROUND(AVG(unplanned_h) OVER (ORDER BY day ROWS BETWEEN 6 PRECEDING AND CURRENT ROW), 1) AS moving_avg_7d
FROM daily
ORDER BY day
LIMIT 15;


-- ---------------------------------------------------------------------
-- 6. FIRST_VALUE, LAST_VALUE, NTILE
-- ---------------------------------------------------------------------

-- 6a) FIRST_VALUE: az ablak első értéke. LAST_VALUE-nál a frame-et
--     ki KELL bővíteni a végéig – az alapértelmezett frame csak az aktuális
--     sorig tart, így a LAST_VALUE az aktuális sort adná vissza!
SELECT DISTINCT
    machine_id,
    FIRST_VALUE(reason_code) OVER w AS first_reason_2025,
    LAST_VALUE(reason_code)  OVER w AS last_reason_2025
FROM downtime_events
WINDOW w AS (
    PARTITION BY machine_id
    ORDER BY start_ts
    ROWS BETWEEN UNBOUNDED PRECEDING AND UNBOUNDED FOLLOWING
)
ORDER BY machine_id
LIMIT 5;

-- 6b) NTILE(n): a sorokat n közel egyenlő csoportba osztja (kvartilis, decilis)
--     A gépek állásidő szerinti negyedei: 1 = legkevesebb, 4 = legtöbb
WITH machine_dt AS (
    SELECT machine_id, SUM(EXTRACT(EPOCH FROM end_ts - start_ts)) / 3600 AS downtime_h
    FROM downtime_events
    GROUP BY machine_id
)
SELECT
    machine_id,
    ROUND(downtime_h, 1)                    AS downtime_h,
    NTILE(4) OVER (ORDER BY downtime_h)     AS quartile
FROM machine_dt
ORDER BY downtime_h;


-- ---------------------------------------------------------------------
-- 7. Deduplikálás ROW_NUMBER-rel – az adatmérnöki "alapminta"
-- ---------------------------------------------------------------------
-- Forrásrendszerekből gyakran érkeznek ismétlődő sorok (újraküldés, hiba).
-- A megoldás: kulcsonként sorszámozunk, és csak az 1-es sort tartjuk meg.
-- Az ORDER BY dönti el, MELYIK példány maradjon (pl. a legfrissebb).
-- A capstone Silver rétegében pontosan ezt csináljuk majd PySparkban.

-- Szimulált "piszkos" adat: néhány rendelés kétszer szerepel, eltérő betöltési idővel
WITH raw_orders AS (
    SELECT order_id, produced_qty, TIMESTAMP '2026-01-01 02:00' AS loaded_at
    FROM production_orders
    WHERE order_id <= 'PO2025-000005'
    UNION ALL
    SELECT order_id, produced_qty + 1, TIMESTAMP '2026-01-02 02:00'    -- javított, újraküldött sor
    FROM production_orders
    WHERE order_id IN ('PO2025-000002', 'PO2025-000004')
),
deduped AS (
    SELECT
        *,
        ROW_NUMBER() OVER (PARTITION BY order_id ORDER BY loaded_at DESC) AS rn
    FROM raw_orders
)
SELECT order_id, produced_qty, loaded_at, rn
FROM deduped
ORDER BY order_id, rn;
-- Végső eredményhez: ... WHERE rn = 1


-- A logikai végrehajtási sorrend kiegészítve:
--   FROM → WHERE → GROUP BY → HAVING → WINDOW függvények → SELECT → DISTINCT → ORDER BY → LIMIT


-- =====================================================================
-- FELADATOK  (megoldások: 1.05_window_functions_solution.sql)
-- =====================================================================
-- 1. Gyártósoronként rangsorold a termékeket a gyártott mennyiség alapján
--    (DENSE_RANK), és csak a soronkénti TOP 3 terméket mutasd.
--
-- 2. MTBF (Mean Time Between Failures): gépenként mennyi az átlagos idő
--    órában két egymást követő hiba (reason_code: MF vagy EF) KEZDETE között?
--    Rendezd a legrosszabbtól (legkisebb MTBF) a legjobbig.
--
-- 3. Minden hibajavító munkalap mellé írd ki, hányadik javítás volt az
--    adott gépen az évben, és mennyi idő telt el az előző javítás óta (napokban).
--
-- 4. Soronként: havi selejt darabszám, futó (kumulált) selejt, és hogy a
--    havi selejt hány százaléka a sor ÉVES selejtjének.
--
-- 5. Technikusonként számold ki a munkalapok munkaóráinak (labor_hours)
--    3 tételes mozgóátlagát időrendben (created_ts). Mutasd a T03-as
--    technikus első 10 munkalapját.
--
-- 6. Deduplikálás: az alábbi "piszkos" táblában egy gép többször szerepel.
--    Tartsd meg gépenként a LEGFRISSEBB (updated_at) sort.
--      VALUES ('M001','ASM','2025-01-01'), ('M001','ASM Pacific','2025-06-01'),
--             ('M002','Fuji','2025-02-01'), ('M003','Yamaha','2025-01-15'),
--             ('M003','Yamaha','2025-01-15')
--    Tipp: WITH dirty(machine_id, manufacturer, updated_at) AS (VALUES ...)
--    Kérdés: mi történik az M003-mal, ahol a két sor teljesen azonos?
-- =====================================================================
