-- =====================================================================
-- 1.04 lecke – Subquery-k és CTE-k – MEGOLDÁSOK
-- =====================================================================

SET search_path TO src;


-- 1. Az átlagnál magasabb selejtarányú termékek
SELECT
    product_id,
    ROUND(100.0 * SUM(scrap_qty) / SUM(produced_qty), 2) AS scrap_pct
FROM production_orders
WHERE status = 'Completed'
GROUP BY product_id
HAVING 100.0 * SUM(scrap_qty) / SUM(produced_qty) > (
    SELECT 100.0 * SUM(scrap_qty) / SUM(produced_qty)
    FROM production_orders
    WHERE status = 'Completed'
)
ORDER BY scrap_pct DESC;
-- Figyelj: az átlagos selejtarány NEM a termékenkénti arányok átlaga,
-- hanem az összes selejt / összes gyártott (súlyozott átlag).


-- 2. Gépek, amelyeken Q1-ben nem volt szoftverhiba
SELECT m.machine_id, m.machine_type
FROM machines AS m
WHERE NOT EXISTS (
    SELECT 1
    FROM downtime_events AS d
    WHERE d.machine_id = m.machine_id
      AND d.reason_code = 'SF'
      AND d.start_ts >= '2025-01-01'
      AND d.start_ts <  '2025-04-01'
)
ORDER BY m.machine_id;


-- 3. Gépenként a leghosszabb állásidő
--    a) CTE + JOIN: előbb a maximum, aztán visszakeressük, melyik esemény volt az
WITH longest AS (
    SELECT machine_id, MAX(end_ts - start_ts) AS max_duration
    FROM downtime_events
    GROUP BY machine_id
)
SELECT
    d.machine_id,
    d.reason_description,
    EXTRACT(EPOCH FROM d.end_ts - d.start_ts) / 60 AS duration_min
FROM downtime_events AS d
JOIN longest AS l
  ON l.machine_id   = d.machine_id
 AND l.max_duration = d.end_ts - d.start_ts
ORDER BY d.machine_id;
-- Ha egy gépnek két egyformán leghosszabb állása lenne, mindkettő megjelenne.

--    b) PostgreSQL-specifikus rövidítés: DISTINCT ON
--       Csoportonként (machine_id) az ORDER BY szerinti ELSŐ sort tartja meg.
SELECT DISTINCT ON (machine_id)
    machine_id,
    reason_description,
    EXTRACT(EPOCH FROM end_ts - start_ts) / 60 AS duration_min
FROM downtime_events
ORDER BY machine_id, end_ts - start_ts DESC;


-- 4. Hónapok, amikor a sor a saját éves átlagánál többet termelt
WITH monthly AS (
    SELECT
        line_id,
        date_trunc('month', actual_start_ts)::date AS month,
        SUM(produced_qty)                          AS produced
    FROM production_orders
    WHERE status = 'Completed'
    GROUP BY line_id, month
),
line_avg AS (
    SELECT line_id, AVG(produced) AS avg_monthly
    FROM monthly
    GROUP BY line_id
)
SELECT
    m.line_id,
    m.month,
    m.produced,
    ROUND(a.avg_monthly) AS avg_monthly
FROM monthly  AS m
JOIN line_avg AS a ON a.line_id = m.line_id
WHERE m.produced > a.avg_monthly
ORDER BY m.line_id, m.month;


-- 5. Gépek korkategóriák szerint – CTE-vel
WITH machine_events AS (
    SELECT m.machine_id, m.install_date, COUNT(d.event_id) AS unplanned_events
    FROM machines AS m
    LEFT JOIN downtime_events AS d
        ON d.machine_id = m.machine_id
       AND d.category = 'Unplanned'
    GROUP BY m.machine_id, m.install_date
),
categorized AS (
    SELECT
        machine_id,
        unplanned_events,
        CASE
            WHEN EXTRACT(year FROM age('2025-12-31'::date, install_date)) < 5   THEN '1: Új'
            WHEN EXTRACT(year FROM age('2025-12-31'::date, install_date)) <= 10 THEN '2: Közepes'
            ELSE                                                                     '3: Régi'
        END AS age_group
    FROM machine_events
)
SELECT
    age_group,
    COUNT(*)                         AS machines,
    ROUND(AVG(unplanned_events), 1)  AS avg_unplanned_events
FROM categorized
GROUP BY age_group
ORDER BY age_group;
-- Ugyanaz az eredmény, de minden lépés külön, néven nevezve olvasható.


-- 6. Legalsó szintű alkatrészek összes darabszáma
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
    SELECT child, qty
    FROM bom
    WHERE parent = 'ECU A'
    UNION ALL
    SELECT b.child, e.qty * b.qty
    FROM bom AS b
    JOIN explode AS e ON b.parent = e.child
)
SELECT child, SUM(qty) AS total_qty
FROM explode AS e
WHERE NOT EXISTS (SELECT 1 FROM bom AS b WHERE b.parent = e.child)   -- nincs további bontása
GROUP BY child
ORDER BY child;
