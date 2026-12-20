-- =====================================================================
-- 1.02 lecke – Dátumok és időbélyegek – MEGOLDÁSOK
-- =====================================================================

SET search_path TO src;


-- 1. Negyedéves rendelésszám és selejtarány
SELECT
    to_char(date_trunc('quarter', actual_start_ts), 'YYYY-"Q"Q')          AS quarter,
    COUNT(*)                                                             AS orders,
    ROUND(100.0 * SUM(scrap_qty) / NULLIF(SUM(produced_qty), 0), 2)      AS scrap_pct
FROM production_orders
WHERE status = 'Completed'
GROUP BY quarter
ORDER BY quarter;
-- Itt rendezhetünk a szövegre is, mert a 'YYYY-"Q"Q' formátum ábécérendben
-- is időrendben van. Általános esetben a date_trunc értékével rendezz.


-- 2. Nem tervezett állásidő órában a hét napjai szerint
SELECT
    EXTRACT(isodow FROM start_ts)                                AS iso_dow,
    to_char(start_ts, 'Dy')                                      AS day_name,
    ROUND(SUM(EXTRACT(EPOCH FROM end_ts - start_ts)) / 3600, 1)  AS downtime_hours
FROM downtime_events
WHERE category = 'Unplanned'
GROUP BY iso_dow, day_name
ORDER BY downtime_hours DESC;
-- A generált adatokban a hét napjai között nincs valódi különbség,
-- az eltérések véletlenszerűek. Egy valódi gyárban itt jönnének elő
-- például a hétvégi gyengébb lefedettség hatásai.


-- 3. Az 5 legtöbb állásidős gép, órában és az év százalékában
SELECT
    machine_id,
    ROUND(SUM(EXTRACT(EPOCH FROM end_ts - start_ts)) / 3600, 1)                       AS downtime_hours,
    ROUND(100.0 * SUM(EXTRACT(EPOCH FROM end_ts - start_ts)) / 3600 / (365 * 24), 2) AS pct_of_year
FROM downtime_events
WHERE start_ts >= '2025-01-01' AND start_ts < '2026-01-01'
GROUP BY machine_id
ORDER BY downtime_hours DESC
LIMIT 5;


-- 4. Havi naptár és a megelőző munkalapok száma
SELECT
    cal.month::date      AS month,
    COUNT(w.wo_id)       AS preventive_orders
FROM generate_series('2025-01-01'::date, '2025-12-01'::date, INTERVAL '1 month') AS cal(month)
LEFT JOIN maintenance_orders AS w
    ON w.wo_type = 'Preventive'
   AND w.created_ts >= cal.month
   AND w.created_ts <  cal.month + INTERVAL '1 month'
GROUP BY cal.month
ORDER BY cal.month;
-- Minden hónapban 25 – havonta minden gépen egy megelőző karbantartás.


-- 5. Hibajavító munkalapok, ahol >1 óra telt el a létrehozás és a kezdés között
SELECT COUNT(*) AS slow_response
FROM maintenance_orders
WHERE wo_type = 'Corrective'
  AND started_ts - created_ts > INTERVAL '1 hour';
-- 0: a generátor 5–30 perc reakcióidővel dolgozik. Próbáld ki
-- INTERVAL '20 minutes'-zel is – így már lesznek találatok.
-- Figyeld meg: INTERVAL-t közvetlenül összehasonlíthatunk INTERVAL-lal.


-- 6. Átlagos átállási idő soronként (előzetes: window function, 1.05 lecke)
--    A LAG() az "előző sort" adja vissza a megadott rendezés szerint,
--    soronként (PARTITION BY line_id) külön-külön.
WITH ordered AS (
    SELECT
        line_id,
        actual_start_ts,
        LAG(actual_end_ts) OVER (PARTITION BY line_id ORDER BY actual_start_ts) AS prev_end_ts
    FROM production_orders
    WHERE status = 'Completed'
)
SELECT
    line_id,
    ROUND(AVG(EXTRACT(EPOCH FROM actual_start_ts - prev_end_ts) / 60), 1) AS avg_changeover_min
FROM ordered
WHERE prev_end_ts IS NOT NULL
GROUP BY line_id
ORDER BY line_id;
-- 60–73 perc soronként. A generátor 15–90 perces átállással dolgozik
-- (átlag ~52,5 perc), de a törölt (Cancelled) rendelések kiszűrése
-- "lyukakat" hagy: ahol egy rendelés elmaradt, ott az előző és a következő
-- között a törölt rendelés tervezett ideje is benne van. Ez a valós
-- adatoknál is tipikus csapda – mindig gondold végig, mit mér a mutató!
