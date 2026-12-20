-- =====================================================================
-- 2.06 lecke – Slowly Changing Dimensions – MEGOLDÁSOK
-- =====================================================================


-- 1. Az M007 gyártósora két időpontban
SELECT d.check_date, dm.machine_id, dm.line_id, dm.line_name
FROM (VALUES (DATE '2025-06-15'), (DATE '2025-12-01')) AS d(check_date)
JOIN dwh.dim_machine AS dm
  ON dm.machine_id = 'M007'
 AND d.check_date >= dm.valid_from
 AND d.check_date <  dm.valid_to
ORDER BY d.check_date;
-- Júniusban még az SMT Line 2-n (L02), decemberben már az SMT Line 1-en (L01)
-- – a gép 2025. szeptember 9-én költözött.


-- 2. Több verzióval rendelkező gépek
SELECT machine_id, COUNT(*) AS versions,
       string_agg(line_id || ' (' || valid_from || ')', ' → ' ORDER BY valid_from) AS history
FROM dwh.dim_machine
WHERE machine_key > 0
GROUP BY machine_id
HAVING COUNT(*) > 1
ORDER BY machine_id;
-- A string_agg összefűzi a csoport értékeit – egy sorban látszik a teljes történet.


-- 3. Nem tervezett állásidő géptípus és gyártósor szerint
SELECT
    dm.line_id,
    dm.machine_type,
    COUNT(*)                                                         AS events,
    ROUND(SUM(EXTRACT(EPOCH FROM d.end_ts - d.start_ts)) / 3600, 1)  AS unplanned_h
FROM stg.downtime_events AS d
JOIN dwh.dim_machine     AS dm
  ON dm.machine_id = d.machine_id
 AND d.start_ts >= dm.valid_from
 AND d.start_ts <  dm.valid_to
WHERE d.category = 'Unplanned'
GROUP BY dm.line_id, dm.machine_type
ORDER BY dm.line_id, unplanned_h DESC;


-- 4. SCD 2 a kritikusságra (szimuláció, visszavonással)
--    ▶ A BEGIN-től a ROLLBACK-ig egyben.
BEGIN;

UPDATE stg.machines SET criticality = 'A' WHERE machine_id = 'M010';

UPDATE dwh.dim_machine AS dm
SET valid_to = DATE '2026-02-01', is_current = FALSE, _updated_at = now()
FROM stg.machines AS s
WHERE dm.machine_id = s.machine_id
  AND dm.is_current
  AND (dm.line_id IS DISTINCT FROM s.line_id OR dm.criticality IS DISTINCT FROM s.criticality);

INSERT INTO dwh.dim_machine (machine_id, machine_name, machine_type, manufacturer,
                             install_date, criticality, line_id, line_name, area,
                             valid_from, valid_to, is_current)
SELECT s.machine_id, s.machine_name, s.machine_type, s.manufacturer,
       s.install_date, s.criticality, s.line_id, l.line_name, l.area,
       DATE '2026-02-01', DATE '9999-12-31', TRUE
FROM stg.machines AS s
JOIN stg.production_lines AS l ON l.line_id = s.line_id
WHERE NOT EXISTS (SELECT 1 FROM dwh.dim_machine dm
                  WHERE dm.machine_id = s.machine_id AND dm.is_current);

SELECT machine_key, machine_id, criticality, valid_from, valid_to, is_current
FROM dwh.dim_machine
WHERE machine_id = 'M010'
ORDER BY valid_from;

ROLLBACK;
-- Két verzió: az eredeti kritikussággal 2026-02-01-ig, és 'A'-val onnantól.
-- Csak az M010 kapott új verziót – a többi gépnél nem változott semmi.


-- 5. SCD típus választása
--    a) SCD 1 – elírás javítása: a régi (hibás) érték nem "történet", felülírjuk.
--    b) SCD 2 – a múltbeli eseményeket a RÉGI sorhoz kell számolni.
--    c) SCD 0 – soha nem változik (ha a forrás mégis mást küldene, azt
--       adatminőségi hibának tekintjük, nem frissítjük).
--    d) SCD 2 – a dim_technician-ben a műszak történetét kell megőrizni.
--       (Most SCD 1-gyel töltjük – ha a riport igényli, át kell alakítani.)


-- 6. Későn érkező változás (late-arriving change)
--    A dimenzióban:
--      * az M013 1. verziójának valid_to-ja 2025-09-05 helyett 2025-08-20 lesz,
--      * a 2. verzió valid_from-ja 2025-08-20 lesz.
--    A fact táblában:
--      * az augusztus 20. és szeptember 5. közötti M013 eseményeknél a régi
--        (1. verziós) machine_key szerepel – ezeket át kell kulcsolni a 2. verzióra
--        (UPDATE a fact táblán, csak az érintett időszakra).
--    Ezért fontos, hogy a betöltés ÚJRAFUTTATHATÓ legyen egy időszakra – és
--    ezért jó, ha a fact táblában megvan a natural key is (event_id, machine_id),
--    hogy az átkulcsolást el lehessen végezni.
