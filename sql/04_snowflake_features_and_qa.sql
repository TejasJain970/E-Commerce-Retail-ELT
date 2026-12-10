-- ============================================================================
-- 04_snowflake_features_and_qa.sql
-- Purpose : 1) Demonstrate Snowflake native capabilities (Zero-Copy Cloning,
--              Time Travel recovery, Result Caching, Warehouse Sizing &
--              Clustering Efficiency).
--           2) Provide 6 Business Insight Queries strictly consuming the
--              governed ANALYTICS.SEM_* semantic views for CSV/Power BI export.
-- ============================================================================

USE WAREHOUSE RETAIL_WH;
USE DATABASE RETAIL_ANALYTICS_DB;
USE SCHEMA ANALYTICS;


-- ============================================================================
-- PART 1: SNOWFLAKE NATIVE FEATURES DEMO
-- ============================================================================

-- ----------------------------------------------------------------------------
-- 1A. ZERO-COPY CLONING
-- Purpose: Instantly clone RETAIL_ANALYTICS_DB into RETAIL_DEV_CLONE to test
--          schema changes safely without duplicating underlying micro-partition
--          storage. Storage is only allocated for net-new or modified blocks.
-- ----------------------------------------------------------------------------
CREATE OR REPLACE DATABASE RETAIL_DEV_CLONE
    CLONE RETAIL_ANALYTICS_DB
    COMMENT = 'Zero-copy dev clone for safely testing schema updates without duplicating storage';

-- Verify the cloned fact table immediately reflects all production rows
SELECT COUNT(*) AS cloned_fct_order_rows
FROM RETAIL_DEV_CLONE.ANALYTICS.FCT_ORDERS;

-- Safely test a schema evolution (adding a new column) inside the dev clone
ALTER TABLE RETAIL_DEV_CLONE.ANALYTICS.DIM_CUSTOMERS
    ADD COLUMN loyalty_tier VARCHAR DEFAULT 'Standard';

SELECT
    customer_id,
    full_name,
    loyalty_tier
FROM RETAIL_DEV_CLONE.ANALYTICS.DIM_CUSTOMERS
LIMIT 5;

-- Confirm production DIM_CUSTOMERS remains completely untouched
DESCRIBE TABLE RETAIL_ANALYTICS_DB.ANALYTICS.DIM_CUSTOMERS;

-- Clean up the temporary dev clone and return context to production DB
DROP DATABASE IF EXISTS RETAIL_DEV_CLONE;
USE DATABASE RETAIL_ANALYTICS_DB;
USE SCHEMA ANALYTICS;


-- ----------------------------------------------------------------------------
-- 1B. TIME TRAVEL (Recovering from an Accidental DELETE)
-- Purpose: Query FCT_ORDERS as it existed 2 minutes ago via AT(OFFSET => -60*2)
--          and restore accidentally deleted rows without restoring from backups.
-- Note   : AT(OFFSET => -60*2) requires FCT_ORDERS to have existed for at least
--          2 minutes. If you just recreated FCT_ORDERS in script 03, wait 2
--          minutes before running this block (or use BEFORE(STATEMENT => $qid)).
-- ----------------------------------------------------------------------------

-- Step 1: Check row count before the accidental delete
SELECT COUNT(*) AS rows_before_delete
FROM RETAIL_ANALYTICS_DB.ANALYTICS.FCT_ORDERS;

-- Step 2: Simulate an accidental DELETE of all 'CANCELED' order line items
DELETE FROM RETAIL_ANALYTICS_DB.ANALYTICS.FCT_ORDERS
WHERE order_status = 'CANCELED';

-- Capture the DELETE statement ID (alternative pointer for BEFORE(STATEMENT => ...))
SET delete_query_id = LAST_QUERY_ID();

-- Step 3: Verify rows are currently missing
SELECT COUNT(*) AS rows_after_delete
FROM RETAIL_ANALYTICS_DB.ANALYTICS.FCT_ORDERS;

-- Step 4: Query FCT_ORDERS as it existed 2 minutes ago using Time Travel
SELECT COUNT(*) AS rows_two_minutes_ago
FROM RETAIL_ANALYTICS_DB.ANALYTICS.FCT_ORDERS AT(OFFSET => -60*2);

-- Step 5: Restore only the missing deleted rows idempotently from Time Travel
-- (If running within <2 minutes of table creation, replace AT(OFFSET => -60*2)
--  with BEFORE(STATEMENT => $delete_query_id).)
INSERT INTO RETAIL_ANALYTICS_DB.ANALYTICS.FCT_ORDERS
SELECT hist.*
FROM RETAIL_ANALYTICS_DB.ANALYTICS.FCT_ORDERS AT(OFFSET => -60*2) AS hist
WHERE hist.order_status = 'CANCELED'
  AND hist.item_id NOT IN (
      SELECT curr.item_id
      FROM RETAIL_ANALYTICS_DB.ANALYTICS.FCT_ORDERS AS curr
  );

-- Step 6: Confirm full restoration matches rows_before_delete
SELECT COUNT(*) AS rows_after_restore
FROM RETAIL_ANALYTICS_DB.ANALYTICS.FCT_ORDERS;


-- ----------------------------------------------------------------------------
-- 1C. RESULT CACHING, WAREHOUSE SIZING & CLUSTERING EFFICIENCY CHECK
-- Purpose:
--   1) Show that repeating an identical query reuses the 24-hour Result Cache
--      (0 bytes scanned, warehouse compute bypassed).
--   2) Inspect bytes scanned, elapsed time, and warehouse size in real time.
--   3) Inspect micro-partition overlap and depth via SYSTEM$CLUSTERING_INFORMATION.
-- ----------------------------------------------------------------------------
ALTER SESSION SET USE_CACHED_RESULT = TRUE;

-- Run 1 (computes from warehouse if not previously cached)
SELECT
    SUM(gross_sales)            AS total_gross_sales,
    SUM(lost_revenue)           AS total_lost_revenue,
    SUM(net_recognized_revenue) AS total_net_revenue,
    SUM(recognized_profit)      AS total_profit
FROM RETAIL_ANALYTICS_DB.ANALYTICS.SEM_REVENUE_SUMMARY;

-- Run 2 (identical SQL: served directly from Snowflake's Result Cache)
SELECT
    SUM(gross_sales)            AS total_gross_sales,
    SUM(lost_revenue)           AS total_lost_revenue,
    SUM(net_recognized_revenue) AS total_net_revenue,
    SUM(recognized_profit)      AS total_profit
FROM RETAIL_ANALYTICS_DB.ANALYTICS.SEM_REVENUE_SUMMARY;

-- Inspect recent session queries: compare BYTES_SCANNED, EXECUTION_TIME, and WAREHOUSE_SIZE
-- (Cached runs show BYTES_SCANNED = 0 and WAREHOUSE_SIZE = NULL.)
SELECT
    QUERY_ID,
    WAREHOUSE_NAME,
    WAREHOUSE_SIZE,
    EXECUTION_STATUS,
    TOTAL_ELAPSED_TIME AS elapsed_ms,
    EXECUTION_TIME     AS exec_ms,
    BYTES_SCANNED,
    ROWS_PRODUCED,
    LEFT(QUERY_TEXT, 75) AS query_snippet
FROM TABLE(INFORMATION_SCHEMA.QUERY_HISTORY_BY_SESSION(RESULT_LIMIT => 10));

-- Inspect micro-partition clustering efficiency on FCT_ORDERS by order_date.
-- average_depth near 1.0 and average_overlaps near 0.0 mean optimal pruning;
-- explicit CLUSTER BY keys only pay off once a table spans many micro-partitions.
SELECT SYSTEM$CLUSTERING_INFORMATION(
    'RETAIL_ANALYTICS_DB.ANALYTICS.FCT_ORDERS',
    '(order_date)'
) AS fct_orders_clustering_info;

-- Historical cache-hit audit (uses ACCOUNT_USAGE; note ~45-min metadata latency)
SELECT
    QUERY_ID,
    WAREHOUSE_NAME,
    WAREHOUSE_SIZE,
    BYTES_SCANNED,
    PERCENTAGE_SCANNED_FROM_CACHE,
    TOTAL_ELAPSED_TIME AS elapsed_ms
FROM SNOWFLAKE.ACCOUNT_USAGE.QUERY_HISTORY
WHERE DATABASE_NAME = 'RETAIL_ANALYTICS_DB'
  AND START_TIME >= DATEADD('DAY', -7, CURRENT_TIMESTAMP())
ORDER BY START_TIME DESC
LIMIT 15;


-- ============================================================================
-- PART 2: 6 BUSINESS INSIGHT QUERIES (Semantic Layer Only: ANALYTICS.SEM_*)
-- All queries strictly consume SEM_* views so business metric definitions stay
-- consistent across CSV exports, Snowsight dashboards, and Power BI.
-- ============================================================================

-- ----------------------------------------------------------------------------
-- INSIGHT 1: Monthly Net Recognized Revenue vs. Lost Revenue
-- Business Question: How are net revenue, profit margins, and revenue lost to
--                    cancellations/returns trending month over month?
-- ----------------------------------------------------------------------------
SELECT
    TO_CHAR(order_month, 'YYYY-MM') AS order_month,
    total_orders,
    completed_orders,
    gross_sales,
    lost_revenue,
    net_recognized_revenue,
    recognized_profit,
    profit_margin_pct,
    ROUND(lost_revenue / NULLIF(gross_sales, 0) * 100, 2) AS lost_revenue_pct_of_gross,
    avg_completed_order_value
FROM RETAIL_ANALYTICS_DB.ANALYTICS.SEM_REVENUE_SUMMARY
ORDER BY order_month;

-- ----------------------------------------------------------------------------
-- INSIGHT 2: Top 5 Most Profitable Product Categories
-- Business Question: Which 5 product categories generate the highest recognized
--                    profit, and how do their margins and return rates compare?
-- ----------------------------------------------------------------------------
SELECT
    category,
    distinct_products_sold,
    completed_orders,
    completed_units_sold,
    net_recognized_revenue,
    recognized_profit,
    profit_margin_pct,
    lost_revenue,
    lost_order_rate_pct
FROM RETAIL_ANALYTICS_DB.ANALYTICS.SEM_CATEGORY_PERFORMANCE
ORDER BY recognized_profit DESC
LIMIT 5;

-- ----------------------------------------------------------------------------
-- INSIGHT 3: Payment Method Breakdown & Fulfillment Reliability
-- Business Question: Which payment methods drive the most recognized revenue,
--                    and do 'Unknown' or specific channels suffer higher loss rates?
-- ----------------------------------------------------------------------------
SELECT
    payment_method,
    total_orders,
    completed_orders,
    lost_orders,
    pending_orders,
    net_recognized_revenue,
    lost_revenue,
    recognized_profit,
    avg_completed_order_value,
    lost_order_rate_pct
FROM RETAIL_ANALYTICS_DB.ANALYTICS.SEM_PAYMENT_METHODS
ORDER BY net_recognized_revenue DESC;

-- ----------------------------------------------------------------------------
-- INSIGHT 4: Customer Segment Revenue & Lifetime Value Summary
-- Business Question: How much revenue comes from Repeat Buyers vs. One-Time
--                    Buyers, and how large is our Inactive signup base?
-- ----------------------------------------------------------------------------
SELECT
    customer_segment,
    COUNT(*)                                                                AS customer_count,
    SUM(completed_orders)                                                   AS total_completed_orders,
    CAST(SUM(net_recognized_revenue) AS NUMBER(12, 2))                      AS total_net_revenue,
    CAST(SUM(recognized_profit) AS NUMBER(12, 2))                           AS total_recognized_profit,
    ROUND(AVG(net_recognized_revenue), 2)                                   AS avg_lifetime_revenue,
    ROUND(
        SUM(net_recognized_revenue) / NULLIF(SUM(completed_orders), 0),
        2
    )                                                                       AS avg_order_value
FROM RETAIL_ANALYTICS_DB.ANALYTICS.SEM_CUSTOMER_METRICS
GROUP BY customer_segment
ORDER BY total_net_revenue DESC;

-- ----------------------------------------------------------------------------
-- INSIGHT 5: Top 10 Geographic Markets (Cities) by Net Recognized Revenue
-- Business Question: Which cities with meaningful customer volume (>= 15
--                    customers) generate the highest revenue and repeat rates?
-- ----------------------------------------------------------------------------
SELECT
    city,
    COUNT(*)                                                                AS total_customers,
    COUNT(CASE WHEN customer_segment = 'Repeat Buyer' THEN 1 END)           AS repeat_buyers,
    ROUND(
        COUNT(CASE WHEN customer_segment = 'Repeat Buyer' THEN 1 END)
        / NULLIF(COUNT(*), 0) * 100,
        2
    )                                                                       AS repeat_buyer_rate_pct,
    SUM(completed_orders)                                                   AS completed_orders,
    CAST(SUM(net_recognized_revenue) AS NUMBER(12, 2))                      AS net_recognized_revenue,
    ROUND(AVG(net_recognized_revenue), 2)                                   AS avg_revenue_per_customer
FROM RETAIL_ANALYTICS_DB.ANALYTICS.SEM_CUSTOMER_METRICS
GROUP BY city
HAVING COUNT(*) >= 15
ORDER BY net_recognized_revenue DESC
LIMIT 10;

-- ----------------------------------------------------------------------------
-- INSIGHT 6: Inactive Signups Win-Back Campaign List
-- Business Question: Which signed-up customers have 0 completed orders
--                    (either never ordered or only had canceled/returned orders),
--                    and which of them have a reachable email on file?
-- ----------------------------------------------------------------------------
SELECT
    customer_id,
    full_name,
    email,
    CASE
        WHEN email != 'Unknown' THEN 'Reachable'
        ELSE 'Missing Email'
    END AS email_status,
    city,
    signup_date,
    total_orders,
    canceled_or_returned_orders,
    lost_revenue
FROM RETAIL_ANALYTICS_DB.ANALYTICS.SEM_CUSTOMER_METRICS
WHERE customer_segment = 'Inactive'
ORDER BY lost_revenue DESC, signup_date DESC;
