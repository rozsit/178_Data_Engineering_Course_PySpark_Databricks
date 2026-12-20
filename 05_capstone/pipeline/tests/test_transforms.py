from datetime import datetime

import pytest

from maintenance_pipeline.transforms import latest_per_key, with_duration_min, with_shift


def test_latest_per_key_keeps_newest_version(spark, loaded_at):
    early, late = loaded_at
    df = spark.createDataFrame(
        [("A", 1, early), ("A", 2, late), ("B", 3, early)],
        "id STRING, value INT, loaded_at TIMESTAMP",
    )
    result = {r.id: r.value for r in latest_per_key(df, keys=["id"], order_cols=["loaded_at"]).collect()}
    assert result == {"A": 2, "B": 3}


def test_latest_per_key_uses_second_column_as_tie_breaker(spark, loaded_at):
    early, _ = loaded_at
    df = spark.createDataFrame(
        [("A", 1, early, "file_01.csv"), ("A", 2, early, "file_02.csv")],
        "id STRING, value INT, loaded_at TIMESTAMP, source STRING",
    )
    rows = latest_per_key(df, keys=["id"], order_cols=["loaded_at", "source"]).collect()
    assert [r.value for r in rows] == [2]


def test_with_duration_min(spark):
    df = spark.createDataFrame(
        [(datetime(2025, 1, 1, 6, 0), datetime(2025, 1, 1, 7, 30))],
        "start_ts TIMESTAMP, end_ts TIMESTAMP",
    )
    assert df.transform(with_duration_min).first().duration_min == 90


@pytest.mark.parametrize(
    ("hour", "minute", "expected"),
    [(5, 59, "C"), (6, 0, "A"), (13, 59, "A"), (14, 0, "B"), (21, 59, "B"), (22, 0, "C")],
)
def test_with_shift_boundaries(spark, hour, minute, expected):
    df = spark.createDataFrame([(datetime(2025, 1, 1, hour, minute),)], "start_ts TIMESTAMP")
    assert df.transform(with_shift).first().shift == expected
