"""Silver réteg: típushelyes, deduplikált, szabványosított, ellenőrzött adat.

Minden függvény tiszta transzformáció (DataFrame be, DataFrame ki) – az írást a job-notebook
végzi a delta_ops függvényeivel. Így a szabályok unit tesztekkel ellenőrizhetők (5.06).

A minta minden mozgásadatra ugyanaz:
  bronze (szöveg) -> típusosítás ellenőrzéssel -> deduplikálás -> javítások (_repairs)
  -> szabályok (_dq_errors) -> szétválasztás: érvényes (silver) / hibás (karantén)
"""

from pyspark.sql import Column, DataFrame
from pyspark.sql import functions as F
from pyspark.sql.window import Window

from maintenance_pipeline.transforms import latest_per_key

# --- Üzleti referenciaértékek ----------------------------------------------------------

REASON_CODES = {
    "PM": "Preventive maintenance",
    "CO": "Changeover",
    "CL": "Cleaning",
    "MF": "Mechanical failure",
    "EF": "Electrical failure",
    "SF": "Software / PLC error",
    "MS": "Material shortage",
    "QI": "Quality issue",
}
ORDER_STATUSES = ["Completed", "Cancelled", "In Progress"]
WO_TYPES = ["Corrective", "Preventive"]
MAX_LABOR_HOURS = 24.0

METADATA_COLUMNS = ["_ingested_at", "_source_file"]
DEDUP_ORDER = ["_ingested_at", "_source_file"]

# Mozgásadatok céltípusai (a bronze-ban minden szöveg)
ORDER_TYPES = {
    "planned_qty": "int",
    "produced_qty": "int",
    "scrap_qty": "int",
    "planned_start_ts": "timestamp",
    "actual_start_ts": "timestamp",
    "actual_end_ts": "timestamp",
}
DOWNTIME_TYPES = {"event_id": "bigint", "start_ts": "timestamp", "end_ts": "timestamp"}
MAINTENANCE_TYPES = {
    "created_ts": "timestamp",
    "started_ts": "timestamp",
    "completed_ts": "timestamp",
    "labor_hours": "double",
    "downtime_event_id": "bigint",
}
USAGE_TYPES = {"usage_id": "bigint", "quantity": "int"}


# --- Általános építőkövek ----------------------------------------------------------------


def trim_strings(df: DataFrame) -> DataFrame:
    """Minden szöveges oszlop: szóközök levágása, az üres szöveg NULL lesz."""
    string_cols = [f.name for f in df.schema.fields if f.dataType.simpleString() == "string"]
    return df.withColumns(
        {c: F.when(F.trim(F.col(c)) == "", None).otherwise(F.trim(F.col(c))) for c in string_cols}
    )


def cast_with_check(df: DataFrame, types: dict[str, str]) -> DataFrame:
    """Típusosítás try_cast-tal. Ha egy nem üres érték nem alakítható át, a _cast_errors
    tömbbe kerül 'invalid_<oszlop>' – így a hibás érték nem tűnik el csendben NULL-ként."""
    errors = [
        F.when(F.col(c).isNotNull() & F.col(c).try_cast(t).isNull(), F.lit(f"invalid_{c}"))
        for c, t in types.items()
    ]
    return df.withColumn("_cast_errors", F.array_compact(F.array(*errors))).withColumns(
        {c: F.col(c).try_cast(t) for c, t in types.items()}
    )


def with_reference_flag(df: DataFrame, ref: DataFrame, column: str, flag: str) -> DataFrame:
    """Hivatkozási integritás: flag = True, ha az érték létezik a referenciában (NULL marad NULL-nak)."""
    keys = ref.select(F.col(column).alias("_ref_key")).distinct().withColumn(flag, F.lit(True))
    return (
        df.join(keys, df[column] == keys["_ref_key"], "left")
        .drop("_ref_key")
        .withColumn(
            flag, F.when(F.col(column).isNull(), None).otherwise(F.coalesce(F.col(flag), F.lit(False)))
        )
    )


def with_dq_errors(df: DataFrame, rules: dict[str, Column]) -> DataFrame:
    """_dq_errors: a megsértett szabályok nevei (a típushibákkal együtt).

    rules: név -> feltétel, ami az ÉRVÉNYES sorra igaz. A NULL eredményt hibának tekintjük.
    """
    failed = [F.when(~F.coalesce(cond, F.lit(False)), F.lit(name)) for name, cond in rules.items()]
    return df.withColumn(
        "_dq_errors",
        F.array_compact(F.concat(F.col("_cast_errors"), F.array(*failed))),
    ).drop("_cast_errors")


def split_valid(df: DataFrame) -> tuple[DataFrame, DataFrame]:
    """(érvényes sorok _dq_errors nélkül, hibás sorok _dq_errors-szal)."""
    is_valid = F.size("_dq_errors") == 0
    return df.where(is_valid).drop("_dq_errors"), df.where(~is_valid)


def to_quarantine(df: DataFrame, entity: str, key: str) -> DataFrame:
    """Egységes karanténformátum: entitás, kulcs, hibák, a teljes rekord JSON-ként, metaadat."""
    business = [c for c in df.columns if not c.startswith("_")]
    return df.select(
        F.lit(entity).alias("entity"),
        F.col(key).cast("string").alias("record_key"),
        F.col("_dq_errors").alias("dq_errors"),
        F.to_json(F.struct(*business)).alias("record"),
        "_source_file",
        "_ingested_at",
        F.current_timestamp().alias("quarantined_at"),
    )


def _repairs(*items: tuple[Column, str]) -> Column:
    """_repairs tömb: a végrehajtott javítások nevei."""
    return F.array_compact(F.array(*[F.when(cond, F.lit(name)) for cond, name in items]))


# --- Törzsadatok ---------------------------------------------------------------------------


def clean_master(df: DataFrame) -> DataFrame:
    """Törzsadat a bronze-ból: szövegek tisztítása, metaadat elhagyása."""
    return trim_strings(df).drop(*METADATA_COLUMNS)


def machine_line_history(machines: DataFrame, moves: DataFrame) -> DataFrame:
    """Gépenként a gyártósor-hozzárendelés érvényességi intervallumai (4.05 lecke).

    valid_from <= t < valid_to; a nem költözött gépeknek egy, 1900-tól 9999-ig tartó intervallum.
    """
    moves = moves.withColumn("move_date", F.to_date("move_date"))
    w = Window.partitionBy("machine_id").orderBy("move_date")
    far_past, far_future = F.lit("1900-01-01").cast("date"), F.lit("9999-12-31").cast("date")

    unmoved = machines.join(moves.select("machine_id").distinct(), "machine_id", "left_anti").select(
        "machine_id", "line_id", far_past.alias("valid_from"), far_future.alias("valid_to")
    )
    before_first = (
        moves.withColumn("_rn", F.row_number().over(w))
        .where(F.col("_rn") == 1)
        .select(
            "machine_id",
            F.col("from_line_id").alias("line_id"),
            far_past.alias("valid_from"),
            F.col("move_date").alias("valid_to"),
        )
    )
    after_each = moves.select(
        "machine_id",
        F.col("to_line_id").alias("line_id"),
        F.col("move_date").alias("valid_from"),
        F.coalesce(F.lead("move_date").over(w), far_future).alias("valid_to"),
    )
    return (
        unmoved.unionByName(before_first)
        .unionByName(after_each)
        .withColumn("is_current", F.col("valid_to") == far_future)
    )


# --- Mozgásadatok --------------------------------------------------------------------------


def clean_production_orders(bronze: DataFrame, products: DataFrame, lines: DataFrame) -> DataFrame:
    """Gyártási rendelések: típus, deduplikálás, szabályok. Kimenet: _dq_errors oszloppal."""
    df = (
        trim_strings(bronze.drop("_rescued_data"))
        .transform(cast_with_check, ORDER_TYPES)
        .transform(latest_per_key, keys=["order_id"], order_cols=DEDUP_ORDER)
        .withColumn("_repairs", F.array().cast("array<string>"))
        .transform(with_reference_flag, products, "product_id", "_product_exists")
        .transform(with_reference_flag, lines, "line_id", "_line_exists")
    )
    rules = {
        "missing_order_id": F.col("order_id").isNotNull(),
        "missing_product_id": F.col("product_id").isNotNull(),
        "unknown_product_id": F.col("_product_exists").isNull() | F.col("_product_exists"),
        "unknown_line_id": F.col("_line_exists"),
        "negative_quantity": (F.col("produced_qty") >= 0) & (F.col("planned_qty") > 0),
        "negative_scrap": F.col("scrap_qty") >= 0,
        "invalid_status": F.col("status").isin(ORDER_STATUSES),
    }
    return df.transform(with_dq_errors, rules).drop("_product_exists", "_line_exists")


def clean_downtime_events(bronze: DataFrame, machines: DataFrame) -> DataFrame:
    """Állásidők: típus, deduplikálás, javítások (felcserélt időpont, okkód a leírásból), szabályok."""
    code_from_description = F.create_map(
        *[F.lit(x) for code, desc in REASON_CODES.items() for x in (desc, code)]
    )
    known_code = F.col("reason_code").isin(list(REASON_CODES))
    swapped = F.col("end_ts") < F.col("start_ts")
    derivable = ~known_code & code_from_description[F.col("reason_description")].isNotNull()

    df = (
        trim_strings(bronze.drop("_rescued_data"))
        .transform(cast_with_check, DOWNTIME_TYPES)
        .transform(latest_per_key, keys=["event_id"], order_cols=DEDUP_ORDER)
        .withColumn(
            "_repairs", _repairs((swapped, "swapped_start_end"), (derivable, "reason_code_from_description"))
        )
        .withColumns(
            {
                "start_ts": F.when(swapped, F.col("end_ts")).otherwise(F.col("start_ts")),
                "end_ts": F.when(swapped, F.col("start_ts")).otherwise(F.col("end_ts")),
                "reason_code": F.when(
                    derivable, code_from_description[F.col("reason_description")]
                ).otherwise(F.col("reason_code")),
            }
        )
        .transform(with_reference_flag, machines, "machine_id", "_machine_exists")
    )
    rules = {
        "missing_event_id": F.col("event_id").isNotNull(),
        "unknown_machine_id": F.col("_machine_exists"),
        "unknown_reason_code": F.col("reason_code").isin(list(REASON_CODES)),
        "missing_timestamps": F.col("start_ts").isNotNull() & F.col("end_ts").isNotNull(),
        "invalid_category": F.col("category").isin("Planned", "Unplanned"),
    }
    return df.transform(with_dq_errors, rules).drop("_machine_exists")


def clean_maintenance_orders(bronze: DataFrame, machines: DataFrame, technicians: DataFrame) -> DataFrame:
    """Munkalapok: típus, deduplikálás, szabályok. A hiányzó technikus megengedett (gold: ismeretlen)."""
    df = (
        trim_strings(bronze.drop("_rescued_data"))
        .transform(cast_with_check, MAINTENANCE_TYPES)
        .transform(latest_per_key, keys=["wo_id"], order_cols=DEDUP_ORDER)
        .withColumn("_repairs", F.array().cast("array<string>"))
        .transform(with_reference_flag, machines, "machine_id", "_machine_exists")
        .transform(with_reference_flag, technicians, "technician_id", "_technician_exists")
    )
    rules = {
        "missing_wo_id": F.col("wo_id").isNotNull(),
        "unknown_machine_id": F.col("_machine_exists"),
        "unknown_technician_id": F.col("_technician_exists").isNull() | F.col("_technician_exists"),
        "invalid_wo_type": F.col("wo_type").isin(WO_TYPES),
        "labor_hours_out_of_range": F.col("labor_hours").between(0, MAX_LABOR_HOURS),
        "completed_before_created": F.col("completed_ts").isNull()
        | (F.col("completed_ts") >= F.col("created_ts")),
    }
    return df.transform(with_dq_errors, rules).drop("_machine_exists", "_technician_exists")


def clean_part_usage(bronze: DataFrame, valid_orders: DataFrame, parts: DataFrame) -> DataFrame:
    """Alkatrész-felhasználás. A munkalapnak az ÉRVÉNYES munkalapok között kell lennie –
    ha a munkalap karanténba került, a hozzá tartozó felhasználás is oda kerül (árva sor)."""
    df = (
        trim_strings(bronze.drop("_rescued_data"))
        .transform(cast_with_check, USAGE_TYPES)
        .transform(latest_per_key, keys=["usage_id"], order_cols=DEDUP_ORDER)
        .withColumn("_repairs", F.array().cast("array<string>"))
        .transform(with_reference_flag, valid_orders, "wo_id", "_wo_exists")
        .transform(with_reference_flag, parts, "part_id", "_part_exists")
    )
    rules = {
        "missing_usage_id": F.col("usage_id").isNotNull(),
        "orphan_wo_id": F.col("_wo_exists"),
        "unknown_part_id": F.col("_part_exists"),
        "non_positive_quantity": F.col("quantity") > 0,
    }
    return df.transform(with_dq_errors, rules).drop("_wo_exists", "_part_exists")
