from dataclasses import FrozenInstanceError

import pytest

from maintenance_pipeline.config import PipelineConfig


def test_schema_and_table_names():
    cfg = PipelineConfig()
    assert cfg.schema("silver") == "workspace.cap_silver"
    assert cfg.table("bronze", "machines") == "workspace.cap_bronze.machines"


def test_other_catalog_changes_every_name():
    cfg = PipelineConfig(catalog="test")
    assert cfg.table("gold", "fact_downtime") == "test.cap_gold.fact_downtime"
    assert cfg.landing_root == "/Volumes/test/cap_landing/raw"


def test_landing_and_checkpoint_paths():
    cfg = PipelineConfig()
    assert cfg.landing_path("downtime_events") == "/Volumes/workspace/cap_landing/raw/downtime_events"
    assert cfg.checkpoint_path("downtime_events").endswith("/_checkpoints/downtime_events")


def test_unknown_layer_raises():
    with pytest.raises(ValueError, match="platinum"):
        PipelineConfig().schema("platinum")


def test_config_is_immutable():
    cfg = PipelineConfig()
    with pytest.raises(FrozenInstanceError):
        cfg.catalog = "other"
