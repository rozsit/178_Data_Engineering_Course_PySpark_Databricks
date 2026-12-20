# Capstone – Gyártási és karbantartási adatpipeline (Databricks)

A 2. modul Neon-adattárházának logikáját építjük újra **PySparkkal, Delta-táblákon**, medallion-architektúrában –
ezúttal **piszkos** forrásadatból, tesztekkel, CI/CD-vel, adatminőség-ellenőrzéssel és ütemezett futtatással.

## Architektúra

```mermaid
flowchart LR
    subgraph Források
        N[(Neon PostgreSQL<br/>törzsadatok)]
        F[/Fájlexportok<br/>CSV, JSON – piszkos/]
    end
    subgraph Databricks["Databricks – workspace katalógus"]
        L[cap_landing<br/>Volume: raw]
        B[cap_bronze<br/>nyers Delta + metaadat]
        S[cap_silver<br/>tisztított, SCD 2]
        G[cap_gold<br/>csillagséma + KPI]
        O[cap_ops<br/>DQ-eredmények, futásnapló]
    end
    F --> L --> B
    N -- JDBC, secretből --> B
    B --> S --> G
    S -. DQ .-> O
    G -. DQ .-> O
    G --> P[Power BI /<br/>AI/BI Dashboard]
```

| Réteg | Séma | Tartalom | A 2. modul megfelelője |
|---|---|---|---|
| Landing | `workspace.cap_landing` | Volume (`raw`) – a beérkező fájlok változatlanul | a CSV-fájlok |
| Bronze | `workspace.cap_bronze` | a forrás **hű másolata** Delta-táblában + betöltési metaadat; nincs tisztítás | `src` séma |
| Silver | `workspace.cap_silver` | tisztított, deduplikált, szabványosított, típushelyes adat; karantén; SCD 2 gépdimenzió | `stg` + `dwh` dimenziók |
| Gold | `workspace.cap_gold` | csillagséma (tények, dimenziók) + széles KPI-táblák | `dwh` tények + `mart` |
| Ops | `workspace.cap_ops` | DQ-eredmények, futásnapló | – |

## Források

- **Törzsadatok** (gépek, gépáthelyezések, gyártósorok, termékek, technikusok, alkatrészek): Neon PostgreSQL `src` séma,
  JDBC-vel, a kapcsolati adatok **Databricks secretben**. *(Ha a Free Edition serverless gépe nem éri el a Neont,
  a törzsadatok is fájlként érkeznek a landing Volume-ba.)*
- **Mozgásadatok** (gyártási rendelések, állásidők, munkalapok, alkatrész-felhasználás): napi fájlexportok a landing
  Volume-ba, a generátor `--dirty` módjával – duplikátumok, NULL-ok, hibás értékek, felcserélt időpontok.

## Mappaszerkezet

```
05_capstone/
├── README.md                     ← ez a fájl
├── 5.01_setup.ipynb              ← leckenotebookok (5.01 … 5.13)
├── source_simulator.py           ← a "forrásrendszer": havi exportfájlok a landingbe
├── ...
├── powerbi/                      ← a dashboard sötét témája (capstone_dark_theme.json)
└── pipeline/                     ← a "valódi" projekt
    ├── pyproject.toml
    ├── scripts/                  ← secret-beállítás, Git folder azonosító lekérése
    ├── src/maintenance_pipeline/ ← config, utils, bronze, silver, gold, dq modulok
    ├── jobs/                     ← a Databricks Job lépései (notebookok) + capstone_pipeline.yml
    └── tests/                    ← pytest unit tesztek (GitHub Actionsben futnak)
```

A repó gyökerében: `.github/workflows/` (CI, 5.07).

## Konvenciók

- táblanév: `<réteg>.<entitás>` – pl. `cap_silver.downtime_events`, `cap_gold.fact_downtime`
- minden bronze-tábla kap: `_ingested_at`, `_source_file`
- minden betöltés **idempotens** (MERGE vagy partíció-felülírás) – bármikor újrafuttatható
- transzformációk: DataFrame → DataFrame függvények, táblát nem olvasnak és nem írnak (4.07)
- időzóna: UTC
