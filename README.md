# Multi-Agent Trading System

## Setup Instructions

### 1. Prerequisites
- Python 3.10+
- PostgreSQL (Local or Docker)
- Redis (Local or Docker)

### 2. Installation
```bash
pip install -r requirements.txt
```

### 3. Database Setup
1. Create a database named `trading_system`.
2. Run the schema script:
   ```bash
   psql -U postgres -d trading_system -f sql/schema.sql
   ```
3. Load initial configuration:
   ```bash
   psql -U postgres -d trading_system -f sql/seed.sql
   ```

### 4. Configuration
Copy `.env.example` to `.env` and update your credentials:
```bash
cp .env.example .env
```
Update `DB_HOST`, `DB_PASSWORD`, `ALPACA_API_KEY`, etc.

### 5. Running
(Coming Soon: Main entry point)
