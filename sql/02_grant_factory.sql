-- Lets the factory's managed identity do only what the pipeline needs.
IF DATABASE_PRINCIPAL_ID('$(FACTORY)') IS NULL
  CREATE USER [$(FACTORY)] FROM EXTERNAL PROVIDER;
GRANT SELECT ON dbo.orders TO [$(FACTORY)];
GRANT SELECT ON etl.watermark TO [$(FACTORY)];
GRANT EXECUTE ON etl.finish_load TO [$(FACTORY)];
GO
