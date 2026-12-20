"""A Databricks Git folderek azonosítójának kiírása (a CI deploy lépéséhez kell) – a SAJÁT GÉPEDEN.

Futtatás a repó gyökeréből (a .env-ben vagy a terminálban DATABRICKS_HOST és DATABRICKS_TOKEN):
    python 05_capstone/pipeline/scripts/list_git_folders.py
"""

from databricks.sdk import WorkspaceClient
from dotenv import load_dotenv


def main() -> None:
    load_dotenv()
    w = WorkspaceClient()
    me = w.current_user.me().user_name
    print(f"Kapcsolódva: {w.config.host} ({me})\n")

    # A Git folderek a saját mappádban vannak; a munkaterület-listázás külön típusként mutatja őket.
    print("A saját mappád tartalma (típus, id, útvonal):")
    for obj in w.workspace.list(f"/Users/{me}"):
        kind = obj.object_type.value if obj.object_type else "?"
        marker = "  <-- Git folder" if kind in ("REPO", "GIT_FOLDER") else ""
        print(f"  {kind:<12} {obj.object_id!s:<20} {obj.path}{marker}")


if __name__ == "__main__":
    main()
