"""Gold réteg: csillagséma (dimenziók + ténytáblák) és KPI-táblák a silver adatból.

A 2. modul Neon-adattárházának (dwh, mart) megfelelője, PySparkkal. Minden függvény tiszta
transzformáció; a job-notebook írja ki az eredményt (teljes felülírás – a gold mindig
újraszámolható a silverből).

Kulcsok: helyettesítő kulcsok (…_key) a természetes kulcs szerinti sorszámmal – stabilak, amíg
a természetes kulcsok halmaza nem változik. Minden dimenzióban van -1-es "ismeretlen" tag (2.05).
"""

from datetime import date

from pyspark.sql import Column, DataFrame, SparkSession
from pyspark.sql import functions as F
from pyspark.sql.window import Window

from maintenance_pipeline.silver import REASON_CODES
from maintenance_pipeline.transforms import with_duration_min, with_shift

UNKNOWN_KEY = -1
CALENDAR_START = date(2025, 1, 1)
CALENDAR_END = date(2025, 12, 31)

# 2025-ös magyar munkaszüneti napok és áthelyezések (2.05 lecke)
SPECIAL_DAYS_2025 = {
    "2025-01-01": ("Ünnepnap", "Újév"),
    "2025-03-15": ("Ünnepnap", "Nemzeti ünnep"),
    "2025-04-18": ("Ünnepnap", "Nagypéntek"),
    "2025-04-20": ("Ünnepnap", "Húsvétvasárnap"),
    "2025-04-21": ("Ünnepnap", "Húsvéthétfő"),
    "2025-05-01": ("Ünnepnap", "A munka ünnepe"),
    "2025-05-02": ("Pihenőnap", "Áthelyezett pihenőnap"),
    "2025-05-17": ("Áthelyezett munkanap", "Ledolgozós szombat"),
    "2025-06-08": ("Ünnepnap", "Pünkösdvasárnap"),
    "2025-06-09": ("Ünnepnap", "Pünkösdhétfő"),
    "2025-08-20": ("Ünnepnap", "Államalapítás ünnepe"),
    "2025-10-18": ("Áthelyezett munkanap", "Ledolgozós szombat"),
    "2025-10-23": ("Ünnepnap", "Nemzeti ünnep"),
    "2025-10-24": ("Pihenőnap", "Áthelyezett pihenőnap"),
    "2025-11-01": ("Ünnepnap", "Mindenszentek"),
    "2025-12-13": ("Áthelyezett munkanap", "Ledolgozós szombat"),
    "2025-12-24": ("Pihenőnap", "Áthelyezett pihenőnap (Szenteste)"),
    "2025-12-25": ("Ünnepnap", "Karácsony"),
    "2025-12-26": ("Ünnepnap", "Karácsony"),
}
MONTHS_HU = ["január", "február", "március", "április", "május", "június", "július",
             "augusztus", "szeptember", "október", "november", "december"]  # fmt: skip
DAYS_HU = ["hétfő", "kedd", "szerda", "csütörtök", "péntek", "szombat", "vasárnap"]

FAILURE_CODES = ["MF", "EF"]


# --- Segédfüggvények ----------------------------------------------------------------------------


def date_key(col: str | Column) -> Column:
    """Dátumkulcs (yyyymmdd egész szám); hiányzó dátumnál -1."""
    c = F.col(col) if isinstance(col, str) else col
    return F.coalesce(F.date_format(c, "yyyyMMdd").cast("int"), F.lit(UNKNOWN_KEY))


def with_surrogate_key(df: DataFrame, key_name: str, order_cols: list[str]) -> DataFrame:
    """Helyettesítő kulcs 1-től, a természetes kulcs szerinti sorrendben (determinisztikus)."""
    w = Window.orderBy(*order_cols)
    return df.select(F.row_number().over(w).alias(key_name), *df.columns)


def add_unknown_member(df: DataFrame, key_name: str, labels: dict[str, object]) -> DataFrame:
    """A -1-es "ismeretlen" tag hozzáadása; a meg nem adott oszlopok NULL-ok."""
    spark = df.sparkSession
    values = {key_name: UNKNOWN_KEY, **labels}
    row = spark.range(1).select(
        *[F.lit(values.get(f.name)).cast(f.dataType).alias(f.name) for f in df.schema.fields]
    )
    return df.unionByName(row)


def _lookup(
    fact: DataFrame, dim: DataFrame, natural: str, key: str, fact_col: str | None = None
) -> DataFrame:
    """Dimenziókulcs a tényhez természetes kulcs alapján; ha nincs találat: -1."""
    fact_col = fact_col or natural
    d = dim.where(F.col(key) != UNKNOWN_KEY).select(F.col(natural).alias(f"_{key}_nat"), key)
    return (
        fact.join(d, fact[fact_col] == d[f"_{key}_nat"], "left")
        .drop(f"_{key}_nat")
        .withColumn(key, F.coalesce(F.col(key), F.lit(UNKNOWN_KEY)))
    )


def _machine_lookup(fact: DataFrame, dim_machine: DataFrame, ts_col: str) -> DataFrame:
    """SCD 2 gépkulcs: az a verzió, amelyik az esemény időpontjában érvényes (4.05 range join)."""
    d = dim_machine.where(F.col("machine_key") != UNKNOWN_KEY).select(
        F.col("machine_id").alias("_m_id"), "machine_key", "valid_from", "valid_to",
        F.col("line_id").alias("_m_line_id"),
    )  # fmt: skip
    cond = (
        (fact["machine_id"] == d["_m_id"])
        & (fact[ts_col] >= d["valid_from"])
        & (fact[ts_col] < d["valid_to"])
    )
    return (
        fact.join(d, cond, "left")
        .drop("_m_id", "valid_from", "valid_to")
        .withColumn("machine_key", F.coalesce(F.col("machine_key"), F.lit(UNKNOWN_KEY)))
    )


# --- Dimenziók --------------------------------------------------------------------------------------


def build_dim_date(spark: SparkSession, start: date = CALENDAR_START, end: date = CALENDAR_END) -> DataFrame:
    """Naptár-dimenzió magyar munkarenddel (2.05 lecke): 365 nap + ismeretlen tag."""
    special = spark.createDataFrame(
        [(d, kind, name) for d, (kind, name) in SPECIAL_DAYS_2025.items()],
        "special_date STRING, kind STRING, holiday_name STRING",
    ).withColumn("special_date", F.to_date("special_date"))

    months = F.array(*[F.lit(m) for m in MONTHS_HU])
    days = F.array(*[F.lit(d) for d in DAYS_HU])
    iso_dow = ((F.dayofweek("full_date") + 5) % 7) + 1  # 1 = hétfő … 7 = vasárnap (4.02 lecke)
    weekend = iso_dow.isin(6, 7)
    day_type = F.coalesce(F.col("kind"), F.when(weekend, "Hétvége").otherwise("Munkanap"))

    dim = (
        spark.range(1)
        .select(F.explode(F.sequence(F.lit(start), F.lit(end))).alias("full_date"))
        .join(special, F.col("full_date") == F.col("special_date"), "left")
        .select(
            date_key("full_date").alias("date_key"),
            "full_date",
            F.year("full_date").alias("year"),
            F.quarter("full_date").alias("quarter"),
            F.concat(
                F.year("full_date").cast("string"), F.lit("-Q"), F.quarter("full_date").cast("string")
            ).alias("year_quarter"),
            F.month("full_date").alias("month"),
            F.element_at(months, F.month("full_date")).alias("month_name_hu"),
            F.date_format("full_date", "yyyy-MM").alias("year_month"),
            F.weekofyear("full_date").alias("iso_week"),
            F.dayofmonth("full_date").alias("day_of_month"),
            iso_dow.alias("iso_day_of_week"),
            F.element_at(days, iso_dow).alias("day_name_hu"),
            weekend.alias("is_weekend"),
            day_type.alias("day_type"),
            day_type.isin("Munkanap", "Áthelyezett munkanap").alias("is_working_day"),
            "holiday_name",
        )
    )
    return add_unknown_member(dim, "date_key", {"day_type": "Ismeretlen"})


def build_dim_line(lines: DataFrame) -> DataFrame:
    dim = with_surrogate_key(lines.select("line_id", "line_name", "area"), "line_key", ["line_id"])
    return add_unknown_member(dim, "line_key", {"line_id": "N/A", "line_name": "Ismeretlen"})


def build_dim_product(products: DataFrame) -> DataFrame:
    dim = with_surrogate_key(
        products.select("product_id", "product_name", "product_family", "std_cycle_time_sec"),
        "product_key",
        ["product_id"],
    )
    return add_unknown_member(dim, "product_key", {"product_id": "N/A", "product_name": "Ismeretlen"})


def build_dim_technician(technicians: DataFrame) -> DataFrame:
    dim = with_surrogate_key(
        technicians.select("technician_id", "technician_name", "shift", "skill"),
        "technician_key",
        ["technician_id"],
    )
    return add_unknown_member(
        dim, "technician_key", {"technician_id": "N/A", "technician_name": "Ismeretlen"}
    )


def build_dim_reason(spark: SparkSession, downtime: DataFrame) -> DataFrame:
    """Okkód-dimenzió: a referencia-kódlista, a kategóriát a tényleges adatból vesszük."""
    codes = spark.createDataFrame(list(REASON_CODES.items()), "reason_code STRING, reason_description STRING")
    categories = downtime.select("reason_code", "category").distinct()
    dim = with_surrogate_key(codes.join(categories, "reason_code", "left"), "reason_key", ["reason_code"])
    return add_unknown_member(dim, "reason_key", {"reason_code": "N/A", "reason_description": "Ismeretlen"})


def build_dim_machine(machines: DataFrame, history: DataFrame) -> DataFrame:
    """SCD 2 gépdimenzió: gépenként a gyártósor-történet minden intervalluma egy sor (2.06 lecke)."""
    attrs = machines.select(
        "machine_id", "machine_name", "machine_type", "manufacturer", "criticality", "install_date"
    )
    dim = with_surrogate_key(
        history.join(attrs, "machine_id").select(
            "machine_id",
            "machine_name",
            "machine_type",
            "manufacturer",
            "criticality",
            "install_date",
            "line_id",
            "valid_from",
            "valid_to",
            "is_current",
        ),  # fmt: skip
        "machine_key",
        ["machine_id", "valid_from"],
    )
    return add_unknown_member(dim, "machine_key", {"machine_id": "N/A", "machine_name": "Ismeretlen"})


# --- Ténytáblák -----------------------------------------------------------------------------------------


def build_fact_downtime(
    downtime: DataFrame, dim_machine: DataFrame, dim_line: DataFrame, dim_reason: DataFrame
) -> DataFrame:
    """Esemény szemcsézettség: egy sor = egy állásidő. A gyártósor az esemény IDŐPONTJÁBAN érvényes sor."""
    fact = (
        downtime.transform(with_duration_min)
        .transform(with_shift)
        .transform(_machine_lookup, dim_machine, "start_ts")
        .transform(_lookup, dim_line, "line_id", "line_key", fact_col="_m_line_id")
        .transform(_lookup, dim_reason, "reason_code", "reason_key")
    )
    return fact.select(
        "event_id",
        date_key(F.to_date("start_ts")).alias("date_key"),
        "machine_key",
        "line_key",
        "reason_key",
        "start_ts",
        "end_ts",
        F.round("duration_min", 2).alias("duration_min"),
        F.lit(1).alias("event_count"),
        "shift",
    )


def build_fact_production(orders: DataFrame, dim_line: DataFrame, dim_product: DataFrame) -> DataFrame:
    """Rendelés szemcsézettség. Csak additív mérőszámok – arányt nem tárolunk (2.04 lecke)."""
    fact = orders.transform(_lookup, dim_line, "line_id", "line_key").transform(
        _lookup, dim_product, "product_id", "product_key"
    )
    return fact.select(
        "order_id",
        date_key(F.to_date("planned_start_ts")).alias("date_key"),
        "line_key",
        "product_key",
        "status",
        "planned_qty",
        "produced_qty",
        "scrap_qty",
        (F.col("produced_qty") - F.col("scrap_qty")).alias("good_qty"),
        "planned_start_ts",
        "actual_start_ts",
        "actual_end_ts",
    )


def build_fact_maintenance(
    maintenance: DataFrame,
    usage: DataFrame,
    parts: DataFrame,
    downtime: DataFrame,
    dim_machine: DataFrame,
    dim_technician: DataFrame,
    dim_reason: DataFrame,
) -> DataFrame:
    """Halmozott pillanatkép: egy munkalap teljes életútja egy sorban (2.07 lecke).

    Az alkatrész-költséget ELŐBB munkalapra összesítjük, csak utána joinoljuk (fan-out ellen, 4.05).
    """
    parts_cost = (
        usage.join(parts.select("part_id", "unit_cost_eur"), "part_id")
        .groupBy("wo_id")
        .agg(F.round(F.sum(F.col("quantity") * F.col("unit_cost_eur")), 2).alias("parts_cost_eur"))
    )
    event_reason = downtime.select(
        F.col("event_id").alias("downtime_event_id"), F.col("reason_code").alias("_event_reason")
    )
    fact = (
        maintenance.join(parts_cost, "wo_id", "left")
        .join(event_reason, "downtime_event_id", "left")
        .withColumn(
            "_reason_code",
            F.coalesce(F.col("_event_reason"), F.when(F.col("wo_type") == "Preventive", F.lit("PM"))),
        )
        .transform(_machine_lookup, dim_machine, "created_ts")
        .transform(_lookup, dim_technician, "technician_id", "technician_key")
        .transform(_lookup, dim_reason, "reason_code", "reason_key", fact_col="_reason_code")
    )
    return fact.select(
        "wo_id",
        date_key(F.to_date("created_ts")).alias("created_date_key"),
        date_key(F.to_date("started_ts")).alias("started_date_key"),
        date_key(F.to_date("completed_ts")).alias("completed_date_key"),
        "machine_key",
        "technician_key",
        "reason_key",
        "downtime_event_id",
        "wo_type",
        "priority",
        "labor_hours",
        F.round((F.unix_timestamp("started_ts") - F.unix_timestamp("created_ts")) / 60, 2).alias(
            "response_minutes"
        ),
        F.round((F.unix_timestamp("completed_ts") - F.unix_timestamp("started_ts")) / 3600, 2).alias(
            "repair_hours"
        ),
        F.coalesce(F.col("parts_cost_eur"), F.lit(0.0)).alias("parts_cost_eur"),
    )


# --- KPI-táblák (széles, riportra kész) ---------------------------------------------------------------------


def _calendar_hours(dim_date: DataFrame) -> DataFrame:
    return (
        dim_date.where(F.col("date_key") != UNKNOWN_KEY)
        .groupBy("year_month")
        .agg((F.count("*") * 24).alias("calendar_h"))
    )


def build_kpi_line_monthly(
    fact_production: DataFrame,
    fact_downtime: DataFrame,
    dim_date: DataFrame,
    dim_line: DataFrame,
    dim_reason: DataFrame,
    dim_machine: DataFrame,
) -> DataFrame:
    """Gyártósor × hónap: gyártás, selejt, állásidő, rendelkezésre állás (a 2.7 mart view megfelelője).

    Rendelkezésre állás = 1 - nem tervezett állásóra / (gépek száma a soron × naptári órák).
    """
    months = dim_date.select("date_key", "year_month")
    prod = (
        fact_production.where(F.col("status") == "Completed")
        .join(months, "date_key")
        .groupBy("line_key", "year_month")
        .agg(F.sum("produced_qty").alias("produced_qty"), F.sum("scrap_qty").alias("scrap_qty"))
    )
    dt = (
        fact_downtime.join(months, "date_key")
        .join(dim_reason.select("reason_key", "category"), "reason_key")
        .groupBy("line_key", "year_month")
        .agg(
            (F.sum(F.when(F.col("category") == "Unplanned", F.col("duration_min"))) / 60).alias(
                "unplanned_h"
            ),
            (F.sum(F.when(F.col("category") == "Planned", F.col("duration_min"))) / 60).alias("planned_h"),
        )
    )
    machines_per_line = (
        dim_machine.where(F.col("is_current"))
        .join(dim_line.select("line_key", "line_id"), "line_id")
        .groupBy("line_key")
        .agg(F.count("*").alias("machines"))
    )
    unplanned = F.coalesce(F.col("unplanned_h"), F.lit(0.0))
    return (
        prod.join(dt, ["line_key", "year_month"], "left")
        .join(_calendar_hours(dim_date), "year_month")
        .join(machines_per_line, "line_key")
        .join(dim_line.select("line_key", "line_id", "line_name", "area"), "line_key")
        .select(
            "line_id",
            "line_name",
            "area",
            "year_month",
            "produced_qty",
            "scrap_qty",
            F.round(100 * F.col("scrap_qty") / F.col("produced_qty"), 2).alias("scrap_pct"),
            F.round(unplanned, 1).alias("unplanned_h"),
            F.round(F.coalesce(F.col("planned_h"), F.lit(0.0)), 1).alias("planned_h"),
            "calendar_h",
            "machines",
            F.round(100 * (1 - unplanned / (F.col("machines") * F.col("calendar_h"))), 2).alias(
                "availability_pct"
            ),
        )
    )


def build_kpi_machine_monthly(
    fact_downtime: DataFrame,
    fact_maintenance: DataFrame,
    dim_date: DataFrame,
    dim_machine: DataFrame,
    dim_reason: DataFrame,
) -> DataFrame:
    """Gép × hónap széles KPI-tábla (One Big Table – a Power BI-hoz is kényelmes).

    MTBF = üzemórák / meghibásodások (MF, EF); MTTR = a meghibásodások átlagos időtartama órában.
    A gép mai attribútumaival (típus, mai sor) – a gép a költözés után is egy sor marad.
    """
    months = dim_date.select("date_key", "year_month")
    machine_ids = dim_machine.select("machine_key", "machine_id")
    reasons = dim_reason.select("reason_key", "reason_code", "category")

    dt = (
        fact_downtime.join(months, "date_key")
        .join(machine_ids, "machine_key")
        .join(reasons, "reason_key")
        .groupBy("machine_id", "year_month")
        .agg(
            (F.sum(F.when(F.col("category") == "Unplanned", F.col("duration_min"))) / 60).alias(
                "unplanned_h"
            ),
            F.count(F.when(F.col("reason_code").isin(FAILURE_CODES), 1)).alias("failures"),
            (F.avg(F.when(F.col("reason_code").isin(FAILURE_CODES), F.col("duration_min"))) / 60).alias(
                "mttr_h"
            ),
        )
    )
    mnt = (
        fact_maintenance.join(months.withColumnRenamed("date_key", "created_date_key"), "created_date_key")
        .join(machine_ids, "machine_key")
        .groupBy("machine_id", "year_month")
        .agg(
            F.count("wo_id").alias("work_orders"),
            F.count(F.when(F.col("wo_type") == "Corrective", 1)).alias("corrective_orders"),
            F.sum("labor_hours").alias("labor_hours"),
            F.sum("parts_cost_eur").alias("parts_cost_eur"),
        )
    )
    current = dim_machine.where(F.col("is_current")).select(
        "machine_id", "machine_name", "machine_type", "criticality", F.col("line_id").alias("current_line_id")
    )
    grid = current.crossJoin(_calendar_hours(dim_date))  # minden gép minden hónapban – akkor is, ha 0 esemény

    unplanned = F.coalesce(F.col("unplanned_h"), F.lit(0.0))
    failures = F.coalesce(F.col("failures"), F.lit(0))
    return (
        grid.join(dt, ["machine_id", "year_month"], "left")
        .join(mnt, ["machine_id", "year_month"], "left")
        .select(
            "machine_id",
            "machine_name",
            "machine_type",
            "criticality",
            "current_line_id",
            "year_month",
            "calendar_h",
            F.round(unplanned, 2).alias("unplanned_h"),
            failures.alias("failures"),
            F.round(F.when(failures > 0, (F.col("calendar_h") - unplanned) / failures), 1).alias("mtbf_h"),
            F.round("mttr_h", 2).alias("mttr_h"),
            F.round(100 * (1 - unplanned / F.col("calendar_h")), 2).alias("availability_pct"),
            F.coalesce(F.col("work_orders"), F.lit(0)).alias("work_orders"),
            F.coalesce(F.col("corrective_orders"), F.lit(0)).alias("corrective_orders"),
            F.round(F.coalesce(F.col("labor_hours"), F.lit(0.0)), 1).alias("labor_hours"),
            F.round(F.coalesce(F.col("parts_cost_eur"), F.lit(0.0)), 2).alias("parts_cost_eur"),
        )
    )
