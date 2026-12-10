# Retail Sales ELT Pipeline & Semantic Layer (Python, SQL & Snowflake)

An end-to-end, portfolio-ready **Extract, Load, Transform (ELT)** data analytics project built with **Python**, **SQL**, and **Snowflake**. This project ingests messy operational retail CSVs into Snowflake, cleans and deduplicates records in a `STAGING` layer, models an `ANALYTICS` **Star Schema**, and exposes a governed **Semantic Layer** (`SEM_*` views) alongside Snowflake native features (**Zero-Copy Cloning**, **Time Travel**, **Result Caching**, and **Clustering Inspection**).

---

## 1. Business Problem & Real-World Use Case

In fast-growing retail teams, analysts and business stakeholders often query raw CSV exports or operational tables directly. That breaks reporting in two ways:

1. **Dirty Raw Data Leaks into KPIs:**
   - Duplicate webhook/batch exports in `orders.csv` (`3.0%` exact duplicate rows) cause **fan-out double counting** when joined directly to `order_items.csv`.
   - Internal QA orders (`customer_id = 'TEST_USER'`) inflate revenue and order volume unless filtered consistently.
   - Missing CRM emails (`5.0%`), missing payment methods (`134` raw rows), and inconsistent whitespace (`"  Maya  Patel "`, `"New  York"`) break customer matching, grouping, and CRM exports.
2. **Inconsistent Metric Definitions Across Teams:**
   - Finance defines **Net Recognized Revenue** as `'COMPLETED'` orders after discounts.
   - Marketing queries all orders (including `'CANCELED'` and `'RETURNED'`) and calls it "Sales."
   - Product teams forget `LEFT JOIN` logic and miss signed-up customers who have never completed an order (`'Inactive'`).

### How This ELT + Semantic Layer Solves It
- **Forgiving Ingestion (`RAW`):** Loads every source row intact (`TRIM_SPACE = FALSE`, unbounded `VARCHAR`, no `NOT NULL`/`UNIQUE` traps) so pipeline loads never break on messy operational exports.
- **Centralized Cleaning (`STAGING`):** Views (`STG_*`) trim/normalize text, replace missing attributes with `'Unknown'` via `COALESCE`, filter `'TEST_USER'` records (and their orphaned line items), cast types, and deduplicate exact order rows via `SELECT DISTINCT`.
- **Dimensional Modeling & Single Source of Truth (`ANALYTICS`):** Materializes a line-item Star Schema (`DIM_CUSTOMERS`, `DIM_PRODUCTS`, `FCT_ORDERS`) and wraps business logic inside governed `SEM_*` views so Snowsight queries, CSV exports, and Power BI dashboards always reconcile to the exact penny.

---

## 2. Architecture Diagram

```mermaid
flowchart LR
    CSV["CSV Sources (data/raw/) - customers, products, orders, order_items"]
    PY["Python Ingestion - scripts/load_to_snowflake.py (PUT + COPY INTO)"]
    RAW["Snowflake RAW - RAW_CUSTOMERS, RAW_PRODUCTS, RAW_ORDERS, RAW_ORDER_ITEMS"]
    STG["Snowflake STAGING - STG_* Views (Clean, Deduplicate, Cast, Filter TEST_USER)"]
    STAR["Snowflake ANALYTICS Star Schema - DIM_CUSTOMERS, DIM_PRODUCTS, FCT_ORDERS"]
    SEM["Snowflake Semantic Layer - SEM_REVENUE_SUMMARY, SEM_CATEGORY_PERFORMANCE, SEM_CUSTOMER_METRICS, SEM_PAYMENT_METHODS"]
    BI["Power BI & Business Insight Queries - sql/04_snowflake_features_and_qa.sql"]

    CSV --> PY --> RAW --> STG --> STAR --> SEM --> BI
```

---

## 3. Repository Structure

```text
Retail SQL Project/
├── .env.example                       # Snowflake credential template (copy to .env)
├── .gitignore                         # Excludes .env, caches, and virtual environments
├── README.md                          # Project documentation
├── data/
│   └── raw/
│       ├── customers.csv              # 500 rows (5.0% missing emails, 50 whitespace issues)
│       ├── products.csv               # 80 rows across 6 retail categories
│       ├── orders.csv                 # 2,500 rows (3.0% duplicates, NULL payments, TEST_USER)
│       └── order_items.csv            # 4,548 line items
├── screenshots/                       # Snowsight & Power BI visuals
│   ├── screenshot_1.png               # Snowsight DB & schema hierarchy (RAW, STAGING, ANALYTICS)
│   ├── screenshot_2.png               # Snowsight query output on SEM_REVENUE_SUMMARY
│   ├── screenshot_3.png               # Power BI 3-visual dashboard (Revenue, Category, Segments)
│   └── screenshot_4.png               # Power BI Model View (3 imported SEM_* views)
├── scripts/
│   ├── generate_retail_data.py        # Reproducible Python dataset generator (SEED = 42)
│   └── load_to_snowflake.py           # Truncate + PUT + COPY INTO loader with row-count QA
└── sql/
    ├── 01_snowflake_setup.sql         # Warehouse, DB, schemas, CSV file format, RAW tables
    ├── 02_staging_transforms.sql      # STAGING views for cleaning and deduplication
    ├── 03_analytics_and_semantics.sql # Star Schema tables + 4 governed SEM_* views
    └── 04_snowflake_features_and_qa.sql # Feature demos + 6 BI insight queries on SEM_* views
```

---

## 4. Key SQL & Snowflake Concepts Used

### Practical, Readable SQL Techniques
- **`SELECT DISTINCT`:** Removes `75` exact duplicate rows in `STG_ORDERS` (`2,500` raw -> `2,419` unique non-test orders) before joining to line items, preventing revenue inflation.
- **`COALESCE` & `NULLIF`:** Converts missing/blank `email` and `payment_method` fields to `'Unknown'`, defaults missing discounts to `0.00`, and prevents division-by-zero in margin and AOV calculations.
- **`TRIM`, `REPLACE`, `LOWER`, `UPPER`, `CAST`:** Strips leading/trailing spaces, collapses double internal spaces (`"New  York"` -> `"New York"`), normalizes email/status casing, and enforces `DATE` and `NUMBER(10, 2)` types.
- **`INNER JOIN`:** Enforces referential integrity in `STG_ORDER_ITEMS` (excluding `11` line items belonging to filtered `TEST_USER` orders) and joins orders, items, and products in `FCT_ORDERS`.
- **`LEFT JOIN`:** Preserves all `500` customers in `SEM_CUSTOMER_METRICS` so customers with `0` completed orders (including `32` signups with zero or canceled-only orders) are captured accurately as `'Inactive'`.
- **`CASE WHEN`, `GROUP BY`, `HAVING`:** Codifies revenue recognition states (`COMPLETED` vs. `CANCELED`/`RETURNED` vs. `PENDING`), segments customers (`Repeat Buyer`, `One-Time Buyer`, `Inactive`), and filters city rollups (`HAVING COUNT(*) >= 15`).

### Star Schema Design (`ANALYTICS` Schema)
| Object | Type | Grain / Role | Row Count |
| :--- | :--- | :--- | :---: |
| `DIM_CUSTOMERS` | Table | 1 row per customer (`signup_month`, `has_valid_email`) | 500 |
| `DIM_PRODUCTS` | Table | 1 row per product (`unit_profit`, `unit_margin_pct`) | 80 |
| `FCT_ORDERS` | Table | 1 row per order line item (`gross_amount`, `discount_amount`, `net_amount`, `total_cost`, `profit`) | 4,537 |

### Governed Semantic Layer (`ANALYTICS.SEM_*` Views)
All business queries in [`sql/04_snowflake_features_and_qa.sql`](sql/04_snowflake_features_and_qa.sql) read **exclusively** from these four semantic views:
- **`SEM_REVENUE_SUMMARY`**: Monthly KPIs enforcing `Gross Sales` (all non-test orders before discounts), `Lost Revenue` (`'CANCELED'` + `'RETURNED'` net value), `Net Recognized Revenue` (`'COMPLETED'` orders after discounts), `Recognized Profit`, and AOV.
- **`SEM_CATEGORY_PERFORMANCE`**: Revenue, profit margin %, and lost-order rate across all `6` product categories.
- **`SEM_CUSTOMER_METRICS`**: Customer lifetime revenue, completed order count, and `customer_segment` (`'Repeat Buyer'` >= 2 completed orders, `'One-Time Buyer'` = 1, `'Inactive'` = 0).
- **`SEM_PAYMENT_METHODS`**: Order volume, fulfillment loss rate, and revenue breakdown across payment methods (including `'Unknown'`).

### Snowflake Native Features ([`sql/04_snowflake_features_and_qa.sql`](sql/04_snowflake_features_and_qa.sql))
- **Zero-Copy Cloning:** Clones `RETAIL_ANALYTICS_DB` to `RETAIL_DEV_CLONE` to test `ALTER TABLE ... ADD COLUMN` safely without duplicating storage, then drops the clone cleanly.
- **Time Travel:** Simulates an accidental `DELETE` of `439` `'CANCELED'` line items from `FCT_ORDERS` (`4,537` -> `4,098`), inspects historical rows via `AT(OFFSET => -60*2)`, and idempotently restores all `439` rows back to `4,537`.
- **Result Caching & Clustering Inspection:** Repeats an identical `SEM_REVENUE_SUMMARY` aggregation to demonstrate `120,832` bytes scanned on Run 1 dropping to `0` bytes scanned (`WAREHOUSE_SIZE = NULL`) on Run 2 via `INFORMATION_SCHEMA.QUERY_HISTORY_BY_SESSION`, and evaluates micro-partition efficiency with `SYSTEM$CLUSTERING_INFORMATION`.

---

## 5. How to Reproduce

### Prerequisites
- Python 3.10+ (tested on Python 3.14)
- A Snowflake account with privileges to create a warehouse, database, and schemas (e.g., `SYSADMIN` or `ACCOUNTADMIN`)

### Step 1: Clone the Repo & Install Python Dependencies
```bash
pip install snowflake-connector-python python-dotenv
```
*(Optional: install `pandas` if you want to explore the generated CSVs locally; [`scripts/generate_retail_data.py`](scripts/generate_retail_data.py) uses only Python's standard library.)*

### Step 2: Configure Snowflake Credentials
Copy [`.env.example`](.env.example) to `.env` in the project root and populate your Snowflake account credentials:
```env
SNOWFLAKE_ACCOUNT=your_account_identifier
SNOWFLAKE_USER=your_username
SNOWFLAKE_PASSWORD=your_password_or_pat
SNOWFLAKE_ROLE=SYSADMIN
SNOWFLAKE_WAREHOUSE=RETAIL_WH
SNOWFLAKE_DATABASE=RETAIL_ANALYTICS_DB
SNOWFLAKE_SCHEMA=RAW
```
*(`.env` is ignored by [`.gitignore`](.gitignore) so secrets are never committed.)*

### Step 3: Run the Pipeline in Order
1. **Generate Raw CSVs** *(already included in `data/raw/`, re-run anytime to regenerate)*:
   ```bash
   python scripts/generate_retail_data.py
   ```
2. **Provision Snowflake Infrastructure & `RAW` Tables:**
   Run [`sql/01_snowflake_setup.sql`](sql/01_snowflake_setup.sql) in a Snowflake Snowsight worksheet (creates `RETAIL_WH`, `RETAIL_ANALYTICS_DB`, `RAW`/`STAGING`/`ANALYTICS` schemas, `CSV_RAW_FORMAT`, and `RAW_*` tables).
3. **Extract & Load CSVs to Snowflake `RAW`:**
   ```bash
   python scripts/load_to_snowflake.py
   ```
   Verifies exact row-count parity (`500` customers, `80` products, `2,500` orders, `4,548` order items).
4. **Build `STAGING` Views:**
   Run [`sql/02_staging_transforms.sql`](sql/02_staging_transforms.sql) in Snowsight.
5. **Build `ANALYTICS` Star Schema & Semantic Views:**
   Run [`sql/03_analytics_and_semantics.sql`](sql/03_analytics_and_semantics.sql) in Snowsight.
6. **Run Snowflake Feature Demos & Business Insight Queries:**
   Run [`sql/04_snowflake_features_and_qa.sql`](sql/04_snowflake_features_and_qa.sql) in Snowsight to execute the Cloning, Time Travel, and Caching demos plus all **6 BI insight queries** across the four `SEM_*` views.
7. **Build the Power BI Report (Optional):**
   In Power BI Desktop, connect to `RETAIL_ANALYTICS_DB.ANALYTICS` in **Import** mode and select `SEM_REVENUE_SUMMARY`, `SEM_CATEGORY_PERFORMANCE`, and `SEM_CUSTOMER_METRICS` (kept unlinked in Model View as shown in [`screenshots/screenshot_4.png`](screenshots/screenshot_4.png)) to reproduce the 3-visual executive dashboard in [`screenshots/screenshot_3.png`](screenshots/screenshot_3.png) (optionally include `SEM_PAYMENT_METHODS` for a 4th visual).

---

## 6. Sample Business Findings & Visuals

Verified metrics from executing the full pipeline on the generated dataset (`2024-01` through `2026-11`):

- **Executive Revenue Reconciliation (`SEM_REVENUE_SUMMARY`):**
  - **Gross Sales (all 2,419 non-test orders):** `$328,095.54`
  - **Total Discounts:** `$13,930.70`
  - **Lost Revenue (`CANCELED` + `RETURNED`):** `$52,979.18`
  - **Pending Revenue:** `$15,266.86`
  - **Net Recognized Revenue (`1,879` `COMPLETED` orders):** `$245,918.80` (**Recognized Profit:** `$103,974.32`)
- **Top Profitable Categories (`SEM_CATEGORY_PERFORMANCE`):**
  - **Electronics** leads with `$73,715.64` Net Recognized Revenue and `$32,491.35` Recognized Profit (`44.08%` margin), followed by **Home & Kitchen** (`$48,602.98` net / `$20,565.10` profit) and **Apparel** (`$45,331.07` net / `$18,837.70` profit). **Beauty & Personal Care** achieves the highest margin at `45.59%`.
- **Payment Method Risk Signal (`SEM_PAYMENT_METHODS`):**
  - `CREDIT_CARD` drives the largest share (`$97,361.49` net revenue), while orders missing a payment method (`'Unknown'`, `127` orders) show a **`36.22%` lost-order rate**—more than double `CREDIT_CARD` (`17.05%`) and `APPLE_PAY` (`14.44%`).
- **Customer Retention & Segmentation (`SEM_CUSTOMER_METRICS`):**
  - **378 Repeat Buyers** (`75.6%` of customers) generate **`$235,118.60`** (**`95.6%`** of total Net Recognized Revenue, `$622.01` avg lifetime value).
  - **90 One-Time Buyers** generate `$10,800.20` (`$120.00` avg lifetime value).
  - **32 Inactive Customers** have `0` completed orders (including churned signups with canceled/returned orders, flagged for email win-back).

### Screenshots

#### 1. Snowflake Schema Hierarchy & Snowsight Query Results
*Object explorer showing `RAW`, `STAGING`, and `ANALYTICS` layers (`screenshot_1.png`) and monthly KPI output from `SEM_REVENUE_SUMMARY` (`screenshot_2.png`):*

![Snowflake Database and Schema Hierarchy](screenshots/screenshot_1.png)

![Snowsight Revenue Summary Results](screenshots/screenshot_2.png)

#### 2. Power BI Executive Dashboard & Semantic Model View
*3-visual Power BI report built on the Semantic Layer (`screenshot_3.png`) and its 3 independent `SEM_*` views in Model View (`screenshot_4.png`):*

![Power BI Retail Executive Dashboard](screenshots/screenshot_3.png)

![Power BI Semantic Layer Model View](screenshots/screenshot_4.png)
