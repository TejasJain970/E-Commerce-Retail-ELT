-- ============================================================================
-- 03_analytics_and_semantics.sql
-- Purpose : Build the Star Schema (DIM_*, FCT_*) and Semantic Layer views
--           (SEM_*) in the ANALYTICS schema with governed business metrics.
-- Layer   : STAGING -> ANALYTICS
-- ============================================================================

USE WAREHOUSE RETAIL_WH;
USE DATABASE RETAIL_ANALYTICS_DB;
USE SCHEMA ANALYTICS;

-- ============================================================================
-- PART A: STAR SCHEMA (Dimensions & Fact Table)
-- ============================================================================

-- ----------------------------------------------------------------------------
-- 1. DIM_CUSTOMERS
-- Business Rules:
--   - Clean customer dimension sourced from STG_CUSTOMERS.
--   - Derives signup_month for cohort reporting and has_valid_email flag for
--     CRM data quality tracking.
-- ----------------------------------------------------------------------------
CREATE OR REPLACE TABLE RETAIL_ANALYTICS_DB.ANALYTICS.DIM_CUSTOMERS AS
SELECT
    customer_id,
    full_name,
    email,
    city,
    signup_date,
    DATE_TRUNC('MONTH', signup_date) AS signup_month,
    CASE
        WHEN email != 'Unknown' THEN TRUE
        ELSE FALSE
    END AS has_valid_email
FROM RETAIL_ANALYTICS_DB.STAGING.STG_CUSTOMERS;

-- ----------------------------------------------------------------------------
-- 2. DIM_PRODUCTS
-- Business Rules:
--   - Clean product catalog sourced from STG_PRODUCTS.
--   - Pre-calculates unit_profit and unit_margin_pct at catalog price.
-- ----------------------------------------------------------------------------
CREATE OR REPLACE TABLE RETAIL_ANALYTICS_DB.ANALYTICS.DIM_PRODUCTS AS
SELECT
    product_id,
    product_name,
    category,
    unit_price,
    cost_price,
    CAST(unit_price - cost_price AS NUMBER(10, 2)) AS unit_profit,
    ROUND(
        (unit_price - cost_price) / NULLIF(unit_price, 0) * 100,
        2
    ) AS unit_margin_pct
FROM RETAIL_ANALYTICS_DB.STAGING.STG_PRODUCTS;

-- ----------------------------------------------------------------------------
-- 3. FCT_ORDERS
-- Grain: One row per order line item (item_id).
-- Business Rules:
--   - Joins deduplicated STG_ORDER_ITEMS, STG_ORDERS, and STG_PRODUCTS.
--   - Calculates line-level financial amounts before status filtering so the
--     Semantic Layer can govern Gross Sales, Lost Revenue, and Net Revenue
--     consistently from a single source of truth:
--       * gross_amount = quantity * unit_price
--       * net_amount   = gross_amount - discount_amount
--       * total_cost   = quantity * cost_price
--       * profit       = net_amount - total_cost
-- ----------------------------------------------------------------------------
CREATE OR REPLACE TABLE RETAIL_ANALYTICS_DB.ANALYTICS.FCT_ORDERS AS
SELECT
    oi.item_id,
    o.order_id,
    o.customer_id,
    oi.product_id,
    o.order_date,
    DATE_TRUNC('MONTH', o.order_date) AS order_month,
    o.order_status,
    o.payment_method,
    oi.quantity,
    p.unit_price,
    p.cost_price,
    CAST(oi.quantity * p.unit_price AS NUMBER(12, 2))                            AS gross_amount,
    oi.discount_amount,
    CAST((oi.quantity * p.unit_price) - oi.discount_amount AS NUMBER(12, 2))      AS net_amount,
    CAST(oi.quantity * p.cost_price AS NUMBER(12, 2))                            AS total_cost,
    CAST(
        ((oi.quantity * p.unit_price) - oi.discount_amount)
        - (oi.quantity * p.cost_price)
        AS NUMBER(12, 2)
    )                                                                             AS profit
FROM RETAIL_ANALYTICS_DB.STAGING.STG_ORDER_ITEMS AS oi
INNER JOIN RETAIL_ANALYTICS_DB.STAGING.STG_ORDERS AS o
    ON oi.order_id = o.order_id
INNER JOIN RETAIL_ANALYTICS_DB.STAGING.STG_PRODUCTS AS p
    ON oi.product_id = p.product_id;


-- ============================================================================
-- PART B: SEMANTIC LAYER (Governed KPI Views)
-- Codifies official business metric definitions in one central place so BI
-- dashboards and analysts never diverge on revenue or segmentation rules.
-- ============================================================================

-- ----------------------------------------------------------------------------
-- 4. SEM_REVENUE_SUMMARY (Monthly Executive Revenue View)
-- Governed Definitions:
--   - Gross Sales            : Total value of all non-test orders (before discounts/cancellations).
--   - Lost Revenue           : Net value of 'CANCELED' and 'RETURNED' orders.
--   - Net Recognized Revenue : Only 'COMPLETED' orders after discounts.
--   - Recognized Profit      : Profit earned strictly on 'COMPLETED' orders.
-- ----------------------------------------------------------------------------
CREATE OR REPLACE VIEW RETAIL_ANALYTICS_DB.ANALYTICS.SEM_REVENUE_SUMMARY AS
SELECT
    order_month,
    COUNT(DISTINCT order_id) AS total_orders,
    COUNT(DISTINCT CASE WHEN order_status = 'COMPLETED' THEN order_id END) AS completed_orders,
    COUNT(DISTINCT CASE WHEN order_status = 'CANCELED' THEN order_id END)  AS canceled_orders,
    COUNT(DISTINCT CASE WHEN order_status = 'RETURNED' THEN order_id END)  AS returned_orders,
    COUNT(DISTINCT CASE WHEN order_status = 'PENDING' THEN order_id END)   AS pending_orders,
    SUM(CASE WHEN order_status = 'COMPLETED' THEN quantity ELSE 0 END)     AS completed_units_sold,

    -- Governed Revenue Metrics
    CAST(SUM(gross_amount) AS NUMBER(12, 2))                               AS gross_sales,
    CAST(SUM(discount_amount) AS NUMBER(12, 2))                            AS total_discounts,
    CAST(
        SUM(CASE WHEN order_status IN ('CANCELED', 'RETURNED') THEN net_amount ELSE 0 END)
        AS NUMBER(12, 2)
    )                                                                      AS lost_revenue,
    CAST(
        SUM(CASE WHEN order_status = 'PENDING' THEN net_amount ELSE 0 END)
        AS NUMBER(12, 2)
    )                                                                      AS pending_revenue,
    CAST(
        SUM(CASE WHEN order_status = 'COMPLETED' THEN net_amount ELSE 0 END)
        AS NUMBER(12, 2)
    )                                                                      AS net_recognized_revenue,
    CAST(
        SUM(CASE WHEN order_status = 'COMPLETED' THEN profit ELSE 0 END)
        AS NUMBER(12, 2)
    )                                                                      AS recognized_profit,

    -- Derived Ratios (protected with NULLIF against division by zero)
    ROUND(
        SUM(CASE WHEN order_status = 'COMPLETED' THEN profit ELSE 0 END)
        / NULLIF(SUM(CASE WHEN order_status = 'COMPLETED' THEN net_amount ELSE 0 END), 0)
        * 100,
        2
    ) AS profit_margin_pct,
    ROUND(
        SUM(CASE WHEN order_status = 'COMPLETED' THEN net_amount ELSE 0 END)
        / NULLIF(COUNT(DISTINCT CASE WHEN order_status = 'COMPLETED' THEN order_id END), 0),
        2
    ) AS avg_completed_order_value
FROM RETAIL_ANALYTICS_DB.ANALYTICS.FCT_ORDERS
GROUP BY order_month
HAVING COUNT(DISTINCT order_id) > 0
ORDER BY order_month;

-- ----------------------------------------------------------------------------
-- 5. SEM_CATEGORY_PERFORMANCE (Category Merchandising & Margin View)
-- Business Rules:
--   - Joins FCT_ORDERS to DIM_PRODUCTS to roll up governed revenue, lost
--     revenue, and margin metrics by product category.
-- ----------------------------------------------------------------------------
CREATE OR REPLACE VIEW RETAIL_ANALYTICS_DB.ANALYTICS.SEM_CATEGORY_PERFORMANCE AS
SELECT
    p.category,
    COUNT(DISTINCT f.product_id) AS distinct_products_sold,
    COUNT(DISTINCT f.order_id)   AS total_orders,
    COUNT(DISTINCT CASE WHEN f.order_status = 'COMPLETED' THEN f.order_id END) AS completed_orders,
    SUM(CASE WHEN f.order_status = 'COMPLETED' THEN f.quantity ELSE 0 END)     AS completed_units_sold,

    CAST(SUM(f.gross_amount) AS NUMBER(12, 2)) AS gross_sales,
    CAST(
        SUM(CASE WHEN f.order_status IN ('CANCELED', 'RETURNED') THEN f.net_amount ELSE 0 END)
        AS NUMBER(12, 2)
    ) AS lost_revenue,
    CAST(
        SUM(CASE WHEN f.order_status = 'COMPLETED' THEN f.net_amount ELSE 0 END)
        AS NUMBER(12, 2)
    ) AS net_recognized_revenue,
    CAST(
        SUM(CASE WHEN f.order_status = 'COMPLETED' THEN f.profit ELSE 0 END)
        AS NUMBER(12, 2)
    ) AS recognized_profit,

    ROUND(
        SUM(CASE WHEN f.order_status = 'COMPLETED' THEN f.profit ELSE 0 END)
        / NULLIF(SUM(CASE WHEN f.order_status = 'COMPLETED' THEN f.net_amount ELSE 0 END), 0)
        * 100,
        2
    ) AS profit_margin_pct,
    ROUND(
        COUNT(DISTINCT CASE WHEN f.order_status IN ('CANCELED', 'RETURNED') THEN f.order_id END)
        / NULLIF(COUNT(DISTINCT f.order_id), 0)
        * 100,
        2
    ) AS lost_order_rate_pct
FROM RETAIL_ANALYTICS_DB.ANALYTICS.FCT_ORDERS AS f
INNER JOIN RETAIL_ANALYTICS_DB.ANALYTICS.DIM_PRODUCTS AS p
    ON f.product_id = p.product_id
GROUP BY p.category
HAVING SUM(f.gross_amount) > 0
ORDER BY net_recognized_revenue DESC;

-- ----------------------------------------------------------------------------
-- 6. SEM_CUSTOMER_METRICS (Customer Lifetime & Segmentation View)
-- Governed Definitions:
--   - Uses LEFT JOIN from DIM_CUSTOMERS to FCT_ORDERS so customers with zero
--     orders (or zero completed orders) are retained as 'Inactive'.
--   - Customer Segment:
--       * 'Repeat Buyer'   : 2 or more COMPLETED orders
--       * 'One-Time Buyer' : Exactly 1 COMPLETED order
--       * 'Inactive'       : 0 COMPLETED orders
-- ----------------------------------------------------------------------------
CREATE OR REPLACE VIEW RETAIL_ANALYTICS_DB.ANALYTICS.SEM_CUSTOMER_METRICS AS
SELECT
    c.customer_id,
    c.full_name,
    c.email,
    c.city,
    c.signup_date,
    COUNT(DISTINCT f.order_id) AS total_orders,
    COUNT(DISTINCT CASE WHEN f.order_status = 'COMPLETED' THEN f.order_id END) AS completed_orders,
    COUNT(DISTINCT CASE WHEN f.order_status IN ('CANCELED', 'RETURNED') THEN f.order_id END) AS canceled_or_returned_orders,

    CASE
        WHEN COUNT(DISTINCT CASE WHEN f.order_status = 'COMPLETED' THEN f.order_id END) >= 2
            THEN 'Repeat Buyer'
        WHEN COUNT(DISTINCT CASE WHEN f.order_status = 'COMPLETED' THEN f.order_id END) = 1
            THEN 'One-Time Buyer'
        ELSE 'Inactive'
    END AS customer_segment,

    CAST(COALESCE(SUM(f.gross_amount), 0.00) AS NUMBER(12, 2)) AS gross_sales,
    CAST(
        COALESCE(SUM(CASE WHEN f.order_status IN ('CANCELED', 'RETURNED') THEN f.net_amount ELSE 0 END), 0.00)
        AS NUMBER(12, 2)
    ) AS lost_revenue,
    CAST(
        COALESCE(SUM(CASE WHEN f.order_status = 'COMPLETED' THEN f.net_amount ELSE 0 END), 0.00)
        AS NUMBER(12, 2)
    ) AS net_recognized_revenue,
    CAST(
        COALESCE(SUM(CASE WHEN f.order_status = 'COMPLETED' THEN f.profit ELSE 0 END), 0.00)
        AS NUMBER(12, 2)
    ) AS recognized_profit,

    COALESCE(
        ROUND(
            SUM(CASE WHEN f.order_status = 'COMPLETED' THEN f.net_amount ELSE 0 END)
            / NULLIF(COUNT(DISTINCT CASE WHEN f.order_status = 'COMPLETED' THEN f.order_id END), 0),
            2
        ),
        0.00
    ) AS avg_completed_order_value,
    MIN(CASE WHEN f.order_status = 'COMPLETED' THEN f.order_date END) AS first_completed_order_date,
    MAX(CASE WHEN f.order_status = 'COMPLETED' THEN f.order_date END) AS last_completed_order_date
FROM RETAIL_ANALYTICS_DB.ANALYTICS.DIM_CUSTOMERS AS c
LEFT JOIN RETAIL_ANALYTICS_DB.ANALYTICS.FCT_ORDERS AS f
    ON c.customer_id = f.customer_id
GROUP BY
    c.customer_id,
    c.full_name,
    c.email,
    c.city,
    c.signup_date;

-- ----------------------------------------------------------------------------
-- 7. SEM_PAYMENT_METHODS (Payment Channel Performance & Reliability View)
-- Business Rules:
--   - Rolls up governed order, revenue, and loss metrics by payment_method
--     (including 'Unknown' where raw payment_method was NULL).
--   - Keeps payment method reporting inside the Semantic Layer so BI queries
--     never need to bypass SEM_* views.
-- ----------------------------------------------------------------------------
CREATE OR REPLACE VIEW RETAIL_ANALYTICS_DB.ANALYTICS.SEM_PAYMENT_METHODS AS
SELECT
    payment_method,
    COUNT(DISTINCT order_id) AS total_orders,
    COUNT(DISTINCT CASE WHEN order_status = 'COMPLETED' THEN order_id END) AS completed_orders,
    COUNT(DISTINCT CASE WHEN order_status IN ('CANCELED', 'RETURNED') THEN order_id END) AS lost_orders,
    COUNT(DISTINCT CASE WHEN order_status = 'PENDING' THEN order_id END) AS pending_orders,

    CAST(SUM(gross_amount) AS NUMBER(12, 2)) AS gross_sales,
    CAST(
        SUM(CASE WHEN order_status IN ('CANCELED', 'RETURNED') THEN net_amount ELSE 0 END)
        AS NUMBER(12, 2)
    ) AS lost_revenue,
    CAST(
        SUM(CASE WHEN order_status = 'COMPLETED' THEN net_amount ELSE 0 END)
        AS NUMBER(12, 2)
    ) AS net_recognized_revenue,
    CAST(
        SUM(CASE WHEN order_status = 'COMPLETED' THEN profit ELSE 0 END)
        AS NUMBER(12, 2)
    ) AS recognized_profit,

    ROUND(
        SUM(CASE WHEN order_status = 'COMPLETED' THEN net_amount ELSE 0 END)
        / NULLIF(COUNT(DISTINCT CASE WHEN order_status = 'COMPLETED' THEN order_id END), 0),
        2
    ) AS avg_completed_order_value,
    ROUND(
        COUNT(DISTINCT CASE WHEN order_status IN ('CANCELED', 'RETURNED') THEN order_id END)
        / NULLIF(COUNT(DISTINCT order_id), 0) * 100,
        2
    ) AS lost_order_rate_pct
FROM RETAIL_ANALYTICS_DB.ANALYTICS.FCT_ORDERS
GROUP BY payment_method
HAVING COUNT(DISTINCT order_id) > 0
ORDER BY net_recognized_revenue DESC;
