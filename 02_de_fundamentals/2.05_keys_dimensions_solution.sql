-- =====================================================================
-- 2.05 lecke – Kulcsok és dimenziók – MEGOLDÁSOK
-- =====================================================================


-- 1. Munkanapok havonta
SELECT year_month, month_name_hu,
       COUNT(*) FILTER (WHERE is_working_day) AS working_days
FROM dwh.dim_date
WHERE date_key > 0
GROUP BY year_month, month_name_hu
ORDER BY year_month;
-- Ugyanez dátumfüggvényekkel sokkal hosszabb lenne, és az ünnepnapokat
-- egyáltalán nem tudná – ezért éri meg a dátum-dimenzió.
-- A legkevesebb munkanap 20: február, április (Nagypéntek + Húsvéthétfő),
-- június (Pünkösdhétfő), augusztus és november. A legtöbb július: 23.


-- 2. Kulcs-stabilitás
--    a) Előtte:
SELECT product_key, product_id, _updated_at FROM dwh.dim_product ORDER BY product_key;
--    b) Futtasd újra a lecke 3. részét (BEGIN ... COMMIT).
--    c) Utána ugyanez a lekérdezés: a product_key-ek ugyanazok, csak az
--       _updated_at lett újabb. Az upsert nem osztott új kulcsot.
--    (Ha a dimenziót DROP + CREATE-tel töltenénk, az IDENTITY újraindulna,
--     és egy átrendezett forrásnál a kulcsok "elcsúszhatnának" – a fact
--     táblák hivatkozásai rossz termékre mutatnának!)


-- 3. Új termék
--    ▶ A BEGIN-től a COMMIT-ig egyben:
BEGIN;
INSERT INTO stg.products (product_id, product_name, product_family, std_cycle_time_sec, _loaded_at, _source)
VALUES ('P013', 'Gateway Module', 'ECU', 90, now(), 'ERP');

INSERT INTO dwh.dim_product (product_id, product_name, product_family, std_cycle_time_sec)
SELECT product_id, product_name, product_family, std_cycle_time_sec
FROM stg.products
ON CONFLICT (product_id) DO UPDATE
SET product_name = EXCLUDED.product_name, product_family = EXCLUDED.product_family,
    std_cycle_time_sec = EXCLUDED.std_cycle_time_sec, _updated_at = now();
COMMIT;

SELECT product_key, product_id, product_name FROM dwh.dim_product WHERE product_id = 'P013';
-- Új kulcsot kapott – de valószínűleg NEM 13-at, hanem nagyobbat (nálam 50)!
-- Ok: az INSERT ... ON CONFLICT minden sorhoz előre "lefoglal" egy számot
-- az IDENTITY-ből, akkor is, ha végül UPDATE lesz belőle. Minden újrafuttatás
-- 12 számot "eléget". Ugyanígy elvész a szám, ha egy beszúrás visszagörget.
-- Ez NEM hiba: a surrogate key-nek nem kell folytonosnak lennie –
-- egyetlen dolga, hogy egyedi és stabil legyen.

-- Takarítás (egyben):
BEGIN;
DELETE FROM dwh.dim_product WHERE product_id = 'P013';
DELETE FROM stg.products    WHERE product_id = 'P013';
COMMIT;


-- 4. SCD 1: felülírás
BEGIN;
UPDATE stg.production_lines SET line_name = 'Final Assembly A' WHERE line_id = 'L04';

INSERT INTO dwh.dim_line (line_id, line_name, area)
SELECT line_id, line_name, area FROM stg.production_lines
ON CONFLICT (line_id) DO UPDATE
SET line_name = EXCLUDED.line_name, area = EXCLUDED.area, _updated_at = now();
COMMIT;

SELECT line_key, line_id, line_name, _updated_at FROM dwh.dim_line WHERE line_id = 'L04';
-- A régi név ("Final Assembly") ELVESZETT – a sor felülíródott, a kulcs
-- ugyanaz maradt. Minden korábbi fact sor mostantól az új néven jelenik
-- meg a riportokban. Néha ez a cél (elírás javítása), néha nem (átszervezés
-- – ott a történet is kell → SCD 2, következő lecke).

-- Visszaállítás (egyben):
BEGIN;
UPDATE stg.production_lines SET line_name = 'Final Assembly' WHERE line_id = 'L04';

INSERT INTO dwh.dim_line (line_id, line_name, area)
SELECT line_id, line_name, area FROM stg.production_lines
ON CONFLICT (line_id) DO UPDATE
SET line_name = EXCLUDED.line_name, area = EXCLUDED.area, _updated_at = now();
COMMIT;


-- 5. Natural vs surrogate key az ERP-cserénél
--    Natural key-re hivatkozó factek esetén:
--      * a régi factek 'P001'-re, az újak 'PRD-0001'-re mutatnának – ugyanaz a
--        termék két "különböző" termékként jelenne meg minden riportban,
--      * az összes régi fact sort át kellene írni (milliók!), vagy a riportokban
--        mindenhol leképezést kellene írni.
--    Surrogate key-re hivatkozó factek esetén:
--      * csak a DIMENZIÓT kell kezelni: a product_key = 1 sor product_id-ja
--        'PRD-0001' lesz (vagy kap egy legacy_product_id oszlopot a régi kóddal),
--      * a fact táblák érintetlenek maradnak – a product_key nem változik.
--    Ez a surrogate key egyik fő értelme: elszigeteli az adattárházat a
--    forrásrendszerek változásaitól.
