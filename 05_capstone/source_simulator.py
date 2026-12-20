"""Forrásrendszer-szimulátor: a "napi" (itt: havi) exportfájlok előállítása a landing Volume-ba.

NEM része a pipeline-nak – ez játssza a gyártásirányítási rendszert, ami a fájlokat küldi.
A 00_setup/generate_data.py piszkos (dirty=True) adatait írja ki havonta és entitásonként:
  production_orders, maintenance_orders, maintenance_part_usage -> CSV
  downtime_events                                                -> JSON Lines
"""

import sys
from pathlib import Path

import pandas as pd

# A repó gyökerének megkeresése (ott van a 00_setup mappa) – a 1.07 lecke mintája
ROOT = next(p for p in [Path.cwd(), *Path.cwd().parents] if (p / "00_setup").is_dir())
sys.path.insert(0, str(ROOT / "00_setup"))

from generate_data import generate_all  # noqa: E402

DATE_COLUMNS = {
    "production_orders": "planned_start_ts",
    "downtime_events": "start_ts",
    "maintenance_orders": "created_ts",
}
FORMATS = {
    "production_orders": "csv",
    "downtime_events": "json",
    "maintenance_orders": "csv",
    "maintenance_part_usage": "csv",
}


def load_source_tables(seed: int = 42) -> dict[str, pd.DataFrame]:
    """A forrásrendszer (piszkos) mozgásadatai."""
    tables = generate_all(seed=seed, dirty=True, include_sensors=False)
    return {name: tables[name] for name in FORMATS}


def _month_of(tables: dict[str, pd.DataFrame], entity: str) -> pd.Series:
    """Melyik havi exportba kerül a sor (az alkatrész-felhasználás a munkalap hónapjába)."""
    df = tables[entity]
    if entity == "maintenance_part_usage":
        created = df.merge(tables["maintenance_orders"][["wo_id", "created_ts"]], on="wo_id", how="left")
        return created["created_ts"].dt.month.to_numpy()
    return df[DATE_COLUMNS[entity]].dt.month


def export_months(tables: dict[str, pd.DataFrame], landing_root: str, months: list[int]) -> pd.DataFrame:
    """A megadott hónapok exportfájljainak kiírása. Visszaad egy összesítőt (fájl, sorok)."""
    written = []
    for entity, fmt in FORMATS.items():
        df = tables[entity]
        month = _month_of(tables, entity)
        folder = Path(landing_root) / entity
        folder.mkdir(parents=True, exist_ok=True)
        for m in months:
            part = df[month == m]
            path = folder / f"{entity}_2025-{m:02d}.{'json' if fmt == 'json' else 'csv'}"
            if fmt == "json":
                text = part.to_json(orient="records", lines=True, date_format="iso")
            else:
                text = part.to_csv(index=False)
            # egyetlen írás (a Volume nem támogatja a hozzáfűzést – 4.01 lecke)
            with open(path, "w", encoding="utf-8") as f:
                f.write(text)
            written.append({"entity": entity, "file": path.name, "rows": len(part)})
    return pd.DataFrame(written)


def export_corrections(landing_root: str, seed: int = 42, negative_scrap_fixes: int = 5) -> pd.DataFrame:
    """A forrásrendszer javítófájljai a karanténba került sorokról (5.12 lecke).

    - minden hiányzó termékű rendelés (product_id pótolva),
    - a negatív selejtű rendelések közül az első `negative_scrap_fixes` darab (a többi hibás marad),
    - minden irreális (999) munkaórás munkalap.
    A javított sor a "valódi" (tiszta) érték – új fájlban érkezik, a régi fájlhoz nem nyúlunk.
    """
    clean = generate_all(seed=seed, dirty=False, include_sensors=False)
    dirty = generate_all(seed=seed, dirty=True, include_sensors=False)

    orders = dirty["production_orders"].drop_duplicates("order_id")
    missing_product = sorted(orders.loc[orders["product_id"].isna(), "order_id"])
    negative_scrap = sorted(orders.loc[orders["scrap_qty"] < 0, "order_id"])
    order_fixes = missing_product + negative_scrap[:negative_scrap_fixes]

    maint = dirty["maintenance_orders"]
    wo_fixes = sorted(maint.loc[maint["labor_hours"] > 24, "wo_id"])

    corrections = {
        "production_orders": clean["production_orders"][clean["production_orders"]["order_id"].isin(order_fixes)],
        "maintenance_orders": clean["maintenance_orders"][clean["maintenance_orders"]["wo_id"].isin(wo_fixes)],
    }

    written = []
    for entity, part in corrections.items():
        path = Path(landing_root) / entity / f"{entity}_corrections_2026-01.csv"
        with open(path, "w", encoding="utf-8") as f:
            f.write(part.to_csv(index=False))
        written.append({"entity": entity, "file": path.name, "rows": len(part)})
    return pd.DataFrame(written)
