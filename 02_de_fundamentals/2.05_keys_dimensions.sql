-- =====================================================================
-- 2.05 lecke – Kulcsok és dimenziók
-- Natural vs surrogate key, IDENTITY, "ismeretlen" tag (-1),
-- dim_date (magyar munkarenddel), dim_line, dim_product, dim_reason,
-- dim_technician – stabil kulcsokkal, upsert (INSERT ... ON CONFLICT) betöltéssel
-- Adatbázis: Neon (PostgreSQL), forrás: stg séma → cél: dwh séma
-- =====================================================================
--
-- Ha a leckét elölről akarod kezdeni (minden dwh dimenziót törölni):
--   DROP TABLE IF EXISTS dwh.dim_date, dwh.dim_line, dwh.dim_product,
--                        dwh.dim_reason, dwh.dim_technician CASCADE;


-- ---------------------------------------------------------------------
-- 1. dim_date – a dátum-dimenzió
-- ---------------------------------------------------------------------
-- A dátum-dimenzió kulcsa kivételesen "beszédes" (smart key): YYYYMMDD
-- egész szám, pl. 20250315. Ez stabil (egy nap kulcsa sosem változik),
-- olvasható, és a fact táblák particionálásánál is hasznos.
--
-- A 2025-ös magyar munkarend (11/2024. NGM rendelet és a munkaszüneti napok):
--   ünnepnapok, áthelyezett pihenőnapok és szombati munkanapok.
--
-- ▶ FUTTATÁS: jelöld ki a BEGIN-től a COMMIT-ig, és futtasd EGYBEN.
-- ✔ VÁRT EREDMÉNY: "COMMIT"; az első futtatáskor a NOTICE/WARNING normális.

BEGIN;

DROP TABLE IF EXISTS dwh.dim_date CASCADE;   -- a dátum-dimenzió kulcsai stabilak, nyugodtan újraépíthető

CREATE TABLE dwh.dim_date (
    date_key        INTEGER      PRIMARY KEY,      -- YYYYMMDD
    full_date       DATE         UNIQUE,
    year            SMALLINT,
    quarter         SMALLINT,
    year_quarter    CHAR(7),                       -- 2025-Q1
    month           SMALLINT,
    month_name_hu   VARCHAR(12),
    year_month      CHAR(7),                       -- 2025-03
    iso_week        SMALLINT,
    day_of_month    SMALLINT,
    iso_day_of_week SMALLINT,                      -- 1 = hétfő ... 7 = vasárnap
    day_name_hu     VARCHAR(10),
    is_weekend      BOOLEAN,
    day_type        VARCHAR(25),                   -- Munkanap / Hétvége / Ünnepnap / Pihenőnap / Áthelyezett munkanap
    is_working_day  BOOLEAN,
    holiday_name    VARCHAR(40)
);

WITH calendar AS (
    SELECT d::date AS full_date
    FROM generate_series('2025-01-01'::date, '2025-12-31'::date, INTERVAL '1 day') AS g(d)
),
special_days(special_date, kind, name) AS (
    VALUES
        (DATE '2025-01-01', 'Ünnepnap',             'Újév'),
        (DATE '2025-03-15', 'Ünnepnap',             'Nemzeti ünnep'),
        (DATE '2025-04-18', 'Ünnepnap',             'Nagypéntek'),
        (DATE '2025-04-20', 'Ünnepnap',             'Húsvétvasárnap'),
        (DATE '2025-04-21', 'Ünnepnap',             'Húsvéthétfő'),
        (DATE '2025-05-01', 'Ünnepnap',             'A munka ünnepe'),
        (DATE '2025-05-02', 'Pihenőnap',            'Áthelyezett pihenőnap'),
        (DATE '2025-05-17', 'Áthelyezett munkanap', 'Ledolgozós szombat'),
        (DATE '2025-06-08', 'Ünnepnap',             'Pünkösdvasárnap'),
        (DATE '2025-06-09', 'Ünnepnap',             'Pünkösdhétfő'),
        (DATE '2025-08-20', 'Ünnepnap',             'Államalapítás ünnepe'),
        (DATE '2025-10-18', 'Áthelyezett munkanap', 'Ledolgozós szombat'),
        (DATE '2025-10-23', 'Ünnepnap',             'Nemzeti ünnep'),
        (DATE '2025-10-24', 'Pihenőnap',            'Áthelyezett pihenőnap'),
        (DATE '2025-11-01', 'Ünnepnap',             'Mindenszentek'),
        (DATE '2025-12-13', 'Áthelyezett munkanap', 'Ledolgozós szombat'),
        (DATE '2025-12-24', 'Pihenőnap',            'Áthelyezett pihenőnap (Szenteste)'),
        (DATE '2025-12-25', 'Ünnepnap',             'Karácsony'),
        (DATE '2025-12-26', 'Ünnepnap',             'Karácsony')
)
INSERT INTO dwh.dim_date
SELECT
    to_char(c.full_date, 'YYYYMMDD')::int                                   AS date_key,
    c.full_date,
    EXTRACT(year    FROM c.full_date)                                       AS year,
    EXTRACT(quarter FROM c.full_date)                                       AS quarter,
    to_char(c.full_date, 'YYYY-"Q"Q')                                       AS year_quarter,
    EXTRACT(month   FROM c.full_date)                                       AS month,
    (ARRAY['január','február','március','április','május','június','július',
           'augusztus','szeptember','október','november','december'])
        [EXTRACT(month FROM c.full_date)]                                   AS month_name_hu,
    to_char(c.full_date, 'YYYY-MM')                                         AS year_month,
    EXTRACT(week    FROM c.full_date)                                       AS iso_week,
    EXTRACT(day     FROM c.full_date)                                       AS day_of_month,
    EXTRACT(isodow  FROM c.full_date)                                       AS iso_day_of_week,
    (ARRAY['hétfő','kedd','szerda','csütörtök','péntek','szombat','vasárnap'])
        [EXTRACT(isodow FROM c.full_date)]                                  AS day_name_hu,
    EXTRACT(isodow FROM c.full_date) IN (6, 7)                              AS is_weekend,
    COALESCE(s.kind,
             CASE WHEN EXTRACT(isodow FROM c.full_date) IN (6, 7)
                  THEN 'Hétvége' ELSE 'Munkanap' END)                       AS day_type,
    COALESCE(s.kind,
             CASE WHEN EXTRACT(isodow FROM c.full_date) IN (6, 7)
                  THEN 'Hétvége' ELSE 'Munkanap' END)
        IN ('Munkanap', 'Áthelyezett munkanap')                             AS is_working_day,
    s.name                                                                  AS holiday_name
FROM calendar AS c
LEFT JOIN special_days AS s ON s.special_date = c.full_date;

-- Az "ismeretlen dátum" tag: ha egy fact sorban hiányzik a dátum
-- (pl. még be nem fejezett munkalap), NULL helyett erre mutat.
INSERT INTO dwh.dim_date (date_key, day_type, is_working_day, holiday_name)
VALUES (-1, 'Ismeretlen', NULL, NULL);

COMMIT;

-- Ellenőrzés
-- ✔ VÁRT EREDMÉNY: 366 sor (365 nap + az ismeretlen tag); típusonként:
--   Munkanap 249, Hétvége 97, Ünnepnap 13, Áthelyezett munkanap 3, Pihenőnap 3,
--   Ismeretlen 1  →  munkanapok összesen: 249 + 3 = 252.
SELECT day_type, COUNT(*) AS days
FROM dwh.dim_date
GROUP BY day_type
ORDER BY days DESC;

-- Egy hét a dimenzióból
SELECT date_key, full_date, day_name_hu, iso_week, day_type, is_working_day, holiday_name
FROM dwh.dim_date
WHERE full_date BETWEEN '2025-10-20' AND '2025-10-26'
ORDER BY full_date;


-- ---------------------------------------------------------------------
-- 2. A többi dimenzió: tábla létrehozása (egyszer)
-- ---------------------------------------------------------------------
-- Surrogate key: GENERATED ALWAYS AS IDENTITY – a PostgreSQL maga oszt
-- egyre növekvő egész számot. A natural key (pl. line_id) UNIQUE marad:
-- ez alapján keressük meg a betöltéskor, hogy egy sor létezik-e már.
--
-- A táblákat CREATE TABLE IF NOT EXISTS-szel hozzuk létre, és NEM dobjuk el
-- minden betöltéskor: a surrogate key-eknek STABILNAK kell maradniuk, mert
-- a fact táblák ezekre hivatkoznak!
--
-- ▶ FUTTATÁS: jelöld ki a BEGIN-től a COMMIT-ig, és futtasd EGYBEN.

BEGIN;

CREATE TABLE IF NOT EXISTS dwh.dim_line (
    line_key     INTEGER GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    line_id      VARCHAR(10) NOT NULL UNIQUE,         -- natural key
    line_name    VARCHAR(50) NOT NULL,
    area         VARCHAR(20) NOT NULL,
    _updated_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS dwh.dim_product (
    product_key         INTEGER GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    product_id          VARCHAR(10) NOT NULL UNIQUE,
    product_name        VARCHAR(60) NOT NULL,
    product_family      VARCHAR(20) NOT NULL,
    std_cycle_time_sec  INTEGER,
    _updated_at         TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS dwh.dim_reason (
    reason_key          INTEGER GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    reason_code         VARCHAR(5)  NOT NULL UNIQUE,
    reason_description  VARCHAR(60) NOT NULL,
    category            VARCHAR(20) NOT NULL,
    _updated_at         TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS dwh.dim_technician (
    technician_key   INTEGER GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    technician_id    VARCHAR(10) NOT NULL UNIQUE,
    technician_name  VARCHAR(60) NOT NULL,
    shift            CHAR(1),
    skill            VARCHAR(20),
    _updated_at      TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- "Ismeretlen" tagok (-1). Az IDENTITY oszlopba kézzel csak az
-- OVERRIDING SYSTEM VALUE kulcsszóval írhatunk. ON CONFLICT DO NOTHING:
-- újrafuttatáskor nem próbálja meg újra beszúrni.
INSERT INTO dwh.dim_line (line_key, line_id, line_name, area)
OVERRIDING SYSTEM VALUE VALUES (-1, 'N/A', 'Ismeretlen', 'Ismeretlen')
ON CONFLICT DO NOTHING;

INSERT INTO dwh.dim_product (product_key, product_id, product_name, product_family)
OVERRIDING SYSTEM VALUE VALUES (-1, 'N/A', 'Ismeretlen', 'Ismeretlen')
ON CONFLICT DO NOTHING;

INSERT INTO dwh.dim_reason (reason_key, reason_code, reason_description, category)
OVERRIDING SYSTEM VALUE VALUES (-1, 'N/A', 'Nincs / ismeretlen ok', 'Ismeretlen')
ON CONFLICT DO NOTHING;

INSERT INTO dwh.dim_technician (technician_key, technician_id, technician_name)
OVERRIDING SYSTEM VALUE VALUES (-1, 'N/A', 'Ismeretlen')
ON CONFLICT DO NOTHING;

COMMIT;


-- ---------------------------------------------------------------------
-- 3. A dimenziók betöltése: upsert (INSERT ... ON CONFLICT ... DO UPDATE)
-- ---------------------------------------------------------------------
-- Logika soronként:
--   * ha a natural key még NINCS a dimenzióban → új sor, ÚJ surrogate key-jel
--   * ha MÁR VAN → frissítjük az attribútumokat, a surrogate key MARAD
-- Ez az "SCD 1" (felülírás) – a 2.06 leckében részletesen.
--
-- ▶ FUTTATÁS: jelöld ki a BEGIN-től a COMMIT-ig, és futtasd EGYBEN.
-- ✔ VÁRT EREDMÉNY: "COMMIT". Akárhányszor futtatod, a kulcsok nem változnak.

BEGIN;

INSERT INTO dwh.dim_line (line_id, line_name, area)
SELECT line_id, line_name, area
FROM stg.production_lines
ORDER BY line_id
ON CONFLICT (line_id) DO UPDATE
SET line_name   = EXCLUDED.line_name,          -- EXCLUDED = a beszúrni próbált új sor
    area        = EXCLUDED.area,
    _updated_at = now();

INSERT INTO dwh.dim_product (product_id, product_name, product_family, std_cycle_time_sec)
SELECT product_id, product_name, product_family, std_cycle_time_sec
FROM stg.products
ORDER BY product_id
ON CONFLICT (product_id) DO UPDATE
SET product_name       = EXCLUDED.product_name,
    product_family     = EXCLUDED.product_family,
    std_cycle_time_sec = EXCLUDED.std_cycle_time_sec,
    _updated_at        = now();

-- Az okkódoknak nincs saját forrástáblája: a mozgásadatokból vezetjük le
INSERT INTO dwh.dim_reason (reason_code, reason_description, category)
SELECT DISTINCT reason_code, reason_description, category
FROM stg.downtime_events
ORDER BY reason_code
ON CONFLICT (reason_code) DO UPDATE
SET reason_description = EXCLUDED.reason_description,
    category           = EXCLUDED.category,
    _updated_at        = now();

INSERT INTO dwh.dim_technician (technician_id, technician_name, shift, skill)
SELECT technician_id, technician_name, shift, skill
FROM stg.technicians
ORDER BY technician_id
ON CONFLICT (technician_id) DO UPDATE
SET technician_name = EXCLUDED.technician_name,
    shift           = EXCLUDED.shift,
    skill           = EXCLUDED.skill,
    _updated_at     = now();

COMMIT;


-- ---------------------------------------------------------------------
-- 4. Ellenőrzés
-- ---------------------------------------------------------------------
-- ✔ VÁRT EREDMÉNY: dim_line 6, dim_product 13, dim_reason 9, dim_technician 13
--   sor (a forrás + 1 "ismeretlen" tag mindegyikben).
SELECT 'dim_line'       AS dimension, COUNT(*) AS rows FROM dwh.dim_line
UNION ALL SELECT 'dim_product',    COUNT(*) FROM dwh.dim_product
UNION ALL SELECT 'dim_reason',     COUNT(*) FROM dwh.dim_reason
UNION ALL SELECT 'dim_technician', COUNT(*) FROM dwh.dim_technician
UNION ALL SELECT 'dim_date',       COUNT(*) FROM dwh.dim_date;

-- A surrogate és a natural key egymás mellett
-- ✔ VÁRT EREDMÉNY: -1 (Ismeretlen), majd 1..5 az L01..L05 sorokhoz.
SELECT line_key, line_id, line_name, area
FROM dwh.dim_line
ORDER BY line_key;

-- Megszorítások a dwh rétegben (a stagingtől eltérően itt VANNAK)
SELECT conrelid::regclass AS table_name, conname, contype
FROM pg_constraint
WHERE connamespace = 'dwh'::regnamespace
ORDER BY table_name, contype;


-- =====================================================================
-- FELADATOK  (megoldások: 2.05_keys_dimensions_solution.sql)
-- =====================================================================
-- 1. A dim_date segítségével: hány munkanap volt 2025-ben havonta?
--    Melyik hónapban volt a legkevesebb?
--
-- 2. Kulcs-stabilitás: jegyezd fel a dim_product kulcsait (product_key,
--    product_id), futtasd le újra a 3. részt, és ellenőrizd, hogy a kulcsok
--    változatlanok-e. Mi változott? (Tipp: _updated_at)
--
-- 3. Új termék érkezik: szúrj be a stg.products-ba egy új terméket
--    ('P013', 'Gateway Module', 'ECU', 90), futtasd újra a 3. részt, és
--    nézd meg, milyen product_key-t kapott. Utána takaríts: töröld a
--    P013-at a stagingből ÉS a dimenzióból.
--
-- 4. SCD 1 a gyakorlatban: módosítsd a stg.production_lines-ban az L04
--    nevét 'Final Assembly A'-ra, futtasd a 3. részt, és nézd meg a
--    dim_line-t. Mi történt a régi névvel? Utána állítsd vissza
--    (a staging újratöltése a 2.03 leckéből, vagy UPDATE vissza + 3. rész).
--
-- 5. Gondolkodtató: az ERP-t lecserélik, és az új rendszerben a termékek
--    azonosítója 'P001' helyett 'PRD-0001' lesz. Mi történne, ha a fact
--    táblák a product_id-ra (natural key) hivatkoznának, és mi történik
--    így, hogy a product_key-re hivatkoznak?
-- =====================================================================
