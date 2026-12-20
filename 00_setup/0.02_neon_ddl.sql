-- 0.03 lecke: a forrásrendszer (MES/CMMS) táblái a Neonban, "src" sémában
-- Futtatás: a 0.03_load_neon.ipynb notebookból, vagy VS Code-ban (PostgreSQL bővítmény) egyben.

DROP SCHEMA IF EXISTS src CASCADE;
CREATE SCHEMA src;

CREATE TABLE src.production_lines (
    line_id    VARCHAR(10) PRIMARY KEY,
    line_name  VARCHAR(50) NOT NULL,
    area       VARCHAR(20) NOT NULL
);

CREATE TABLE src.machines (
    machine_id    VARCHAR(10) PRIMARY KEY,
    machine_name  VARCHAR(60) NOT NULL,
    machine_type  VARCHAR(40) NOT NULL,
    manufacturer  VARCHAR(40),
    line_id       VARCHAR(10) NOT NULL REFERENCES src.production_lines (line_id),
    install_date  DATE,
    criticality   CHAR(1) CHECK (criticality IN ('A', 'B', 'C'))
);

CREATE TABLE src.machine_moves (
    move_id       INTEGER PRIMARY KEY,
    machine_id    VARCHAR(10) NOT NULL REFERENCES src.machines (machine_id),
    move_date     DATE NOT NULL,
    from_line_id  VARCHAR(10) NOT NULL REFERENCES src.production_lines (line_id),
    to_line_id    VARCHAR(10) NOT NULL REFERENCES src.production_lines (line_id)
);

CREATE TABLE src.products (
    product_id          VARCHAR(10) PRIMARY KEY,
    product_name        VARCHAR(60) NOT NULL,
    product_family      VARCHAR(20) NOT NULL,
    std_cycle_time_sec  INTEGER NOT NULL
);

CREATE TABLE src.technicians (
    technician_id    VARCHAR(10) PRIMARY KEY,
    technician_name  VARCHAR(60) NOT NULL,
    shift            CHAR(1) NOT NULL,
    skill            VARCHAR(20) NOT NULL
);

CREATE TABLE src.spare_parts (
    part_id        VARCHAR(10) PRIMARY KEY,
    part_name      VARCHAR(60) NOT NULL,
    category       VARCHAR(20) NOT NULL,
    unit_cost_eur  NUMERIC(10, 2) NOT NULL
);

CREATE TABLE src.production_orders (
    order_id          VARCHAR(20) PRIMARY KEY,
    line_id           VARCHAR(10) NOT NULL REFERENCES src.production_lines (line_id),
    product_id        VARCHAR(10) REFERENCES src.products (product_id),
    planned_qty       INTEGER NOT NULL,
    produced_qty      INTEGER,
    scrap_qty         INTEGER,
    planned_start_ts  TIMESTAMP NOT NULL,
    actual_start_ts   TIMESTAMP,
    actual_end_ts     TIMESTAMP,
    status            VARCHAR(20) NOT NULL
);

CREATE TABLE src.downtime_events (
    event_id            INTEGER PRIMARY KEY,
    machine_id          VARCHAR(10) NOT NULL REFERENCES src.machines (machine_id),
    start_ts            TIMESTAMP NOT NULL,
    end_ts              TIMESTAMP,
    reason_code         VARCHAR(5) NOT NULL,
    reason_description  VARCHAR(60),
    category            VARCHAR(20) NOT NULL
);

CREATE TABLE src.maintenance_orders (
    wo_id              VARCHAR(20) PRIMARY KEY,
    machine_id         VARCHAR(10) NOT NULL REFERENCES src.machines (machine_id),
    wo_type            VARCHAR(20) NOT NULL,
    priority           VARCHAR(10),
    created_ts         TIMESTAMP NOT NULL,
    started_ts         TIMESTAMP,
    completed_ts       TIMESTAMP,
    technician_id      VARCHAR(10) REFERENCES src.technicians (technician_id),
    labor_hours        NUMERIC(6, 1),
    downtime_event_id  INTEGER REFERENCES src.downtime_events (event_id),
    description        VARCHAR(100)
);

CREATE TABLE src.maintenance_part_usage (
    usage_id  INTEGER PRIMARY KEY,
    wo_id     VARCHAR(20) NOT NULL REFERENCES src.maintenance_orders (wo_id),
    part_id   VARCHAR(10) NOT NULL REFERENCES src.spare_parts (part_id),
    quantity  INTEGER NOT NULL CHECK (quantity > 0)
);
