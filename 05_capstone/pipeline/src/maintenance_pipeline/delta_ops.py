"""Delta-műveletek: írás, upsert, insert-only, SCD 2 MERGE (4.09–4.11 leckék alapján).

Ezek a függvények írnak táblába – a transzformációk (bronze/silver/gold modulok)
viszont nem; azok DataFrame-et kapnak és adnak vissza (4.07).
"""

from delta.tables import DeltaTable
from pyspark.sql import DataFrame, SparkSession
from pyspark.sql import functions as F

from maintenance_pipeline.logging_utils import get_logger

log = get_logger(__name__)


def table_exists(spark: SparkSession, table_name: str) -> bool:
    """Létezik-e a tábla."""
    return spark.catalog.tableExists(table_name)


def last_operation_metrics(spark: SparkSession, table_name: str) -> dict:
    """A tábla utolsó műveletének neve és metrikái a history-ból."""
    row = DeltaTable.forName(spark, table_name).history(1).first()
    return {"operation": row["operation"], **(row["operationMetrics"] or {})}


def overwrite_table(df: DataFrame, table_name: str) -> None:
    """Teljes felülírás (kis dimenziókhoz, gold-táblákhoz). Idempotens."""
    df.write.mode("overwrite").option("overwriteSchema", "true").saveAsTable(table_name)
    log.info("overwrite kész: %s", table_name)


def replace_where(df: DataFrame, table_name: str, condition: str) -> None:
    """A tábla feltételnek megfelelő részének cseréje (pl. a karantén egy entitása). Idempotens."""
    if not table_exists(df.sparkSession, table_name):
        df.write.saveAsTable(table_name)
    else:
        df.write.mode("overwrite").option("replaceWhere", condition).saveAsTable(table_name)
    log.info("replace_where kész: %s [%s]", table_name, condition)


def upsert(
    spark: SparkSession,
    source: DataFrame,
    table_name: str,
    keys: list[str],
    update_only_changed: bool = True,
) -> dict:
    """SCD 1 upsert: létező kulcs -> frissítés, új kulcs -> beszúrás.

    Ha a tábla még nem létezik, létrehozza a forrásból. A forrásnak kulcsonként
    egyedinek kell lennie (deduplikálás előtte!).
    """
    if not table_exists(spark, table_name):
        source.write.saveAsTable(table_name)
        log.info("létrehozva: %s (%d sor)", table_name, spark.table(table_name).count())
        return last_operation_metrics(spark, table_name)

    on = " AND ".join(f"t.{k} = s.{k}" for k in keys)
    value_cols = [c for c in source.columns if c not in keys]
    merge = DeltaTable.forName(spark, table_name).alias("t").merge(source.alias("s"), on)

    if value_cols:
        condition = None
        if update_only_changed:
            condition = " OR ".join(f"NOT (t.{c} <=> s.{c})" for c in value_cols)
        merge = merge.whenMatchedUpdate(condition=condition, set={c: f"s.{c}" for c in value_cols})

    merge.whenNotMatchedInsertAll().execute()
    metrics = last_operation_metrics(spark, table_name)
    log.info(
        "upsert kész: %s | beszúrt: %s, frissített: %s",
        table_name,
        metrics.get("numTargetRowsInserted"),
        metrics.get("numTargetRowsUpdated"),
    )
    return metrics


def insert_new(spark: SparkSession, source: DataFrame, table_name: str, keys: list[str]) -> dict:
    """Insert-only MERGE: csak az új kulcsokat szúrja be (idempotens eseménybetöltés)."""
    if not table_exists(spark, table_name):
        source.write.saveAsTable(table_name)
        log.info("létrehozva: %s", table_name)
        return last_operation_metrics(spark, table_name)

    on = " AND ".join(f"t.{k} = s.{k}" for k in keys)
    (
        DeltaTable.forName(spark, table_name)
        .alias("t")
        .merge(source.alias("s"), on)
        .whenNotMatchedInsertAll()
        .execute()
    )
    metrics = last_operation_metrics(spark, table_name)
    log.info("insert_new kész: %s | beszúrt: %s", table_name, metrics.get("numTargetRowsInserted"))
    return metrics


def scd2_merge(
    spark: SparkSession,
    source: DataFrame,
    table_name: str,
    key: str,
    tracked: list[str],
) -> dict:
    """SCD 2 MERGE "staged union" mintával (4.10 lecke).

    A source-ban kell egy effective_date oszlop. A céltáblában: valid_from, valid_to, is_current.
    """
    current = spark.table(table_name).where("is_current").select(key, *tracked)

    same = F.lit(True)
    for c in tracked:
        same = same & F.col(f"s.{c}").eqNullSafe(F.col(f"t.{c}"))

    changed = (
        source.alias("s")
        .join(current.alias("t"), F.col(f"s.{key}") == F.col(f"t.{key}"), "inner")
        .where(~same)
        .select([F.col(f"s.{c}") for c in source.columns])
    )
    staged = source.withColumn("merge_key", F.col(key)).unionByName(
        changed.withColumn("merge_key", F.lit(None).cast("string"))
    )

    change_cond = " OR ".join(f"NOT (t.{c} <=> s.{c})" for c in tracked)
    insert_cols = [c for c in source.columns if c != "effective_date"]

    (
        DeltaTable.forName(spark, table_name)
        .alias("t")
        .merge(staged.alias("s"), f"t.{key} = s.merge_key AND t.is_current = true")
        .whenMatchedUpdate(condition=change_cond, set={"is_current": "false", "valid_to": "s.effective_date"})
        .whenNotMatchedInsert(
            values={
                **{c: f"s.{c}" for c in insert_cols},
                "valid_from": "s.effective_date",
                "valid_to": "DATE'9999-12-31'",
                "is_current": "true",
            }
        )
        .execute()
    )
    metrics = last_operation_metrics(spark, table_name)
    log.info(
        "scd2_merge kész: %s | új verzió/kulcs: %s, lezárt: %s",
        table_name,
        metrics.get("numTargetRowsInserted"),
        metrics.get("numTargetRowsUpdated"),
    )
    return metrics
