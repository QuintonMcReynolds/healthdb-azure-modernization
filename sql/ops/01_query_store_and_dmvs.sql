/*  Diagnostics toolkit: Query Store + DMVs (works on SQL Server 2016+, Azure SQL DB, MI) */

-- Enable Query Store (on by default in Azure SQL Database)
ALTER DATABASE CURRENT SET QUERY_STORE = ON
  (OPERATION_MODE = READ_WRITE, QUERY_CAPTURE_MODE = AUTO, MAX_STORAGE_SIZE_MB = 1024);

-- 1) Top 10 queries by total CPU over the last 24h (Query Store)
SELECT TOP (10)
    q.query_id,
    LEFT(qt.query_sql_text, 200)                               AS query_text,
    SUM(rs.count_executions)                                   AS executions,
    SUM(rs.avg_cpu_time * rs.count_executions) / 1000          AS total_cpu_ms,
    MAX(rs.max_duration) / 1000                                AS max_duration_ms,
    COUNT(DISTINCT p.plan_id)                                  AS plan_count   -- >1 can mean plan regression
FROM sys.query_store_query q
JOIN sys.query_store_query_text qt         ON qt.query_text_id = q.query_text_id
JOIN sys.query_store_plan p                ON p.query_id = q.query_id
JOIN sys.query_store_runtime_stats rs      ON rs.plan_id = p.plan_id
JOIN sys.query_store_runtime_stats_interval i ON i.runtime_stats_interval_id = rs.runtime_stats_interval_id
WHERE i.start_time >= DATEADD(HOUR, -24, SYSUTCDATETIME())
GROUP BY q.query_id, qt.query_sql_text
ORDER BY total_cpu_ms DESC;

-- 2) Force the known-good plan after a regression
-- EXEC sys.sp_query_store_force_plan @query_id = <id>, @plan_id = <good_plan_id>;

-- 3) Live blocking chains (who is blocking whom right now)
SELECT r.session_id, r.blocking_session_id, r.wait_type, r.wait_time AS wait_ms,
       DB_NAME(r.database_id) AS db, SUBSTRING(t.text, 1, 200) AS running_sql
FROM sys.dm_exec_requests r
CROSS APPLY sys.dm_exec_sql_text(r.sql_handle) t
WHERE r.blocking_session_id <> 0;

-- 4) Top waits since startup (where time is going: IO, locks, CPU, log)
SELECT TOP (10) wait_type, wait_time_ms / 1000.0 AS wait_s, waiting_tasks_count
FROM sys.dm_os_wait_stats
WHERE wait_type NOT LIKE 'SLEEP%' AND wait_type NOT LIKE 'BROKER%' AND wait_type NOT LIKE '%QUEUE%'
ORDER BY wait_time_ms DESC;

-- 5) Missing-index suggestions (treat as hints, not orders: check overlap and write cost)
SELECT TOP (10)
    ROUND(s.avg_total_user_cost * s.avg_user_impact * (s.user_seeks + s.user_scans), 0) AS benefit,
    d.statement AS table_name, d.equality_columns, d.inequality_columns, d.included_columns
FROM sys.dm_db_missing_index_group_stats s
JOIN sys.dm_db_missing_index_groups g  ON g.index_group_handle = s.group_handle
JOIN sys.dm_db_missing_index_details d ON d.index_handle = g.index_handle
ORDER BY benefit DESC;

-- 6) Concurrency: turn on row versioning so readers don't block writers
--    (Azure SQL Database has READ_COMMITTED_SNAPSHOT ON by default; MI/VM do not)
-- ALTER DATABASE CURRENT SET READ_COMMITTED_SNAPSHOT ON WITH ROLLBACK IMMEDIATE;
-- ALTER DATABASE CURRENT SET ALLOW_SNAPSHOT_ISOLATION ON;

-- 7) Recent deadlocks from the built-in system_health session (MI / VM)
SELECT CAST(event_data AS XML) AS deadlock_graph
FROM sys.fn_xe_file_target_read_file('system_health*.xel', NULL, NULL, NULL)
WHERE object_name = 'xml_deadlock_report';
