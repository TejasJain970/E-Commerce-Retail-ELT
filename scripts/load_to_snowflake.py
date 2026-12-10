"""Extract & Load (EL) script: truncate RAW Snowflake tables and load local CSV files.

Reads Snowflake connection settings from ``.env`` in the project root,
stages each CSV from ``data/raw/`` into Snowflake using ``PUT``, and loads
it via ``COPY INTO`` while preserving raw whitespace and NULLs for STAGING.
"""

from __future__ import annotations

import csv
from dataclasses import dataclass
import os
from pathlib import Path
import re
import sys
from typing import TYPE_CHECKING

from dotenv import load_dotenv
import snowflake.connector

if TYPE_CHECKING:
    from snowflake.connector.cursor import SnowflakeCursor


PROJECT_ROOT = Path(__file__).resolve().parent.parent
RAW_DATA_DIR = PROJECT_ROOT / "data" / "raw"

# Order loads dimensions before fact tables for readability.
TABLE_CSV_MAPPING: tuple[tuple[str, str], ...] = (
    ("RAW_CUSTOMERS", "customers.csv"),
    ("RAW_PRODUCTS", "products.csv"),
    ("RAW_ORDERS", "orders.csv"),
    ("RAW_ORDER_ITEMS", "order_items.csv"),
)

IDENTIFIER_RE = re.compile(r"^[A-Za-z_][A-Za-z0-9_$]*$")


@dataclass(frozen=True)
class SnowflakeConfig:
    account: str
    user: str
    password: str
    warehouse: str
    database: str
    schema: str
    role: str | None


@dataclass(frozen=True)
class LoadSummaryRow:
    table_name: str
    csv_filename: str
    local_rows: int
    snowflake_rows: int

    @property
    def matched(self) -> bool:
        return self.local_rows == self.snowflake_rows


def validate_identifier(name: str, env_var: str) -> str:
    """Validate unquoted Snowflake SQL identifiers read from environment variables."""
    if not IDENTIFIER_RE.match(name):
        raise ValueError(
            f"Invalid Snowflake identifier '{name}' in {env_var}. "
            "Use alphanumeric characters and underscores only."
        )
    return name


def load_snowflake_config(env_path: Path) -> SnowflakeConfig:
    """Load and validate Snowflake credentials and context from .env."""
    load_dotenv(dotenv_path=env_path)

    required_vars = ("SNOWFLAKE_ACCOUNT", "SNOWFLAKE_USER", "SNOWFLAKE_PASSWORD")
    missing = [var for var in required_vars if not os.getenv(var, "").strip()]
    if missing:
        raise RuntimeError(
            f"Missing required environment variable(s): {', '.join(missing)}. "
            f"Copy .env.example to {env_path.name} and fill in your Snowflake credentials."
        )

    warehouse = validate_identifier(
        os.getenv("SNOWFLAKE_WAREHOUSE", "RETAIL_WH").strip(),
        "SNOWFLAKE_WAREHOUSE",
    )
    database = validate_identifier(
        os.getenv("SNOWFLAKE_DATABASE", "RETAIL_ANALYTICS_DB").strip(),
        "SNOWFLAKE_DATABASE",
    )
    schema = validate_identifier(
        os.getenv("SNOWFLAKE_SCHEMA", "RAW").strip(),
        "SNOWFLAKE_SCHEMA",
    )
    role_raw = os.getenv("SNOWFLAKE_ROLE", "").strip()
    role = validate_identifier(role_raw, "SNOWFLAKE_ROLE") if role_raw else None

    return SnowflakeConfig(
        account=os.environ["SNOWFLAKE_ACCOUNT"].strip(),
        user=os.environ["SNOWFLAKE_USER"].strip(),
        password=os.environ["SNOWFLAKE_PASSWORD"].strip(),
        warehouse=warehouse,
        database=database,
        schema=schema,
        role=role,
    )


def count_csv_data_rows(csv_path: Path) -> int:
    """Count data rows in a CSV file (excluding the header row)."""
    with csv_path.open("r", newline="", encoding="utf-8") as fh:
        reader = csv.reader(fh)
        header = next(reader, None)
        if header is None:
            return 0
        return sum(1 for _ in reader)


def verify_local_files(raw_dir: Path) -> dict[str, tuple[Path, int]]:
    """Ensure all expected raw CSV files exist before touching Snowflake."""
    resolved: dict[str, tuple[Path, int]] = {}
    missing_files: list[Path] = []

    for table_name, filename in TABLE_CSV_MAPPING:
        csv_path = raw_dir / filename
        if not csv_path.is_file():
            missing_files.append(csv_path)
        else:
            resolved[table_name] = (csv_path, count_csv_data_rows(csv_path))

    if missing_files:
        formatted = ", ".join(str(p) for p in missing_files)
        raise FileNotFoundError(
            f"Missing raw CSV file(s): {formatted}. "
            "Run scripts/generate_retail_data.py first."
        )
    return resolved


def load_table_from_csv(
    cursor: SnowflakeCursor,
    table_name: str,
    csv_path: Path,
) -> int:
    """Truncate target RAW table, stage CSV via PUT, and load via COPY INTO."""
    # Single-quoted POSIX file:// URI handles paths containing spaces on Windows/macOS.
    file_uri = f"file://{csv_path.resolve().as_posix()}".replace("'", "\\'")

    cursor.execute(f"TRUNCATE TABLE {table_name}")
    cursor.execute(f"REMOVE @%{table_name}")
    cursor.execute(
        f"PUT '{file_uri}' @%{table_name} AUTO_COMPRESS = TRUE OVERWRITE = TRUE"
    )
    cursor.execute(
        f"""
        COPY INTO {table_name}
        FROM @%{table_name}
        FILE_FORMAT = (
            TYPE = 'CSV'
            FIELD_DELIMITER = ','
            SKIP_HEADER = 1
            FIELD_OPTIONALLY_ENCLOSED_BY = '"'
            EMPTY_FIELD_AS_NULL = TRUE
            TRIM_SPACE = FALSE
            NULL_IF = ('', 'NULL', 'null')
        )
        ON_ERROR = 'ABORT_STATEMENT'
        PURGE = TRUE
        """
    )

    cursor.execute(f"SELECT COUNT(*) FROM {table_name}")
    row = cursor.fetchone()
    return int(row[0]) if row else 0


def print_summary(results: list[LoadSummaryRow]) -> None:
    """Print an aligned row-count verification report."""
    print("\nSnowflake RAW Load Verification Summary")
    print("-" * 72)
    print(f"{'Table':<18} {'Source CSV':<18} {'CSV Rows':>10} {'Snowflake':>10} {'Status':>10}")
    print("-" * 72)
    for row in results:
        status = "OK" if row.matched else "MISMATCH"
        print(
            f"{row.table_name:<18} {row.csv_filename:<18} "
            f"{row.local_rows:>10,} {row.snowflake_rows:>10,} {status:>10}"
        )
    print("-" * 72)


def main() -> int:
    env_path = PROJECT_ROOT / ".env"
    config = load_snowflake_config(env_path)
    local_files = verify_local_files(RAW_DATA_DIR)

    connect_kwargs: dict[str, str] = {
        "account": config.account,
        "user": config.user,
        "password": config.password,
        "warehouse": config.warehouse,
        "database": config.database,
        "schema": config.schema,
    }
    if config.role:
        connect_kwargs["role"] = config.role

    print(
        f"Connecting to Snowflake account '{config.account}' "
        f"({config.database}.{config.schema} on {config.warehouse})..."
    )
    conn = snowflake.connector.connect(**connect_kwargs)
    results: list[LoadSummaryRow] = []

    try:
        with conn.cursor() as cur:
            cur.execute(f"USE WAREHOUSE {config.warehouse}")
            cur.execute(f"USE DATABASE {config.database}")
            cur.execute(f"USE SCHEMA {config.schema}")

            for table_name, filename in TABLE_CSV_MAPPING:
                csv_path, local_rows = local_files[table_name]
                print(f"Loading {filename} -> {config.schema}.{table_name}...")
                snowflake_rows = load_table_from_csv(cur, table_name, csv_path)
                results.append(
                    LoadSummaryRow(
                        table_name=table_name,
                        csv_filename=filename,
                        local_rows=local_rows,
                        snowflake_rows=snowflake_rows,
                    )
                )
    finally:
        conn.close()

    print_summary(results)
    if not all(row.matched for row in results):
        print("ERROR: One or more tables failed row-count verification.", file=sys.stderr)
        return 1

    print("All 4 RAW tables loaded and verified successfully.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
