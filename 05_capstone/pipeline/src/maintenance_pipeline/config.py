"""A pipeline konfigurációja: katalógus, sémák, táblanevek, útvonalak.

Minden név innen jön – a kódban sehol nincs beégetett "workspace.cap_silver..." szöveg.
Így egy másik környezetre (pl. teszt katalógus) egyetlen helyen kell átállni.
"""

from dataclasses import dataclass

LAYERS = ("landing", "bronze", "silver", "gold", "ops")

# A napi fájlexportban érkező entitások (mozgásadatok)
FILE_ENTITIES = (
    "production_orders",
    "downtime_events",
    "maintenance_orders",
    "maintenance_part_usage",
)

# A Neonból (vagy fájlból) érkező törzsadatok
MASTER_ENTITIES = (
    "production_lines",
    "machines",
    "machine_moves",
    "products",
    "technicians",
    "spare_parts",
)


@dataclass(frozen=True)
class PipelineConfig:
    """Környezetfüggő beállítások. A frozen=True miatt futás közben nem módosítható."""

    catalog: str = "workspace"
    schema_prefix: str = "cap"
    landing_volume: str = "raw"
    secret_scope: str = "capstone"
    # A törzsadatok forrása: "neon" (JDBC) vagy "files" (landing Volume) – lásd 5.03 lecke
    master_source: str = "neon"

    def schema(self, layer: str) -> str:
        """Teljes sémanév, pl. schema("silver") -> 'workspace.cap_silver'."""
        if layer not in LAYERS:
            raise ValueError(f"Ismeretlen réteg: {layer!r}. Lehetséges: {LAYERS}")
        return f"{self.catalog}.{self.schema_prefix}_{layer}"

    def table(self, layer: str, name: str) -> str:
        """Teljes táblanév, pl. table("bronze", "machines") -> 'workspace.cap_bronze.machines'."""
        return f"{self.schema(layer)}.{name}"

    @property
    def landing_root(self) -> str:
        """A landing Volume gyökere."""
        return f"/Volumes/{self.catalog}/{self.schema_prefix}_landing/{self.landing_volume}"

    def landing_path(self, entity: str) -> str:
        """Egy entitás landing-mappája, pl. .../raw/downtime_events."""
        return f"{self.landing_root}/{entity}"

    def master_landing_path(self, entity: str) -> str:
        """Fájlos törzsadat helye (ha master_source == "files"), pl. .../raw/master/machines."""
        return f"{self.landing_root}/master/{entity}"

    def checkpoint_path(self, entity: str) -> str:
        """Az Auto Loader checkpointja (a landing Volume _checkpoints mappájában)."""
        return f"{self.landing_root}/_checkpoints/{entity}"


DEFAULT_CONFIG = PipelineConfig()
