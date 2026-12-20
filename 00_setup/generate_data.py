"""
generate_data.py – szintetikus gyártási / karbantartási adatkészlet generátor
==========================================================================

Egy fiktív elektronikai gyár MES (gyártásirányítás) és CMMS (karbantartás)
rendszerének adatait állítja elő, 2025. január 1. és december 31. között.

Használat parancssorból (VS Code terminál, a 00_setup mappában):

    python generate_data.py                      # tiszta adatok -> ../data/clean
    python generate_data.py --dirty              # "piszkos" adatok -> ../data/dirty
    python generate_data.py --no-sensors         # szenzoradatok nélkül (gyorsabb)

Használat Pythonból (notebookban, Databricksben is):

    from generate_data import generate_all
    tables = generate_all(seed=42, dirty=False, include_sensors=True)
    tables["machines"].head()

A fix seed miatt minden futtatás ugyanazt az adatot adja.
"""

from __future__ import annotations

import argparse
from pathlib import Path

import numpy as np
import pandas as pd

# ---------------------------------------------------------------------------
# Alapbeállítások
# ---------------------------------------------------------------------------
START = pd.Timestamp("2025-01-01 00:00:00")
END = pd.Timestamp("2026-01-01 00:00:00")  # kizárólagos felső határ
SENSOR_FREQ = "5min"

TABLE_ORDER = [
    "production_lines",
    "machines",
    "machine_moves",
    "products",
    "technicians",
    "spare_parts",
    "production_orders",
    "downtime_events",
    "maintenance_orders",
    "maintenance_part_usage",
    "sensor_readings",
]


# ---------------------------------------------------------------------------
# Törzsadatok
# ---------------------------------------------------------------------------
def make_production_lines() -> pd.DataFrame:
    return pd.DataFrame(
        {
            "line_id": ["L01", "L02", "L03", "L04", "L05"],
            "line_name": [
                "SMT Line 1",
                "SMT Line 2",
                "THT Line",
                "Final Assembly",
                "Test & Packaging",
            ],
            "area": ["SMT", "SMT", "THT", "Assembly", "Testing"],
        }
    )


MACHINE_TYPES_BY_AREA = {
    "SMT": ["Screen Printer", "Pick and Place", "Pick and Place", "Reflow Oven", "AOI"],
    "THT": ["Wave Soldering", "Selective Soldering", "AOI", "Conformal Coating", "Press"],
    "Assembly": ["Screwing Station", "Press", "Screwing Station", "Glue Dispenser", "Laser Marker"],
    "Testing": ["ICT Tester", "Functional Tester", "Functional Tester", "Labeler", "Packing Machine"],
}

MANUFACTURERS = {
    "Screen Printer": ["ASM", "Ekra"],
    "Pick and Place": ["ASM", "Fuji", "Yamaha"],
    "Reflow Oven": ["Rehm", "Heller"],
    "AOI": ["Koh Young", "Viscom"],
    "Wave Soldering": ["Ersa", "Seho"],
    "Selective Soldering": ["Ersa", "Pillarhouse"],
    "Conformal Coating": ["Nordson", "PVA"],
    "Press": ["Schmidt", "Kistler"],
    "Screwing Station": ["Deprag", "Atlas Copco"],
    "Glue Dispenser": ["Nordson", "Scheugenpflug"],
    "Laser Marker": ["Trumpf", "Keyence"],
    "ICT Tester": ["Keysight", "Teradyne"],
    "Functional Tester": ["National Instruments", "Spea"],
    "Labeler": ["Zebra", "Bluhm"],
    "Packing Machine": ["Bosch Packaging", "Schubert"],
}


def make_machines(rng: np.random.Generator, lines: pd.DataFrame) -> pd.DataFrame:
    rows = []
    n = 1
    for _, line in lines.iterrows():
        for mtype in MACHINE_TYPES_BY_AREA[line["area"]]:
            install = pd.Timestamp("2012-01-01") + pd.Timedelta(days=int(rng.integers(0, 12 * 365)))
            rows.append(
                {
                    "machine_id": f"M{n:03d}",
                    "machine_name": f"{mtype} {line['line_id']}-{n:02d}",
                    "machine_type": mtype,
                    "manufacturer": rng.choice(MANUFACTURERS[mtype]),
                    "line_id": line["line_id"],
                    "install_date": install.date(),
                    "criticality": rng.choice(["A", "B", "C"], p=[0.3, 0.5, 0.2]),
                }
            )
            n += 1
    return pd.DataFrame(rows)


def make_machine_moves(rng: np.random.Generator, machines: pd.DataFrame) -> tuple[pd.DataFrame, pd.DataFrame]:
    """Néhány gép év közben másik sorra kerül (SCD példa).

    Visszaadja a mozgásnaplót és a gépek táblát a JELENLEGI (év végi) sorral.
    A machines.line_id tehát a mai állapot, a machine_moves a történet.
    """
    movable = machines[machines["machine_type"].isin(["Pick and Place", "AOI", "Press", "Screwing Station", "Functional Tester"])]
    chosen = movable.sample(n=4, random_state=int(rng.integers(0, 1_000_000)))

    # azonos típusú gépek között cserélünk sort, hogy szakmailag értelmes legyen
    smt_lines = ["L01", "L02"]
    moves = []
    machines = machines.copy()
    for i, (_, m) in enumerate(chosen.iterrows(), start=1):
        if m["line_id"] in smt_lines:
            to_line = "L02" if m["line_id"] == "L01" else "L01"
        else:
            options = [l for l in ["L03", "L04", "L05"] if l != m["line_id"]]
            to_line = rng.choice(options)
        move_date = (START + pd.Timedelta(days=int(rng.integers(60, 300)))).date()
        moves.append(
            {
                "move_id": i,
                "machine_id": m["machine_id"],
                "move_date": move_date,
                "from_line_id": m["line_id"],
                "to_line_id": to_line,
            }
        )
        machines.loc[machines["machine_id"] == m["machine_id"], "line_id"] = to_line

    moves_df = pd.DataFrame(moves).sort_values("move_date").reset_index(drop=True)
    moves_df["move_id"] = range(1, len(moves_df) + 1)
    return moves_df, machines


def make_products() -> pd.DataFrame:
    data = [
        ("P001", "Engine Control Unit A", "ECU", 95),
        ("P002", "Engine Control Unit B", "ECU", 110),
        ("P003", "Transmission Control Unit", "ECU", 120),
        ("P004", "Brake Sensor Module", "Sensor", 45),
        ("P005", "Pressure Sensor", "Sensor", 30),
        ("P006", "Temperature Sensor", "Sensor", 25),
        ("P007", "Radar Sensor Board", "Sensor", 80),
        ("P008", "IGBT Power Module", "Power", 150),
        ("P009", "DC-DC Converter", "Power", 70),
        ("P010", "Battery Management Board", "Power", 130),
        ("P011", "LED Driver Board", "Lighting", 35),
        ("P012", "Body Control Module", "ECU", 100),
    ]
    return pd.DataFrame(data, columns=["product_id", "product_name", "product_family", "std_cycle_time_sec"])


def make_technicians() -> pd.DataFrame:
    data = [
        ("T01", "Kovács Péter", "A", "Mechanical"),
        ("T02", "Nagy Gábor", "A", "Electrical"),
        ("T03", "Szabó László", "A", "Mechanical"),
        ("T04", "Tóth Zoltán", "A", "Electrical"),
        ("T05", "Horváth István", "B", "Mechanical"),
        ("T06", "Varga Attila", "B", "Electrical"),
        ("T07", "Kiss Tamás", "B", "Mechanical"),
        ("T08", "Molnár Ferenc", "B", "Electrical"),
        ("T09", "Németh Balázs", "C", "Mechanical"),
        ("T10", "Farkas Csaba", "C", "Electrical"),
        ("T11", "Balogh Gergely", "C", "Mechanical"),
        ("T12", "Papp Norbert", "C", "Electrical"),
    ]
    return pd.DataFrame(data, columns=["technician_id", "technician_name", "shift", "skill"])


def make_spare_parts(rng: np.random.Generator) -> pd.DataFrame:
    parts = [
        ("Nozzle", "Mechanical"), ("Feeder", "Mechanical"), ("Vacuum Pump", "Mechanical"),
        ("Conveyor Belt", "Mechanical"), ("Bearing", "Mechanical"), ("Drive Belt", "Mechanical"),
        ("Squeegee Blade", "Mechanical"), ("Solder Pot Pump", "Mechanical"), ("Pneumatic Cylinder", "Mechanical"),
        ("Gripper Finger", "Mechanical"), ("Filter Cartridge", "Consumable"), ("Lubricant 1L", "Consumable"),
        ("Cleaning Paper Roll", "Consumable"), ("Flux Nozzle", "Consumable"), ("O-Ring Set", "Consumable"),
        ("Heating Element", "Electrical"), ("Thermocouple", "Electrical"), ("Servo Motor", "Electrical"),
        ("Stepper Motor", "Electrical"), ("Proximity Sensor", "Electrical"), ("Light Barrier", "Electrical"),
        ("Power Supply 24V", "Electrical"), ("PLC I/O Module", "Electrical"), ("Camera Module", "Electrical"),
        ("LED Light Ring", "Electrical"), ("Test Probe", "Electrical"), ("Relay", "Electrical"),
        ("Fan", "Electrical"), ("Cable Harness", "Electrical"), ("Touch Panel", "Electrical"),
    ]
    rows = []
    for i, (name, cat) in enumerate(parts, start=1):
        base = {"Consumable": 20, "Mechanical": 180, "Electrical": 250}[cat]
        rows.append(
            {
                "part_id": f"SP{i:03d}",
                "part_name": name,
                "category": cat,
                "unit_cost_eur": round(float(base * rng.lognormal(0, 0.6)), 2),
            }
        )
    return pd.DataFrame(rows)


# ---------------------------------------------------------------------------
# Mozgásadatok
# ---------------------------------------------------------------------------
def make_production_orders(rng: np.random.Generator, lines: pd.DataFrame, products: pd.DataFrame) -> pd.DataFrame:
    """Soronként egymás utáni gyártási rendelések, egész évben."""
    rows = []
    for _, line in lines.iterrows():
        t = START + pd.Timedelta(hours=6)
        while t < END - pd.Timedelta(days=1):
            prod = products.sample(n=1, random_state=int(rng.integers(0, 1_000_000))).iloc[0]
            planned_qty = int(rng.choice([200, 300, 400, 500, 600, 800, 1000]))
            duration_sec = planned_qty * prod["std_cycle_time_sec"] * rng.uniform(1.02, 1.35)
            start = t
            end = start + pd.Timedelta(seconds=float(duration_sec))

            cancelled = rng.random() < 0.02
            if cancelled:
                produced, scrap, status = 0, 0, "Cancelled"
                actual_start, actual_end = pd.NaT, pd.NaT
            else:
                scrap = int(rng.binomial(planned_qty, rng.uniform(0.002, 0.03)))
                produced = int(planned_qty - rng.integers(0, max(2, planned_qty // 50)))
                status = "Completed"
                actual_start, actual_end = start, end

            rows.append(
                {
                    "line_id": line["line_id"],
                    "product_id": prod["product_id"],
                    "planned_qty": planned_qty,
                    "produced_qty": produced,
                    "scrap_qty": scrap,
                    "planned_start_ts": start.floor("h"),
                    "actual_start_ts": actual_start,
                    "actual_end_ts": actual_end,
                    "status": status,
                }
            )
            # átállás (changeover) a következő rendelésig
            t = end + pd.Timedelta(minutes=float(rng.uniform(15, 90)))

    df = pd.DataFrame(rows).sort_values(["planned_start_ts", "line_id"]).reset_index(drop=True)
    df.insert(0, "order_id", [f"PO2025-{i:06d}" for i in range(1, len(df) + 1)])
    # az év végén még futó rendelés
    df.loc[df["actual_end_ts"] >= END, ["actual_end_ts", "status"]] = [pd.NaT, "In Progress"]
    for c in ["actual_start_ts", "actual_end_ts"]:
        df[c] = df[c].dt.floor("s")
    return df


DOWNTIME_REASONS = [
    # code, description, category, átlagos perc
    ("PM", "Preventive maintenance", "Planned", 120),
    ("CO", "Changeover", "Planned", 45),
    ("CL", "Cleaning", "Planned", 30),
    ("MF", "Mechanical failure", "Unplanned", 90),
    ("EF", "Electrical failure", "Unplanned", 75),
    ("SF", "Software / PLC error", "Unplanned", 25),
    ("MS", "Material shortage", "Unplanned", 40),
    ("QI", "Quality issue", "Unplanned", 35),
]


def make_downtime_events(rng: np.random.Generator, machines: pd.DataFrame) -> pd.DataFrame:
    reasons = pd.DataFrame(DOWNTIME_REASONS, columns=["reason_code", "reason_description", "category", "mean_min"])
    total_minutes = int((END - START).total_seconds() // 60)
    rows = []
    for _, m in machines.iterrows():
        # kritikusabb gép = több figyelem, kevesebb hiba
        rate = {"A": 0.25, "B": 0.35, "C": 0.45}[m["criticality"]]  # esemény / nap
        n_events = int(rng.poisson(rate * 365))
        starts = np.sort(rng.integers(0, total_minutes, size=n_events))
        probs = np.array([0.08, 0.15, 0.12, 0.2, 0.15, 0.12, 0.1, 0.08])
        picks = rng.choice(len(reasons), size=n_events, p=probs)
        for s, r in zip(starts, picks):
            reason = reasons.iloc[r]
            dur = max(5, float(rng.gamma(2.0, reason["mean_min"] / 2.0)))
            st = START + pd.Timedelta(minutes=int(s))
            rows.append(
                {
                    "machine_id": m["machine_id"],
                    "start_ts": st,
                    "end_ts": (st + pd.Timedelta(minutes=dur)).floor("min"),
                    "reason_code": reason["reason_code"],
                    "reason_description": reason["reason_description"],
                    "category": reason["category"],
                }
            )
    df = pd.DataFrame(rows).sort_values(["start_ts", "machine_id"]).reset_index(drop=True)
    df.insert(0, "event_id", range(1, len(df) + 1))
    return df


def make_maintenance_orders(
    rng: np.random.Generator,
    machines: pd.DataFrame,
    downtime: pd.DataFrame,
    technicians: pd.DataFrame,
) -> pd.DataFrame:
    rows = []

    # 1) Megelőző karbantartás: havonta minden gépen
    for _, m in machines.iterrows():
        offset = int(rng.integers(0, 28))
        for month in range(1, 13):
            created = pd.Timestamp(year=2025, month=month, day=1) + pd.Timedelta(days=offset % 28, hours=7)
            started = created + pd.Timedelta(hours=float(rng.uniform(1, 48)))
            labor = round(float(rng.uniform(0.5, 4.0)), 1)
            rows.append(
                {
                    "machine_id": m["machine_id"],
                    "wo_type": "Preventive",
                    "priority": "Low",
                    "created_ts": created,
                    "started_ts": started,
                    "completed_ts": started + pd.Timedelta(hours=labor * rng.uniform(1.0, 1.05)),
                    "technician_id": rng.choice(technicians["technician_id"]),
                    "labor_hours": labor,
                    "downtime_event_id": pd.NA,
                    "description": "Monthly preventive maintenance",
                }
            )

    # 2) Hibajavítás: a mechanikai és elektromos hibákhoz
    failures = downtime[downtime["reason_code"].isin(["MF", "EF"])]
    mech = technicians[technicians["skill"] == "Mechanical"]["technician_id"].to_numpy()
    elec = technicians[technicians["skill"] == "Electrical"]["technician_id"].to_numpy()
    for _, ev in failures.iterrows():
        created = ev["start_ts"] + pd.Timedelta(minutes=float(rng.uniform(2, 15)))
        started = created + pd.Timedelta(minutes=float(rng.uniform(5, 30)))
        completed = max(ev["end_ts"], started + pd.Timedelta(minutes=10))
        labor = round(max(0.2, (completed - started).total_seconds() / 3600 * rng.uniform(0.8, 1.02)), 1)
        rows.append(
            {
                "machine_id": ev["machine_id"],
                "wo_type": "Corrective",
                "priority": rng.choice(["High", "Medium"], p=[0.6, 0.4]),
                "created_ts": created,
                "started_ts": started,
                "completed_ts": completed,
                "technician_id": rng.choice(mech if ev["reason_code"] == "MF" else elec),
                "labor_hours": labor,
                "downtime_event_id": ev["event_id"],
                "description": ev["reason_description"],
            }
        )

    df = pd.DataFrame(rows)
    df = df[df["created_ts"] < END].sort_values(["created_ts", "machine_id"]).reset_index(drop=True)
    for c in ["created_ts", "started_ts", "completed_ts"]:
        df[c] = df[c].dt.floor("s")
    df.loc[df["completed_ts"] >= END, "completed_ts"] = pd.NaT  # év végén még nyitott
    df["downtime_event_id"] = df["downtime_event_id"].astype("Int64")
    df.insert(0, "wo_id", [f"WO2025-{i:05d}" for i in range(1, len(df) + 1)])
    return df


def make_maintenance_part_usage(
    rng: np.random.Generator, maint: pd.DataFrame, parts: pd.DataFrame
) -> pd.DataFrame:
    consumables = parts[parts["category"] == "Consumable"]["part_id"].to_numpy()
    repair_parts = parts[parts["category"] != "Consumable"]["part_id"].to_numpy()
    rows = []
    for _, wo in maint.iterrows():
        if wo["wo_type"] == "Preventive":
            if rng.random() < 0.7:
                for p in rng.choice(consumables, size=int(rng.integers(1, 3)), replace=False):
                    rows.append((wo["wo_id"], p, int(rng.integers(1, 4))))
        else:
            if rng.random() < 0.6:
                for p in rng.choice(repair_parts, size=int(rng.integers(1, 4)), replace=False):
                    rows.append((wo["wo_id"], p, int(rng.integers(1, 3))))
    df = pd.DataFrame(rows, columns=["wo_id", "part_id", "quantity"])
    df.insert(0, "usage_id", range(1, len(df) + 1))
    return df


SENSOR_PROFILE = {
    # machine_type: (alap hőmérséklet °C, alap rezgés mm/s, alap teljesítmény kW)
    "Reflow Oven": (240, 1.2, 35),
    "Wave Soldering": (255, 1.5, 28),
    "Selective Soldering": (280, 1.3, 12),
    "Screen Printer": (28, 2.0, 3),
    "Pick and Place": (32, 3.5, 6),
    "AOI": (30, 0.8, 2),
    "Conformal Coating": (45, 1.0, 5),
    "Press": (38, 4.5, 15),
    "Screwing Station": (33, 3.0, 2),
    "Glue Dispenser": (40, 1.0, 1.05),
    "Laser Marker": (35, 0.6, 4),
    "ICT Tester": (29, 0.5, 1.05),
    "Functional Tester": (31, 0.5, 2),
    "Labeler": (30, 1.5, 1),
    "Packing Machine": (34, 3.8, 7),
}


def make_sensor_readings(rng: np.random.Generator, machines: pd.DataFrame, downtime: pd.DataFrame) -> pd.DataFrame:
    """Ötpercenkénti szenzoradatok. Mechanikai hiba előtt 24 órával nő a rezgés,
    állásidő alatt leesik a teljesítmény és a hőmérséklet."""
    ts = pd.date_range(START, END, freq=SENSOR_FREQ, inclusive="left")
    n = len(ts)
    ts_ns = ts.as_unit("ns").asi8   # mindig nanoszekundumban (pandas 3 alapból mikroszekundumot használ!)
    hours = ts.hour.to_numpy() + ts.minute.to_numpy() / 60
    daily = np.sin(2 * np.pi * (hours - 9) / 24)  # napi ingadozás (környezeti hő)

    frames = []
    for _, m in machines.iterrows():
        t0, v0, p0 = SENSOR_PROFILE[m["machine_type"]]
        temp = t0 + 0.02 * t0 * daily + rng.normal(0, 0.01 * t0 + 0.3, n)
        vib = v0 * (1 + rng.normal(0, 0.08, n))
        power = p0 * (1 + rng.normal(0, 0.05, n))

        ev = downtime[downtime["machine_id"] == m["machine_id"]]
        for _, e in ev.iterrows():
            s = np.searchsorted(ts_ns, e["start_ts"].value)
            f = np.searchsorted(ts_ns, e["end_ts"].value)
            if e["reason_code"] == "MF":  # előjel: rezgés emelkedés a hiba előtt
                pre = max(0, s - 288)
                vib[pre:s] *= np.linspace(1.0, 2.2, s - pre)
            power[s:f] = p0 * 0.05
            temp[s:f] = np.minimum(temp[s:f], 25 + rng.normal(0, 0.5, f - s))

        frames.append(
            pd.DataFrame(
                {
                    "machine_id": m["machine_id"],
                    "reading_ts": ts,
                    "temperature_c": np.round(temp, 2),
                    "vibration_mm_s": np.round(np.clip(vib, 0, None), 3),
                    "power_kw": np.round(np.clip(power, 0, None), 2),
                }
            )
        )
    return pd.concat(frames, ignore_index=True)


# ---------------------------------------------------------------------------
# "Piszkos" adatok (Data Quality gyakorláshoz)
# ---------------------------------------------------------------------------
def make_dirty(rng: np.random.Generator, t: dict[str, pd.DataFrame]) -> dict[str, pd.DataFrame]:
    t = {k: v.copy() for k, v in t.items()}

    # gépek: következetlen írásmód, felesleges szóközök
    m = t["machines"]
    idx = m.sample(frac=0.25, random_state=1).index
    m.loc[idx, "machine_type"] = m.loc[idx, "machine_type"].str.upper()
    idx = m.sample(frac=0.2, random_state=2).index
    m.loc[idx, "manufacturer"] = "  " + m.loc[idx, "manufacturer"] + " "

    # gyártási rendelések: duplikátumok, hiányzó termék, negatív selejt
    po = t["production_orders"]
    dups = po.sample(frac=0.01, random_state=3)
    po = pd.concat([po, dups], ignore_index=True)
    po.loc[po.sample(frac=0.005, random_state=4).index, "product_id"] = None
    po.loc[po.sample(frac=0.003, random_state=5).index, "scrap_qty"] *= -1
    t["production_orders"] = po.sample(frac=1, random_state=6).reset_index(drop=True)

    # állásidők: vége a kezdés előtt, ismeretlen okkód
    dt = t["downtime_events"]
    bad = dt.sample(frac=0.005, random_state=7).index
    dt.loc[bad, ["start_ts", "end_ts"]] = dt.loc[bad, ["end_ts", "start_ts"]].to_numpy()
    dt.loc[dt.sample(frac=0.003, random_state=8).index, "reason_code"] = "XX"

    # karbantartás: hiányzó technikus, hihetetlen munkaóra
    mo = t["maintenance_orders"]
    mo.loc[mo.sample(frac=0.01, random_state=9).index, "technician_id"] = None
    mo.loc[mo.sample(frac=0.003, random_state=10).index, "labor_hours"] = 999.0

    # szenzor: hiányzó értékek és kiugró hibás mérések
    if "sensor_readings" in t:
        s = t["sensor_readings"]
        s.loc[s.sample(frac=0.002, random_state=11).index, "temperature_c"] = np.nan
        s.loc[s.sample(frac=0.0005, random_state=12).index, "temperature_c"] = 9999.0
        s.loc[s.sample(frac=0.001, random_state=13).index, "vibration_mm_s"] = -1.0

    return t


# ---------------------------------------------------------------------------
# Fő függvények
# ---------------------------------------------------------------------------
def generate_all(seed: int = 42, dirty: bool = False, include_sensors: bool = True) -> dict[str, pd.DataFrame]:
    """Az összes táblát legenerálja, és egy {táblanév: DataFrame} szótárat ad vissza."""
    rng = np.random.default_rng(seed)

    lines = make_production_lines()
    machines = make_machines(rng, lines)
    moves, machines = make_machine_moves(rng, machines)
    products = make_products()
    technicians = make_technicians()
    parts = make_spare_parts(rng)
    orders = make_production_orders(rng, lines, products)
    downtime = make_downtime_events(rng, machines)
    maint = make_maintenance_orders(rng, machines, downtime, technicians)
    usage = make_maintenance_part_usage(rng, maint, parts)

    tables = {
        "production_lines": lines,
        "machines": machines,
        "machine_moves": moves,
        "products": products,
        "technicians": technicians,
        "spare_parts": parts,
        "production_orders": orders,
        "downtime_events": downtime,
        "maintenance_orders": maint,
        "maintenance_part_usage": usage,
    }
    if include_sensors:
        tables["sensor_readings"] = make_sensor_readings(rng, machines, downtime)

    if dirty:
        tables = make_dirty(rng, tables)
    return tables


def save_csv(tables: dict[str, pd.DataFrame], out_dir: str | Path) -> None:
    out = Path(out_dir)
    out.mkdir(parents=True, exist_ok=True)
    for name in TABLE_ORDER:
        if name in tables:
            path = out / f"{name}.csv"
            tables[name].to_csv(path, index=False)
            print(f"{name:<24} {len(tables[name]):>10,} sor  ->  {path}")


def main() -> None:
    parser = argparse.ArgumentParser(description="Szintetikus gyártási adatkészlet generátor")
    parser.add_argument("--out", default=None, help="kimeneti mappa (alapértelmezés: ../data/clean vagy ../data/dirty)")
    parser.add_argument("--dirty", action="store_true", help="hibás adatokkal szennyezett változat")
    parser.add_argument("--no-sensors", action="store_true", help="szenzoradatok kihagyása")
    parser.add_argument("--seed", type=int, default=42)
    args = parser.parse_args()

    out = args.out or Path(__file__).resolve().parent.parent / "data" / ("dirty" if args.dirty else "clean")
    tables = generate_all(seed=args.seed, dirty=args.dirty, include_sensors=not args.no_sensors)
    save_csv(tables, out)


if __name__ == "__main__":
    main()
