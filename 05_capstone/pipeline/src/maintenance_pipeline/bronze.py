"""Bronze réteg: a források hű másolata Delta-táblákban, betöltési metaadattal.

- Mozgásadatok: fájlok a landing Volume-ból, Auto Loaderrel (inkrementális, idempotens).
  Minden oszlop szövegként érkezik – a típusosítás és a tisztítás a silver dolga.
- Törzsadatok: teljes pillanatkép (snapshot) a Neonból JDBC-vel, vagy fájlból; minden futás felülírja.
"""

from pyspark.sql import DataFrame, SparkSession
from pyspark.sql import functions as F

from maintenance_pipeline.config import PipelineConfig
from maintenance_pipeline.delta_ops import overwrite_table, table_exists
from maintenance_pipeline.logging_utils import get_logger

log = get_logger(__name__)

# Entitásonként a landing fájlformátuma
FILE_FORMATS = {
    "production_orders": "csv",
    "downtime_events": "json",
    "maintenance_orders": "csv",
    "maintenance_part_usage": "csv",
}


# --- Transzformációk (táblát nem olvasnak, nem írnak) -------------------------------


def with_file_metadata(df: DataFrame) -> DataFrame:
    """Betöltési metaadat fájlos forráshoz: mikor és melyik fájlból jött a sor."""
    return df.withColumns(
        {
            "_ingested_at": F.current_timestamp(),
            "_source_file": F.col("_metadata.file_path"),
        }
    )


def with_source_metadata(df: DataFrame, source: str) -> DataFrame:
    """Betöltési metaadat nem fájlos forráshoz (pl. adatbázis)."""
    return df.withColumns(
        {
            "_ingested_at": F.current_timestamp(),
            "_source_file": F.lit(source),
        }
    )


# --- Mozgásadatok: Auto Loader -------------------------------------------------------


def ingest_landing_files(spark: SparkSession, cfg: PipelineConfig, entity: str) -> int:
    """Az entitás landing-mappájának ÚJ fájljait betölti a bronze táblába.

    Auto Loader + availableNow: csak a még fel nem dolgozott fájlokat olvassa (a checkpoint
    tartja nyilván), majd leáll. Újrafuttatva nem duplikál. Visszaadja az új sorok számát.
    """
    fmt = FILE_FORMATS[entity]
    target = cfg.table("bronze", entity)
    checkpoint = cfg.checkpoint_path(entity)
    before = spark.table(target).count() if table_exists(spark, target) else 0

    reader = (
        spark.readStream.format("cloudFiles")
        .option("cloudFiles.format", fmt)
        .option("cloudFiles.schemaLocation", f"{checkpoint}/_schema")
        .option("cloudFiles.inferColumnTypes", "false")  # minden oszlop szöveg
        .option("cloudFiles.schemaEvolutionMode", "rescue")  # váratlan oszlop -> _rescued_data
    )
    if fmt == "csv":
        reader = reader.option("header", "true")

    query = (
        reader.load(cfg.landing_path(entity))
        .transform(with_file_metadata)
        .writeStream.option("checkpointLocation", checkpoint)
        .trigger(availableNow=True)
        .toTable(target)
    )
    query.awaitTermination()

    added = spark.table(target).count() - before
    log.info("bronze %-24s +%d sor (fájlból)", entity, added)
    return added


# --- Törzsadatok: pillanatkép -----------------------------------------------------------


def jdbc_options(host: str, database: str, user: str, password: str) -> dict[str, str]:
    """JDBC-beállítások a Neonhoz (SSL kötelező)."""
    return {
        "url": f"jdbc:postgresql://{host}:5432/{database}?sslmode=require",
        "user": user,
        "password": password,
        "driver": "org.postgresql.Driver",
    }


def read_master(spark: SparkSession, cfg: PipelineConfig, entity: str, jdbc: dict | None = None) -> DataFrame:
    """Egy törzsadat-tábla beolvasása a beállított forrásból (cfg.master_source)."""
    if cfg.master_source == "neon":
        if jdbc is None:
            raise ValueError("master_source = 'neon', de nincs megadva jdbc beállítás.")
        df = spark.read.format("jdbc").options(**jdbc).option("dbtable", f"src.{entity}").load()
        return df.transform(with_source_metadata, f"neon:src.{entity}")

    if cfg.master_source == "files":
        df = spark.read.option("header", "true").csv(cfg.master_landing_path(entity))
        return df.withColumns(
            {"_ingested_at": F.current_timestamp(), "_source_file": F.col("_metadata.file_path")}
        )

    raise ValueError(f"Ismeretlen master_source: {cfg.master_source!r}")


def ingest_master(spark: SparkSession, cfg: PipelineConfig, entity: str, jdbc: dict | None = None) -> int:
    """Törzsadat-pillanatkép a bronze-ba (felülírás – idempotens; az előzmény a Delta history-ban)."""
    df = read_master(spark, cfg, entity, jdbc)
    target = cfg.table("bronze", entity)
    overwrite_table(df, target)
    n = spark.table(target).count()
    log.info("bronze %-24s %d sor (%s)", entity, n, cfg.master_source)
    return n
