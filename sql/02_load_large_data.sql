-- Google Pay UPI database
-- Phase 5: Load the 20x large CSV dataset into the tables created in 01_schema.sql.
--
-- Run this command from the project root (the folder containing large_data/):
-- psql -d gpay_large -v ON_ERROR_STOP=1 -f sql/02_load_large_data.sql
--
-- The file uses psql's \copy command, reading CSV paths relative to the current working directory.
-- Load into an empty set of tables.

\set ON_ERROR_STOP on

BEGIN;

-- 1. CITIES (10 rows)
\copy gpay.cities (city_id, city_name, state) FROM 'large_data/cities.csv' WITH (FORMAT csv, HEADER true);

-- 2. USERS (800,000 rows)
\copy gpay.users (user_id, full_name, phone, email, city_id, kyc_status, is_blocked, created_at) FROM 'large_data/users.csv' WITH (FORMAT csv, HEADER true);

-- 3. BANK ACCOUNTS (1,066,666 rows)
\copy gpay.bank_accounts (account_id, user_id, bank_name, ifsc, account_last4, account_type, is_primary, linked_at) FROM 'large_data/bank_accounts.csv' WITH (FORMAT csv, HEADER true);

-- 4. VPAS (1,066,666 rows)
\copy gpay.vpas (vpa, user_id, account_id, is_active, created_at) FROM 'large_data/vpas.csv' WITH (FORMAT csv, HEADER true);

-- 5. MERCHANTS (60,000 rows)
\copy gpay.merchants (merchant_id, merchant_name, mcc, merchant_vpa, city_id, is_verified, onboarded_on) FROM 'large_data/merchants.csv' WITH (FORMAT csv, HEADER true);

-- 6. TRANSACTIONS (5,009,340 rows)
\copy gpay.transactions (txn_id, upi_ref, txn_type, payer_vpa, payee_vpa, merchant_id, amount, note, initiated_at, completed_at, status, failure_code) FROM 'large_data/transactions.csv' WITH (FORMAT csv, HEADER true);

-- 7. REWARDS (798,991 rows)
\copy gpay.rewards (reward_id, user_id, txn_id, reward_type, amount, status, issued_at, expires_at, credited_at) FROM 'large_data/rewards.csv' WITH (FORMAT csv, HEADER true);

-- 8. BILL PAYMENTS (600,000 rows)
\copy gpay.bill_payments (bill_id, user_id, biller_category, biller_name, consumer_number, amount, due_date, status, paid_at) FROM 'large_data/bill_payments.csv' WITH (FORMAT csv, HEADER true);

-- 9. DISPUTES (73,365 rows)
\copy gpay.disputes (dispute_id, txn_id, raised_by, reason, raised_at, status, resolved_at) FROM 'large_data/disputes.csv' WITH (FORMAT csv, HEADER true);

-- Refresh PostgreSQL statistics after the bulk load.
ANALYZE gpay.cities;
ANALYZE gpay.users;
ANALYZE gpay.bank_accounts;
ANALYZE gpay.vpas;
ANALYZE gpay.merchants;
ANALYZE gpay.transactions;
ANALYZE gpay.rewards;
ANALYZE gpay.bill_payments;
ANALYZE gpay.disputes;

COMMIT;

-- Large dataset loaded and committed successfully.
