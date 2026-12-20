-- =====================================================================
-- 1.02 lecke – Dátumok és időbélyegek
-- Típusok, kinyerés, csonkolás, aritmetika, naptártábla, időzónák
-- Adatbázis: Neon (PostgreSQL), séma: src
-- =====================================================================

SET search_path TO src;


-- ---------------------------------------------------------------------
-- 1. Dátum- és időtípusok
-- ---------------------------------------------------------------------
--   DATE         – csak dátum                        2025-03-15
--   TIMESTAMP    – dátum + idő, időzóna NÉLKÜL        2025-03-15 14:30:00
--   TIMESTAMPTZ  – dátum + idő, időzónával (egy abszolút időpont)
--   INTERVAL     – időtartam                         2 hours 15 mins
--
-- A mi forrásadataink TIMESTAMP típusúak: a gyár helyi ideje, időzóna
-- megjelölés nélkül ("naiv" időbélyeg) – ez MES rendszereknél gyakori.

-- 1a) Az aktuális idő különböző formái
SELECT
    current_date       AS today,          -- DATE
    now()              AS now_tz,         -- TIMESTAMPTZ (a tranzakció kezdete)
    localtimestamp     AS now_local,      -- TIMESTAMP (a session időzónájában)
    current_setting('TimeZone') AS session_tz;

-- 1b) Típuskonverzió (cast): ::tipus vagy CAST(... AS tipus)
SELECT
    '2025-03-15'::date                          AS a_date,
    CAST('2025-03-15 14:30' AS timestamp)       AS a_timestamp,
    '2025-03-15 14:30:59'::timestamp::date      AS ts_to_date,   -- az idő levágódik
    '90 minutes'::interval                      AS an_interval;


-- ---------------------------------------------------------------------
-- 2. Részek kinyerése: EXTRACT
-- ---------------------------------------------------------------------
--   year, quarter, month, day, hour, minute,
--   dow    (hét napja: 0 = vasárnap ... 6 = szombat)
--   isodow (ISO: 1 = hétfő ... 7 = vasárnap)  ← Európában ez a természetes
--   week   (ISO hét sorszáma), doy (az év hányadik napja), epoch (másodpercek 1970 óta)

SELECT
    order_id,
    actual_start_ts,
    EXTRACT(year    FROM actual_start_ts) AS yr,
    EXTRACT(quarter FROM actual_start_ts) AS qtr,
    EXTRACT(month   FROM actual_start_ts) AS mon,
    EXTRACT(week    FROM actual_start_ts) AS iso_week,
    EXTRACT(isodow  FROM actual_start_ts) AS iso_dow,
    EXTRACT(hour    FROM actual_start_ts) AS hr
FROM production_orders
WHERE actual_start_ts IS NOT NULL
LIMIT 5;

-- Melyik órában indul a legtöbb nem tervezett állás?
SELECT
    EXTRACT(hour FROM start_ts) AS hour_of_day,
    COUNT(*)                    AS events
FROM downtime_events
WHERE category = 'Unplanned'
GROUP BY hour_of_day
ORDER BY hour_of_day;


-- ---------------------------------------------------------------------
-- 3. Formázás: to_char
-- ---------------------------------------------------------------------
-- Megjelenítésre való (az eredmény SZÖVEG!). Szűrésre, rendezésre
-- a dátumot magát használd, ne a formázott szöveget.
SELECT
    actual_start_ts,
    to_char(actual_start_ts, 'YYYY-MM-DD')      AS iso_date,
    to_char(actual_start_ts, 'YYYY. MM. DD. HH24:MI') AS hu_style,
    to_char(actual_start_ts, 'YYYY-"W"IW')      AS iso_year_week,
    to_char(actual_start_ts, 'Dy')              AS day_name
FROM production_orders
WHERE actual_start_ts IS NOT NULL
LIMIT 5;


-- ---------------------------------------------------------------------
-- 4. Csonkolás: date_trunc – idősoros riportok alapja
-- ---------------------------------------------------------------------
-- Az időpontot a megadott egység ELEJÉRE vágja: 'hour', 'day', 'week',
-- 'month', 'quarter', 'year'. A 'week' ISO hét: hétfő 00:00.
SELECT
    '2025-03-15 14:37:12'::timestamp                       AS ts,
    date_trunc('hour',  '2025-03-15 14:37:12'::timestamp)  AS to_hour,
    date_trunc('day',   '2025-03-15 14:37:12'::timestamp)  AS to_day,
    date_trunc('week',  '2025-03-15 14:37:12'::timestamp)  AS to_week,
    date_trunc('month', '2025-03-15 14:37:12'::timestamp)  AS to_month;

-- Havi gyártási összesítő – a date_trunc eredménye rendezhető és
-- JOIN-olható marad, a to_char-ral formázott szöveg csak kiírásra kell.
SELECT
    date_trunc('month', actual_start_ts)::date AS month,
    COUNT(*)                                    AS orders,
    SUM(produced_qty)                           AS produced
FROM production_orders
WHERE status = 'Completed'
GROUP BY month
ORDER BY month;


-- ---------------------------------------------------------------------
-- 5. Dátumaritmetika
-- ---------------------------------------------------------------------

-- 5a) Időpont ± intervallum = időpont
SELECT
    '2025-03-15 14:00'::timestamp + INTERVAL '90 minutes' AS plus_90min,
    '2025-03-15'::date + 7                                AS plus_7_days,   -- DATE + egész = nap
    '2025-01-31'::date + INTERVAL '1 month'               AS plus_1_month;  -- figyelj: feb. 28!

-- 5b) Időpont - időpont = INTERVAL;  dátum - dátum = egész (napok)
SELECT
    event_id,
    start_ts,
    end_ts,
    end_ts - start_ts                               AS duration,        -- INTERVAL
    EXTRACT(EPOCH FROM end_ts - start_ts) / 60      AS duration_min,    -- szám, percben
    '2025-12-31'::date - '2025-01-01'::date         AS days_between     -- egész
FROM downtime_events
LIMIT 5;

-- 5c) age(): "emberi" különbség évekkel, hónapokkal
SELECT
    machine_id,
    install_date,
    age('2025-12-31'::date, install_date)                          AS machine_age,
    EXTRACT(year FROM age('2025-12-31'::date, install_date))       AS age_years
FROM machines
ORDER BY install_date
LIMIT 5;

-- 5d) MTTR (Mean Time To Repair) – a karbantartás egyik fő mutatója:
--     hibajavító munkalapok átlagos javítási ideje órában, géptípusonként
SELECT
    m.machine_type,
    COUNT(*)                                                                   AS repairs,
    ROUND(AVG(EXTRACT(EPOCH FROM w.completed_ts - w.started_ts) / 3600), 2)    AS mttr_hours
FROM maintenance_orders AS w
JOIN machines AS m ON m.machine_id = w.machine_id
WHERE w.wo_type = 'Corrective'
  AND w.completed_ts IS NOT NULL
GROUP BY m.machine_type
ORDER BY mttr_hours DESC;


-- ---------------------------------------------------------------------
-- 6. Időintervallumok szűrése – a leggyakoribb hiba
-- ---------------------------------------------------------------------

-- ROSSZ: a BETWEEN mindkét határt tartalmazza, és a '2025-03-31'
-- valójában '2025-03-31 00:00:00' – a március 31-i nap többi része kimarad!
SELECT COUNT(*) AS rossz
FROM downtime_events
WHERE start_ts BETWEEN '2025-03-01' AND '2025-03-31';

-- JÓ: félig nyitott intervallum  [kezdet, következő időszak kezdete)
SELECT COUNT(*) AS jo
FROM downtime_events
WHERE start_ts >= '2025-03-01'
  AND start_ts <  '2025-04-01';

-- Szintén ROSSZ (bár helyes eredményt ad): a ::date konverzió miatt a
-- PostgreSQL nem tud indexet használni a start_ts oszlopon (1.06 lecke).
-- WHERE start_ts::date = '2025-03-15'

-- Átfedés: mely állásidők érintették március 15-ét?
-- Két intervallum akkor fed át, ha  A.kezdet < B.vég  ÉS  A.vég > B.kezdet
SELECT event_id, machine_id, start_ts, end_ts
FROM downtime_events
WHERE start_ts <  '2025-03-16'
  AND end_ts   >  '2025-03-15'
ORDER BY start_ts
LIMIT 10;


-- ---------------------------------------------------------------------
-- 7. Naptártábla: generate_series
-- ---------------------------------------------------------------------
-- Riportoknál gyakori gond: ha egy napon nem történt semmi, az a nap
-- egyszerűen kimarad az eredményből. Megoldás: előbb legyártjuk az összes
-- napot (naptár / "date spine"), és ehhez LEFT JOIN-oljuk az adatokat.

-- 7a) Napok sorozata
SELECT generate_series('2025-02-01'::date, '2025-02-07'::date, INTERVAL '1 day')::date AS day;

-- 7b) Az M001-es gép napi állásideje februárban – a 0-s napokkal együtt
SELECT
    cal.day,
    COUNT(d.event_id) AS events          -- COUNT(oszlop): a párosítatlan napra 0
FROM generate_series('2025-02-01'::date, '2025-02-28'::date, INTERVAL '1 day') AS cal(day)
LEFT JOIN downtime_events AS d
    ON d.machine_id = 'M001'
   AND d.start_ts >= cal.day
   AND d.start_ts <  cal.day + INTERVAL '1 day'
GROUP BY cal.day
ORDER BY cal.day;
-- Figyeld meg: a gépre vonatkozó szűrés az ON-ban van, nem a WHERE-ben.
-- WHERE-ben a NULL-os (esemény nélküli) napokat kiszűrné, és a LEFT JOIN
-- INNER JOIN-ná "romlana".


-- ---------------------------------------------------------------------
-- 8. Időzónák
-- ---------------------------------------------------------------------
-- A Neon szerver UTC-ben fut (lásd 1a: session_tz). Az adataink viszont
-- a gyár helyi idejében (Europe/Budapest) vannak, időzóna nélkül.
--
-- AT TIME ZONE két irányban működik:
--   TIMESTAMP   AT TIME ZONE 'zóna'  → TIMESTAMPTZ  ("ez az idő ebben a zónában értendő")
--   TIMESTAMPTZ AT TIME ZONE 'zóna'  → TIMESTAMP    ("mennyi az idő ebben a zónában?")

SELECT
    actual_start_ts                                                    AS local_naive,
    actual_start_ts AT TIME ZONE 'Europe/Budapest'                     AS as_absolute,
    (actual_start_ts AT TIME ZONE 'Europe/Budapest') AT TIME ZONE 'UTC' AS utc_naive
FROM production_orders
WHERE order_id IN ('PO2025-000001', 'PO2025-001362')   -- egy téli és egy nyári rendelés
ORDER BY actual_start_ts;
-- Az "as_absolute" oszlop egy abszolút időpont; a kijelzése a session
-- időzónájától függ. Neonon (UTC) így látod: 2025-01-01 05:00:00+00.
-- Próbáld ki:  SET TIME ZONE 'Europe/Budapest';  majd futtasd újra!
-- (Visszaállítás:  SET TIME ZONE 'UTC';)
--
-- Télen 1, nyáron 2 óra a különbség UTC-hez képest (téli/nyári időszámítás).
-- Ezért tárolják az adattárházak jellemzően UTC-ben az időt, és csak
-- megjelenítéskor váltanak helyi időre. Erre a 2. és 3. modulban visszatérünk.


-- =====================================================================
-- FELADATOK  (megoldások: 1.02_dates_timestamps_solution.sql)
-- =====================================================================
-- 1. Negyedévenként (pl. 2025-Q1) hány gyártási rendelés teljesült
--    (Completed), és mennyi volt a selejtarány (%)?
--
-- 2. A hét melyik napján (hétfő = 1 … vasárnap = 7) volt a legtöbb
--    nem tervezett állásidő ÓRÁBAN? Írd ki a nap rövid nevét is (to_char).
--
-- 3. Gépenként mennyi volt a 2025-ös összes állásidő órában, és ez az
--    év hány százaléka? (Egy év = 365 * 24 óra.) A 5 legrosszabb gép kell.
--
-- 4. Készíts havi naptárat 2025-re (generate_series, havi lépés), és
--    mellé a hónapban létrehozott megelőző (Preventive) munkalapok számát.
--
-- 5. Mely karbantartási munkalapoknál telt el 1 óránál több a
--    létrehozás (created_ts) és a munka megkezdése (started_ts) között
--    a hibajavító (Corrective) munkalapok közül? Hány ilyen van?
--
-- 6. Mennyi volt az átlagos átállási idő (changeover) percben soronként?
--    Az átállás = egy rendelés vége és ugyanazon a soron a KÖVETKEZŐ
--    rendelés kezdete közti idő.  Ez nehéz – a megoldás a window
--    function-ök (1.05 lecke) előzetese. Próbáld meg, de nem baj, ha nem megy!
-- =====================================================================
