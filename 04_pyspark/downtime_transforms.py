"""Újrahasználható DataFrame-transzformációk az állásidő-adatokhoz (4.07 lecke).

Minden függvény DataFrame-et kap és DataFrame-et ad vissza, nem olvas táblát,
és nem ír sehova -> önállóan tesztelhető, és .transform()-mal láncolható.
"""

from pyspark.sql import DataFrame
from pyspark.sql import functions as F

FAILURE_CODES = ["MF", "EF"]


def with_duration_min(df: DataFrame) -> DataFrame:
    """Hozzáadja a duration_min oszlopot (end_ts - start_ts, percben)."""
    return df.withColumn(
        "duration_min",
        (F.unix_timestamp("end_ts") - F.unix_timestamp("start_ts")) / 60,
    )


def with_shift(df: DataFrame, ts_col: str = "start_ts") -> DataFrame:
    """Műszak a kezdés órája alapján: A 6-14, B 14-22, C 22-6."""
    hour = F.hour(ts_col)
    return df.withColumn(
        "shift",
        F.when(hour.between(6, 13), "A")
        .when(hour.between(14, 21), "B")
        .otherwise("C"),
    )


def only_unplanned(df: DataFrame) -> DataFrame:
    """Csak a nem tervezett állásidők."""
    return df.where(F.col("category") == "Unplanned")


def only_failures(df: DataFrame, min_minutes: float = 0) -> DataFrame:
    """Gépi és elektromos hibák, legalább min_minutes hosszúak."""
    is_failure = F.col("reason_code").isin(FAILURE_CODES)
    is_long_enough = F.col("duration_min") >= min_minutes
    return df.where(is_failure & is_long_enough)
