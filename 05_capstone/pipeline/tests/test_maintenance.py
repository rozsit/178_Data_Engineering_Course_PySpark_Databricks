from datetime import datetime

from maintenance_pipeline.silver import clean_maintenance_orders

T1 = datetime(2026, 1, 1, 8, 0)
SCHEMA = (
    "wo_id STRING, machine_id STRING, wo_type STRING, priority STRING, created_ts STRING, "
    "started_ts STRING, completed_ts STRING, technician_id STRING, labor_hours STRING, "
    "downtime_event_id STRING, description STRING, _ingested_at TIMESTAMP, _source_file STRING"
)


def wo(wo_id, technician="T01", hours="2.5"):
    return (
        wo_id,
        "M1",
        "Corrective",
        "High",
        "2025-01-01 06:00:00",
        "2025-01-01 06:30:00",
        "2025-01-01 09:00:00",
        technician,
        hours,
        "1",
        "Repair",
        T1,
        "m.csv",
    )


def test_clean_maintenance_orders(spark):
    bronze = spark.createDataFrame(
        [wo("W1"), wo("W2", hours="999"), wo("W3", technician=None), wo("W4", technician="T99")],
        SCHEMA,
    )
    machines = spark.createDataFrame([("M1",)], "machine_id STRING")
    technicians = spark.createDataFrame([("T01",)], "technician_id STRING")

    result = {
        r.wo_id: r._dq_errors for r in clean_maintenance_orders(bronze, machines, technicians).collect()
    }

    assert result == {
        "W1": [],
        "W2": ["labor_hours_out_of_range"],
        "W3": [],
        "W4": ["unknown_technician_id"],
    }
