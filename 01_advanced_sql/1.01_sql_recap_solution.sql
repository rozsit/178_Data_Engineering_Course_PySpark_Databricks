-- =====================================================================
-- 1.01 lecke – SQL ismétlés – MEGOLDÁSOK
-- =====================================================================

SET search_path TO src;


-- 1. 2015 előtt telepített gépek, a legrégebbivel kezdve
SELECT machine_id, machine_type, manufacturer, install_date
FROM machines
WHERE install_date < '2015-01-01'
ORDER BY install_date;


-- 2. Különböző gyártók száma
--    COUNT(DISTINCT oszlop): az egyedi, nem NULL értékeket számolja
SELECT COUNT(DISTINCT manufacturer) AS manufacturers
FROM machines;


-- 3. Állásidő-okok: eseményszám és átlagos időtartam percben, >400 esemény
SELECT
    reason_description,
    COUNT(*)                                                  AS events,
    ROUND(AVG(EXTRACT(EPOCH FROM end_ts - start_ts) / 60), 1)  AS avg_duration_min
FROM downtime_events
GROUP BY reason_description
HAVING COUNT(*) > 400
ORDER BY events DESC;
-- Megjegyzés: a HAVING-ben nem használhatjuk az "events" aliast,
-- mert a HAVING logikailag a SELECT előtt fut. Az ORDER BY-ban igen.


-- 4. Gyártott és selejt darab gyártósoronként (Completed)
SELECT
    l.line_name,
    SUM(o.produced_qty) AS produced,
    SUM(o.scrap_qty)    AS scrap
FROM production_orders AS o
JOIN production_lines  AS l ON l.line_id = o.line_id
WHERE o.status = 'Completed'
GROUP BY l.line_name
ORDER BY produced DESC;


-- 5. Technikusok munkalapjai és munkaórái (munkalap nélküliek is, 0-val)
SELECT
    t.technician_id,
    t.technician_name,
    t.skill,
    COUNT(w.wo_id)                  AS work_orders,   -- COUNT(*) itt 1-et adna a párosítatlanokra!
    COALESCE(SUM(w.labor_hours), 0) AS labor_hours    -- COALESCE: NULL helyett 0 (1.03 lecke)
FROM technicians AS t
LEFT JOIN maintenance_orders AS w
    ON w.technician_id = t.technician_id
GROUP BY t.technician_id, t.technician_name, t.skill
ORDER BY labor_hours DESC;
-- A mi adatainkban minden technikusnak van munkalapja, de a lekérdezés
-- akkor is helyes eredményt adna, ha egy új kolléga még nem dolgozott semmin.


-- 6. Alkatrészköltség géptípusonként
SELECT
    m.machine_type,
    SUM(u.quantity * p.unit_cost_eur) AS parts_cost_eur
FROM maintenance_part_usage AS u
JOIN maintenance_orders     AS w ON w.wo_id      = u.wo_id
JOIN machines               AS m ON m.machine_id = w.machine_id
JOIN spare_parts            AS p ON p.part_id    = u.part_id
GROUP BY m.machine_type
ORDER BY parts_cost_eur DESC;
