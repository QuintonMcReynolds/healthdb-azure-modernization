# Local lab

```bash
cd local
echo "MSSQL_SA_PASSWORD=$(openssl rand -base64 24)" > .env   # git-ignored
docker compose up -d
docker compose exec mssql /opt/mssql-tools18/bin/sqlcmd -C -S localhost -U sa -P "$MSSQL_SA_PASSWORD" -Q "CREATE DATABASE ClinicalDB"
python -m tools.migrate_schema --conn "Driver={ODBC Driver 18 for SQL Server};Server=127.0.0.1;Database=ClinicalDB;UID=sa;PWD=$MSSQL_SA_PASSWORD;TrustServerCertificate=yes"
```

The `sa` login exists only in this throwaway container. Azure uses Entra ID only (ADR 0003).
