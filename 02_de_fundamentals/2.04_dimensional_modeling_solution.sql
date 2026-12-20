-- =====================================================================
-- 2.04 lecke – Dimenzionális modellezés – MEGOLDÁSOK
-- =====================================================================


-- 1. Órás szenzor-összesítő fact (elméleti)
--    Grain: 1 sor = 1 gép + 1 óra  (periodikus pillanatkép / periodic snapshot)
--    Mérőszámok:
--      reading_count        – additív (összeadható órák, gépek mentén)
--      sum_temperature_c    – additív "segédoszlop" az átlaghoz
--      avg_temperature_c    – NEM additív (átlagok átlaga torzít!)
--      max_vibration_mm_s   – nem additív összeadással, de MAX-szal
--                             tovább összesíthető (napi max = órás maxok maxa)
--      energy_kwh           – additív (power_kw × idő)
--    Gyakorlati fogás: az átlag helyett tároljuk az összeget és a darabszámot,
--    így bármely szinten helyes átlag számolható: SUM(sum) / SUM(count).


-- 2. Éjfélen átnyúló állásidők
SELECT
    COUNT(*)                                              AS all_events,
    COUNT(*) FILTER (WHERE start_ts::date <> end_ts::date) AS crosses_midnight
FROM stg.downtime_events;
-- 138 esemény (kb. 4%) átnyúlik éjfélen. A dátum-kulcsnál dönteni kell:
--   * a KEZDÉS napjához rendeljük (egyszerű, mi is így tesszük), VAGY
--   * napokra bontjuk az eseményt (pontosabb napi állásidő, de bonyolultabb).
-- A döntést dokumentálni kell – különben két riport eltérő napi számokat ad.


-- 3. Mérőszámok osztályozása
--    a) produced_qty            – additív
--    b) állásidő percben        – additív
--    c) rendelkezésre állás %   – nem additív (arány: tároljuk az alkotóit!)
--    d) MTBF                    – nem additív (átlag: összes működési idő / hibák száma)
--    e) készlet hónap végén     – félig additív (alkatrészek mentén összeadható,
--                                 hónapok mentén NEM – ott az utolsó érték kell)
--    f) labor_hours             – additív


-- 4. Minőségellenőrzés fact
--    Grain: 1 sor = 1 ellenőrzés (tranzakciós fact)
--    Mérőszámok: inspection_count (=1), nok_count (0/1) → a NOK-arány számolható
--    Újrahasznosított (conformed) dimenziók: dim_date, dim_product, dim_line
--    Új dimenziók: dim_inspector (ellenőr), dim_defect (hibakód + leírás + kategória)
--    Az OK/NOK eredmény kis kardinalitású attribútum – lehet a factben
--    (degenerált / jelző oszlop), vagy egy kis "junk" dimenzióban.
--    Mivel a dim_date, dim_product és dim_line közös, a selejt (fact_production)
--    és a NOK ellenőrzések (fact_inspection) egymás mellett elemezhetők –
--    ez a conformed dimenziók értelme.
