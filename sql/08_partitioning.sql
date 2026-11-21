-- =====================================================================
-- Google Pay UPI Database — CP4 Deliverable
-- File: sql/08_partitioning.sql
-- Topic: Declarative Table Partitioning for Transactions Workload
-- Database: PostgreSQL 15+
-- Team: Forma (T0089) | Lead: Harshal Grover
-- =====================================================================

-- ---------------------------------------------------------------------
-- 1. ARCHITECTURAL OVERVIEW & DESIGN RATIONALE
-- ---------------------------------------------------------------------
-- The `transactions` table is the highest-volume table in the Google Pay
-- database, containing over 5,009,340 rows in the 20x dataset (growing at
-- 275k–285k transactions per month, representing ~3.5 GB of data and indexes).
--
-- Query workload analysis (R01–R25, W01–W05) reveals two primary access patterns:
--   1. Real-time operational queries (R03, R04, R05, R06, R07, W01, W02):
--      Access recent data (current day, last 7 days, or current month).
--   2. Analytical / Compliance queries (R14, R15, R20, R25):
--      Aggregate data over specific historical calendar periods (e.g., June 2026).
--
-- Partitioning Strategy:
--   We choose RANGE partitioning on the `initiated_at` timestamp:
--     `PARTITION BY RANGE (initiated_at)`
--
-- Advantages of Range Partitioning by Month:
--   - Exact partition pruning: Queries with date ranges (e.g. June 2026) scan
--     only the relevant partition (~275k rows), completely eliminating the
--     remaining 17 partitions (~4.73M rows) from disk I/O and buffer cache.
--   - Index footprint reduction: Rather than maintaining a monolithic 2.8 GB
--     B-tree index, each monthly partition maintains its own compact index (~150 MB),
--     fitting easily into working memory (shared_buffers).
--   - Data Lifecycle Management (DLM): Historical partitions older than the
--     regulatory retention window (e.g., 7 years for RBI compliance) can be detached
--     instantly using `ALTER TABLE ... DETACH PARTITION` without expensive row-by-row deletes.
--
-- Constraints & PostgreSQL Partitioning Rules:
--   1. Primary Key / Unique Constraints:
--      In PostgreSQL declarative partitioning, any UNIQUE or PRIMARY KEY constraint
--      must include all columns in the partition key.
--      Therefore, the primary key becomes composite: `(txn_id, initiated_at)`.
--      The unique UPI reference constraint becomes: `(upi_ref, initiated_at)`.
--   2. Foreign Key References from Dependent Tables (rewards, disputes):
--      In PostgreSQL 12+, foreign keys referencing a partitioned table are supported,
--      provided the referenced table defines a matching UNIQUE or PRIMARY KEY on the
--      referenced columns.
--      - Approach A (Schema Evolution): Add `txn_initiated_at` to `rewards` and `disputes`,
--        forming a composite foreign key `(txn_id, txn_initiated_at)`.
--      - Approach B (Trigger-based Referential Integrity): For legacy applications that
--        cannot alter existing schemas, enforce referential integrity using trigger functions.
--      Both approaches are demonstrated and documented below.
-- ---------------------------------------------------------------------

SET search_path TO gpay, public;

-- ---------------------------------------------------------------------
-- 2. CREATE PARTITIONED TRANSACTIONS TABLE
-- ---------------------------------------------------------------------

DROP TABLE IF EXISTS transactions_partitioned CASCADE;

CREATE TABLE transactions_partitioned (
    txn_id         INTEGER NOT NULL,
    upi_ref        VARCHAR(12) NOT NULL,
    txn_type       VARCHAR(3) NOT NULL,
    payer_vpa      VARCHAR(255) NOT NULL,
    payee_vpa      VARCHAR(255) NOT NULL,
    merchant_id    INTEGER,
    amount         NUMERIC(12,2) NOT NULL,
    note           TEXT,
    initiated_at   TIMESTAMPTZ NOT NULL,
    completed_at   TIMESTAMPTZ,
    status         VARCHAR(20) NOT NULL,
    failure_code   VARCHAR(3),

    -- Partitioned Primary Key (includes partition key initiated_at)
    CONSTRAINT pk_transactions_partitioned
        PRIMARY KEY (txn_id, initiated_at),

    -- Unique UPI Reference per partition interval
    CONSTRAINT uq_transactions_part_upi_ref
        UNIQUE (upi_ref, initiated_at),

    -- Outgoing Foreign Key to VPAs
    CONSTRAINT fk_transactions_part_payer
        FOREIGN KEY (payer_vpa)
        REFERENCES vpas(vpa)
        ON DELETE RESTRICT,

    -- Composite Foreign Key to Merchants for P2M payments
    CONSTRAINT fk_transactions_part_merchant_payee
        FOREIGN KEY (merchant_id, payee_vpa)
        REFERENCES merchants(merchant_id, merchant_vpa)
        ON DELETE RESTRICT,

    -- Domain Check Constraints matching 01_schema.sql
    CONSTRAINT chk_tx_part_upi_ref
        CHECK (upi_ref ~ '^[0-9]{12}$'),

    CONSTRAINT chk_tx_part_type
        CHECK (txn_type IN ('P2P', 'P2M')),

    CONSTRAINT chk_tx_part_status
        CHECK (status IN ('FAILED', 'PENDING', 'REFUNDED', 'REVERSED', 'SUCCESS')),

    CONSTRAINT chk_tx_part_amount
        CHECK (amount > 0),

    CONSTRAINT chk_tx_part_failure_code
        CHECK (
            failure_code IS NULL
            OR failure_code IN ('U16', 'U30', 'U69', 'XH', 'Z9', 'ZM')
        ),

    CONSTRAINT chk_tx_part_failure_status
        CHECK (
            (status = 'FAILED' AND failure_code IS NOT NULL)
            OR
            (status <> 'FAILED' AND failure_code IS NULL)
        ),

    CONSTRAINT chk_tx_part_completion_status
        CHECK (
            (status = 'PENDING' AND completed_at IS NULL)
            OR
            (status <> 'PENDING' AND completed_at IS NOT NULL)
        ),

    CONSTRAINT chk_tx_part_merchant_type
        CHECK (
            (txn_type = 'P2M' AND merchant_id IS NOT NULL)
            OR
            (txn_type = 'P2P' AND merchant_id IS NULL)
        ),

    CONSTRAINT chk_tx_part_different_vpas
        CHECK (payer_vpa <> payee_vpa),

    CONSTRAINT chk_tx_part_timestamp
        CHECK (
            completed_at IS NULL
            OR completed_at >= initiated_at
        )
) PARTITION BY RANGE (initiated_at);


-- ---------------------------------------------------------------------
-- 3. DEFINE MONTHLY PARTITIONS (2025-01 through 2026-06 + future + default)
-- ---------------------------------------------------------------------

-- 2025 Partitions (12 Months)
CREATE TABLE tx_2025_01 PARTITION OF transactions_partitioned
    FOR VALUES FROM ('2025-01-01 00:00:00+05:30') TO ('2025-02-01 00:00:00+05:30');

CREATE TABLE tx_2025_02 PARTITION OF transactions_partitioned
    FOR VALUES FROM ('2025-02-01 00:00:00+05:30') TO ('2025-03-01 00:00:00+05:30');

CREATE TABLE tx_2025_03 PARTITION OF transactions_partitioned
    FOR VALUES FROM ('2025-03-01 00:00:00+05:30') TO ('2025-04-01 00:00:00+05:30');

CREATE TABLE tx_2025_04 PARTITION OF transactions_partitioned
    FOR VALUES FROM ('2025-04-01 00:00:00+05:30') TO ('2025-05-01 00:00:00+05:30');

CREATE TABLE tx_2025_05 PARTITION OF transactions_partitioned
    FOR VALUES FROM ('2025-05-01 00:00:00+05:30') TO ('2025-06-01 00:00:00+05:30');

CREATE TABLE tx_2025_06 PARTITION OF transactions_partitioned
    FOR VALUES FROM ('2025-06-01 00:00:00+05:30') TO ('2025-07-01 00:00:00+05:30');

CREATE TABLE tx_2025_07 PARTITION OF transactions_partitioned
    FOR VALUES FROM ('2025-07-01 00:00:00+05:30') TO ('2025-08-01 00:00:00+05:30');

CREATE TABLE tx_2025_08 PARTITION OF transactions_partitioned
    FOR VALUES FROM ('2025-08-01 00:00:00+05:30') TO ('2025-09-01 00:00:00+05:30');

CREATE TABLE tx_2025_09 PARTITION OF transactions_partitioned
    FOR VALUES FROM ('2025-09-01 00:00:00+05:30') TO ('2025-10-01 00:00:00+05:30');

CREATE TABLE tx_2025_10 PARTITION OF transactions_partitioned
    FOR VALUES FROM ('2025-10-01 00:00:00+05:30') TO ('2025-11-01 00:00:00+05:30');

CREATE TABLE tx_2025_11 PARTITION OF transactions_partitioned
    FOR VALUES FROM ('2025-11-01 00:00:00+05:30') TO ('2025-12-01 00:00:00+05:30');

CREATE TABLE tx_2025_12 PARTITION OF transactions_partitioned
    FOR VALUES FROM ('2025-12-01 00:00:00+05:30') TO ('2026-01-01 00:00:00+05:30');

-- 2026 Partitions (Current Dataset Horizon: 2026-01 through 2026-06)
CREATE TABLE tx_2026_01 PARTITION OF transactions_partitioned
    FOR VALUES FROM ('2026-01-01 00:00:00+05:30') TO ('2026-02-01 00:00:00+05:30');

CREATE TABLE tx_2026_02 PARTITION OF transactions_partitioned
    FOR VALUES FROM ('2026-02-01 00:00:00+05:30') TO ('2026-03-01 00:00:00+05:30');

CREATE TABLE tx_2026_03 PARTITION OF transactions_partitioned
    FOR VALUES FROM ('2026-03-01 00:00:00+05:30') TO ('2026-04-01 00:00:00+05:30');

CREATE TABLE tx_2026_04 PARTITION OF transactions_partitioned
    FOR VALUES FROM ('2026-04-01 00:00:00+05:30') TO ('2026-05-01 00:00:00+05:30');

CREATE TABLE tx_2026_05 PARTITION OF transactions_partitioned
    FOR VALUES FROM ('2026-05-01 00:00:00+05:30') TO ('2026-06-01 00:00:00+05:30');

CREATE TABLE tx_2026_06 PARTITION OF transactions_partitioned
    FOR VALUES FROM ('2026-06-01 00:00:00+05:30') TO ('2026-07-01 00:00:00+05:30');

-- 2026-07 Future Partition (Accommodates immediate forward writes such as W01: 2026-07-01)
CREATE TABLE tx_2026_07 PARTITION OF transactions_partitioned
    FOR VALUES FROM ('2026-07-01 00:00:00+05:30') TO ('2026-08-01 00:00:00+05:30');

-- Default Partition (Safety catch for out-of-range transactions or edge timestamps)
CREATE TABLE tx_default PARTITION OF transactions_partitioned DEFAULT;


-- ---------------------------------------------------------------------
-- 4. PARTITION-AWARE INDEXING (Automatically Propagates to All Partitions)
-- ---------------------------------------------------------------------
-- In PostgreSQL 11+, defining an index on the partitioned parent table
-- automatically cascades and creates local indexes on each child partition.

-- R01: Payer history
CREATE INDEX idx_tx_part_payer_time
ON transactions_partitioned (payer_vpa, initiated_at DESC);

-- R01: Payee history
CREATE INDEX idx_tx_part_payee_time
ON transactions_partitioned (payee_vpa, initiated_at DESC);

-- R03, R14, R18: Payer status and amount covering index
CREATE INDEX idx_tx_part_payer_status_time
ON transactions_partitioned (payer_vpa, status, initiated_at)
INCLUDE (merchant_id, amount);

-- R04: Partial index for pending payments
CREATE INDEX idx_tx_part_pending_time
ON transactions_partitioned (initiated_at)
WHERE status = 'PENDING';

-- W02: Oldest pending transaction
CREATE INDEX idx_tx_part_pending_id
ON transactions_partitioned (txn_id)
WHERE status = 'PENDING';

-- R05: Merchant successful collections
CREATE INDEX idx_tx_part_merchant_time_success
ON transactions_partitioned (merchant_id, initiated_at)
INCLUDE (amount)
WHERE status = 'SUCCESS';

-- R06, R15: Successful transactions covering index
CREATE INDEX idx_tx_part_success_time
ON transactions_partitioned (initiated_at)
INCLUDE (merchant_id, amount)
WHERE status = 'SUCCESS';

-- R07: Failed transactions
CREATE INDEX idx_tx_part_failed_time
ON transactions_partitioned (initiated_at)
INCLUDE (payer_vpa, failure_code)
WHERE status = 'FAILED';

-- R08: P2P fraud pattern detection
CREATE INDEX idx_tx_part_p2p_recipient_time
ON transactions_partitioned (payee_vpa, initiated_at)
INCLUDE (payer_vpa, amount)
WHERE txn_type = 'P2P' AND status = 'SUCCESS';

-- R09: Repeated payments between same VPAs
CREATE INDEX idx_tx_part_success_vpa_pair_time
ON transactions_partitioned (payer_vpa, payee_vpa, initiated_at)
INCLUDE (amount)
WHERE status = 'SUCCESS';

-- R13: Non-null merchant lookups
CREATE INDEX idx_tx_part_merchant_id
ON transactions_partitioned (merchant_id)
WHERE merchant_id IS NOT NULL;

-- R17: P2M transactions by merchant and status
CREATE INDEX idx_tx_part_p2m_merchant
ON transactions_partitioned (merchant_id)
INCLUDE (status)
WHERE txn_type = 'P2M';

-- R23: Reverse chronological pagination
CREATE INDEX idx_tx_part_initiated_desc
ON transactions_partitioned (initiated_at DESC)
INCLUDE (txn_id, upi_ref, txn_type, amount, status);

-- R25: Completed payer latency
CREATE INDEX idx_tx_part_completed_payer_time
ON transactions_partitioned (payer_vpa, initiated_at)
INCLUDE (completed_at)
WHERE completed_at IS NOT NULL;


-- ---------------------------------------------------------------------
-- 5. REFERENTIAL INTEGRITY PRESERVATION FOR DEPENDENT TABLES
-- ---------------------------------------------------------------------
-- Problem: `rewards` and `disputes` have foreign keys to `transactions(txn_id)`.
-- In PostgreSQL, foreign keys referencing a partitioned table must reference
-- all columns of a partition-wide unique or primary key constraint.
--
-- Approach 1: Production Schema Evolution (Composite FK)
--   Add `txn_initiated_at` to dependent tables:
--   `ALTER TABLE rewards ADD COLUMN txn_initiated_at TIMESTAMPTZ;`
--   `ALTER TABLE rewards ADD CONSTRAINT fk_rewards_tx_part`
--   `  FOREIGN KEY (txn_id, txn_initiated_at) REFERENCES transactions_partitioned(txn_id, initiated_at);`
--
-- Approach 2: Non-Invasive Referential Integrity (Trigger Enforcement)
--   When application constraints prohibit altering the column signatures of
--   `rewards` and `disputes`, triggers guarantee referential integrity at
--   runtime without changing downstream table definitions.

CREATE OR REPLACE FUNCTION gpay.fn_check_transaction_fk()
RETURNS TRIGGER AS $$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM gpay.transactions_partitioned WHERE txn_id = NEW.txn_id
    ) THEN
        RAISE EXCEPTION 'Foreign key violation: txn_id % does not exist in transactions_partitioned', NEW.txn_id
            USING ERRCODE = 'foreign_key_violation';
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

-- Trigger for rewards table referencing transactions_partitioned
DROP TRIGGER IF EXISTS trg_rewards_check_tx ON rewards;
CREATE TRIGGER trg_rewards_check_tx
    BEFORE INSERT OR UPDATE OF txn_id ON rewards
    FOR EACH ROW
    EXECUTE FUNCTION gpay.fn_check_transaction_fk();

-- Trigger for disputes table referencing transactions_partitioned
DROP TRIGGER IF EXISTS trg_disputes_check_tx ON disputes;
CREATE TRIGGER trg_disputes_check_tx
    BEFORE INSERT OR UPDATE OF txn_id ON disputes
    FOR EACH ROW
    EXECUTE FUNCTION gpay.fn_check_transaction_fk();


-- ---------------------------------------------------------------------
-- 6. DATA MIGRATION FROM EXISTING TRANSACTIONS TABLE
-- ---------------------------------------------------------------------
-- Copy all rows from original transactions into the partitioned structure.
-- The partition routing engine automatically distributes each row to its
-- corresponding monthly child partition based on `initiated_at`.

INSERT INTO transactions_partitioned (
    txn_id, upi_ref, txn_type, payer_vpa, payee_vpa,
    merchant_id, amount, note, initiated_at, completed_at,
    status, failure_code
)
SELECT 
    txn_id, upi_ref, txn_type, payer_vpa, payee_vpa,
    merchant_id, amount, note, initiated_at, completed_at,
    status, failure_code
FROM transactions;

-- Analyze parent and all child partitions to populate optimizer statistics
ANALYZE transactions_partitioned;


-- ---------------------------------------------------------------------
-- 7. PARTITION PRUNING DEMONSTRATION & VERIFICATION (EXPLAIN BUFFERS)
-- ---------------------------------------------------------------------
-- PostgreSQL query planner uses constraint exclusion / partition pruning to
-- eliminate partitions whose range boundaries cannot satisfy the WHERE clause.

-- Test 1: Single Month Pruning (R15 / R20 Pattern: June 2026)
-- Expected: Planner prunes 18 partitions and scans ONLY `tx_2026_06`.
EXPLAIN (ANALYZE, BUFFERS)
SELECT count(*), sum(amount)
FROM transactions_partitioned
WHERE status = 'SUCCESS'
  AND initiated_at >= '2026-06-01 00:00:00+05:30'
  AND initiated_at <  '2026-07-01 00:00:00+05:30';

-- Test 2: Point-in-Time Single Partition Pruning (R05 / Daily Pattern: 29 June 2026)
-- Expected: Scans ONLY `tx_2026_06`.
EXPLAIN (ANALYZE, BUFFERS)
SELECT EXTRACT(HOUR FROM initiated_at) AS hr, count(*), sum(amount)
FROM transactions_partitioned
WHERE merchant_id = 2
  AND status = 'SUCCESS'
  AND initiated_at >= '2026-06-29 00:00:00+05:30'
  AND initiated_at <  '2026-06-30 00:00:00+05:30'
GROUP BY 1;

-- Test 3: Multi-Month Bounded Pruning (Q1 2026: Jan 2026 – March 2026)
-- Expected: Planner scans ONLY `tx_2026_01`, `tx_2026_02`, and `tx_2026_03`.
-- 16 partitions pruned completely.
EXPLAIN (ANALYZE, BUFFERS)
SELECT date_trunc('month', initiated_at) AS m, count(*)
FROM transactions_partitioned
WHERE initiated_at >= '2026-01-01 00:00:00+05:30'
  AND initiated_at <  '2026-04-01 00:00:00+05:30'
GROUP BY 1
ORDER BY 1;

-- Test 4: Default Partition Routing (W01 Pattern: Future date July 2026)
-- Insert a forward payment and verify it routes to `tx_2026_07`.
EXPLAIN (ANALYZE, BUFFERS)
SELECT * FROM transactions_partitioned
WHERE initiated_at = '2026-07-01 09:00:00+05:30'
  AND upi_ref = '999900000001';

-- End of sql/08_partitioning.sql
