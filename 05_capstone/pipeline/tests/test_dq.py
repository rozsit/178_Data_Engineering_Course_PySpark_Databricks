import pytest
from pyspark.sql import functions as F

from maintenance_pipeline.dq import (
    ERROR,
    WARN,
    CheckResult,
    check_condition,
    check_foreign_key,
    check_range,
    check_unique,
    check_unknown_ratio,
    failed,
    raise_on_errors,
)


def test_check_unique_detects_duplicates(spark):
    df = spark.createDataFrame([("A",), ("A",), ("B",)], "id STRING")
    result = check_unique(df, "t", ["id"])
    assert not result.passed
    assert result.observed == 1  # egy kulcs duplikált


def test_check_foreign_key_finds_orphans(spark):
    fact = spark.createDataFrame([(1,), (2,), (3,)], "machine_key INT")
    dim = spark.createDataFrame([(1,), (2,)], "machine_key INT")
    result = check_foreign_key(fact, "fact", "machine_key", dim, "machine_key")
    assert not result.passed
    assert result.observed == 1


def test_check_range_treats_null_as_violation(spark):
    df = spark.createDataFrame([(5.0,), (30.0,), (None,)], "hours DOUBLE")
    assert check_range(df, "t", "hours", 0, 24).observed == 2


def test_check_condition(spark):
    df = spark.createDataFrame([(1, 2), (3, 1)], "start INT, end INT")
    assert check_condition(df, "t", "end_after_start", F.col("end") >= F.col("start")).observed == 1


def test_check_unknown_ratio(spark):
    df = spark.createDataFrame([(-1,), (1,), (2,), (3,)], "k INT")
    result = check_unknown_ratio(df, "t", "k", max_ratio=0.1)
    assert result.observed == 0.25
    assert not result.passed
    assert result.severity == WARN


def test_raise_on_errors_ignores_warnings():
    ok = CheckResult("unique", "t", ERROR, True, 0, "0")
    warning = CheckResult("unknown_ratio", "t", WARN, False, 0.1, "<= 0.05")
    raise_on_errors([ok, warning])  # nem dob kivételt
    assert failed([ok, warning]) == [warning]


def test_raise_on_errors_raises_for_failed_error():
    bad = CheckResult("unique", "fact", ERROR, False, 3, "0 duplikált kulcs", "event_id")
    with pytest.raises(RuntimeError, match="fact: unique"):
        raise_on_errors([bad])
