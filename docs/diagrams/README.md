# Diagramok

## A 2. modul DWH csillagsémája (`dwh` séma, Neon PostgreSQL)

Forrás: [`dwh_star_schema.mmd`](dwh_star_schema.mmd) – a GitHub a lenti blokkot magától kirajzolja.

```mermaid
erDiagram
  DIM_DATE ||--o{ FACT_DOWNTIME : "start date"
  DIM_MACHINE ||--o{ FACT_DOWNTIME : "machine (SCD2)"
  DIM_LINE ||--o{ FACT_DOWNTIME : "line at event"
  DIM_REASON ||--o{ FACT_DOWNTIME : "reason"
  DIM_DATE ||--o{ FACT_PRODUCTION : "start date"
  DIM_LINE ||--o{ FACT_PRODUCTION : "line"
  DIM_PRODUCT ||--o{ FACT_PRODUCTION : "product"
  DIM_DATE ||--o{ FACT_MAINTENANCE : "created, started, completed"
  DIM_MACHINE ||--o{ FACT_MAINTENANCE : "machine (SCD2)"
  DIM_TECHNICIAN ||--o{ FACT_MAINTENANCE : "technician"
  DIM_REASON |o--o{ FACT_MAINTENANCE : "trigger reason"
  FACT_DOWNTIME {
    int event_id "degenerate"
    int date_key FK
    int machine_key FK
    int line_key FK
    int reason_key FK
    numeric duration_min
    int event_count
  }
  FACT_PRODUCTION {
    string order_id "degenerate"
    int date_key FK
    int line_key FK
    int product_key FK
    string status
    int planned_qty
    int produced_qty
    int scrap_qty
  }
  FACT_MAINTENANCE {
    string wo_id "degenerate"
    int created_date_key FK
    int completed_date_key FK
    int machine_key FK
    int technician_key FK
    numeric labor_hours
    numeric repair_hours
    numeric parts_cost_eur
  }
  DIM_DATE {
    int date_key PK
    date full_date
    int iso_week
    string month_name
    bool is_weekend
  }
  DIM_MACHINE {
    int machine_key PK
    string machine_id "natural key"
    string machine_type
    string line_id
    date valid_from
    date valid_to
    bool is_current
  }
  DIM_LINE {
    int line_key PK
    string line_id "natural key"
    string line_name
    string area
  }
  DIM_PRODUCT {
    int product_key PK
    string product_id "natural key"
    string product_family
  }
  DIM_REASON {
    int reason_key PK
    string reason_code "natural key"
    string category
  }
  DIM_TECHNICIAN {
    int technician_key PK
    string technician_id "natural key"
    string shift
    string skill
  }
```

## Képek

| Kép | Tartalom |
|---|---|
| [`dwh_layers_vs_medallion.png`](../images/dwh_layers_vs_medallion.png) | Klasszikus DWH-rétegek vs. medallion (2. modul) |
| [`narrow_vs_wide_transformation.png`](../images/narrow_vs_wide_transformation.png) | Narrow vs. wide transzformáció, shuffle (3. modul) |
| [`databricks_screen.png`](../images/databricks_screen.png) | Databricks Free Edition munkafelület, Git folder |
| [`capstone_pipeline.png`](../images/capstone_pipeline.png) | A capstone Job négy taskja |
| [`capstone_pipeline_run.png`](../images/capstone_pipeline_run.png) | Job-futás menet közben |
| [`power_bi_model_view.png`](../images/power_bi_model_view.png) | Power BI modell nézet (csillagséma) |
| [`dashboard_1_overview.png`](../images/dashboard_1_overview.png) | Dashboard – áttekintés |
| [`dashboard_2_machines.png`](../images/dashboard_2_machines.png) | Dashboard – gépek |
| [`dashboard_3_downtime.png`](../images/dashboard_3_downtime.png) | Dashboard – állásidő-elemzés, Pareto |
| [`original_training_plan.png`](../images/original_training_plan.png) | Az eredeti képzési terv, amelyből a kurzus kiindult |
