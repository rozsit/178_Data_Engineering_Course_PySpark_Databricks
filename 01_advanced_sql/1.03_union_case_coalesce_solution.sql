-- =====================================================================
-- 1.03 lecke – Halmazműveletek, CASE WHEN, COALESCE – MEGOLDÁSOK
-- =====================================================================

SET search_path TO src;


-- 1. Technikusok és gyártósorok egy listában
SELECT 'Technician' AS resource_type, technician_name AS name
FROM technicians
UNION ALL
SELECT 'Line', line_name
FROM production_lines
ORDER BY resource_type, name;
-- UNION ALL elég: a két forrás eleve nem fedi egymást.


-- 2. Nem tervezett állásidők műszakonként
SELECT
    CASE
        WHEN EXTRACT(hour FROM start_ts) >= 6  AND EXTRACT(hour FROM start_ts) < 14 THEN 'A'
        WHEN EXTRACT(hour FROM start_ts) >= 14 AND EXTRACT(hour FROM start_ts) < 22 THEN 'B'
        ELSE 'C'
    END                                                         AS shift,
    COUNT(*)                                                    AS events,
    ROUND(SUM(EXTRACT(EPOCH FROM end_ts - start_ts)) / 3600, 1) AS downtime_hours
FROM downtime_events
WHERE category = 'Unplanned'
GROUP BY shift
ORDER BY shift;
-- A C műszak 8 órája (22–6) két naptári napra esik, de az óra alapú
-- besorolás ezt automatikusan kezeli.


-- 3. Rendelések státusz szerint, soronként (pivot)
SELECT
    line_id,
    COUNT(*) FILTER (WHERE status = 'Completed')    AS completed,
    COUNT(*) FILTER (WHERE status = 'Cancelled')    AS cancelled,
    COUNT(*) FILTER (WHERE status = 'In Progress')  AS in_progress,
    COUNT(*)                                        AS total
FROM production_orders
GROUP BY line_id
ORDER BY line_id;

-- Ugyanez CASE-zel (minden adatbázisban működik):
SELECT
    line_id,
    SUM(CASE WHEN status = 'Completed'   THEN 1 ELSE 0 END) AS completed,
    SUM(CASE WHEN status = 'Cancelled'   THEN 1 ELSE 0 END) AS cancelled,
    SUM(CASE WHEN status = 'In Progress' THEN 1 ELSE 0 END) AS in_progress
FROM production_orders
GROUP BY line_id
ORDER BY line_id;


-- 4. Gépek korkategóriák szerint, átlagos nem tervezett állásszámmal
--    A belső lekérdezés (derived table) gépenként számol, a külső kategóriánként.
SELECT
    age_group,
    COUNT(*)                          AS machines,
    ROUND(AVG(unplanned_events), 1)   AS avg_unplanned_events
FROM (
    SELECT
        m.machine_id,
        CASE
            WHEN EXTRACT(year FROM age('2025-12-31'::date, m.install_date)) < 5   THEN '1: Új'
            WHEN EXTRACT(year FROM age('2025-12-31'::date, m.install_date)) <= 10 THEN '2: Közepes'
            ELSE                                                                       '3: Régi'
        END AS age_group,
        COUNT(d.event_id) AS unplanned_events
    FROM machines AS m
    LEFT JOIN downtime_events AS d
        ON d.machine_id = m.machine_id
       AND d.category = 'Unplanned'
    GROUP BY m.machine_id, age_group
) AS per_machine
GROUP BY age_group
ORDER BY age_group;
-- Meglepő: az új gépek állnak a legtöbbet! A generátorban a kor nem
-- befolyásolja a hibák számát, csak a kritikusság (A < B < C), így a
-- különbség abból jön, hogy véletlenül több C-s gép került az új csoportba.
-- Tanulság: egy összefüggés mögött mindig keresd a "zavaró változót"!
-- Próbáld ki a csoportosítást criticality szerint is.


-- 5. Munkalapok a kiváltó állásidő okával
SELECT
    w.wo_id,
    w.wo_type,
    COALESCE(d.reason_description, 'Tervezett karbantartás') AS reason
FROM maintenance_orders AS w
LEFT JOIN downtime_events AS d
    ON d.event_id = w.downtime_event_id
ORDER BY w.created_ts
LIMIT 20;


-- 6. Az M001-en soha nem használt alkatrészek
SELECT p.part_id, p.part_name, p.category
FROM (
    SELECT part_id FROM spare_parts
    EXCEPT
    SELECT u.part_id
    FROM maintenance_part_usage AS u
    JOIN maintenance_orders     AS w ON w.wo_id = u.wo_id
    WHERE w.machine_id = 'M001'
) AS never_used
JOIN spare_parts AS p ON p.part_id = never_used.part_id
ORDER BY p.part_id;
