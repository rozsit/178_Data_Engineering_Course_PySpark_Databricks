-- =====================================================================
-- 2.04 lecke – Dimenzionális modellezés: az adatok "profilozása" a
-- tervezéshez. Szemcsézettség (grain), kardinalitás, mérőszámok.
-- Adatbázis: Neon (PostgreSQL), séma: stg (a 2.03-ban töltöttük be)
--
-- Ebben a leckében NEM hozunk létre táblát – a lekérdezések a tervezési
-- döntéseket támasztják alá. Minden rész önálló lekérdezés:
-- ▶ FUTTATÁS: jelöld ki az adott lekérdezést (a pontosvesszőig), és futtasd.
-- =====================================================================


-- ---------------------------------------------------------------------
-- 1. A szemcsézettség (grain) ellenőrzése
-- ---------------------------------------------------------------------
-- A fact tábla tervezésének első kérdése: MIT jelent EGY sor?
-- Ha a grain "egy állásidő-esemény", akkor az event_id-nak egyedinek kell lennie.
-- ✔ VÁRT EREDMÉNY: rows = distinct_keys minden sorban (a grain tiszta).

SELECT 'downtime_events: 1 sor = 1 esemény'  AS candidate_grain,
       COUNT(*) AS rows, COUNT(DISTINCT event_id) AS distinct_keys
FROM stg.downtime_events
UNION ALL
SELECT 'production_orders: 1 sor = 1 rendelés',
       COUNT(*), COUNT(DISTINCT order_id)
FROM stg.production_orders
UNION ALL
SELECT 'maintenance_orders: 1 sor = 1 munkalap',
       COUNT(*), COUNT(DISTINCT wo_id)
FROM stg.maintenance_orders
UNION ALL
SELECT 'part_usage: 1 sor = 1 munkalap + 1 alkatrész',
       COUNT(*), COUNT(DISTINCT (wo_id, part_id))
FROM stg.maintenance_part_usage;


-- ---------------------------------------------------------------------
-- 2. Dimenzió-jelöltek kardinalitása
-- ---------------------------------------------------------------------
-- Kevés különböző érték (alacsony kardinalitás) = tipikus dimenzió-attribútum,
-- amely szerint szűrünk és csoportosítunk ("by" szavak: soronként, típusonként).
-- ✔ VÁRT EREDMÉNY: néhány tíz különböző érték oszloponként.

SELECT 'machine_id'         AS attribute, COUNT(DISTINCT machine_id)         AS distinct_values FROM stg.machines
UNION ALL SELECT 'machine_type',        COUNT(DISTINCT machine_type)        FROM stg.machines
UNION ALL SELECT 'manufacturer',        COUNT(DISTINCT manufacturer)        FROM stg.machines
UNION ALL SELECT 'criticality',         COUNT(DISTINCT criticality)         FROM stg.machines
UNION ALL SELECT 'line_id',             COUNT(DISTINCT line_id)             FROM stg.production_lines
UNION ALL SELECT 'area',                COUNT(DISTINCT area)                FROM stg.production_lines
UNION ALL SELECT 'reason_code',         COUNT(DISTINCT reason_code)         FROM stg.downtime_events
UNION ALL SELECT 'product_family',      COUNT(DISTINCT product_family)      FROM stg.products
UNION ALL SELECT 'order status',        COUNT(DISTINCT status)              FROM stg.production_orders;


-- ---------------------------------------------------------------------
-- 3. Hierarchiák felismerése
-- ---------------------------------------------------------------------
-- Egy dimenzión belül gyakran van hierarchia: terület → gyártósor → gép.
-- Ellenőrizzük: minden gyártósor pontosan EGY területhez tartozik?
-- ✔ VÁRT EREDMÉNY: 0 sor (nincs olyan sor, amely több területhez tartozna).

SELECT line_id, COUNT(DISTINCT area) AS areas
FROM stg.production_lines
GROUP BY line_id
HAVING COUNT(DISTINCT area) > 1;

-- Az állásidő-okok hierarchiája: kategória → okkód
-- ✔ VÁRT EREDMÉNY: 8 sor; minden okkódhoz egy kategória és egy leírás.
SELECT category, reason_code, reason_description, COUNT(*) AS events
FROM stg.downtime_events
GROUP BY category, reason_code, reason_description
ORDER BY category, reason_code;


-- ---------------------------------------------------------------------
-- 4. Mérőszámok: additív vagy nem?
-- ---------------------------------------------------------------------
-- Additív:      bármely dimenzió mentén összeadható (darabszám, időtartam)
-- Félig additív: csak bizonyos dimenziók mentén (pl. készletszint: gépek
--               mentén igen, idő mentén NEM – a hétfői + keddi készlet nem
--               "összes készlet")
-- Nem additív:  arányok, százalékok – nem összeadhatók!
--
-- Példa: a selejtarány soronként ÉS összesen.
-- ✔ VÁRT EREDMÉNY: a soronkénti arányok összege (sum_of_pcts) értelmetlen
--   szám; a helyes összesített arány a darabszámokból számolt (correct_total_pct).

WITH per_line AS (
    SELECT
        line_id,
        SUM(scrap_qty)                                     AS scrap,
        SUM(produced_qty)                                  AS produced,
        100.0 * SUM(scrap_qty) / SUM(produced_qty)         AS scrap_pct
    FROM stg.production_orders
    WHERE status = 'Completed'
    GROUP BY line_id
)
SELECT
    ROUND(SUM(scrap_pct), 2)                         AS sum_of_pcts,        -- ROSSZ
    ROUND(AVG(scrap_pct), 4)                         AS avg_of_pcts,        -- csak akkor jó, ha egyforma súlyúak
    ROUND(100.0 * SUM(scrap) / SUM(produced), 4)     AS correct_total_pct   -- JÓ: összeadható részekből
FROM per_line;
-- Itt az átlag (avg_of_pcts) véletlenül közel esik a helyeshez, mert a sorok
-- hasonló mennyiséget gyártanak – de 4 tizedesjegyen már látszik az eltérés.
-- Ha az egyik sor 10-szer annyit gyártana, az átlag nagyot tévedne.
-- Tanulság: a fact táblába az ADDITÍV alkotóelemeket tesszük (scrap_qty,
-- produced_qty), az arányt mindig a lekérdezés végén számoljuk ki.


-- ---------------------------------------------------------------------
-- 5. Melyik időpont? – "szerepjátszó" (role-playing) dátumok
-- ---------------------------------------------------------------------
-- Egy munkalapnak több dátuma is van: létrehozás, kezdés, befejezés.
-- Ugyanaz a dátum-dimenzió több SZEREPBEN kapcsolódik a facthez.
-- ✔ VÁRT EREDMÉNY: néhány munkalap, ahol a három dátum eltér (pl. éjfél
--   körül nyitott vagy több napig tartó munkák).

SELECT wo_id, created_ts::date AS created_date, started_ts::date AS started_date,
       completed_ts::date AS completed_date
FROM stg.maintenance_orders
WHERE created_ts::date <> completed_ts::date
ORDER BY created_ts
LIMIT 10;


-- ---------------------------------------------------------------------
-- 6. Mekkora lesz a modell?
-- ---------------------------------------------------------------------
-- A dimenziók kicsik (tíz–ezer sor), a fact táblák nagyok (ezer–milliárd sor).
-- A dátum-dimenzió: 1 sor / nap → 2025-re 365 sor.
-- ✔ VÁRT EREDMÉNY: a mozgásadatok (fact-jelöltek) nagyságrendekkel nagyobbak.

SELECT 'dim-jelölt: machines' AS candidate, COUNT(*) AS rows FROM stg.machines
UNION ALL SELECT 'dim-jelölt: production_lines', COUNT(*) FROM stg.production_lines
UNION ALL SELECT 'dim-jelölt: products',         COUNT(*) FROM stg.products
UNION ALL SELECT 'dim-jelölt: technicians',      COUNT(*) FROM stg.technicians
UNION ALL SELECT 'dim-jelölt: dátum (2025)',     365
UNION ALL SELECT 'fact-jelölt: downtime_events', COUNT(*) FROM stg.downtime_events
UNION ALL SELECT 'fact-jelölt: production_orders', COUNT(*) FROM stg.production_orders
UNION ALL SELECT 'fact-jelölt: maintenance_orders', COUNT(*) FROM stg.maintenance_orders;


-- =====================================================================
-- FELADATOK  (megoldások: 2.04_dimensional_modeling_solution.sql)
-- =====================================================================
-- 1. Grain: a szenzoradatok (csak Databricksben vannak, itt NE futtasd) grainje
--    "1 sor = 1 gép, 5 perc". Ha a riportokhoz elég ÓRÁS felbontás, mi lenne
--    egy órás összesítő fact tábla grainje, és milyen mérőszámai lennének
--    (átlag/max hőmérséklet, ...)? Melyik additív közülük?
--
-- 2. Profilozás: az állásidő-eseményeknél ellenőrizd, hogy egy esemény
--    mindig egy napon belül marad-e (start_ts és end_ts dátuma azonos).
--    Hány esemény nyúlik át éjfélen? Miért fontos ez a dátum-kulcs
--    kiválasztásánál?
--
-- 3. Mérőszámok osztályozása – additív, félig additív vagy nem additív:
--    a) produced_qty   b) állásidő percben   c) rendelkezésre állás %
--    d) MTBF (óra)     e) a raktári alkatrészkészlet hónap végén
--    f) munkaóra (labor_hours)
--
-- 4. Bus matrix bővítés: a gyár bevezet egy minőségellenőrzési rendszert
--    (minden ellenőrzés: termék, gyártósor, időpont, ellenőr, eredmény
--    OK/NOK, hibakód). Mi lenne az új fact tábla grainje, mely MEGLÉVŐ
--    dimenziókat használhatná újra, és milyen újakat igényelne?
-- =====================================================================
