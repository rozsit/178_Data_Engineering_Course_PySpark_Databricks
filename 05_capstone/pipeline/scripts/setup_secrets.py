"""A Neon kapcsolati adatainak feltöltése Databricks secretbe – a SAJÁT GÉPEDEN futtasd (VS Code).

Előfeltétel (egyszer):
    conda activate de_course
    pip install databricks-sdk python-dotenv

A repó gyökerében lévő .env fájlban (NEM kerül Gitbe!) legyen:
    DATABASE_URL=postgresql://user:jelszo@ep-xxx.eu-central-1.aws.neon.tech/neondb?sslmode=require
    DATABRICKS_HOST=https://<a-te-workspace-od>.cloud.databricks.com
    DATABRICKS_TOKEN=dapi...

Futtatás a repó gyökeréből:
    python 05_capstone/pipeline/scripts/setup_secrets.py

A Neon-adatokat a DATABASE_URL-ből bontja ki; ha nincs ilyen változó, rákérdez (a jelszót rejtve).
Semmilyen titkot nem ír ki a képernyőre.
"""

import os
from getpass import getpass
from urllib.parse import unquote, urlparse

from databricks.sdk import WorkspaceClient
from dotenv import load_dotenv

SCOPE = "capstone"
URL_VARIABLES = ("DATABASE_URL", "NEON_DATABASE_URL", "NEON_URL")


def neon_from_url(url: str) -> dict[str, str]:
    """postgresql://user:pass@host[:port]/db?... -> a négy kapcsolati adat."""
    p = urlparse(url)
    if p.scheme not in ("postgresql", "postgres") or not p.hostname:
        raise ValueError("A DATABASE_URL nem postgresql://... formátumú.")
    return {
        "neon_host": p.hostname,
        "neon_database": p.path.lstrip("/"),
        "neon_user": unquote(p.username or ""),
        "neon_password": unquote(p.password or ""),
    }


def neon_from_prompt() -> dict[str, str]:
    return {
        "neon_host": input("Neon host (pl. ep-xxx.eu-central-1.aws.neon.tech): ").strip(),
        "neon_database": input("Neon adatbázis (pl. neondb): ").strip(),
        "neon_user": input("Neon felhasználó: ").strip(),
        "neon_password": getpass("Neon jelszó (nem látszik gépelés közben): ").strip(),
    }


def main() -> None:
    load_dotenv()  # a .env a futtatás helyéről (repó gyökér) töltődik be

    url_var = next((v for v in URL_VARIABLES if os.getenv(v)), None)
    if url_var:
        print(f"Neon-adatok a(z) {url_var} változóból.")
        neon = neon_from_url(os.environ[url_var])
    else:
        print("Nincs DATABASE_URL a .env-ben – kézi megadás.")
        neon = neon_from_prompt()

    missing = [k for k, v in neon.items() if not v]
    if missing:
        raise SystemExit(f"Hiányzó adat(ok): {missing}")

    w = WorkspaceClient()  # DATABRICKS_HOST és DATABRICKS_TOKEN a .env-ből
    print(f"Kapcsolódva: {w.config.host} ({w.current_user.me().user_name})")

    if SCOPE not in [s.name for s in w.secrets.list_scopes()]:
        w.secrets.create_scope(scope=SCOPE)
        print(f"Scope létrehozva: {SCOPE}")
    else:
        print(f"Scope már létezik: {SCOPE}")

    for key, value in neon.items():
        w.secrets.put_secret(scope=SCOPE, key=key, string_value=value)
        print(f"  {key}: mentve")

    keys = sorted(s.key for s in w.secrets.list_secrets(scope=SCOPE))
    print(f"\nA(z) '{SCOPE}' scope kulcsai: {keys}")


if __name__ == "__main__":
    main()
