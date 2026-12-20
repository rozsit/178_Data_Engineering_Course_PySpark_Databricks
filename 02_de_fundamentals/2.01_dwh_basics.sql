-- =====================================================================
-- 2.01 lecke – Mi az adattárház? OLTP vs OLAP
-- A forrásrendszer (src) OLTP jellegű lekérdezései, és egy elemzési
-- kérdés, ami megmutatja, miért kell külön adattárház.
-- Adatbázis: Neon (PostgreSQL), séma: src
-- =====================================================================

SET search_path TO src;


-- ---------------------------------------------------------------------
-- 1. OLTP jellegű műveletek – így használja a MES/CMMS rendszer
-- ---------------------------------------------------------------------
-- Rövid, sok, egyedi sorokat érintő műveletek, kulcs szerinti eléréssel.

-- 1a) Egy munkalap megnyitása (a képernyőn) – kulcs szerinti keresés
SELECT *
FROM maintenance_orders
WHERE wo_id = 'WO2025-00042';

-- 1b) Egy tranzakció: a technikus lezár egy munkalapot ÉS rögzíti a
--     felhasznált alkatrészt. Vagy mindkettő megtörténik, vagy egyik sem
--     (atomicitás – az ACID "A"-ja). Itt ROLLBACK-kel visszavonjuk, hogy
--     az adataink ne változzanak.
BEGIN;

UPDATE maintenance_orders
SET completed_ts = '2025-01-03 10:00:00',
    labor_hours  = 2.5
WHERE wo_id = 'WO2025-00042';

INSERT INTO maintenance_part_usage (usage_id, wo_id, part_id, quantity)
VALUES (99999, 'WO2025-00042', 'SP005', 1);

SELECT wo_id, completed_ts, labor_hours FROM maintenance_orders WHERE wo_id = 'WO2025-00042';
SELECT * FROM maintenance_part_usage WHERE usage_id = 99999;

ROLLBACK;   -- mindkét változás visszavonva

SELECT * FROM maintenance_part_usage WHERE usage_id = 99999;   -- 0 sor


-- ---------------------------------------------------------------------
-- 2. OLAP jellegű kérdés – így kérdez az elemző / a vezetés
-- ---------------------------------------------------------------------
-- Sok sort átfogó, összesítő, több táblát összekapcsoló lekérdezések.
--
-- Kérdés: "Mennyi volt a havi nem tervezett állásidő gyártósoronként?"

-- 2a) Az "egyszerű" (naiv) válasz
SELECT
    m.line_id,
    date_trunc('month', d.start_ts)::date                         AS month,
    ROUND(SUM(EXTRACT(EPOCH FROM d.end_ts - d.start_ts)) / 3600, 1) AS unplanned_h
FROM downtime_events AS d
JOIN machines AS m ON m.machine_id = d.machine_id
WHERE d.category = 'Unplanned'
GROUP BY m.line_id, month
ORDER BY m.line_id, month;
-- HIBÁS! A machines.line_id a gép MAI sorát mutatja. A 4, év közben
-- költözött gép korábbi állásai így rossz gyártósorhoz kerülnek.

-- 2b) A helyes válasz az OLTP sémán: minden állásidőhöz meg kell keresni,
--     melyik soron volt a gép AZ ESEMÉNY IDEJÉN.
WITH event_line AS (
    SELECT
        d.event_id,
        d.start_ts,
        d.end_ts,
        COALESCE(
            -- az esemény előtti utolsó költözés célsora
            (SELECT mv.to_line_id
             FROM machine_moves AS mv
             WHERE mv.machine_id = d.machine_id
               AND mv.move_date <= d.start_ts
             ORDER BY mv.move_date DESC
             LIMIT 1),
            -- ha még nem költözött: az első költözés kiinduló sora
            (SELECT mv.from_line_id
             FROM machine_moves AS mv
             WHERE mv.machine_id = d.machine_id
             ORDER BY mv.move_date
             LIMIT 1),
            -- ha soha nem költözött: a mostani sora
            m.line_id
        ) AS line_id_at_event
    FROM downtime_events AS d
    JOIN machines AS m ON m.machine_id = d.machine_id
    WHERE d.category = 'Unplanned'
)
SELECT
    line_id_at_event                                              AS line_id,
    date_trunc('month', start_ts)::date                           AS month,
    ROUND(SUM(EXTRACT(EPOCH FROM end_ts - start_ts)) / 3600, 1)   AS unplanned_h
FROM event_line
GROUP BY line_id_at_event, month
ORDER BY line_id, month;

-- 2c) Mennyi a különbség a két válasz között soronként (egész évre)?
WITH naive AS (
    SELECT m.line_id, SUM(EXTRACT(EPOCH FROM d.end_ts - d.start_ts)) / 3600 AS h
    FROM downtime_events AS d
    JOIN machines AS m ON m.machine_id = d.machine_id
    WHERE d.category = 'Unplanned'
    GROUP BY m.line_id
),
correct AS (
    SELECT
        COALESCE(
            (SELECT mv.to_line_id FROM machine_moves AS mv
             WHERE mv.machine_id = d.machine_id AND mv.move_date <= d.start_ts
             ORDER BY mv.move_date DESC LIMIT 1),
            (SELECT mv.from_line_id FROM machine_moves AS mv
             WHERE mv.machine_id = d.machine_id
             ORDER BY mv.move_date LIMIT 1),
            m.line_id
        ) AS line_id,
        EXTRACT(EPOCH FROM d.end_ts - d.start_ts) / 3600 AS h
    FROM downtime_events AS d
    JOIN machines AS m ON m.machine_id = d.machine_id
    WHERE d.category = 'Unplanned'
)
SELECT
    n.line_id,
    ROUND(n.h, 1)                       AS naive_h,
    ROUND(SUM(c.h), 1)                  AS correct_h,
    ROUND(n.h - SUM(c.h), 1)            AS difference_h
FROM naive AS n
JOIN correct AS c ON c.line_id = n.line_id
GROUP BY n.line_id, n.h
ORDER BY n.line_id;

-- Tanulság:
--   * Az OLTP séma a MOSTANI állapotot tárolja jól – a történetet nem
--     (vagy csak nehezen kibányászhatóan).
--   * Egy egyszerű üzleti kérdéshez bonyolult, nehezen ellenőrizhető SQL kell,
--     és ezt MINDEN elemzőnek MINDEN riportban helyesen kellene megírnia.
--   * Az adattárház ezt EGYSZER oldja meg a betöltéskor (2.06 lecke: SCD 2),
--     és utána a kérdés egy egyszerű JOIN + GROUP BY lesz.


-- =====================================================================
-- FELADATOK  (megoldások: 2.01_dwh_basics_solution.sql)
-- =====================================================================
-- 1. Sorold be az alábbi lekérdezéseket OLTP vagy OLAP kategóriába:
--    a) Az M007-es gép adatlapjának megnyitása.
--    b) Az előző negyedév selejtaránya termékcsaládonként.
--    c) Új állásidő-esemény rögzítése a gép kezelőpultjáról.
--    d) A legtöbb alkatrészt fogyasztó 10 géptípus az elmúlt 3 évben.
--    e) Egy technikus mai munkalapjainak listája a tabletjén.
--
-- 2. Készíts egy saját tranzakciót: egy új állásidő-esemény beszúrása
--    (event_id = 99999) és egy hozzá tartozó hibajavító munkalap
--    (wo_id = 'WO-TEST-1'). Ellenőrizd SELECT-tel, majd ROLLBACK.
--
-- 3. A 2b lekérdezés alapján: melyik gépek "rossz" sorhoz kerülnének a naiv
--    lekérdezésben, és hány nem tervezett állásidő-eseményük érintett?
--    (Azok az események, ahol a naiv és a helyes line_id eltér.)
-- =====================================================================
