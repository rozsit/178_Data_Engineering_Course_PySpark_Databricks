# Data Engineering kurzus – SQL, PySpark, Databricks

Magyar nyelvű, gyakorlatközpontú adatmérnöki kurzus **ingyenes eszközökkel**. Egyetlen, végig ugyanazon
gyártási-karbantartási adathalmazon haladunk a haladó SQL-től a Spark belső működésén és a PySparkon át egy teljes,
tesztelt, CI/CD-vel telepített, ütemezett **Databricks-pipeline-ig** és egy **Power BI-dashboardig**.

A szöveg magyar, a kód és a szakkifejezések angolok – ahogy a munkában is találkozol velük.

![Maintenance KPI dashboard](docs/images/dashboard_1_overview.png)

## Kinek szól?

- Aki tud alap SQL-t (SELECT, WHERE, JOIN, GROUP BY) és alap Pythont (függvény, lista, dict, pandas alapok),
- és szeretné érteni, **hogyan épül fel egy valódi adatpipeline**: rétegek, modellezés, minőség, automatizálás.

Telepítendő Java, Linux/WSL vagy virtuális gép **nem kell**. Windows 11-en készült, de macOS-en is követhető.

## Eszközök (mind ingyenes)

| Eszköz | Mire |
|---|---|
| [Databricks Free Edition](https://www.databricks.com/learn/free-edition) | Spark, Delta Lake, Unity Catalog, Jobs – serverless |
| [Neon](https://neon.tech) | PostgreSQL a felhőben (SQL-modulok, adattárház, a capstone törzsadat-forrása) |
| [VS Code](https://code.visualstudio.com) + PostgreSQL bővítmény | szerkesztés, SQL futtatása, Git |
| [Miniconda](https://www.anaconda.com/docs/getting-started/miniconda/main) | Python 3.12 környezet (`de_course`) |
| GitHub + GitHub Actions | verziókezelés, CI/CD |
| Power BI Desktop | vizualizáció (a capstone végén) |

## Felépítés

| Modul | Mappa | Tartalom |
|---|---|---|
| 0. Előkészítés | [`00_setup`](00_setup) | adatgenerátor, Neon-séma, betöltés Neonba és Databricksbe |
| 1. Haladó SQL | [`01_advanced_sql`](01_advanced_sql) | dátumok, halmazműveletek, CTE, window függvények, indexek, SQLite |
| 2. DE alapok | [`02_de_fundamentals`](02_de_fundamentals) | DWH, lake/lakehouse, rétegek, dimenzionális modellezés, kulcsok, SCD, ténytáblák, batch vs. stream |
| 3. Spark | [`03_spark`](03_spark) | architektúra, fájlformátumok, adattípusok, particionálás, lazy evaluation, Catalyst, shuffle |
| 4. PySpark | [`04_pyspark`](04_pyspark) | olvasás/írás, oszlopok, szűrés, aggregálás, window, join, Spark SQL, kódszervezés, cache/broadcast, Delta CRUD, MERGE, karbantartás |
| 5. Capstone | [`05_capstone`](05_capstone) | medallion-pipeline: Auto Loader, JDBC + secretek, silver-tisztítás és karantén, unit tesztek, CI/CD, gold csillagséma, adatminőség, Databricks Job, Power BI, javító adatok |

A leckék neve `<modul>.<lecke>_<téma>` (pl. `4.05_joins.ipynb`). A feladatok megoldása a `_solution`
végződésű párfájlban van. A capstone leckéi egy-egy notebookból vagy markdown-útmutatóból állnak, megoldásfájl nélkül:
ott a pipeline kódja maga a megoldás ([`05_capstone/pipeline`](05_capstone/pipeline)).

A teljes, összefüggő tananyag (elmélet, lépésről lépésre útmutatók, várt eredmények, tippek) a
[`docs`](docs) mappában van, és PDF-ként a **Releases** oldalon is letölthető.

## Hogyan kezdj hozzá?

1. Olvasd el a tananyag *Előkészületek* fejezetét (VS Code, Git/GitHub, Databricks, Neon regisztráció).
2. Készíts saját másolatot erről a repóról (**Use this template** vagy fork), és klónozd a gépedre.
3. Python-környezet:
   ```
   conda create -n de_course python=3.12
   conda activate de_course
   pip install pandas numpy "psycopg[binary]" python-dotenv databricks-sdk ipykernel ruff pytest
   ```
4. Másold a `.env.example`-t `.env` néven a repó gyökerébe, és töltsd ki a saját adataiddal.
   **A `.env` soha nem kerülhet Gitbe** (a `.gitignore` kizárja).
5. Generáld le az adatokat:
   ```
   python 00_setup/generate_data.py
   python 00_setup/generate_data.py --dirty
   ```
6. Kezdd a `00_setup/0.01_hello_databricks.ipynb` leckével.

## CI

A [`.github/workflows/capstone_ci.yml`](.github/workflows/capstone_ci.yml) minden pushnál lefuttatja a ruff
lintert és a pipeline unit tesztjeit. A Databricks-telepítés (deploy) csak akkor fut, ha beállítod a
`DATABRICKS_HOST`, `DATABRICKS_TOKEN` és `DATABRICKS_REPO_ID` secreteket (lásd az 5.07 leckét); nélkülük kimarad.

## Licenc

- **Kód** (`.py`, `.sql`, notebookok kódcellái, workflow-k, konfigurációk): [MIT](LICENSE)
- **Tananyag szövege és ábrái** (markdown, notebookok szöveges cellái, `docs/`): [CC BY-NC 4.0](LICENSE-CONTENT)
  – szabadon megosztható és átdolgozható a forrás megjelölésével, **nem kereskedelmi** célra.

Az adathalmaz szintetikus: a generátor véletlenszerűen állítja elő, valódi üzemre, gépre vagy személyre nem utal.
A termék- és szolgáltatásnevek (Databricks, Power BI, Neon stb.) a tulajdonosaik védjegyei.
