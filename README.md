# Snowflake + dbt + Airflow Pipeline

Portfolio Project: An end-to-end data pipeline built on Snowflake's TPC-H sample data. dbt transforms raw tables into dimension and fact tables, Airflow orchestrates the run with tests between the layers, and GitHub Actions validates every change.

**Tech Stack:** Snowflake, dbt, Apache Airflow, GitHub Actions

## Highlights

- A layered dbt project (staging -> intermediate -> marts) with 134 tests
- Customer history tracked with a dbt snapshot (**SCD Type 2**), so each order stays linked to the customer's details at that time
- Incremental `fct_lineitem` (merge strategy) that handles re-sent and late-arriving data
- An Airflow DAG with 25 tasks and a test gate after each layer
- CI that builds into its own schema, so it never overwrites development tables
- Data scenarios simulated on purpose (SCD2 changes, duplicates, late-arriving data, incremental loads), with the fixes they led to

## Architecture

![Pipeline architecture: Snowflake sample data flows through raw, staging, intermediate, marts and summary layers built by dbt, orchestrated by Airflow and validated by GitHub Actions, with separate schemas for dev, CI and Airflow](docs/images/analytics-engineer-project-architecture.png)

| Layer        | What it holds                                                         | Built as                              |
| ------------ | --------------------------------------------------------------------- | ------------------------------------- |
| Raw          | Copies of `customer`, `orders` and `lineitem`                         | Table                                 |
| Staging      | One model per source table (8 total), renamed columns and basic tests | View                                  |
| Intermediate | Deduplication, amount calculations, customer snapshot                 | View (Table for snapshot)             |
| Marts        | 5 dimensions and 2 fact tables                                        | Table (`fct_lineitem` is incremental) |
| Summary      | Daily sales by nation                                                 | Table                                 |

## Key design decisions

### 1. Separate Schemas

- What: dbt models have 3 dedicated schemas that all read from the `raw` schema
  - Development: `analytics`
  - CI: `analytics_ci`
  - Airflow: `analytics_airflow`
- Why: To prevent overwriting each other’s tables every time dbt builds the model
- Tradeoff: All CI runs share the `analytics_ci` schema, so there might be a conflict when there are two runs at the same time

### 2. Snapshot read from raw, joined to facts by version

- What: `int_customer_scd` reads directly from `raw.customer`, `dim_customer` keeps every version of the customer since it reads from `int_customer_scd`. `fct_orders` then gives each order the customer version that was valid on its order date.
- Why: A snapshot should record what the source contained, separate from staging logic (any changes to `stg_customer`).
- Tradeoff: `customer_key` isn’t unique since `dim_customer` stores every version of the customer. Without the order date check, `fct_orders` would have duplicate orders.

### 3. `fct_lineitem` is incremental

- What: `fct_lineitem` is an incremental model (merge) that, on each run, processes line items with a `loaded_at` newer than the latest one in the table. It also reprocesses line items that don't have a customer yet (`customer_version_key` is still NULL).
- Why: A line item that arrives before its order is saved with a NULL `customer_version_key`. Since it's no longer newer than the latest `loaded_at`, it would never be picked up again once its order arrived.
- Tradeoff: If an order never arrives, its line item fails the `relationships` tests against the missing order. In the Airflow DAG, `test_staging` fails first and stops the run, so no later group runs and `fct_daily_sales_summary` is not rebuilt. Without the test gates, the line item would stay in `fct_lineitem` with a NULL `customer_version_key` and be re-checked on every run. One solution, though not yet implemented, is to create an alert in Airflow to flag it and move line items with a missing order to another table.

### 4. Deduplication: newest `loaded_at` wins

- What: In `int_orders_deduped` and `int_lineitem_deduped`, one row per key is kept based on the latest `loaded_at`
- Why: Since this is from Snowflake’s `TPCH_SF1` and was cloned using CTAS (Create Table As Select), it doesn’t have a Primary Key constraint. A re-sent record will appear as an extra row
- Tradeoff: In case two records have the same `loaded_at`, only one record is kept based on `ROW_NUMBER()` and which one is not guaranteed. Providing another key in `ORDER BY` would act as a tie-breaker

### 5. Key-pair auth with an unencrypted key

- What: dbt and Airflow connect to Snowflake using a key file, while CI connects to Snowflake by using stored secrets in GitHub
- Why: Accessing Snowflake with a password triggered an MFA prompt, which dbt, Airflow and CI can’t answer because they run without a person
- Tradeoff: The unencrypted key file is on my local machine. If someone wants to clone and use this project, they must create their own key file and modify their yml file to connect dbt to Snowflake. In a real project, an encrypted key with a passphrase is more secure

## Data quality and simulation

> Note: These scenarios were run with dbt directly, before Airflow was added. The `updated_at` and `loaded_at` columns and the changes made in each scenario are simulated. The segment change for customer 1 is dated 2026, so existing orders still link to the BUILDING version.

### 1. Duplicate Orders

- What I did: Inserted a copy of order 1 into `raw.orders` with a newer `loaded_at` to simulate duplicate records.
- What I saw: `stg_orders` has 2 rows for order key 1 since staging only renames columns. `int_orders_deduped` only shows 1 record, with the latest `loaded_at`.
- What I changed: Nothing. Built the dedup model first, and this scenario verified it. Cleaned up by deleting the extra row after simulating it.

![stg_orders showing two rows for order 1](docs/images/dedup-stg-orders.png)
![int_orders_deduped showing one row for order 1](docs/images/dedup-int-orders-deduped.png)

### 2. SCD Type 2

- What I did: Updated the market segment for customer 1 from BUILDING to FURNITURE
- What I saw: In `raw.customer`, the market segment for customer 1 is FURNITURE after updating it. In `int_customer_scd`, both market segments BUILDING and FURNITURE show for customer 1. The BUILDING market segment is closed because `dbt_valid_to` has a value.
- What I changed: Nothing. Built the snapshot first and this data simulation verified it.

![int_customer_scd showing two versions of customer 1](docs/images/scd-customer-1.png)

### 3. Incremental and Idempotency

- What I did: For incremental, I inserted 2 records in `raw.orders` and 6 records in `raw.lineitem` (3 line items per order)
- What I saw: On the first run, `fct_lineitem` merged the 6 inserted rows based on the merge query history. On the second run, no records were inserted or updated.
- What I changed: Nothing. Built the incremental table and this simulation verified it.

![fct_lineitem merge on the first run, 6 rows inserted](docs/images/incremental-first-run.png)

![fct_lineitem merge on the second run, 0 rows inserted](docs/images/incremental-second-run.png)

### 4. Corrected line item and late orders

#### A) Corrected line item

- What I did: Added a corrected line item for line number 1 with order key 1 in `raw.lineitem` (changed the quantity and recalculated extended price) with a corrected total price for order key 1 in `raw.orders`. Both of them have a newer `loaded_at`.
- What I saw: The `unique` tests in `stg_lineitem` and `stg_orders` failed because both versions of the line item and the order were read. A singular test also failed because the absolute difference between total price and total gross revenue was greater than 1.
- What I changed: First, I created a new model, `int_lineitem_deduped`, to handle deduplication, and `int_lineitem_calcs` now reads from it instead of `stg_lineitem`. Then I moved the `unique` tests to `int_orders_deduped` and `int_lineitem_deduped`, on `order_key` and `line_item_key`. I cleaned up by deleting the simulated rows.

Before the fix: 3 of 34 tests failed

![dbt test before the fix, 3 errors out of 34 tests](docs/images/b1-test-before.png)

After the fix: all 33 tests passed

![dbt test after the fix, 33 tests passed](docs/images/b1-test-after.png)

#### B) Late orders arriving

- What I did: Added a line item for order key 9100001 to `raw.lineitem` before its order existed in `raw.orders`. Added the order later and re-ran the models.
- What I saw: 4 tests failed when there was a line item but no order: `not_null` on `customer_version_key` in `fct_lineitem`, and the `relationships` tests on `order_key` in `stg_lineitem`, `int_lineitem_deduped` and `fct_lineitem`. The line item in `fct_lineitem` had a NULL `customer_version_key`. It was still NULL after the order arrived because the incremental filter only picked up line items with a newer `loaded_at`.
- What I changed: Added a second condition to the incremental filter in `fct_lineitem`, so it also reprocesses line items whose order key has a NULL `customer_version_key`. After applying the change, the line item got its `customer_version_key`. I cleaned up by deleting the simulated rows.

Before Fix

![fct_lineitem row for order 9100001 with a NULL customer_version_key](docs/images/b2-null-key.png)

After Fix

![fct_lineitem row for order 9100001 with a customer_version_key](docs/images/b2-key-filled.png)

## Orchestration

An Airflow DAG (`dbt_pipeline`) runs the dbt project as 25 tasks in 4 groups: staging, intermediate, marts and summary. Each model has its own task and each layer ends with a test gate: `test_staging`, `test_intermediate`, `test_marts`, `test_summary`.

Test Gates: Ensure that there are no issues or errors before the next layer is built

One task per model: When there’s a failed model, it’s easy to spot in the Graph view and retries on its own (`retries = 1`). A pool (`dbt_pool`) limits how many run at once

Isolation: Each task writes dbt’s working files to its own `--target-path`, so parallel tasks don’t overwrite each other

![Airflow Graph view of the dbt_pipeline DAG](docs/images/airflow-graph.png)

## CI/CD

A GitHub Actions workflow (`ci.yml`) runs `dbt build` on every pull request and every push to the main branch, so a failing model or test fails the run. It connects to Snowflake with the key-pair credentials stored in GitHub secrets. It builds into its own schema (`analytics_ci`) to prevent overwriting development tables.

## How to run

### Prerequisites: Python, a Snowflake account, a key pair (.p8 file) for key-pair authentication

1. Clone this repo
2. In Snowflake, run the `snowflake_setup.sql` inside the docs folder to create the database, schema, warehouse and roles. Also to copy the sample tables to raw. Replace `<your_user>` with your Snowflake account.
3. Generate a key pair and register the public key with your Snowflake user (https://docs.snowflake.com/en/user-guide/key-pair-auth#set-the-rsa_public_key-user-property)
4. Install dbt: `pip install dbt-core==1.12.2 dbt-snowflake==1.12.0`
5. Create a profiles.yml with the account details and the path to your private key
6. From the dbt project folder, run `dbt deps` to install dbt packages. Then run `dbt debug` to check any errors. If there are no errors, run `dbt build`

## Phase 2

1. Implement a schedule and failure alerts in Airflow
2. Move line items with a missing order to a separate table
3. Add a tie-breaker to deduplication `ORDER BY`
4. Encrypt the Snowflake private key or use a secrets manager

## How this project was built

I built the project myself: I wrote the dbt models, ran every build and simulation, and debugged the failures. The design decisions above were worked out in discussion with Claude, which I also used as a reviewer and for guidance on the pricing formulas and parts of the Airflow code.
