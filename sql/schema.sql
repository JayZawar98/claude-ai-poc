-- System State Table
CREATE TABLE system_state (
    id SERIAL PRIMARY KEY,
    timestamp TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    status VARCHAR(50) NOT NULL, -- ACTIVE, PAUSED, ERROR, SHUTDOWN
    cash_balance DECIMAL(18, 8) NOT NULL,
    buying_power DECIMAL(18, 8) NOT NULL,
    total_equity DECIMAL(18, 8) NOT NULL,
    daily_pnl DECIMAL(18, 8) NOT NULL,
    risk_used_percent DECIMAL(5, 2) NOT NULL,
    metadata JSONB,
    CONSTRAINT valid_status CHECK (status IN ('ACTIVE', 'PAUSED', 'ERROR', 'SHUTDOWN'))
);

-- Active Positions Table
CREATE TABLE positions (
    id SERIAL PRIMARY KEY,
    symbol VARCHAR(20) NOT NULL,
    quantity DECIMAL(18, 8) NOT NULL,
    entry_price DECIMAL(18, 8) NOT NULL,
    current_price DECIMAL(18, 8),
    entry_time TIMESTAMPTZ NOT NULL,
    stop_loss DECIMAL(18, 8) NOT NULL,
    take_profit DECIMAL(18, 8) NOT NULL,
    strategy_id VARCHAR(50) NOT NULL,
    unrealized_pnl DECIMAL(18, 8),
    risk_amount DECIMAL(18, 8) NOT NULL,
    status VARCHAR(20) NOT NULL, -- OPEN, CLOSED, PARTIALLY_FILLED
    broker_order_id VARCHAR(100),
    metadata JSONB,
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- Event Log Table (Append-Only)
CREATE TABLE event_log (
    id BIGSERIAL PRIMARY KEY,
    event_id UUID NOT NULL UNIQUE DEFAULT gen_random_uuid(),
    timestamp TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    event_type VARCHAR(50) NOT NULL,
    agent_id VARCHAR(50) NOT NULL,
    action_id UUID,
    symbol VARCHAR(20),
    data JSONB NOT NULL,
    causation_event_id UUID, -- References parent event
    sequence_number BIGINT NOT NULL,
    signature VARCHAR(255), -- For tamper detection
    INDEX idx_event_type (event_type),
    INDEX idx_timestamp (timestamp),
    INDEX idx_action_id (action_id)
);

-- Actions Table (Proposed/Approved/Executed)
CREATE TABLE actions (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    action_type VARCHAR(20) NOT NULL, -- BUY, SELL, HOLD
    symbol VARCHAR(20) NOT NULL,
    quantity DECIMAL(18, 8),
    price DECIMAL(18, 8),
    stop_loss DECIMAL(18, 8),
    take_profit DECIMAL(18, 8),
    strategy_id VARCHAR(50) NOT NULL,
    confidence DECIMAL(3, 2) NOT NULL,
    reasoning JSONB NOT NULL,
    status VARCHAR(30) NOT NULL, -- PROPOSED, APPROVED, REJECTED, EXECUTED, EXPIRED, INVALIDATED
    valid_until TIMESTAMPTZ NOT NULL,
    market_snapshot JSONB NOT NULL,
    risk_assessment JSONB NOT NULL,
    approved_at TIMESTAMPTZ,
    executed_at TIMESTAMPTZ,
    user_id VARCHAR(50),
    INDEX idx_status (status),
    INDEX idx_valid_until (valid_until)
);

-- Risk Limits Configuration
CREATE TABLE risk_config (
    id SERIAL PRIMARY KEY,
    version INTEGER NOT NULL,
    max_position_size_percent DECIMAL(5, 2) NOT NULL,
    max_daily_loss_percent DECIMAL(5, 2) NOT NULL,
    max_total_risk_percent DECIMAL(5, 2) NOT NULL,
    max_open_positions INTEGER NOT NULL,
    max_correlation DECIMAL(3, 2) NOT NULL,
    allowed_hours_start TIME NOT NULL,
    allowed_hours_end TIME NOT NULL,
    allowed_symbols TEXT[], -- NULL = all allowed
    blacklisted_symbols TEXT[],
    active BOOLEAN NOT NULL DEFAULT false,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    approved_by VARCHAR(50),
    CONSTRAINT single_active_config UNIQUE (active) WHERE active = true
);

-- Strategy Performance Tracking
CREATE TABLE strategy_performance (
    id SERIAL PRIMARY KEY,
    strategy_id VARCHAR(50) NOT NULL,
    date DATE NOT NULL,
    trades_count INTEGER NOT NULL DEFAULT 0,
    wins INTEGER NOT NULL DEFAULT 0,
    losses INTEGER NOT NULL DEFAULT 0,
    total_pnl DECIMAL(18, 8) NOT NULL DEFAULT 0,
    win_rate DECIMAL(5, 2),
    avg_win DECIMAL(18, 8),
    avg_loss DECIMAL(18, 8),
    sharpe_ratio DECIMAL(6, 3),
    max_drawdown DECIMAL(5, 2),
    current_weight DECIMAL(3, 2) NOT NULL DEFAULT 1.0,
    metadata JSONB,
    UNIQUE(strategy_id, date)
);

-- Agent Health Monitoring
CREATE TABLE agent_health (
    id SERIAL PRIMARY KEY,
    agent_id VARCHAR(50) NOT NULL,
    timestamp TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    status VARCHAR(20) NOT NULL, -- HEALTHY, DEGRADED, FAILED
    last_heartbeat TIMESTAMPTZ NOT NULL,
    error_count INTEGER NOT NULL DEFAULT 0,
    avg_latency_ms INTEGER,
    metadata JSONB,
    INDEX idx_agent_status (agent_id, status)
);
