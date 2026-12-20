"""Általános, újrahasznosítható DataFrame-transzformációk (4.04, 4.07 leckék alapján).

Minden függvény: DataFrame be, DataFrame ki; nem olvas táblát, nem ír sehova.
"""

from pyspark.sql import DataFrame
from pyspark.sql import functions as F
from pyspark.sql.window import Window


def latest_per_key(df: DataFrame, keys: list[str], order_cols: list[str]) -> DataFrame:
    """Kulcsonként a legfrissebb sor (determinisztikus deduplikálás).

    order_cols: csökkenő sorrendben értelmezett oszlopok; az utolsó legyen egyértelmű holtverseny-feloldó.
    """
    w = Window.partitionBy(*keys).orderBy(*[F.col(c).desc() for c in order_cols])
    return df.withColumn("_rn", F.row_number().over(w)).where(F.col("_rn") == 1).drop("_rn")


def with_duration_min(df: DataFrame, start_col: str = "start_ts", end_col: str = "end_ts") -> DataFrame:
    """duration_min oszlop: (end - start) percben."""
    return df.withColumn(
        "duration_min",
        (F.unix_timestamp(end_col) - F.unix_timestamp(start_col)) / 60,
    )


def with_shift(df: DataFrame, ts_col: str = "start_ts") -> DataFrame:
    """Műszak a kezdés órája alapján: A 6-14, B 14-22, C 22-6."""
    hour = F.hour(ts_col)
    return df.withColumn(
        "shift",
        F.when(hour.between(6, 13), "A").when(hour.between(14, 21), "B").otherwise("C"),
    )
