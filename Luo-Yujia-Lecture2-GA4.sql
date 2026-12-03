-- IC/CP-W05 BigQuery SQL Lecture 2
-- Author: Yujia Luo
-- Prepared: 2026-12-02
-- Dialect: GoogleSQL / BigQuery Standard SQL
-- Run one numbered statement at a time in BigQuery (US location).
-- Execution status: not run; verify outputs and add authentic screenshots.

-- ==================================================================
-- QUERY 01: CTEs: Total users and new users
-- ==================================================================
WITH UserInfo AS (
  SELECT
    user_pseudo_id,
    MAX(IF(event_name IN ('first_visit', 'first_open'), 1, 0)) AS is_new_user
  FROM `bigquery-public-data.ga4_obfuscated_sample_ecommerce.events_*`
  WHERE _TABLE_SUFFIX BETWEEN '20201101' AND '20201130'
    AND user_pseudo_id IS NOT NULL
  GROUP BY user_pseudo_id
)
SELECT
  COUNT(*) AS total_users,
  SUM(is_new_user) AS new_users
FROM UserInfo;

-- ==================================================================
-- QUERY 02: Arrays and UNNEST: Extract page locations
-- ==================================================================
SELECT
  TIMESTAMP_MICROS(event_timestamp) AS event_time,
  (
    SELECT ep.value.string_value
    FROM UNNEST(event_params) AS ep
    WHERE ep.key = 'page_location'
    LIMIT 1
  ) AS page_location
FROM `bigquery-public-data.ga4_obfuscated_sample_ecommerce.events_*`
WHERE event_name = 'page_view'
  AND _TABLE_SUFFIX BETWEEN '20201201' AND '20201202'
ORDER BY event_time, page_location
LIMIT 50;

-- ==================================================================
-- QUERY 03: Arrays and UNNEST: Purchase item rows
-- ==================================================================
SELECT
  e.event_date,
  item.item_name,
  COUNT(*) AS item_rows
FROM `bigquery-public-data.ga4_obfuscated_sample_ecommerce.events_*` AS e
CROSS JOIN UNNEST(e.items) AS item
WHERE e.event_name = 'purchase'
  AND _TABLE_SUFFIX BETWEEN '20201201' AND '20201231'
GROUP BY e.event_date, item.item_name
ORDER BY item_rows DESC, e.event_date, item.item_name
LIMIT 20;

-- ==================================================================
-- QUERY 04: STRING_AGG: Event names observed each day
-- ==================================================================
SELECT
  event_date,
  STRING_AGG(DISTINCT event_name, ', ' ORDER BY event_name) AS events_seen
FROM `bigquery-public-data.ga4_obfuscated_sample_ecommerce.events_*`
WHERE _TABLE_SUFFIX BETWEEN '20201201' AND '20201203'
GROUP BY event_date
ORDER BY event_date;

-- ==================================================================
-- QUERY 05: ARRAY_AGG, use case 1: User-level cart item list
-- ==================================================================
SELECT
  e.user_pseudo_id,
  ARRAY_AGG(item.item_name IGNORE NULLS) AS items_added_to_cart
FROM `bigquery-public-data.ga4_obfuscated_sample_ecommerce.events_*` AS e
CROSS JOIN UNNEST(e.items) AS item
WHERE e.event_name = 'add_to_cart'
  AND _TABLE_SUFFIX BETWEEN '20201201' AND '20201231'
GROUP BY e.user_pseudo_id
ORDER BY e.user_pseudo_id
LIMIT 10;

-- ==================================================================
-- QUERY 06: ARRAY_AGG, use case 2: Session-level cart summary
-- ==================================================================
WITH add_to_cart AS (
  SELECT
    e.user_pseudo_id,
    (
      SELECT ep.value.int_value
      FROM UNNEST(e.event_params) AS ep
      WHERE ep.key = 'ga_session_id'
      LIMIT 1
    ) AS session_id,
    TIMESTAMP_MICROS(e.event_timestamp) AS event_time,
    i.item_id,
    i.item_name,
    i.quantity,
    i.price
  FROM `bigquery-public-data.ga4_obfuscated_sample_ecommerce.events_*` AS e
  CROSS JOIN UNNEST(e.items) AS i
  WHERE e.event_name = 'add_to_cart'
    AND _TABLE_SUFFIX BETWEEN '20210101' AND '20210131'
)
SELECT
  user_pseudo_id,
  session_id,
  COUNT(*) AS total_add_to_cart_item_rows,
  ARRAY_AGG(
    STRUCT(item_id, item_name, quantity, price, event_time)
    ORDER BY quantity DESC, event_time ASC, item_id ASC
    LIMIT 10
  ) AS cart_items
FROM add_to_cart
WHERE session_id IS NOT NULL
  AND user_pseudo_id IS NOT NULL
GROUP BY user_pseudo_id, session_id
ORDER BY user_pseudo_id, session_id;

-- ==================================================================
-- QUERY 07: LEFT JOIN: Daily users, transactions, and conversion
-- ==================================================================
WITH daily_users AS (
  SELECT
    event_date,
    COUNT(DISTINCT user_pseudo_id) AS users
  FROM `bigquery-public-data.ga4_obfuscated_sample_ecommerce.events_*`
  WHERE _TABLE_SUFFIX BETWEEN '20201201' AND '20201231'
  GROUP BY event_date
),
daily_purchases AS (
  SELECT
    event_date,
    COUNT(DISTINCT COALESCE(
      NULLIF(ecommerce.transaction_id, ''),
      (SELECT ep.value.string_value
       FROM UNNEST(event_params) AS ep
       WHERE ep.key = 'transaction_id'
       LIMIT 1)
    )) AS purchases,
    COUNT(DISTINCT user_pseudo_id) AS purchasing_users
  FROM `bigquery-public-data.ga4_obfuscated_sample_ecommerce.events_*`
  WHERE event_name = 'purchase'
    AND _TABLE_SUFFIX BETWEEN '20201201' AND '20201231'
  GROUP BY event_date
)
SELECT
  u.event_date,
  u.users,
  IFNULL(p.purchases, 0) AS purchases,
  IFNULL(p.purchasing_users, 0) AS purchasing_users,
  ROUND(SAFE_DIVIDE(IFNULL(p.purchases, 0), u.users) * 100, 2)
    AS transactions_per_100_users,
  ROUND(SAFE_DIVIDE(IFNULL(p.purchasing_users, 0), u.users) * 100, 2)
    AS user_purchase_conversion_rate_pct
FROM daily_users AS u
LEFT JOIN daily_purchases AS p
  ON u.event_date = p.event_date
ORDER BY u.event_date;

-- ==================================================================
-- QUERY 08: Window functions and QUALIFY: Top event types per day
-- ==================================================================
WITH daily_event_counts AS (
  SELECT
    event_date,
    event_name,
    COUNT(*) AS events
  FROM `bigquery-public-data.ga4_obfuscated_sample_ecommerce.events_*`
  WHERE _TABLE_SUFFIX BETWEEN '20201201' AND '20201207'
  GROUP BY event_date, event_name
)
SELECT
  event_date,
  event_name,
  events,
  RANK() OVER (PARTITION BY event_date ORDER BY events DESC) AS rnk
FROM daily_event_counts
QUALIFY rnk <= 3
ORDER BY event_date, rnk, event_name;

-- ==================================================================
-- QUERY 09: Window functions: Rolling purchase-event average
-- ==================================================================
WITH daily_purchases AS (
  SELECT
    PARSE_DATE('%Y%m%d', event_date) AS dt,
    COUNT(*) AS purchases
  FROM `bigquery-public-data.ga4_obfuscated_sample_ecommerce.events_*`
  WHERE event_name = 'purchase'
    AND _TABLE_SUFFIX BETWEEN '20201201' AND '20201231'
  GROUP BY dt
)
SELECT
  dt,
  purchases,
  AVG(purchases) OVER (
    ORDER BY dt
    ROWS BETWEEN 6 PRECEDING AND CURRENT ROW
  ) AS purchases_7d_avg
FROM daily_purchases
ORDER BY dt;

-- ==================================================================
-- QUERY 10: Approximate functions: Approximate users per event type
-- ==================================================================
SELECT
  event_name,
  APPROX_COUNT_DISTINCT(user_pseudo_id) AS approx_users
FROM `bigquery-public-data.ga4_obfuscated_sample_ecommerce.events_*`
WHERE _TABLE_SUFFIX BETWEEN '20201201' AND '20201231'
GROUP BY event_name
ORDER BY approx_users DESC, event_name
LIMIT 15;
