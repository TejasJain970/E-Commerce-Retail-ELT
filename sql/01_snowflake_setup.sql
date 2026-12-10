-- ============================================================================
-- 01_snowflake_setup.sql
-- Purpose : Provision Snowflake compute, database, schemas, file format, and
--           forgiving RAW landing tables for the Retail Analytics ELT pipeline.
-- Run as  : SYSADMIN (or a role with CREATE WAREHOUSE / CREATE DATABASE privileges)
-- ============================================================================

-- 1. Compute Warehouse
-- X-SMALL with 60-second auto-suspend keeps portfolio/dev costs minimal.
CREATE WAREHOUSE IF NOT EXISTS RETAIL_WH
    WITH
    WAREHOUSE_SIZE = 'XSMALL'
    AUTO_SUSPEND = 60
    AUTO_RESUME = TRUE
    INITIALLY_SUSPENDED = TRUE
    COMMENT = 'Compute warehouse for Retail SQL Analytics ELT project';

USE WAREHOUSE RETAIL_WH;

-- 2. Database & Layered Medallion-Style Schemas
--   RAW       : Untouched landing tables matching raw CSV sources
--   STAGING   : Cleaned, standardized, deduplicated views/tables
--   ANALYTICS : Analytics-ready dimensions, facts, and KPI marts
CREATE DATABASE IF NOT EXISTS RETAIL_ANALYTICS_DB
    COMMENT = 'End-to-end Retail ELT analytics warehouse';

USE DATABASE RETAIL_ANALYTICS_DB;

CREATE SCHEMA IF NOT EXISTS RAW
    COMMENT = 'Raw ingested retail CSV tables with minimal constraints';

CREATE SCHEMA IF NOT EXISTS STAGING
    COMMENT = 'Cleaned, trimmed, deduplicated, and type-safe staging models';

CREATE SCHEMA IF NOT EXISTS ANALYTICS
    COMMENT = 'Star-schema dimensional models and business KPI reporting tables';

-- 3. Reusable CSV File Format in RAW
-- TRIM_SPACE = FALSE preserves raw whitespace issues so STAGING SQL cleans them.
-- EMPTY_FIELD_AS_NULL = TRUE maps blank CSV fields (e.g., missing email) to NULL.
USE SCHEMA RAW;

CREATE OR REPLACE FILE FORMAT CSV_RAW_FORMAT
    TYPE = 'CSV'
    FIELD_DELIMITER = ','
    SKIP_HEADER = 1
    FIELD_OPTIONALLY_ENCLOSED_BY = '"'
    EMPTY_FIELD_AS_NULL = TRUE
    TRIM_SPACE = FALSE
    NULL_IF = ('', 'NULL', 'null')
    COMMENT = 'Standard CSV format for raw retail ingestion';

-- 4. RAW Landing Tables
-- Design principle: Use forgiving types (unbounded VARCHAR for messy strings,
-- NUMBER for quantities/prices, DATE for ISO dates) and omit NOT NULL / UNIQUE
-- constraints so dirty source records load reliably without pipeline failures.

CREATE TABLE IF NOT EXISTS RETAIL_ANALYTICS_DB.RAW.RAW_CUSTOMERS (
    customer_id  VARCHAR,
    full_name    VARCHAR,
    email        VARCHAR,
    city         VARCHAR,
    signup_date  DATE
)
COMMENT = 'Raw customer records (~500 rows; contains NULL emails and whitespace noise)';

CREATE TABLE IF NOT EXISTS RETAIL_ANALYTICS_DB.RAW.RAW_PRODUCTS (
    product_id    VARCHAR,
    product_name  VARCHAR,
    category      VARCHAR,
    unit_price    NUMBER(10, 2),
    cost_price    NUMBER(10, 2)
)
COMMENT = 'Raw product catalog (~80 rows across 6 retail categories)';

CREATE TABLE IF NOT EXISTS RETAIL_ANALYTICS_DB.RAW.RAW_ORDERS (
    order_id        VARCHAR,
    customer_id     VARCHAR,
    order_date      DATE,
    order_status    VARCHAR,
    payment_method  VARCHAR
)
COMMENT = 'Raw orders (~2,500 rows; contains ~3% duplicates, NULL payments, TEST_USER rows)';

CREATE TABLE IF NOT EXISTS RETAIL_ANALYTICS_DB.RAW.RAW_ORDER_ITEMS (
    item_id          VARCHAR,
    order_id         VARCHAR,
    product_id       VARCHAR,
    quantity         NUMBER(10, 0),
    discount_amount  NUMBER(10, 2)
)
COMMENT = 'Raw order line items (~4,500+ rows linked to orders and products)';
