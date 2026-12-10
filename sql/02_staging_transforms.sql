-- ============================================================================
-- 02_staging_transforms.sql
-- Purpose : Clean, standardize, deduplicate, and type-cast RAW retail data
--           into governed STAGING views.
-- Layer   : RAW -> STAGING
-- ============================================================================

USE WAREHOUSE RETAIL_WH;
USE DATABASE RETAIL_ANALYTICS_DB;
USE SCHEMA STAGING;

-- ----------------------------------------------------------------------------
-- 1. STG_CUSTOMERS
-- Business Rules:
--   - Trim leading/trailing whitespace and collapse double spaces in names/cities.
--   - Normalize valid email addresses to lowercase; replace missing/blank emails
--     with 'Unknown' using COALESCE + NULLIF.
--   - Explicitly cast signup_date to DATE.
-- ----------------------------------------------------------------------------
CREATE OR REPLACE VIEW RETAIL_ANALYTICS_DB.STAGING.STG_CUSTOMERS AS
SELECT
    TRIM(customer_id)                                     AS customer_id,
    REPLACE(TRIM(full_name), '  ', ' ')                   AS full_name,
    COALESCE(LOWER(NULLIF(TRIM(email), '')), 'Unknown')   AS email,
    REPLACE(TRIM(city), '  ', ' ')                        AS city,
    CAST(signup_date AS DATE)                             AS signup_date
FROM RETAIL_ANALYTICS_DB.RAW.RAW_CUSTOMERS
WHERE customer_id IS NOT NULL
  AND TRIM(customer_id) != '';

-- ----------------------------------------------------------------------------
-- 2. STG_PRODUCTS
-- Business Rules:
--   - Trim whitespace on product identifiers, names, and categories.
--   - Cast unit_price and cost_price cleanly to NUMBER(10, 2).
-- ----------------------------------------------------------------------------
CREATE OR REPLACE VIEW RETAIL_ANALYTICS_DB.STAGING.STG_PRODUCTS AS
SELECT
    TRIM(product_id)                  AS product_id,
    TRIM(product_name)                AS product_name,
    TRIM(category)                    AS category,
    CAST(unit_price AS NUMBER(10, 2)) AS unit_price,
    CAST(cost_price AS NUMBER(10, 2)) AS cost_price
FROM RETAIL_ANALYTICS_DB.RAW.RAW_PRODUCTS
WHERE product_id IS NOT NULL
  AND TRIM(product_id) != '';

-- ----------------------------------------------------------------------------
-- 3. STG_ORDERS
-- Business Rules:
--   - Remove exact duplicate order rows using SELECT DISTINCT.
--   - Exclude QA/internal test orders where customer_id = 'TEST_USER'.
--   - Standardize order_status to uppercase and replace NULL/blank
--     payment_method values with 'Unknown' using COALESCE.
--   - Explicitly cast order_date to DATE.
-- ----------------------------------------------------------------------------
CREATE OR REPLACE VIEW RETAIL_ANALYTICS_DB.STAGING.STG_ORDERS AS
SELECT DISTINCT
    TRIM(order_id)                                               AS order_id,
    TRIM(customer_id)                                            AS customer_id,
    CAST(order_date AS DATE)                                     AS order_date,
    UPPER(TRIM(order_status))                                    AS order_status,
    COALESCE(UPPER(NULLIF(TRIM(payment_method), '')), 'Unknown') AS payment_method
FROM RETAIL_ANALYTICS_DB.RAW.RAW_ORDERS
WHERE order_id IS NOT NULL
  AND customer_id IS NOT NULL
  AND TRIM(customer_id) != 'TEST_USER';

-- ----------------------------------------------------------------------------
-- 4. STG_ORDER_ITEMS
-- Business Rules:
--   - Remove any accidental duplicate line items via SELECT DISTINCT.
--   - Cast quantity to integer NUMBER(10, 0) and discount_amount to NUMBER(10, 2),
--     defaulting NULL discounts to 0.00.
--   - INNER JOIN to STG_ORDERS so line items belonging to filtered 'TEST_USER'
--     orders are excluded consistently at the staging boundary.
-- ----------------------------------------------------------------------------
CREATE OR REPLACE VIEW RETAIL_ANALYTICS_DB.STAGING.STG_ORDER_ITEMS AS
SELECT DISTINCT
    TRIM(oi.item_id)                                   AS item_id,
    TRIM(oi.order_id)                                  AS order_id,
    TRIM(oi.product_id)                                AS product_id,
    CAST(oi.quantity AS NUMBER(10, 0))                 AS quantity,
    CAST(COALESCE(oi.discount_amount, 0.00) AS NUMBER(10, 2)) AS discount_amount
FROM RETAIL_ANALYTICS_DB.RAW.RAW_ORDER_ITEMS AS oi
INNER JOIN RETAIL_ANALYTICS_DB.STAGING.STG_ORDERS AS o
    ON TRIM(oi.order_id) = o.order_id
WHERE oi.item_id IS NOT NULL
  AND oi.product_id IS NOT NULL
  AND oi.quantity > 0;
