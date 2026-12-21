USE ROLE sysadmin;

-- DB Creation
CREATE DATABASE IF NOT EXISTS dbt_transformation_db;

USE DATABASE dbt_transformation_db;

-- Schema Creation
-- Raw -> for cloned tables (TPCH_SF1.CUSTOMER and TPCH_SF1.ORDERS, TPCH_SF1.LINEITEM)
CREATE SCHEMA IF NOT EXISTS dbt_transformation_db.raw;

-- Analytics -> Where dbt models will reside
CREATE SCHEMA IF NOT EXISTS dbt_transformation_db.analytics;

-- Warehouse Creation
-- AE_WH
CREATE WAREHOUSE IF NOT EXISTS ae_wh 
WAREHOUSE_SIZE = XSMALL -- SMALL | MEDIUM | LARGE | XLARGE | XXLARGE | XXXLARGE | X4LARGE | X5LARGE | X6LARGE
INITIALLY_SUSPENDED = TRUE
AUTO_RESUME = TRUE 
AUTO_SUSPEND = 60
COMMENT = 'Dedicated warehouse to be used by Analytics Engineering role';

--DE_WH
CREATE WAREHOUSE IF NOT EXISTS de_wh 
WAREHOUSE_SIZE = XSMALL -- SMALL | MEDIUM | LARGE | XLARGE | XXLARGE | XXXLARGE | X4LARGE | X5LARGE | X6LARGE
INITIALLY_SUSPENDED = TRUE
AUTO_RESUME = TRUE 
AUTO_SUSPEND = 60
COMMENT = 'Dedicated warehouse to be used by Data Engineering role';

-- Role creation and granting privileges

-- analytics_engineer
USE ROLE securityadmin;

CREATE ROLE IF NOT EXISTS analytics_engineer
COMMENT = 'This role will use dbt for data transformation. Privileges will be limited to the following: USAGE, SELECT, CREATE TABLES and CREATE VIEWS';

GRANT USAGE ON DATABASE dbt_transformation_db TO ROLE analytics_engineer;
GRANT USAGE ON SCHEMA dbt_transformation_db.analytics TO ROLE analytics_engineer;
GRANT USAGE ON SCHEMA dbt_transformation_db.raw TO ROLE analytics_engineer; -- To access cloned tables
GRANT USAGE ON WAREHOUSE ae_wh TO ROLE analytics_engineer;
GRANT SELECT ON FUTURE TABLES IN SCHEMA dbt_transformation_db.analytics TO ROLE analytics_engineer;
GRANT SELECT ON FUTURE VIEWS IN SCHEMA dbt_transformation_db.analytics TO ROLE analytics_engineer;
GRANT SELECT ON FUTURE TABLES IN SCHEMA dbt_transformation_db.raw TO ROLE analytics_engineer;
GRANT CREATE SCHEMA ON DATABASE dbt_transformation_db TO ROLE analytics_engineer; -- lets dbt create the analytics_ci and analytics_airflow schemas
GRANT CREATE TABLE ON SCHEMA dbt_transformation_db.analytics TO ROLE analytics_engineer;
GRANT CREATE VIEW ON SCHEMA dbt_transformation_db.analytics TO ROLE analytics_engineer;
-- Replace <your_user> with your Snowflake user
GRANT ROLE analytics_engineer TO USER <your_user>; 
GRANT ROLE analytics_engineer TO ROLE sysadmin;

-- data_engineer
CREATE ROLE IF NOT EXISTS data_engineer 
COMMENT = 'This role will be in charge of creation of DB, Schemas, Tables and Views and DML Operations (INSERT, UPDATE, DELETE) to simulate the following scenarios: SCD Type 2 and Deduplication';

GRANT USAGE ON DATABASE dbt_transformation_db TO ROLE data_engineer;
GRANT USAGE ON SCHEMA dbt_transformation_db.raw TO ROLE data_engineer;
GRANT USAGE ON WAREHOUSE de_wh TO ROLE data_engineer;
GRANT SELECT, INSERT, UPDATE, DELETE ON FUTURE TABLES IN SCHEMA dbt_transformation_db.raw TO ROLE data_engineer;
GRANT SELECT ON FUTURE VIEWS IN SCHEMA dbt_transformation_db.raw TO ROLE data_engineer;
GRANT CREATE TABLE ON SCHEMA dbt_transformation_db.raw TO ROLE data_engineer;
GRANT CREATE VIEW ON SCHEMA dbt_transformation_db.raw TO ROLE data_engineer;
-- Replace <your_user> with your Snowflake user
GRANT ROLE data_engineer TO USER <your_user>;
GRANT ROLE data_engineer TO ROLE sysadmin;


-- Grant access to the TPC-H sample data. Harmless if the roles can already read it.
USE ROLE accountadmin;
GRANT IMPORTED PRIVILEGES ON DATABASE snowflake_sample_data TO ROLE data_engineer;
GRANT IMPORTED PRIVILEGES ON DATABASE snowflake_sample_data TO ROLE analytics_engineer;

-- Copy the tables from snowflake sample data to raw schema

USE ROLE data_engineer;
USE SCHEMA dbt_transformation_db.raw;
USE WAREHOUSE de_wh;

-- Customer
CREATE TABLE IF NOT EXISTS raw.customer
AS 
SELECT 
	*, 
	'1998-01-01'::TIMESTAMP_NTZ(9) AS updated_at
FROM 
	snowflake_sample_data.tpch_sf1.customer;
	
	
-- Order
CREATE TABLE IF NOT EXISTS raw.orders
AS 
SELECT 
	*, 
	'1998-01-01'::TIMESTAMP_NTZ(9) AS loaded_at
FROM 
	snowflake_sample_data.tpch_sf1.orders;

-- Lineitem
CREATE TABLE IF NOT EXISTS raw.lineitem
AS 
SELECT 
    *,
    '1998-01-01'::TIMESTAMP_NTZ(9) AS loaded_at
FROM 
    snowflake_sample_data.tpch_sf1.lineitem;