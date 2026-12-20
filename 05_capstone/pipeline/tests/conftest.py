"""Közös pytest-beállítások: a spark fixture.

- Databricksben a már futó sessiont használjuk.
- Máshol (GitHub Actions) helyi Sparkot indítunk – ehhez Java kell, ami a CI-gépen telepítve van.
"""

import os
import time
from datetime import datetime

import pytest
from pyspark.sql import SparkSession

# A Python-oldali időbélyeg-átalakítás is UTC-ben történjen (a tesztek naiv datetime-okat várnak)
os.environ["TZ"] = "UTC"
if hasattr(time, "tzset"):
    time.tzset()


@pytest.fixture(scope="session")
def spark() -> SparkSession:
    session = SparkSession.getActiveSession()
    if session is None and os.getenv("DATABRICKS_RUNTIME_VERSION"):
        session = SparkSession.builder.getOrCreate()
    if session is None:
        session = (
            SparkSession.builder.master("local[1]")
            .appName("maintenance-pipeline-tests")
            .config("spark.sql.shuffle.partitions", "1")
            .config("spark.ui.enabled", "false")
            .getOrCreate()
        )
    session.conf.set("spark.sql.session.timeZone", "UTC")
    return session


@pytest.fixture
def loaded_at():
    """Két betöltési időpont a deduplikálási tesztekhez."""
    return datetime(2026, 1, 1, 8, 0), datetime(2026, 1, 1, 9, 0)
