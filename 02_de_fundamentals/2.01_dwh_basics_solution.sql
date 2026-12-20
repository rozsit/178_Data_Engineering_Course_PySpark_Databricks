-- =====================================================================
-- 2.01 lecke – Mi az adattárház? – MEGOLDÁSOK
-- =====================================================================

SET search_path TO src;


-- 1. OLTP vagy OLAP?
--    a) OLTP – egy sor, kulcs szerinti olvasás
--    b) OLAP – összesítés sok soron, időszakra
--    c) OLTP – egyetlen sor beszúrása, tranzakció
--    d) OLAP – több év, aggregálás, rangsor
--    e) OLTP – kevés sor, szűrt lista egy felhasználónak
--       (Határeset: lista, de kis, egyedi, operatív lekérdezés.)


-- 2. Saját tranzakció
BEGIN;

INSERT INTO downtime_events (event_id, machine_id, start_ts, end_ts,
                             reason_code, reason_description, category)
VALUES (99999, 'M001', '2025-12-31 10:00', '2025-12-31 11:30',
        'MF', 'Mechanical failure', 'Unplanned');

INSERT INTO maintenance_orders (wo_id, machine_id, wo_type, priority, created_ts,
                                technician_id, downtime_event_id, description)
VALUES ('WO-TEST-1', 'M001', 'Corrective', 'High', '2025-12-31 10:05',
        'T01', 99999, 'Mechanical failure');

SELECT d.event_id, d.start_ts, w.wo_id, w.technician_id
FROM downtime_events AS d
JOIN maintenance_orders AS w ON w.downtime_event_id = d.event_id
WHERE d.event_id = 99999;

ROLLBACK;
-- Figyeld meg a sorrendet: előbb a "szülő" (downtime_events), aztán a
-- "gyerek" (maintenance_orders), különben az idegen kulcs hibát dobna.


-- 3. Az érintett gépek és események
WITH event_line AS (
    SELECT
        d.event_id,
        d.machine_id,
        m.line_id AS naive_line_id,
        COALESCE(
            (SELECT mv.to_line_id FROM machine_moves AS mv
             WHERE mv.machine_id = d.machine_id AND mv.move_date <= d.start_ts
             ORDER BY mv.move_date DESC LIMIT 1),
            (SELECT mv.from_line_id FROM machine_moves AS mv
             WHERE mv.machine_id = d.machine_id
             ORDER BY mv.move_date LIMIT 1),
            m.line_id
        ) AS correct_line_id
    FROM downtime_events AS d
    JOIN machines AS m ON m.machine_id = d.machine_id
    WHERE d.category = 'Unplanned'
)
SELECT
    machine_id,
    naive_line_id,
    correct_line_id,
    COUNT(*) AS affected_events
FROM event_line
WHERE naive_line_id <> correct_line_id
GROUP BY machine_id, naive_line_id, correct_line_id
ORDER BY machine_id;
-- A 4 költözött gép eseményei közül azok érintettek, amelyek a költözés
-- ELŐTT történtek. A márciusban költözött M003-nál kevés, a szeptemberben
-- költözötteknél (M007, M013, M022) az év nagyobb része.
