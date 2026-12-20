-- =====================================================================
-- 1.05 lecke – Window function-ök – MEGOLDÁSOK
-- =====================================================================

SET search_path TO src;


-- 1. Soronként a TOP 3 termék gyártott mennyiség szerint
WITH product_totals AS (
    SELECT line_id, product_id, SUM(produced_qty) AS produced
    FROM production_orders
    WHERE status = 'Completed'
    GROUP BY line_id, product_id
),
ranked AS (
    SELECT
        *,
        DENSE_RANK() OVER (PARTITION BY line_id ORDER BY produced DESC) AS rnk
    FROM product_totals
)
SELECT line_id, rnk, product_id, produced
FROM ranked
WHERE rnk <= 3
ORDER BY line_id, rnk;


-- 2. MTBF gépenként (órában)
WITH failures AS (
    SELECT
        machine_id,
        start_ts,
        LAG(start_ts) OVER (PARTITION BY machine_id ORDER BY start_ts) AS prev_start_ts
    FROM downtime_events
    WHERE reason_code IN ('MF', 'EF')
)
SELECT
    machine_id,
    COUNT(*) + 1                                                          AS failures,
    ROUND(AVG(EXTRACT(EPOCH FROM start_ts - prev_start_ts)) / 3600, 1)    AS mtbf_hours
FROM failures
WHERE prev_start_ts IS NOT NULL
GROUP BY machine_id
ORDER BY mtbf_hours;
-- A "COUNT(*) + 1": n hibához n-1 köz tartozik (az első hibának nincs előzője).
-- Szakmai megjegyzés: a pontos MTBF a hibák közötti MŰKÖDÉSI időt méri
-- (előző hiba VÉGE → következő KEZDETE); itt az egyszerűség kedvéért a
-- kezdetek közötti időt vettük.


-- 3. Hányadik javítás és mennyi idő telt el az előző óta
SELECT
    wo_id,
    machine_id,
    created_ts,
    ROW_NUMBER() OVER w                                                   AS repair_no,
    ROUND(EXTRACT(EPOCH FROM created_ts - LAG(created_ts) OVER w) / 86400, 1) AS days_since_prev
FROM maintenance_orders
WHERE wo_type = 'Corrective'
WINDOW w AS (PARTITION BY machine_id ORDER BY created_ts)
ORDER BY machine_id, created_ts
LIMIT 20;


-- 4. Havi és kumulált selejt, valamint az éves részarány soronként
WITH monthly AS (
    SELECT
        line_id,
        date_trunc('month', actual_start_ts)::date AS month,
        SUM(scrap_qty)                             AS scrap
    FROM production_orders
    WHERE status = 'Completed'
    GROUP BY line_id, month
)
SELECT
    line_id,
    month,
    scrap,
    SUM(scrap) OVER (PARTITION BY line_id ORDER BY month
                     ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW)        AS cumulative_scrap,
    ROUND(100.0 * scrap / SUM(scrap) OVER (PARTITION BY line_id), 1)          AS pct_of_year
FROM monthly
ORDER BY line_id, month;


-- 5. Munkaórák 3 tételes mozgóátlaga technikusonként
WITH moving AS (
    SELECT
        technician_id,
        wo_id,
        created_ts,
        labor_hours,
        ROUND(AVG(labor_hours) OVER (
            PARTITION BY technician_id
            ORDER BY created_ts
            ROWS BETWEEN 2 PRECEDING AND CURRENT ROW
        ), 2) AS moving_avg_3
    FROM maintenance_orders
)
SELECT *
FROM moving
WHERE technician_id = 'T03'
ORDER BY created_ts
LIMIT 10;
-- Fontos: a szűrést (T03) a CTE-n KÍVÜL végezzük. Ha a WHERE a window
-- function-nel egy szinten lenne, ugyanazt kapnánk – mert a partíció úgyis
-- technikusonkénti. De ha pl. dátumra szűrnénk belül, az első sorok
-- mozgóátlagából hiányoznának a korábbi (kiszűrt) munkalapok!


-- 6. Deduplikálás – gépenként a legfrissebb sor
WITH dirty(machine_id, manufacturer, updated_at) AS (
    VALUES
        ('M001', 'ASM',         DATE '2025-01-01'),
        ('M001', 'ASM Pacific', DATE '2025-06-01'),
        ('M002', 'Fuji',        DATE '2025-02-01'),
        ('M003', 'Yamaha',      DATE '2025-01-15'),
        ('M003', 'Yamaha',      DATE '2025-01-15')
),
ranked AS (
    SELECT
        *,
        ROW_NUMBER() OVER (PARTITION BY machine_id ORDER BY updated_at DESC) AS rn
    FROM dirty
)
SELECT machine_id, manufacturer, updated_at
FROM ranked
WHERE rn = 1
ORDER BY machine_id;
-- Az M003-nál a két sor teljesen azonos, így mindegy, melyik kapja az 1-es
-- sorszámot – az eredmény ugyanaz. Ha viszont a sorok eltérnének, de az
-- updated_at azonos lenne, a ROW_NUMBER ÖNKÉNYESEN választana (futásonként
-- akár mást!). Ezért az ORDER BY-t érdemes egy egyedi oszloppal kiegészíteni
-- (pl. ORDER BY updated_at DESC, load_id DESC), hogy determinisztikus legyen.
