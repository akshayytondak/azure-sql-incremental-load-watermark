-- Source table with invented orders, plus the control tables. Safe to run more than once.
SET NOCOUNT ON;
IF SCHEMA_ID('etl') IS NULL EXEC('CREATE SCHEMA etl');

IF OBJECT_ID('dbo.orders') IS NULL
BEGIN
  CREATE TABLE dbo.orders (
    order_id    int           NOT NULL PRIMARY KEY,
    customer    nvarchar(50)  NOT NULL,
    status      varchar(20)   NOT NULL,
    quantity    int           NOT NULL,
    unit_price  decimal(10,2) NOT NULL,
    modified_at datetime2(3)  NOT NULL DEFAULT SYSUTCDATETIME(),
    row_version rowversion    NOT NULL, -- SQL Server changes this on every insert and update
    INDEX ix_orders_row_version (row_version)
  );
  INSERT dbo.orders (order_id, customer, status, quantity, unit_price)
  SELECT value, CONCAT('Customer ', value % 97), 'new', 1 + value % 5, 5 + (value % 400) * 0.25
  FROM GENERATE_SERIES(1, 1000);
END;

IF OBJECT_ID('etl.watermark') IS NULL
BEGIN
  CREATE TABLE etl.watermark (
    table_name     sysname NOT NULL PRIMARY KEY,
    last_watermark bigint  NOT NULL -- highest row_version that is safely in the lake
  );
  INSERT etl.watermark VALUES ('dbo.orders', 0);
END;

IF OBJECT_ID('etl.load_log') IS NULL
  CREATE TABLE etl.load_log (
    run_id         varchar(50)  NOT NULL PRIMARY KEY,
    table_name     sysname      NOT NULL,
    from_watermark bigint       NOT NULL,
    to_watermark   bigint       NOT NULL,
    rows_copied    bigint       NOT NULL,
    finished_at    datetime2(3) NOT NULL DEFAULT SYSUTCDATETIME()
  );
GO
-- Moves the watermark and writes the log together. Fails if someone else moved it first.
CREATE OR ALTER PROCEDURE etl.finish_load
  @table_name sysname, @old_watermark bigint, @new_watermark bigint, @rows_copied bigint, @run_id varchar(50)
AS
BEGIN
  SET NOCOUNT, XACT_ABORT ON;
  BEGIN TRANSACTION;
  UPDATE etl.watermark SET last_watermark = @new_watermark
  WHERE table_name = @table_name AND last_watermark = @old_watermark;
  IF @@ROWCOUNT <> 1 THROW 50001, 'The watermark is not where this run started. Nothing was changed.', 1;
  INSERT etl.load_log (run_id, table_name, from_watermark, to_watermark, rows_copied)
  VALUES (@run_id, @table_name, @old_watermark, @new_watermark, @rows_copied);
  COMMIT;
END;
GO
