-- =====================================================================
-- 2.02 lecke – 1. rész: Data Warehouse – "schema-on-write"
-- A klasszikus adattárház a sémát ÍRÁSKOR kényszeríti ki:
-- ami nem felel meg, be sem kerül.
-- Adatbázis: Neon (PostgreSQL), séma: src
-- =====================================================================

-- Ebben a fájlban a táblákat teljes névvel (src.downtime_events) írjuk:
-- a ROLLBACK a "SET search_path" beállítást is visszavonná, ha az
-- ugyanabban a tranzakcióban futott.

-- FONTOS: az 1–4. lépés SZÁNDÉKOSAN hibát dob. Ha a VS Code bővítmény a
-- kapcsolatot tranzakcióban tartja, egy hiba után "beragad" a tranzakció
-- ("current transaction is aborted"). Ezért minden hibás utasítás után
-- futtasd a mellette lévő ROLLBACK;-et is (jelöld ki a kettőt együtt).


-- 1. Rossz típus: elutasítva
INSERT INTO src.downtime_events (event_id, machine_id, start_ts, end_ts, reason_code, category)
VALUES (90001, 'M001', 'tegnap délután', '2025-12-31 11:00', 'MF', 'Unplanned');
-- ERROR: invalid input syntax for type timestamp: "tegnap délután"
ROLLBACK;


-- 2. Hiányzó kötelező érték (NOT NULL): elutasítva
INSERT INTO src.downtime_events (event_id, machine_id, start_ts, reason_code, category)
VALUES (90002, 'M001', '2025-12-31 10:00', 'MF', NULL);
-- ERROR: null value in column "category" violates not-null constraint
ROLLBACK;


-- 3. Nem létező gép (FOREIGN KEY): elutasítva
INSERT INTO src.downtime_events (event_id, machine_id, start_ts, reason_code, category)
VALUES (90003, 'M999', '2025-12-31 10:00', 'MF', 'Unplanned');
-- ERROR: violates foreign key constraint
ROLLBACK;


-- 4. Új, ismeretlen oszlop (a forrásrendszer bővült): elutasítva
INSERT INTO src.downtime_events (event_id, machine_id, start_ts, reason_code, category, operator_id)
VALUES (90004, 'M001', '2025-12-31 10:00', 'MF', 'Unplanned', 'OP17');
-- ERROR: column "operator_id" of relation "downtime_events" does not exist
ROLLBACK;


-- 5. A sémát előbb módosítani kell (ALTER TABLE) – ez tervezett,
--    ellenőrzött lépés. Itt egy tranzakcióban kipróbáljuk, majd visszavonjuk.
BEGIN;

ALTER TABLE src.downtime_events ADD COLUMN operator_id VARCHAR(10);

INSERT INTO src.downtime_events (event_id, machine_id, start_ts, end_ts, reason_code, category, operator_id)
VALUES (90004, 'M001', '2025-12-31 10:00', '2025-12-31 10:30', 'MF', 'Unplanned', 'OP17');

SELECT event_id, machine_id, operator_id FROM src.downtime_events WHERE event_id = 90004;

ROLLBACK;   -- az oszlop ÉS a sor is visszavonva (PostgreSQL-ben a DDL is tranzakciós!)

SELECT column_name
FROM information_schema.columns
WHERE table_schema = 'src' AND table_name = 'downtime_events'
ORDER BY ordinal_position;   -- operator_id nincs a listában


-- Tanulság:
--   + Ami bekerül, az garantáltan "jó": típus, kötelező mezők, hivatkozások.
--   + Az elemző megbízhat az adatban.
--   - Minden új forrás / új oszlop előtt tervezni és módosítani kell a sémát.
--   - Strukturálatlan adat (képek, PDF-ek, gépnaplók, JSON üzenetek) nem fér bele.
