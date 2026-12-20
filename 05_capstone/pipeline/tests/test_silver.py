import json
from datetime import date, datetime

from pyspark.sql import functions as F

from maintenance_pipeline.silver import (
    cast_with_check,
    clean_downtime_events,
    clean_part_usage,
    clean_production_orders,
    machine_line_history,
    split_valid,
    to_quarantine,
    trim_strings,
    with_dq_errors,
)

T1 = datetime(2026, 1, 1, 8, 0)
T2 = datetime(2026, 1, 1, 9, 0)
META = "_ingested_at TIMESTAMP, _source_file STRING"


def by_key(df, key):
    """{kulcs: sor} szótár az egyszerű ellenőrzéshez."""
    return {r[key]: r for r in df.collect()}


# --- építőkövek ------------------------------------------------------------------------


def test_trim_strings_trims_and_turns_empty_into_null(spark):
    df = spark.createDataFrame([("  ASM ", "   ", 1)], "a STRING, b STRING, n INT")
    row = trim_strings(df).first()
    assert row.a == "ASM"
    assert row.b is None
    assert row.n == 1


def test_cast_with_check_records_invalid_values_but_not_nulls(spark):
    df = spark.createDataFrame([("10",), ("12a",), (None,)], "qty STRING")
    rows = df.transform(cast_with_check, {"qty": "int"}).collect()
    assert [(r.qty, r._cast_errors) for r in rows] == [(10, []), (None, ["invalid_qty"]), (None, [])]


def test_with_dq_errors_treats_null_condition_as_failure(spark):
    df = spark.createDataFrame([(5,), (None,)], "qty INT").withColumn(
        "_cast_errors", F.array().cast("array<string>")
    )
    rows = df.transform(with_dq_errors, {"qty_positive": F.col("qty") > 0}).collect()
    assert [r._dq_errors for r in rows] == [[], ["qty_positive"]]


def test_split_valid(spark):
    df = spark.createDataFrame([(1, []), (2, ["x"])], "id INT, _dq_errors ARRAY<STRING>")
    valid, invalid = split_valid(df)
    assert [r.id for r in valid.collect()] == [1]
    assert "_dq_errors" not in valid.columns
    assert [r.id for r in invalid.collect()] == [2]


def test_to_quarantine_keeps_only_business_columns_in_record(spark):
    df = spark.createDataFrame(
        [("O1", 5, ["negative_scrap"], [], T1, "f.csv")],
        f"order_id STRING, qty INT, _dq_errors ARRAY<STRING>, _repairs ARRAY<STRING>, {META}",
    )
    row = to_quarantine(df, "production_orders", "order_id").first()
    assert row.entity == "production_orders"
    assert row.record_key == "O1"
    assert row.dq_errors == ["negative_scrap"]
    assert json.loads(row.record) == {"order_id": "O1", "qty": 5}


# --- gyártási rendelések -----------------------------------------------------------------

ORDER_SCHEMA = (
    "order_id STRING, line_id STRING, product_id STRING, planned_qty STRING, produced_qty STRING, "
    "scrap_qty STRING, planned_start_ts STRING, actual_start_ts STRING, actual_end_ts STRING, "
    f"status STRING, {META}"
)


def order_row(order_id, product_id="P1", produced="100", scrap="2", ingested=T1):
    ts = "2025-01-01 06:00:00"
    return (order_id, "L1", product_id, "100", produced, scrap, ts, ts, ts, "Completed", ingested, "f.csv")


def test_clean_production_orders(spark):
    bronze = spark.createDataFrame(
        [
            order_row("O1", produced="90", ingested=T1),
            order_row("O1", produced="95", ingested=T2),  # újabb változat
            order_row("O2", product_id=None),
            order_row("O3", product_id="P9"),
            order_row("O4", scrap="-1"),
            order_row("O5", produced="1x"),
        ],
        ORDER_SCHEMA,
    )
    products = spark.createDataFrame([("P1",)], "product_id STRING")
    lines = spark.createDataFrame([("L1",)], "line_id STRING")

    result = by_key(clean_production_orders(bronze, products, lines), "order_id")

    assert len(result) == 5  # O1 deduplikálva
    assert result["O1"].produced_qty == 95
    assert result["O1"]._dq_errors == []
    assert result["O2"]._dq_errors == ["missing_product_id"]
    assert result["O3"]._dq_errors == ["unknown_product_id"]
    assert result["O4"]._dq_errors == ["negative_scrap"]
    assert "invalid_produced_qty" in result["O5"]._dq_errors


# --- állásidők ------------------------------------------------------------------------------

DOWNTIME_SCHEMA = (
    "event_id STRING, machine_id STRING, start_ts STRING, end_ts STRING, reason_code STRING, "
    f"reason_description STRING, category STRING, {META}"
)


def dt_row(event_id, start, end, code, description, machine="M1", category="Unplanned"):
    return (
        event_id,
        machine,
        f"2025-01-01 {start}",
        f"2025-01-01 {end}",
        code,
        description,
        category,
        T1,
        "a",
    )


def test_clean_downtime_events_repairs_and_rules(spark):
    bronze = spark.createDataFrame(
        [
            dt_row("1", "06:00:00", "06:30:00", "MF", "Mechanical failure"),
            dt_row("2", "08:00:00", "07:00:00", "EF", "Electrical failure"),  # felcserélt időpont
            dt_row("3", "09:00:00", "09:10:00", "XX", "Mechanical failure"),  # kód a leírásból
            dt_row("4", "10:00:00", "10:10:00", "XX", "Something else"),  # nem kikövetkeztethető
            dt_row("5", "11:00:00", "11:10:00", "CL", "Cleaning", machine="M9", category="Planned"),
        ],
        DOWNTIME_SCHEMA,
    )
    machines = spark.createDataFrame([("M1",)], "machine_id STRING")

    result = by_key(clean_downtime_events(bronze, machines), "event_id")

    assert result[1]._repairs == [] and result[1]._dq_errors == []
    # felcserélt időpont: visszacserélve, és jelölve
    assert result[2].start_ts == datetime(2025, 1, 1, 7, 0)
    assert result[2].end_ts == datetime(2025, 1, 1, 8, 0)
    assert result[2]._repairs == ["swapped_start_end"]
    # ismeretlen kód, de a leírásból kikövetkeztethető
    assert result[3].reason_code == "MF"
    assert result[3]._repairs == ["reason_code_from_description"]
    assert result[3]._dq_errors == []
    # ismeretlen kód, nem kikövetkeztethető -> karantén
    assert result[4]._dq_errors == ["unknown_reason_code"]
    # nem létező gép
    assert result[5]._dq_errors == ["unknown_machine_id"]


# --- alkatrész-felhasználás ---------------------------------------------------------------


def test_clean_part_usage_orphans_go_to_quarantine(spark):
    bronze = spark.createDataFrame(
        [
            ("1", "W1", "SP1", "2", T1, "u"),
            ("2", "W2", "SP1", "1", T1, "u"),  # a munkalap nincs az érvényesek között
            ("3", "W1", "SP9", "1", T1, "u"),  # nem létező alkatrész
            ("4", "W1", "SP1", "0", T1, "u"),  # nulla mennyiség
        ],
        f"usage_id STRING, wo_id STRING, part_id STRING, quantity STRING, {META}",
    )
    valid_orders = spark.createDataFrame([("W1",)], "wo_id STRING")
    parts = spark.createDataFrame([("SP1",)], "part_id STRING")

    result = by_key(clean_part_usage(bronze, valid_orders, parts), "usage_id")

    assert result[1]._dq_errors == []
    assert result[2]._dq_errors == ["orphan_wo_id"]
    assert result[3]._dq_errors == ["unknown_part_id"]
    assert result[4]._dq_errors == ["non_positive_quantity"]


# --- gépek gyártósor-története ---------------------------------------------------------------


def test_machine_line_history(spark):
    machines = spark.createDataFrame([("M1", "L01"), ("M2", "L02")], "machine_id STRING, line_id STRING")
    moves = spark.createDataFrame(
        [("M2", "2025-03-01", "L01", "L02")],
        "machine_id STRING, move_date STRING, from_line_id STRING, to_line_id STRING",
    )

    rows = machine_line_history(machines, moves).orderBy("machine_id", "valid_from").collect()
    got = [(r.machine_id, r.line_id, r.valid_from, r.valid_to, r.is_current) for r in rows]

    assert got == [
        ("M1", "L01", date(1900, 1, 1), date(9999, 12, 31), True),
        ("M2", "L01", date(1900, 1, 1), date(2025, 3, 1), False),
        ("M2", "L02", date(2025, 3, 1), date(9999, 12, 31), True),
    ]
