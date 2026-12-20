from datetime import date, datetime

from maintenance_pipeline.gold import (
    UNKNOWN_KEY,
    add_unknown_member,
    build_dim_date,
    build_dim_line,
    build_dim_machine,
    build_dim_reason,
    build_fact_downtime,
    with_surrogate_key,
)


def test_dim_date_hungarian_calendar_2025(spark):
    dim = build_dim_date(spark)
    assert dim.count() == 366  # 365 nap + ismeretlen tag
    assert dim.where("is_working_day").count() == 252

    oct23 = dim.where("full_date = DATE'2025-10-23'").first()
    assert oct23.date_key == 20251023
    assert oct23.day_type == "Ünnepnap"
    assert oct23.day_name_hu == "csütörtök"
    assert oct23.month_name_hu == "október"
    assert oct23.year_quarter == "2025-Q4"

    saturday_workday = dim.where("full_date = DATE'2025-12-13'").first()
    assert saturday_workday.is_weekend and saturday_workday.is_working_day


def test_surrogate_key_and_unknown_member(spark):
    df = spark.createDataFrame([("L02", "B"), ("L01", "A")], "line_id STRING, line_name STRING")
    dim = add_unknown_member(with_surrogate_key(df, "line_key", ["line_id"]), "line_key", {"line_id": "N/A"})
    got = sorted((r.line_key, r.line_id) for r in dim.collect())
    assert got == [(UNKNOWN_KEY, "N/A"), (1, "L01"), (2, "L02")]


def test_fact_downtime_uses_line_valid_at_event_time(spark):
    lines = spark.createDataFrame(
        [("L01", "Line 1", "SMT"), ("L02", "Line 2", "SMT")], "line_id STRING, line_name STRING, area STRING"
    )
    machines = spark.createDataFrame(
        [("M1", "Press 1", "Press", "X", "A", date(2020, 1, 1))],
        "machine_id STRING, machine_name STRING, machine_type STRING, manufacturer STRING, "
        "criticality STRING, install_date DATE",
    )
    history = spark.createDataFrame(
        [
            ("M1", "L01", date(1900, 1, 1), date(2025, 3, 1), False),
            ("M1", "L02", date(2025, 3, 1), date(9999, 12, 31), True),
        ],
        "machine_id STRING, line_id STRING, valid_from DATE, valid_to DATE, is_current BOOLEAN",
    )
    downtime = spark.createDataFrame(
        [
            (1, "M1", datetime(2025, 2, 10, 8, 0), datetime(2025, 2, 10, 9, 0), "MF", "Unplanned"),
            (2, "M1", datetime(2025, 4, 10, 8, 0), datetime(2025, 4, 10, 8, 30), "XX", "Unplanned"),
        ],
        "event_id BIGINT, machine_id STRING, start_ts TIMESTAMP, end_ts TIMESTAMP, reason_code STRING, "
        "category STRING",
    )
    dim_line = build_dim_line(lines)
    dim_machine = build_dim_machine(machines, history)
    dim_reason = build_dim_reason(spark, downtime)

    fact = build_fact_downtime(downtime, dim_machine, dim_line, dim_reason)
    line_of = {r.line_key: r.line_id for r in dim_line.collect()}
    rows = {r.event_id: r for r in fact.collect()}

    assert fact.count() == 2  # a join nem vesztett és nem duplikált sort
    assert line_of[rows[1].line_key] == "L01"  # költözés előtt
    assert line_of[rows[2].line_key] == "L02"  # költözés után
    assert rows[1].duration_min == 60
    assert rows[1].date_key == 20250210
    assert rows[2].reason_key == UNKNOWN_KEY  # ismeretlen okkód -> -1
