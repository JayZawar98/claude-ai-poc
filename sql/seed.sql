-- Initial Risk Configuration Seed
INSERT INTO risk_config (
    version,
    max_position_size_percent,
    max_daily_loss_percent,
    max_total_risk_percent,
    max_open_positions,
    max_correlation,
    allowed_hours_start,
    allowed_hours_end,
    allowed_symbols,
    blacklisted_symbols,
    active,
    approved_by
) VALUES (
    1,                  -- version
    5.0,                -- max_position_size_percent (5%)
    2.0,                -- max_daily_loss_percent (2%)
    10.0,               -- max_total_risk_percent (10%)
    5,                  -- max_open_positions
    0.80,               -- max_correlation (80%)
    '09:30:00',         -- allowed_hours_start
    '16:00:00',         -- allowed_hours_end
    NULL,               -- allowed_symbols (NULL = all allowed)
    ARRAY['GME', 'AMC'],-- blacklisted_symbols (Example meme stocks)
    true,               -- active
    'SYSTEM_INIT'       -- approved_by
);
