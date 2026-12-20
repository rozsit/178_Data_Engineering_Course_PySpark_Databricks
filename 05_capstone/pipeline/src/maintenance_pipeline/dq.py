"""Adatminőség-ellenőrzések (data quality, DQ) a silver és gold táblákra.

Minden ellenőrzés egy CheckResult-ot ad vissza: mit néztünk, mennyi lett, mennyit vártunk,
átment-e. Súlyosság:
  error – a pipeline-nak le kell állnia (a hibás adat nem mehet tovább a riportokba)
  warn  – figyelmeztetés: rögzítjük és jelezzük, de a pipeline fut tovább

Az eredmények a cap_ops.dq_results táblába kerülnek (append) – így visszakövethető,
melyik futásnál mi volt az adat állapota.
"""

from dataclasses import asdict, dataclass

from pyspark.sql import Column, DataFrame, SparkSession
from pyspark.sql import functions as F

ERROR = "error"
WARN = "warn"


@dataclass(frozen=True)
class CheckResult:
    check: str
    table: str
    severity: str
    passed: bool
    observed: float
    expected: str
    details: str = ""


# --- Ellenőrzések -------------------------------------------------------------------------------------


def check_row_count(df: DataFrame, table: str, min_rows: int = 1, severity: str = ERROR) -> CheckResult:
    """Legalább min_rows sor van-e (üres tábla = elakadt betöltés)."""
    n = df.count()
    return CheckResult("row_count", table, severity, n >= min_rows, n, f">= {min_rows}")


def check_unique(df: DataFrame, table: str, keys: list[str], severity: str = ERROR) -> CheckResult:
    """A kulcs egyedi-e (duplikátum = fan-out a joinoknál, dupla számolás a riportban)."""
    dupes = df.groupBy(*keys).count().where(F.col("count") > 1).count()
    return CheckResult("unique", table, severity, dupes == 0, dupes, "0 duplikált kulcs", ", ".join(keys))


def check_not_null(df: DataFrame, table: str, columns: list[str], severity: str = ERROR) -> CheckResult:
    """Kötelező oszlopokban nincs-e NULL."""
    cond = F.lit(False)
    for c in columns:
        cond = cond | F.col(c).isNull()
    n = df.where(cond).count()
    return CheckResult("not_null", table, severity, n == 0, n, "0 sor", ", ".join(columns))


def check_condition(
    df: DataFrame, table: str, name: str, condition: Column, severity: str = ERROR
) -> CheckResult:
    """Tetszőleges soronkénti szabály: hány sor SÉRTI a feltételt (NULL eredmény = sértés)."""
    n = df.where(~F.coalesce(condition, F.lit(False))).count()
    return CheckResult(name, table, severity, n == 0, n, "0 sor")


def check_accepted_values(
    df: DataFrame, table: str, column: str, values: list[str], severity: str = ERROR
) -> CheckResult:
    """Az oszlop csak a megengedett értékeket veszi-e fel."""
    n = df.where(~F.col(column).isin(values) | F.col(column).isNull()).count()
    return CheckResult("accepted_values", table, severity, n == 0, n, f"⊆ {values}", column)


def check_range(
    df: DataFrame,
    table: str,
    column: str,
    min_value: float | None = None,
    max_value: float | None = None,
    severity: str = ERROR,
) -> CheckResult:
    """Az értékek a [min_value, max_value] tartományban vannak-e."""
    cond = F.lit(True)
    if min_value is not None:
        cond = cond & (F.col(column) >= min_value)
    if max_value is not None:
        cond = cond & (F.col(column) <= max_value)
    n = df.where(~F.coalesce(cond, F.lit(False))).count()
    return CheckResult("range", table, severity, n == 0, n, f"[{min_value}, {max_value}]", column)


def check_foreign_key(
    df: DataFrame, table: str, column: str, ref: DataFrame, ref_column: str, severity: str = ERROR
) -> CheckResult:
    """Hivatkozási integritás: minden kulcsérték létezik-e a hivatkozott táblában."""
    orphans = (
        df.select(column)
        .distinct()
        .join(ref.select(F.col(ref_column).alias(column)).distinct(), column, "left_anti")
    )
    n = orphans.count()
    return CheckResult("foreign_key", table, severity, n == 0, n, "0 árva érték", f"{column} -> {ref_column}")


def check_unknown_ratio(
    df: DataFrame, table: str, key_column: str, max_ratio: float, severity: str = WARN
) -> CheckResult:
    """A -1-es (ismeretlen) dimenziótagra mutató sorok aránya legfeljebb max_ratio."""
    total = df.count()
    unknown = df.where(F.col(key_column) == -1).count()
    ratio = unknown / total if total else 0.0
    return CheckResult(
        "unknown_ratio", table, severity, ratio <= max_ratio, round(ratio, 4), f"<= {max_ratio}", key_column
    )


def check_reconciliation(
    source_count: int, target_count: int, table: str, source_name: str, severity: str = ERROR
) -> CheckResult:
    """Egyeztetés: a cél ugyanannyi sort tartalmaz-e, mint a forrás (nincs sorvesztés, duplikálás)."""
    return CheckResult(
        "reconciliation",
        table,
        severity,
        source_count == target_count,
        target_count,
        f"= {source_count}",
        source_name,
    )


def check_quarantine_ratio(
    quarantine: DataFrame, entity: str, valid_count: int, max_ratio: float = 0.02, severity: str = WARN
) -> CheckResult:
    """A karanténba került sorok aránya legfeljebb max_ratio – ha nő, a forrásrendszerrel baj van."""
    bad = quarantine.where(F.col("entity") == entity).count()
    total = bad + valid_count
    ratio = bad / total if total else 0.0
    return CheckResult(
        "quarantine_ratio",
        f"quarantine[{entity}]",
        severity,
        ratio <= max_ratio,
        round(ratio, 4),
        f"<= {max_ratio}",
    )


# --- Eredmények -------------------------------------------------------------------------------------------


def results_to_df(spark: SparkSession, results: list[CheckResult], run_id: str) -> DataFrame:
    """Az eredmények DataFrame-ként, futásazonosítóval és időbélyeggel – a dq_results táblához."""
    rows = [{**asdict(r), "observed": float(r.observed)} for r in results]
    schema = "check STRING, table STRING, severity STRING, passed BOOLEAN, observed DOUBLE, expected STRING, details STRING"
    return (
        spark.createDataFrame([tuple(r.values()) for r in rows], schema)
        .withColumn("run_id", F.lit(run_id))
        .withColumn("checked_at", F.current_timestamp())
    )


def failed(results: list[CheckResult], severity: str | None = None) -> list[CheckResult]:
    """A sikertelen ellenőrzések (opcionálisan csak az adott súlyosságúak)."""
    return [r for r in results if not r.passed and (severity is None or r.severity == severity)]


def raise_on_errors(results: list[CheckResult]) -> None:
    """Ha van sikertelen error szintű ellenőrzés, kivételt dob – a Job lépése ettől lesz piros."""
    errors = failed(results, ERROR)
    if errors:
        lines = [
            f"{r.table}: {r.check} ({r.details}) – kapott {r.observed}, várt {r.expected}" for r in errors
        ]
        raise RuntimeError("Adatminőség-hiba:\n  " + "\n  ".join(lines))
