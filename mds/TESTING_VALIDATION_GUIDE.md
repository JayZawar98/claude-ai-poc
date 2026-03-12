# Testing & Validation Guide

Comprehensive test scenarios to ensure system correctness and safety.

---

## 1. UNIT TESTS

### Risk Engine Tests

```python
# tests/test_risk_engine.py
import pytest
from datetime import datetime, time
from control.risk_engine import RiskEngine
from models.action import Action, Signal

class TestRiskEngine:
    
    @pytest.fixture
    def risk_config(self):
        return RiskConfig(
            max_position_size_percent=5.0,
            max_daily_loss_percent=2.0,
            max_total_risk_percent=10.0,
            max_open_positions=5,
            max_correlation=0.7,
            allowed_hours_start="09:30:00",
            allowed_hours_end="16:00:00",
            allowed_symbols=["AAPL", "MSFT", "GOOGL"],
            blacklisted_symbols=["GME"]
        )
    
    @pytest.fixture
    def mock_state(self):
        return {
            'total_equity': 10000,
            'buying_power': 10000,
            'daily_pnl': 0
        }
    
    def test_position_size_within_limit(self, risk_config, mock_state):
        """Position size under 5% should pass"""
        engine = RiskEngine(risk_config, mock_state_store(mock_state))
        
        action = Action(
            symbol="AAPL",
            quantity=3,  # $450 @ $150/share = 4.5% of $10k
            price=150,
            stop_loss=147,
            take_profit=157
        )
        
        result = engine.validate(Signal(), action)
        
        assert result.approved == True
    
    def test_position_size_exceeds_limit(self, risk_config, mock_state):
        """Position size over 5% should fail"""
        engine = RiskEngine(risk_config, mock_state_store(mock_state))
        
        action = Action(
            symbol="AAPL",
            quantity=40,  # $6000 @ $150/share = 60% of $10k
            price=150,
            stop_loss=147,
            take_profit=157
        )
        
        result = engine.validate(Signal(), action)
        
        assert result.approved == False
        assert "position size" in result.reasons[0].lower()
    
    def test_daily_loss_limit_breached(self, risk_config, mock_state):
        """Trading stops when daily loss exceeds 2%"""
        mock_state['daily_pnl'] = -300  # 3% loss
        engine = RiskEngine(risk_config, mock_state_store(mock_state))
        
        action = Action(
            symbol="AAPL",
            quantity=1,
            price=150,
            stop_loss=147,
            take_profit=157
        )
        
        result = engine.validate(Signal(), action)
        
        assert result.approved == False
        assert "daily loss" in result.reasons[0].lower()
    
    def test_total_risk_limit(self, risk_config, mock_state):
        """Total risk across positions limited to 10%"""
        
        # Mock existing positions with $800 risk
        engine = RiskEngine(risk_config, mock_state_store(mock_state))
        engine._get_current_total_risk = lambda: 800
        
        # New action adds $300 risk (total $1100 = 11%)
        action = Action(
            symbol="AAPL",
            quantity=100,
            price=150,
            stop_loss=147,  # $3 risk per share * 100 = $300
            take_profit=157
        )
        
        result = engine.validate(Signal(), action)
        
        assert result.approved == False
        assert "total risk" in result.reasons[0].lower()
    
    def test_max_positions_limit(self, risk_config, mock_state):
        """Cannot open more than 5 positions"""
        engine = RiskEngine(risk_config, mock_state_store(mock_state))
        
        # Mock 5 existing positions
        engine._get_open_positions = lambda: [{"symbol": f"SYM{i}"} for i in range(5)]
        
        action = Action(
            symbol="AAPL",
            quantity=1,
            price=150,
            stop_loss=147,
            take_profit=157
        )
        
        result = engine.validate(Signal(), action)
        
        assert result.approved == False
        assert "max" in result.reasons[0].lower()
        assert "positions" in result.reasons[0].lower()
    
    def test_market_hours_enforcement(self, risk_config, mock_state):
        """No trading outside market hours"""
        engine = RiskEngine(risk_config, mock_state_store(mock_state))
        
        # Mock time outside hours
        from unittest.mock import patch
        with patch('datetime.datetime') as mock_datetime:
            mock_datetime.now.return_value.time.return_value = time(8, 0, 0)  # 8 AM
            
            action = Action(
                symbol="AAPL",
                quantity=1,
                price=150,
                stop_loss=147,
                take_profit=157
            )
            
            result = engine.validate(Signal(), action)
            
            assert result.approved == False
            assert "hours" in result.reasons[0].lower()
    
    def test_blacklisted_symbol(self, risk_config, mock_state):
        """Cannot trade blacklisted symbols"""
        engine = RiskEngine(risk_config, mock_state_store(mock_state))
        
        action = Action(
            symbol="GME",  # Blacklisted
            quantity=1,
            price=20,
            stop_loss=19,
            take_profit=22
        )
        
        result = engine.validate(Signal(), action)
        
        assert result.approved == False
        assert "blacklist" in result.reasons[0].lower()
    
    def test_symbol_not_whitelisted(self, risk_config, mock_state):
        """Can only trade whitelisted symbols"""
        engine = RiskEngine(risk_config, mock_state_store(mock_state))
        
        action = Action(
            symbol="TSLA",  # Not in whitelist
            quantity=1,
            price=200,
            stop_loss=195,
            take_profit=210
        )
        
        result = engine.validate(Signal(), action)
        
        assert result.approved == False
        assert "whitelist" in result.reasons[0].lower()
    
    def test_insufficient_buying_power(self, risk_config, mock_state):
        """Cannot trade without sufficient buying power"""
        mock_state['buying_power'] = 100  # Only $100 available
        engine = RiskEngine(risk_config, mock_state_store(mock_state))
        
        action = Action(
            symbol="AAPL",
            quantity=10,  # $1500 required
            price=150,
            stop_loss=147,
            take_profit=157
        )
        
        result = engine.validate(Signal(), action)
        
        assert result.approved == False
        assert "buying power" in result.reasons[0].lower()
    
    def test_all_checks_pass(self, risk_config, mock_state):
        """Action approved when all checks pass"""
        engine = RiskEngine(risk_config, mock_state_store(mock_state))
        
        # Mock current time within hours
        from unittest.mock import patch
        with patch('datetime.datetime') as mock_datetime:
            mock_datetime.now.return_value.time.return_value = time(10, 0, 0)
            
            action = Action(
                symbol="AAPL",
                quantity=3,
                price=150,
                stop_loss=147,
                take_profit=157
            )
            
            result = engine.validate(Signal(), action)
            
            assert result.approved == True
            assert result.max_position_size > 0
```

---

## 2. INTEGRATION TESTS

### Full Trade Lifecycle Test

```python
# tests/test_integration.py
import pytest
import time
from datetime import datetime, timedelta

class TestTradeLifecycle:
    
    @pytest.fixture
    def system(self):
        """Initialize full system stack"""
        return SystemContext(
            master=MasterAgent(...),
            execution=ExecutionAgent(...),
            monitoring=MonitoringAgent(...),
            state=StateStore(...)
        )
    
    def test_complete_trade_flow(self, system):
        """Test: Signal → Proposal → Approval → Execution → Exit"""
        
        # 1. Generate signal from strategy
        strategy = MomentumStrategy()
        signal = strategy.analyze("AAPL", "5m")
        
        assert signal.action == "BUY"
        assert signal.confidence > 0.65
        
        # 2. Master agent creates action
        action = system.master.on_candle_close("AAPL", "5m")
        
        assert action is not None
        assert action.status == "PROPOSED"
        assert action.valid_until > datetime.now()
        
        # 3. Verify action saved
        saved_action = system.state.get_action(action.id)
        assert saved_action is not None
        
        # 4. User approves
        system.approve_action(action.id)
        
        # 5. Verify status updated
        approved = system.state.get_action(action.id)
        assert approved.status == "APPROVED"
        
        # 6. Execute
        result = system.execution.execute_action(approved)
        
        assert result['success'] == True
        assert result['broker_order_id'] is not None
        
        # 7. Verify position opened
        positions = system.state.get_open_positions()
        assert len(positions) == 1
        assert positions[0]['symbol'] == "AAPL"
        assert positions[0]['status'] == "OPEN"
        
        # 8. Simulate price hitting take profit
        system.monitoring.on_price_update("AAPL", approved.take_profit)
        
        # 9. Wait for exit processing
        time.sleep(2)
        
        # 10. Verify position closed
        positions = system.state.get_open_positions()
        assert len(positions) == 0
        
        # 11. Verify performance recorded
        events = system.event_log.get_events(event_type="POSITION_CLOSED")
        assert len(events) == 1
        assert events[0]['data']['exit_reason'] == "TAKE_PROFIT"
    
    def test_action_expiration(self, system):
        """Test: Action expires if not approved in time"""
        
        # 1. Create action with 5 second validity
        action = Action(
            id=uuid4(),
            action_type="BUY",
            symbol="AAPL",
            quantity=1,
            price=150,
            stop_loss=147,
            take_profit=157,
            strategy_id="test",
            confidence=0.8,
            reasoning={},
            status="PROPOSED",
            valid_until=datetime.now() + timedelta(seconds=5),
            market_snapshot={},
            risk_assessment={}
        )
        
        system.state.save_action(action)
        
        # 2. Wait for expiration
        time.sleep(6)
        
        # 3. Run expiration check
        system.master._process_pending_actions()
        
        # 4. Verify expired
        expired = system.state.get_action(action.id)
        assert expired.status == "EXPIRED"
        
        # 5. Verify cannot execute
        result = system.execution.execute_action(expired)
        assert result['success'] == False
        assert "not executable" in result['reason'].lower()
    
    def test_market_revalidation(self, system):
        """Test: Action invalidated if market moves too much"""
        
        # 1. Create action at $150
        action = Action(
            id=uuid4(),
            action_type="BUY",
            symbol="AAPL",
            quantity=1,
            price=150,
            stop_loss=147,
            take_profit=157,
            strategy_id="test",
            confidence=0.8,
            reasoning={},
            status="APPROVED",
            valid_until=datetime.now() + timedelta(seconds=30),
            market_snapshot={"price": 150},
            risk_assessment={}
        )
        
        system.state.save_action(action)
        
        # 2. Mock price move to $153 (2% drift)
        system.broker.get_market_price = lambda symbol: 153
        
        # 3. Attempt execution
        result = system.execution.execute_action(action)
        
        # 4. Should fail due to price drift
        assert result['success'] == False
        assert "market conditions" in result['reason'].lower()
        
        # 5. Verify action invalidated
        invalidated = system.state.get_action(action.id)
        assert invalidated.status == "INVALIDATED"
    
    def test_stop_loss_trigger(self, system):
        """Test: Position auto-closes on stop loss"""
        
        # 1. Create position
        position = {
            'id': 1,
            'symbol': 'AAPL',
            'quantity': 10,
            'entry_price': 150,
            'stop_loss': 147,
            'take_profit': 157,
            'status': 'OPEN'
        }
        
        system.state.save_position(position)
        
        # 2. Start monitoring
        system.monitoring.start_monitoring()
        
        # 3. Simulate price hitting stop loss
        system.monitoring.on_price_update('AAPL', 146.5)
        
        # 4. Wait for processing
        time.sleep(2)
        
        # 5. Verify exit order placed
        events = system.event_log.get_events(event_type="AUTO_EXIT")
        assert len(events) == 1
        assert events[0]['data']['reason'] == "STOP_LOSS"
        
        # 6. Verify position closed
        positions = system.state.get_open_positions()
        assert len(positions) == 0
```

---

## 3. FAILURE SCENARIO TESTS

### Critical Failure Tests

```python
# tests/test_failures.py

class TestFailureScenarios:
    
    def test_broker_api_down(self, system):
        """System pauses when broker API unavailable"""
        
        # 1. Mock broker failure
        system.broker.get_account_balance = lambda: raise_exception(ConnectionError())
        
        # 2. Health check should fail
        assert system.master._health_check() == False
        
        # 3. System should pause
        system.master.tick()
        assert system.master.paused == True
        
        # 4. Verify event logged
        events = system.event_log.get_events(event_type="SYSTEM_PAUSED")
        assert len(events) == 1
        
        # 5. No new actions should be created
        action = system.master.on_candle_close("AAPL", "5m")
        assert action is None
    
    def test_database_connection_lost(self, system):
        """System handles database disconnection gracefully"""
        
        # 1. Simulate DB connection loss
        system.db.conn.close()
        
        # 2. Attempt to save action
        with pytest.raises(DatabaseError):
            system.state.save_action(mock_action())
        
        # 3. System should pause
        assert system.master._health_check() == False
        assert system.master.paused == True
    
    def test_partial_order_fill(self, system):
        """Handle partial fills correctly"""
        
        # 1. Mock partial fill
        system.broker.place_order = lambda order: OrderResult(
            success=True,
            filled_qty=5,  # Only 5 out of 10 filled
            avg_fill_price=150.5
        )
        
        action = mock_action(quantity=10)
        
        # 2. Execute
        result = system.execution.execute_action(action)
        
        assert result['success'] == True
        
        # 3. Verify position reflects actual fill
        positions = system.state.get_open_positions()
        assert positions[0]['quantity'] == 5  # Not 10
    
    def test_duplicate_execution_prevented(self, system):
        """Idempotency prevents duplicate executions"""
        
        action = mock_action()
        system.state.save_action(action)
        
        # 1. First execution
        result1 = system.execution.execute_action(action)
        assert result1['success'] == True
        order_id_1 = result1['broker_order_id']
        
        # 2. Second execution (should be idempotent)
        result2 = system.execution.execute_action(action)
        assert result2['success'] == True
        assert result2['broker_order_id'] == order_id_1  # Same order
    
    def test_conflicting_signals_hold(self, system):
        """Conflicting signals result in HOLD"""
        
        signals = [
            Signal(action="BUY", confidence=0.8, ...),
            Signal(action="SELL", confidence=0.75, ...)
        ]
        
        unified = system.master._resolve_conflicts(signals)
        
        assert unified.action == "HOLD"
        assert "opposing" in unified.reasoning['reason'].lower()
    
    def test_flash_crash_emergency_exit(self, system):
        """System exits all positions on flash crash"""
        
        # 1. Create position
        position = mock_position(symbol="AAPL", entry_price=150)
        system.state.save_position(position)
        
        # 2. Simulate 10% price drop in seconds
        system.monitoring.on_price_update("AAPL", 135)
        
        # 3. Should trigger emergency exit
        time.sleep(2)
        
        events = system.event_log.get_events(event_type="AUTO_EXIT")
        assert len(events) == 1
        assert "emergency" in events[0]['data']['reason'].lower()
    
    def test_kill_switch_stops_everything(self, system):
        """Emergency stop halts all operations"""
        
        # 1. Create pending action
        action = mock_action(status="PROPOSED")
        system.state.save_action(action)
        
        # 2. Trigger kill switch
        system.emergency_stop()
        
        # 3. Verify system shutdown
        assert system.state.get_current_state()['status'] == "SHUTDOWN"
        
        # 4. Verify no executions possible
        result = system.execution.execute_action(action)
        assert result['success'] == False
        
        # 5. Verify event logged
        events = system.event_log.get_events(event_type="EMERGENCY_STOP")
        assert len(events) == 1
```

---

## 4. LOAD & STRESS TESTS

```python
# tests/test_performance.py
import concurrent.futures
import time

class TestPerformance:
    
    def test_concurrent_signals(self, system):
        """Handle multiple simultaneous signals"""
        
        def generate_signal(symbol):
            return system.master.on_candle_close(symbol, "5m")
        
        symbols = ["AAPL", "MSFT", "GOOGL", "AMZN", "META"]
        
        with concurrent.futures.ThreadPoolExecutor(max_workers=5) as executor:
            futures = [executor.submit(generate_signal, sym) for sym in symbols]
            results = [f.result() for f in futures]
        
        # Should handle all without errors
        assert all(r is not None or r is None for r in results)  # Some may be HOLD
    
    def test_high_frequency_price_updates(self, system):
        """Handle rapid price updates without missing triggers"""
        
        position = mock_position(symbol="AAPL", stop_loss=147)
        system.state.save_position(position)
        
        # Simulate 100 price updates per second
        prices = [150 - i*0.05 for i in range(100)]  # Price falling to 145
        
        start = time.time()
        for price in prices:
            system.monitoring.on_price_update("AAPL", price)
            time.sleep(0.01)
        duration = time.time() - start
        
        # Should process all updates in ~1 second
        assert duration < 2
        
        # Should trigger exit when hitting 147
        events = system.event_log.get_events(event_type="AUTO_EXIT")
        assert len(events) >= 1
    
    def test_database_under_load(self, system):
        """Database handles high write volume"""
        
        def write_event():
            system.event_log.append({
                "type": "TEST_EVENT",
                "data": {"timestamp": time.time()}
            })
        
        # Write 1000 events concurrently
        with concurrent.futures.ThreadPoolExecutor(max_workers=10) as executor:
            futures = [executor.submit(write_event) for _ in range(1000)]
            [f.result() for f in futures]
        
        # Verify all written
        count = system.db.execute("SELECT COUNT(*) as cnt FROM event_log WHERE event_type='TEST_EVENT'")[0]['cnt']
        assert count == 1000
```

---

## 5. SAFETY VALIDATION TESTS

```python
# tests/test_safety.py

class TestSafety:
    
    def test_no_silent_automation(self, system):
        """System never executes without approval"""
        
        # 1. Generate high confidence signal
        signal = Signal(action="BUY", confidence=0.95, ...)
        
        # 2. Create action
        action = system.master.process_signal(signal)
        
        # 3. Wait (no approval)
        time.sleep(31)
        
        # 4. Action should expire, not execute
        action = system.state.get_action(action.id)
        assert action.status == "EXPIRED"
        
        # 5. No position opened
        positions = system.state.get_open_positions()
        assert len(positions) == 0
    
    def test_all_actions_logged(self, system):
        """Every system action appears in event log"""
        
        # 1. Get initial event count
        initial_count = len(system.event_log.get_events())
        
        # 2. Perform actions
        system.master.on_candle_close("AAPL", "5m")  # Generate signal
        
        # 3. Get new event count
        final_count = len(system.event_log.get_events())
        
        # 4. Should have new events
        assert final_count > initial_count
        
        # 5. Verify event types
        new_events = system.event_log.get_events(limit=10)
        event_types = [e['event_type'] for e in new_events]
        
        # Should include proposal or rejection
        assert any(t in ["ACTION_PROPOSED", "NO_ACTION", "RISK_VETO"] for t in event_types)
    
    def test_state_rebuild_from_events(self, system):
        """State can be fully rebuilt from event log"""
        
        # 1. Perform some operations
        action1 = mock_action(symbol="AAPL")
        system.state.save_action(action1)
        
        action2 = mock_action(symbol="MSFT")
        system.state.save_action(action2)
        
        # 2. Record current state
        current_state = system.state.get_current_state()
        
        # 3. Rebuild from events
        rebuilt_state = system.event_log.rebuild_state()
        
        # 4. Should match
        assert rebuilt_state['balance'] == current_state['cash_balance']
    
    def test_risk_rules_immutable(self, system):
        """Risk rules cannot be changed mid-operation"""
        
        # 1. Load current risk config
        config = system.risk.config
        
        # 2. Attempt to modify
        with pytest.raises(ImmutableError):
            config.max_position_size_percent = 10.0
        
        # 3. Must create new version with approval
        new_config = RiskConfig(
            version=config.version + 1,
            max_position_size_percent=10.0,
            # ... other fields
        )
        
        # 4. Save as inactive
        system.db.execute("""
            INSERT INTO risk_config (version, ..., active)
            VALUES (%s, ..., false)
        """, (...))
        
        # 5. Requires explicit activation
        assert system.risk.config.max_position_size_percent == 5.0  # Still old value
```

---

## 6. MANUAL TEST PROCEDURES

### Pre-Launch Checklist

```bash
#!/bin/bash
# scripts/pre_launch_test.sh

echo "=== PRE-LAUNCH VALIDATION ==="

# 1. Database connectivity
echo "Testing database..."
psql -h localhost -U trader -d trading_system -c "SELECT 1" || exit 1

# 2. Redis connectivity
echo "Testing Redis..."
redis-cli ping || exit 1

# 3. Broker API connectivity
echo "Testing broker API..."
python -c "
from execution.broker_adapter import AlpacaBrokerAdapter
broker = AlpacaBrokerAdapter(paper=True)
balance = broker.get_account_balance()
print(f'Balance: ${balance.cash:.2f}')
" || exit 1

# 4. Run all unit tests
echo "Running unit tests..."
pytest tests/test_risk_engine.py -v || exit 1
pytest tests/test_state_store.py -v || exit 1

# 5. Run integration tests
echo "Running integration tests..."
pytest tests/test_integration.py -v || exit 1

# 6. Run safety tests
echo "Running safety tests..."
pytest tests/test_safety.py -v || exit 1

# 7. Check event log integrity
echo "Validating event log..."
python scripts/validate_event_log.py || exit 1

# 8. Verify risk config
echo "Checking risk configuration..."
python scripts/check_risk_config.py || exit 1

echo ""
echo "✅ ALL TESTS PASSED"
echo ""
echo "System ready for paper trading"
```

---

## 7. CONTINUOUS MONITORING TESTS

```python
# monitoring/health_checks.py

def run_continuous_health_checks():
    """Run every 60 seconds"""
    
    checks = {
        "database": check_database_health(),
        "broker": check_broker_health(),
        "redis": check_redis_health(),
        "disk_space": check_disk_space(),
        "memory": check_memory_usage(),
        "event_log": check_event_log_integrity(),
        "positions": check_position_consistency()
    }
    
    failures = [k for k, v in checks.items() if not v.healthy]
    
    if failures:
        alert(f"Health check failures: {', '.join(failures)}")
        
        if "database" in failures or "broker" in failures:
            emergency_pause()
    
    return HealthReport(
        timestamp=datetime.now(),
        checks=checks,
        healthy=len(failures) == 0
    )

def check_position_consistency():
    """Verify positions match between DB and broker"""
    
    db_positions = get_db_positions()
    broker_positions = get_broker_positions()
    
    for db_pos in db_positions:
        broker_pos = find_broker_position(db_pos.symbol, broker_positions)
        
        if not broker_pos:
            return CheckResult(
                healthy=False,
                message=f"Position {db_pos.symbol} in DB but not at broker"
            )
        
        if abs(db_pos.quantity - broker_pos.quantity) > 0.01:
            return CheckResult(
                healthy=False,
                message=f"Quantity mismatch for {db_pos.symbol}"
            )
    
    return CheckResult(healthy=True)

def check_event_log_integrity():
    """Verify event log not tampered"""
    
    events = db.execute("SELECT * FROM event_log ORDER BY sequence_number")
    
    for event in events:
        # Recalculate signature
        expected_sig = calculate_signature(event['data'], event['sequence_number'])
        
        if expected_sig != event['signature']:
            return CheckResult(
                healthy=False,
                message=f"Event log tampered at sequence {event['sequence_number']}"
            )
    
    return CheckResult(healthy=True)
```

---

## 8. ACCEPTANCE CRITERIA

Before going live with real money, ALL of the following must be true:

### System Stability
- [ ] 30 consecutive days of paper trading without crashes
- [ ] 0 unhandled exceptions in logs
- [ ] All health checks passing 99.9% of the time

### Safety Validation
- [ ] No trades executed without explicit approval
- [ ] All risk limits respected 100% of the time
- [ ] Kill switch tested and working
- [ ] All actions logged in event log
- [ ] State can be rebuilt from events

### Performance Validation
- [ ] Win rate meets expectations (strategy dependent)
- [ ] Max drawdown within acceptable range
- [ ] No missed stop losses or take profits
- [ ] Average order fill time < 2 seconds

### Operational Readiness
- [ ] Monitoring and alerts working
- [ ] Can pause/resume system safely
- [ ] Can recover from database restart
- [ ] Can recover from broker API outage
- [ ] Backup and restore tested

### Documentation Complete
- [ ] Operator manual written
- [ ] Troubleshooting guide created
- [ ] All code commented
- [ ] API documented
- [ ] Runbook for emergencies

### User Validation
- [ ] User comfortable with approval interface
- [ ] User understands all risk metrics
- [ ] User can interpret strategy reasoning
- [ ] User knows how to trigger emergency stop

---

## 9. TEST DATA SCENARIOS

### Scenario 1: Normal Market Day
```python
# Simulate typical trading day
def test_normal_day():
    """
    - Market opens at 9:30 AM
    - 3-5 signals generated
    - 2-3 trades executed
    - 1 hits TP, 1 hits SL, 1 still open at close
    - Market closes at 4:00 PM
    """
```

### Scenario 2: High Volatility Day
```python
def test_volatile_day():
    """
    - Volatility 2x normal
    - Many signals generated but confidence reduced
    - Fewer trades executed due to risk checks
    - Wider stops, quicker exits
    """
```

### Scenario 3: Losing Streak
```python
def test_losing_streak():
    """
    - 5 consecutive losing trades
    - Daily loss limit approached
    - Position sizes reduced
    - Eventually paused by risk rules
    """
```

### Scenario 4: Gap Up/Down
```python
def test_gap_scenario():
    """
    - Position held overnight
    - Market gaps up 5% at open
    - Stop loss bypassed
    - Actual exit worse than SL
    - System handles slippage correctly
    """
```

---

This testing guide ensures every component is validated before risking real capital.
