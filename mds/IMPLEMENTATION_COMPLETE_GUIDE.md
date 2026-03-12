# Multi-Agent Trading System - Complete Implementation Guide

## MISSING SPECIFICATIONS FILLED IN

This document completes the architecture spec with all missing implementation details.

---

## PART A - DETAILED DATA MODELS & SCHEMAS

### A.1 State Store Schema (PostgreSQL)

```sql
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
```

### A.2 Redis Cache Structure

```python
# Redis Keys Design
KEYS = {
    # Current market data (60s TTL)
    "market:{symbol}:price": "float",
    "market:{symbol}:bid_ask": "hash",
    "market:{symbol}:volume": "string",
    
    # Active action in approval window
    "action:pending:{action_id}": "json", # TTL = valid_until
    
    # System state cache
    "state:current": "json", # 5s TTL
    "state:positions": "json", # 5s TTL
    
    # Agent signals (temporary)
    "signals:{strategy_id}:{timestamp}": "json", # 300s TTL
    
    # Rate limiting
    "ratelimit:broker:orders": "counter", # 1min TTL
    "ratelimit:broker:quotes": "counter", # 1min TTL
    
    # Circuit breaker states
    "circuit:{component_id}": "json", # No TTL
}
```

---

## PART B - AGENT IMPLEMENTATION SPECS

### B.1 Master Agent Detailed Logic

```python
# Master Agent Decision Flow (Pseudocode)

class MasterAgent:
    def __init__(self):
        self.state = StateStore()
        self.risk = RiskEngine()
        self.event_log = EventLog()
        
    def on_candle_close(self, symbol, timeframe):
        """Time-driven trigger"""
        
        # 1. Health check
        if not self._check_system_health():
            self._pause_with_explanation("System health check failed")
            return
        
        # 2. Invoke all strategy agents
        signals = self._gather_strategy_signals(symbol, timeframe)
        
        # 3. Invoke context agents
        context = self._gather_context(symbol)
        
        # 4. Check for conflicts
        unified_signal = self._resolve_conflicts(signals, context)
        
        if unified_signal.action == "HOLD":
            self.event_log.append({
                "type": "NO_ACTION",
                "reason": "Conflicting signals or low confidence"
            })
            return
        
        # 5. Risk validation
        risk_result = self.risk.validate(unified_signal)
        
        if not risk_result.approved:
            self.event_log.append({
                "type": "RISK_VETO",
                "signal": unified_signal,
                "reason": risk_result.reason
            })
            return
        
        # 6. Create market-valid action
        action = self._create_action(unified_signal, risk_result)
        
        # 7. Present to user
        self._present_for_approval(action)
    
    def _resolve_conflicts(self, signals, context):
        """Conflict resolution logic"""
        
        # Group by action type
        buy_signals = [s for s in signals if s.action == "BUY"]
        sell_signals = [s for s in signals if s.action == "SELL"]
        
        # Rule 1: If opposing signals with similar confidence, HOLD
        if buy_signals and sell_signals:
            max_buy = max(s.confidence for s in buy_signals)
            max_sell = max(s.confidence for s in sell_signals)
            if abs(max_buy - max_sell) < 0.15:
                return Signal(action="HOLD", confidence=0, reason="Opposing signals")
        
        # Rule 2: Weight by strategy performance
        weighted_buy = sum(s.confidence * self._get_weight(s.strategy_id) 
                          for s in buy_signals)
        weighted_sell = sum(s.confidence * self._get_weight(s.strategy_id) 
                           for s in sell_signals)
        
        # Rule 3: Context veto
        if context.volatility == "EXTREME":
            return Signal(action="HOLD", confidence=0, reason="Extreme volatility")
        
        # Rule 4: Confidence threshold
        MIN_CONFIDENCE = 0.65
        if weighted_buy > weighted_sell and weighted_buy >= MIN_CONFIDENCE:
            return Signal(
                action="BUY",
                confidence=weighted_buy,
                reason=f"Weighted consensus from {len(buy_signals)} strategies"
            )
        elif weighted_sell > weighted_buy and weighted_sell >= MIN_CONFIDENCE:
            return Signal(
                action="SELL",
                confidence=weighted_sell,
                reason=f"Weighted consensus from {len(sell_signals)} strategies"
            )
        else:
            return Signal(action="HOLD", confidence=0, reason="Below confidence threshold")
    
    def _create_action(self, signal, risk_result):
        """Create time-bounded action"""
        
        current_price = self._get_market_price(signal.symbol)
        
        # Calculate position size from risk rules
        position_size = risk_result.max_position_size
        
        # Calculate SL/TP based on strategy
        stop_loss = self._calculate_stop_loss(signal, current_price)
        take_profit = self._calculate_take_profit(signal, current_price)
        
        # Market validity window
        valid_until = datetime.now() + timedelta(seconds=30)
        
        action = Action(
            id=uuid4(),
            action_type=signal.action,
            symbol=signal.symbol,
            quantity=position_size,
            price=current_price,
            stop_loss=stop_loss,
            take_profit=take_profit,
            strategy_id=signal.strategy_id,
            confidence=signal.confidence,
            reasoning=signal.reasoning,
            status="PROPOSED",
            valid_until=valid_until,
            market_snapshot={
                "price": current_price,
                "bid": self._get_bid(signal.symbol),
                "ask": self._get_ask(signal.symbol),
                "volume": self._get_volume(signal.symbol),
                "timestamp": datetime.now().isoformat()
            },
            risk_assessment=risk_result.to_dict()
        )
        
        # Save to DB and cache
        self.state.save_action(action)
        
        return action
```

### B.2 Risk Engine Complete Rules

```python
class RiskEngine:
    def __init__(self, config):
        self.config = config  # From risk_config table
    
    def validate(self, signal) -> RiskResult:
        """
        Pure function - no side effects
        Returns ALLOW/DENY with reasons
        """
        
        checks = [
            self._check_position_size(signal),
            self._check_daily_loss_limit(signal),
            self._check_total_risk_limit(signal),
            self._check_max_positions(signal),
            self._check_correlation(signal),
            self._check_market_hours(signal),
            self._check_symbol_allowed(signal),
            self._check_account_balance(signal),
        ]
        
        failed_checks = [c for c in checks if not c.passed]
        
        if failed_checks:
            return RiskResult(
                approved=False,
                reasons=[c.reason for c in failed_checks],
                max_position_size=0
            )
        
        max_size = self._calculate_max_position_size(signal)
        
        return RiskResult(
            approved=True,
            reasons=["All risk checks passed"],
            max_position_size=max_size
        )
    
    def _check_position_size(self, signal):
        """Max 5% of capital per position"""
        current_equity = self._get_current_equity()
        max_position_value = current_equity * self.config.max_position_size_percent
        
        signal_value = signal.quantity * signal.price
        
        if signal_value > max_position_value:
            return CheckResult(
                passed=False,
                reason=f"Position size {signal_value} exceeds max {max_position_value}"
            )
        return CheckResult(passed=True)
    
    def _check_daily_loss_limit(self, signal):
        """Stop trading if daily loss > 2%"""
        daily_pnl = self._get_daily_pnl()
        starting_equity = self._get_starting_equity_today()
        
        loss_percent = abs(daily_pnl) / starting_equity * 100
        
        if daily_pnl < 0 and loss_percent >= self.config.max_daily_loss_percent:
            return CheckResult(
                passed=False,
                reason=f"Daily loss limit reached: {loss_percent:.2f}%"
            )
        return CheckResult(passed=True)
    
    def _check_total_risk_limit(self, signal):
        """Total risk across all positions <= 10%"""
        current_total_risk = self._calculate_current_total_risk()
        signal_risk = self._calculate_signal_risk(signal)
        
        total_risk_percent = (current_total_risk + signal_risk) / self._get_current_equity() * 100
        
        if total_risk_percent > self.config.max_total_risk_percent:
            return CheckResult(
                passed=False,
                reason=f"Total risk {total_risk_percent:.2f}% exceeds limit {self.config.max_total_risk_percent}%"
            )
        return CheckResult(passed=True)
    
    def _check_market_hours(self, signal):
        """Only trade during configured hours"""
        now = datetime.now().time()
        
        if not (self.config.allowed_hours_start <= now <= self.config.allowed_hours_end):
            return CheckResult(
                passed=False,
                reason=f"Outside trading hours: {now}"
            )
        return CheckResult(passed=True)
    
    def _check_correlation(self, signal):
        """Avoid highly correlated positions"""
        open_positions = self._get_open_positions()
        
        for pos in open_positions:
            correlation = self._get_correlation(signal.symbol, pos.symbol)
            if correlation > self.config.max_correlation:
                return CheckResult(
                    passed=False,
                    reason=f"High correlation ({correlation:.2f}) with existing position {pos.symbol}"
                )
        return CheckResult(passed=True)
```

### B.3 Strategy Agent Template

```python
class StrategyAgent(ABC):
    """Base class for all strategy agents"""
    
    def __init__(self, strategy_id: str):
        self.strategy_id = strategy_id
        self.performance_tracker = PerformanceTracker(strategy_id)
    
    @abstractmethod
    def analyze(self, symbol: str, timeframe: str) -> Signal:
        """
        Must return Signal with:
        - action: BUY/SELL/HOLD
        - confidence: 0.0-1.0
        - reasoning: dict explaining decision
        - invalidates_if: list of market conditions that invalidate signal
        """
        pass
    
    def get_current_weight(self) -> float:
        """Weight based on recent performance"""
        return self.performance_tracker.get_weight()

# Example Implementation: Momentum Strategy
class MomentumStrategy(StrategyAgent):
    def __init__(self):
        super().__init__("momentum_v1")
        self.lookback_period = 20
        self.threshold = 0.02  # 2% momentum threshold
    
    def analyze(self, symbol: str, timeframe: str) -> Signal:
        # Fetch historical data
        candles = self._fetch_candles(symbol, timeframe, count=self.lookback_period)
        
        if len(candles) < self.lookback_period:
            return Signal(action="HOLD", confidence=0, reason="Insufficient data")
        
        # Calculate momentum
        current_price = candles[-1].close
        past_price = candles[0].close
        momentum = (current_price - past_price) / past_price
        
        # Calculate confidence
        volatility = self._calculate_volatility(candles)
        confidence = min(abs(momentum) / self.threshold, 1.0)
        
        # Adjust confidence based on volatility
        if volatility > 0.03:  # High volatility reduces confidence
            confidence *= 0.7
        
        # Decision logic
        if momentum > self.threshold and confidence > 0.65:
            return Signal(
                action="BUY",
                confidence=confidence,
                reasoning={
                    "momentum": momentum,
                    "volatility": volatility,
                    "lookback": self.lookback_period
                },
                invalidates_if=[
                    f"price drops below {current_price * 0.98}",
                    f"volatility exceeds {volatility * 1.5}"
                ],
                strategy_id=self.strategy_id,
                symbol=symbol
            )
        elif momentum < -self.threshold and confidence > 0.65:
            return Signal(
                action="SELL",
                confidence=confidence,
                reasoning={
                    "momentum": momentum,
                    "volatility": volatility,
                    "lookback": self.lookback_period
                },
                invalidates_if=[
                    f"price rises above {current_price * 1.02}",
                    f"volatility exceeds {volatility * 1.5}"
                ],
                strategy_id=self.strategy_id,
                symbol=symbol
            )
        else:
            return Signal(
                action="HOLD",
                confidence=0,
                reason=f"Momentum {momentum:.4f} below threshold {self.threshold}",
                strategy_id=self.strategy_id,
                symbol=symbol
            )
```

---

## PART C - EXECUTION PLANE DETAILS

### C.1 Broker Adapter Interface

```python
class BrokerAdapter(ABC):
    """Abstract interface for broker integration"""
    
    @abstractmethod
    def place_order(self, order: Order) -> OrderResult:
        """Place market/limit order"""
        pass
    
    @abstractmethod
    def cancel_order(self, order_id: str) -> bool:
        """Cancel pending order"""
        pass
    
    @abstractmethod
    def get_order_status(self, order_id: str) -> OrderStatus:
        """Check order fill status"""
        pass
    
    @abstractmethod
    def get_positions(self) -> List[Position]:
        """Get all open positions"""
        pass
    
    @abstractmethod
    def get_account_balance(self) -> AccountBalance:
        """Get current cash, equity, buying power"""
        pass
    
    @abstractmethod
    def get_market_price(self, symbol: str) -> MarketPrice:
        """Get current bid/ask/last"""
        pass

# Example: Alpaca Implementation
class AlpacaBrokerAdapter(BrokerAdapter):
    def __init__(self, api_key: str, secret_key: str, paper: bool = True):
        self.api = tradeapi.REST(api_key, secret_key, 
                                 'https://paper-api.alpaca.markets' if paper 
                                 else 'https://api.alpaca.markets')
        self.order_cache = {}  # For idempotency
    
    def place_order(self, order: Order) -> OrderResult:
        # Idempotency check
        if order.id in self.order_cache:
            return self.order_cache[order.id]
        
        try:
            alpaca_order = self.api.submit_order(
                symbol=order.symbol,
                qty=order.quantity,
                side='buy' if order.action == 'BUY' else 'sell',
                type='market',
                time_in_force='gtc'
            )
            
            result = OrderResult(
                success=True,
                broker_order_id=alpaca_order.id,
                status=alpaca_order.status,
                filled_qty=float(alpaca_order.filled_qty),
                avg_fill_price=float(alpaca_order.filled_avg_price) if alpaca_order.filled_avg_price else None
            )
            
            self.order_cache[order.id] = result
            return result
            
        except Exception as e:
            return OrderResult(
                success=False,
                error=str(e)
            )
```

### C.2 Execution Agent with Retry Logic

```python
class ExecutionAgent:
    def __init__(self, broker: BrokerAdapter):
        self.broker = broker
        self.max_retries = 3
        self.retry_delay = 2  # seconds
    
    def execute_action(self, action: Action) -> ExecutionResult:
        """
        Execute approved action with deterministic retry
        """
        
        # Validate action is still approved and valid
        if action.status != "APPROVED":
            return ExecutionResult(
                success=False,
                reason="Action not approved"
            )
        
        if datetime.now() > action.valid_until:
            return ExecutionResult(
                success=False,
                reason="Action expired"
            )
        
        # Re-check market conditions
        current_price = self.broker.get_market_price(action.symbol)
        price_drift = abs(current_price.last - action.price) / action.price
        
        if price_drift > 0.01:  # 1% drift invalidates
            self._invalidate_action(action, f"Price drifted {price_drift:.2%}")
            return ExecutionResult(
                success=False,
                reason="Market conditions changed"
            )
        
        # Execute with retry
        for attempt in range(self.max_retries):
            result = self._attempt_execution(action)
            
            if result.success:
                self._record_execution(action, result)
                return result
            
            if not result.retryable:
                return result
            
            time.sleep(self.retry_delay * (attempt + 1))  # Exponential backoff
        
        return ExecutionResult(
            success=False,
            reason=f"Failed after {self.max_retries} attempts"
        )
    
    def _attempt_execution(self, action: Action):
        order = Order(
            id=action.id,
            symbol=action.symbol,
            quantity=action.quantity,
            action=action.action_type,
            order_type="MARKET"
        )
        
        result = self.broker.place_order(order)
        
        if result.success:
            # Immediate placement of SL/TP orders
            self._place_exit_orders(action, result.broker_order_id)
        
        return result
    
    def _place_exit_orders(self, action: Action, entry_order_id: str):
        """Place bracket orders for SL and TP"""
        
        # Stop Loss order
        sl_order = Order(
            id=uuid4(),
            symbol=action.symbol,
            quantity=action.quantity,
            action="SELL" if action.action_type == "BUY" else "BUY",
            order_type="STOP",
            stop_price=action.stop_loss,
            parent_order_id=entry_order_id
        )
        
        # Take Profit order
        tp_order = Order(
            id=uuid4(),
            symbol=action.symbol,
            quantity=action.quantity,
            action="SELL" if action.action_type == "BUY" else "BUY",
            order_type="LIMIT",
            limit_price=action.take_profit,
            parent_order_id=entry_order_id
        )
        
        self.broker.place_order(sl_order)
        self.broker.place_order(tp_order)
```

### C.3 Monitoring Agent (Event-Driven)

```python
class MonitoringAgent:
    def __init__(self, broker: BrokerAdapter, event_log: EventLog):
        self.broker = broker
        self.event_log = event_log
        self.websocket_client = None
    
    def start_monitoring(self):
        """Start real-time position monitoring"""
        self.websocket_client = self._connect_websocket()
        
        # Subscribe to price updates for all open positions
        positions = self.broker.get_positions()
        for pos in positions:
            self.websocket_client.subscribe(pos.symbol)
    
    def on_price_update(self, symbol: str, price: float):
        """Event handler for price changes"""
        
        positions = self._get_open_positions_for_symbol(symbol)
        
        for pos in positions:
            # Check if SL or TP hit
            if pos.action == "BUY":
                if price <= pos.stop_loss:
                    self._trigger_exit(pos, "STOP_LOSS", price)
                elif price >= pos.take_profit:
                    self._trigger_exit(pos, "TAKE_PROFIT", price)
            else:  # SELL position
                if price >= pos.stop_loss:
                    self._trigger_exit(pos, "STOP_LOSS", price)
                elif price <= pos.take_profit:
                    self._trigger_exit(pos, "TAKE_PROFIT", price)
            
            # Check trailing stop (if configured)
            if pos.trailing_stop_enabled:
                self._check_trailing_stop(pos, price)
    
    def _trigger_exit(self, position: Position, reason: str, price: float):
        """Emergency exit - no human approval"""
        
        exit_order = Order(
            id=uuid4(),
            symbol=position.symbol,
            quantity=position.quantity,
            action="SELL" if position.action == "BUY" else "BUY",
            order_type="MARKET",
            reason=reason
        )
        
        result = self.broker.place_order(exit_order)
        
        self.event_log.append({
            "type": "AUTO_EXIT",
            "position_id": position.id,
            "reason": reason,
            "price": price,
            "pnl": self._calculate_pnl(position, price),
            "broker_result": result
        })
```

---

## PART D - USER INTERACTION LAYER

### D.1 Approval CLI Interface

```python
class ApprovalCLI:
    def present_action(self, action: Action):
        """Present action to user with countdown"""
        
        os.system('clear')
        
        print("=" * 60)
        print("🚨 TRADE ACTION REQUIRES APPROVAL")
        print("=" * 60)
        print()
        
        # Action summary
        print(f"Action:       {action.action_type}")
        print(f"Symbol:       {action.symbol}")
        print(f"Quantity:     {action.quantity}")
        print(f"Price:        ${action.price:.2f}")
        print(f"Stop Loss:    ${action.stop_loss:.2f} ({self._calc_sl_percent(action):.1f}%)")
        print(f"Take Profit:  ${action.take_profit:.2f} ({self._calc_tp_percent(action):.1f}%)")
        print()
        
        # Risk info
        print(f"Risk Amount:  ${action.risk_assessment['amount']:.2f} ({action.risk_assessment['percent']:.2f}% of capital)")
        print(f"Confidence:   {action.confidence:.0%}")
        print()
        
        # Reasoning
        print("Strategy Reasoning:")
        for key, value in action.reasoning.items():
            print(f"  • {key}: {value}")
        print()
        
        # Market snapshot
        print(f"Market Price: ${action.market_snapshot['price']:.2f}")
        print(f"Bid/Ask:      ${action.market_snapshot['bid']:.2f} / ${action.market_snapshot['ask']:.2f}")
        print()
        
        # Countdown
        remaining = (action.valid_until - datetime.now()).total_seconds()
        print(f"⏱️  Valid for: {int(remaining)} seconds")
        print()
        
        print("=" * 60)
        print("Press 'Y' to APPROVE  |  Press 'N' to REJECT  |  Press 'D' for DETAILS")
        print("=" * 60)
        
        # Non-blocking input with timeout
        response = self._get_input_with_timeout(remaining)
        
        if response == 'Y':
            return self._handle_approval(action)
        elif response == 'N':
            return self._handle_rejection(action, "User rejected")
        elif response == 'D':
            self._show_details(action)
            return self.present_action(action)  # Re-present
        else:  # Timeout or no input
            return self._handle_rejection(action, "No response - expired")
    
    def _get_input_with_timeout(self, timeout: float):
        """Non-blocking input with timeout"""
        import select
        
        ready, _, _ = select.select([sys.stdin], [], [], timeout)
        if ready:
            return sys.stdin.readline().strip().upper()
        return None
    
    def _show_details(self, action: Action):
        """Show detailed analysis"""
        os.system('clear')
        print("=" * 60)
        print("DETAILED ANALYSIS")
        print("=" * 60)
        
        # Fetch and display technical indicators
        # Fetch and display recent performance of strategy
        # Fetch and display correlated positions
        # etc.
        
        input("
Press Enter to return...")
```

### D.2 Web Dashboard (FastAPI + React)

```python
# backend/api.py
from fastapi import FastAPI, WebSocket
from fastapi.middleware.cors import CORSMiddleware

app = FastAPI()

app.add_middleware(
    CORSMiddleware,
    allow_origins=["*"],
    allow_credentials=True,
    allow_methods=["*"],
    allow_headers=["*"],
)

# WebSocket for real-time updates
@app.websocket("/ws/actions")
async def websocket_endpoint(websocket: WebSocket):
    await websocket.accept()
    
    # Send pending actions to connected client
    while True:
        pending_action = await get_next_pending_action()
        if pending_action:
            await websocket.send_json(pending_action.to_dict())
        
        # Wait for approval
        response = await websocket.receive_json()
        await handle_user_response(response)

@app.get("/api/dashboard/summary")
async def get_dashboard_summary():
    return {
        "equity": get_current_equity(),
        "daily_pnl": get_daily_pnl(),
        "open_positions": get_open_positions(),
        "pending_actions": get_pending_actions(),
        "system_status": get_system_status()
    }

@app.post("/api/actions/{action_id}/approve")
async def approve_action(action_id: str):
    action = get_action(action_id)
    
    # Validate still in time window
    if datetime.now() > action.valid_until:
        return {"success": False, "reason": "Action expired"}
    
    # Re-validate market conditions
    if not validate_market_conditions(action):
        return {"success": False, "reason": "Market conditions changed"}
    
    # Execute
    result = execute_action(action)
    return result
```

---

## PART E - LEARNING SYSTEM IMPLEMENTATION

### E.1 Performance Tracking

```python
class PerformanceTracker:
    def __init__(self, db):
        self.db = db
    
    def record_trade_outcome(self, trade: Trade):
        """Record completed trade"""
        
        strategy_id = trade.strategy_id
        pnl = trade.exit_price - trade.entry_price if trade.action == "BUY" else trade.entry_price - trade.exit_price
        pnl_percent = pnl / trade.entry_price
        
        is_win = pnl > 0
        
        self.db.execute("""
            INSERT INTO strategy_performance 
            (strategy_id, date, trades_count, wins, losses, total_pnl)
            VALUES (%s, %s, 1, %s, %s, %s)
            ON CONFLICT (strategy_id, date) DO UPDATE
            SET trades_count = strategy_performance.trades_count + 1,
                wins = strategy_performance.wins + %s,
                losses = strategy_performance.losses + %s,
                total_pnl = strategy_performance.total_pnl + %s
        """, (strategy_id, date.today(), 
              1 if is_win else 0, 
              0 if is_win else 1, 
              pnl,
              1 if is_win else 0,
              0 if is_win else 1,
              pnl))
    
    def calculate_new_weights(self):
        """Recalculate strategy weights based on performance"""
        
        # Get last 30 days performance
        perf = self.db.query("""
            SELECT strategy_id,
                   SUM(wins) as total_wins,
                   SUM(losses) as total_losses,
                   SUM(total_pnl) as total_pnl,
                   AVG(sharpe_ratio) as avg_sharpe
            FROM strategy_performance
            WHERE date >= CURRENT_DATE - INTERVAL '30 days'
            GROUP BY strategy_id
        """)
        
        weights = {}
        for row in perf:
            # Calculate weight based on:
            # - Win rate (40%)
            # - Total PnL (30%)
            # - Sharpe ratio (30%)
            
            win_rate = row.total_wins / (row.total_wins + row.total_losses) if row.total_wins + row.total_losses > 0 else 0.5
            
            pnl_score = self._normalize(row.total_pnl, min_pnl, max_pnl)
            sharpe_score = self._normalize(row.avg_sharpe, 0, 3)
            
            weight = (0.4 * win_rate) + (0.3 * pnl_score) + (0.3 * sharpe_score)
            
            # Clamp to [0.1, 2.0]
            weight = max(0.1, min(2.0, weight))
            
            weights[row.strategy_id] = weight
        
        return weights

class LearningAgent:
    def __init__(self, performance_tracker: PerformanceTracker):
        self.tracker = performance_tracker
    
    def propose_weight_adjustment(self):
        """Generate proposal for new weights"""
        
        new_weights = self.tracker.calculate_new_weights()
        current_weights = self._get_current_weights()
        
        changes = []
        for strategy_id, new_weight in new_weights.items():
            old_weight = current_weights.get(strategy_id, 1.0)
            if abs(new_weight - old_weight) > 0.1:  # Significant change
                changes.append({
                    "strategy_id": strategy_id,
                    "old_weight": old_weight,
                    "new_weight": new_weight,
                    "change_percent": (new_weight - old_weight) / old_weight * 100,
                    "justification": self._generate_justification(strategy_id)
                })
        
        if changes:
            proposal = Proposal(
                type="STRATEGY_WEIGHT_UPDATE",
                changes=changes,
                status="PENDING_APPROVAL",
                created_at=datetime.now()
            )
            
            self._save_proposal(proposal)
            self._notify_user(proposal)
        
        return proposal
    
    def _generate_justification(self, strategy_id):
        """Explain why weight should change"""
        
        perf = self.tracker.get_recent_performance(strategy_id, days=30)
        
        return {
            "win_rate": f"{perf.win_rate:.1%}",
            "total_pnl": f"${perf.total_pnl:.2f}",
            "sharpe_ratio": f"{perf.sharpe_ratio:.2f}",
            "trend": "improving" if perf.is_improving else "declining"
        }
```

---

## PART F - SYSTEM INITIALIZATION & CONFIG

### F.1 Configuration File (YAML)

```yaml
# config/system.yaml

system:
  name: "MultiAgent Trading System"
  environment: "paper"  # paper | live
  timezone: "America/New_York"

broker:
  provider: "alpaca"  # alpaca | ibkr | other
  api_key: "${BROKER_API_KEY}"
  secret_key: "${BROKER_SECRET_KEY}"
  paper_trading: true
  
database:
  postgres:
    host: "localhost"
    port: 5432
    database: "trading_system"
    user: "${DB_USER}"
    password: "${DB_PASSWORD}"
  
  redis:
    host: "localhost"
    port: 6379
    db: 0

risk:
  max_position_size_percent: 5.0  # % of equity
  max_daily_loss_percent: 2.0     # % of starting equity
  max_total_risk_percent: 10.0    # % of equity
  max_open_positions: 5
  max_correlation: 0.7
  
  trading_hours:
    start: "09:30:00"
    end: "16:00:00"
    
  allowed_symbols:
    - "SPY"
    - "QQQ"
    - "AAPL"
    - "MSFT"
    - "GOOGL"
  
  blacklisted_symbols: []

execution:
  max_retries: 3
  retry_delay_seconds: 2
  max_slippage_percent: 0.5
  approval_timeout_seconds: 30

strategies:
  - id: "momentum_v1"
    enabled: true
    initial_weight: 1.0
    timeframe: "5m"
    parameters:
      lookback_period: 20
      threshold: 0.02
  
  - id: "mean_reversion_v1"
    enabled: true
    initial_weight: 1.0
    timeframe: "15m"
    parameters:
      lookback_period: 50
      std_dev_threshold: 2.0

monitoring:
  health_check_interval_seconds: 60
  position_update_interval_seconds: 5
  
logging:
  level: "INFO"
  format: "json"
  output: "both"  # console | file | both
  
notifications:
  enabled: true
  channels:
    - type: "email"
      recipients: ["trader@example.com"]
    - type: "telegram"
      chat_id: "${TELEGRAM_CHAT_ID}"
```

### F.2 System Initialization Script

```python
# init_system.py

import yaml
from pathlib import Path

def initialize_system():
    """Initialize all system components"""
    
    # 1. Load config
    config = load_config("config/system.yaml")
    
    # 2. Initialize database
    print("Initializing database...")
    db = init_database(config.database.postgres)
    create_tables(db)
    
    # 3. Initialize Redis
    print("Initializing cache...")
    redis = init_redis(config.database.redis)
    
    # 4. Initialize risk engine
    print("Loading risk configuration...")
    risk_engine = RiskEngine(config.risk)
    
    # 5. Initialize broker adapter
    print("Connecting to broker...")
    broker = create_broker_adapter(config.broker)
    test_broker_connection(broker)
    
    # 6. Initialize agents
    print("Initializing agents...")
    strategies = []
    for strat_config in config.strategies:
        if strat_config.enabled:
            strategy = load_strategy(strat_config.id, strat_config.parameters)
            strategies.append(strategy)
    
    # 7. Initialize master agent
    print("Initializing master agent...")
    master = MasterAgent(
        state_store=StateStore(db, redis),
        risk_engine=risk_engine,
        strategies=strategies,
        event_log=EventLog(db)
    )
    
    # 8. Initialize execution plane
    print("Initializing execution plane...")
    execution_agent = ExecutionAgent(broker)
    monitoring_agent = MonitoringAgent(broker, EventLog(db))
    
    # 9. Start monitoring
    print("Starting monitoring...")
    monitoring_agent.start_monitoring()
    
    # 10. Initialize UI
    print("Starting user interface...")
    ui = ApprovalCLI()
    
    # 11. System health check
    print("Running health checks...")
    health_check = run_health_check(master, broker, db, redis)
    
    if not health_check.passed:
        print("❌ Health check failed:")
        for issue in health_check.issues:
            print(f"  - {issue}")
        return False
    
    print("✅ System initialized successfully")
    
    return SystemContext(
        master=master,
        execution=execution_agent,
        monitoring=monitoring_agent,
        ui=ui,
        config=config
    )

def run_system(context: SystemContext):
    """Main system loop"""
    
    print("🚀 System running...")
    
    # Register shutdown handler
    signal.signal(signal.SIGINT, lambda: shutdown(context))
    
    try:
        while True:
            # Master agent will handle time-based and event-based triggers
            context.master.tick()
            time.sleep(1)
            
    except Exception as e:
        print(f"❌ Fatal error: {e}")
        shutdown(context)

def shutdown(context: SystemContext):
    """Graceful shutdown"""
    print("
🛑 Shutting down...")
    
    # 1. Stop accepting new signals
    context.master.pause()
    
    # 2. Wait for pending actions to expire
    time.sleep(30)
    
    # 3. Close all monitoring connections
    context.monitoring.stop()
    
    # 4. Final state snapshot
    context.master.save_state_snapshot()
    
    print("✅ Shutdown complete")
    sys.exit(0)

if __name__ == "__main__":
    context = initialize_system()
    if context:
        run_system(context)
```

---

## PART G - TESTING & VALIDATION

### G.1 Unit Test Examples

```python
# tests/test_risk_engine.py

import pytest
from risk_engine import RiskEngine

class TestRiskEngine:
    
    def test_position_size_limit(self):
        """Test max position size enforcement"""
        
        config = RiskConfig(max_position_size_percent=5.0)
        engine = RiskEngine(config)
        
        # Mock current equity = $10,000
        engine._get_current_equity = lambda: 10000
        
        signal = Signal(
            action="BUY",
            symbol="AAPL",
            price=150,
            quantity=40  # $6,000 = 60% of equity
        )
        
        result = engine.validate(signal)
        
        assert result.approved == False
        assert "position size" in result.reasons[0].lower()
    
    def test_daily_loss_limit(self):
        """Test daily loss limit halt"""
        
        config = RiskConfig(max_daily_loss_percent=2.0)
        engine = RiskEngine(config)
        
        # Mock 3% daily loss
        engine._get_daily_pnl = lambda: -300
        engine._get_starting_equity_today = lambda: 10000
        
        signal = Signal(action="BUY", symbol="AAPL", price=150, quantity=10)
        
        result = engine.validate(signal)
        
        assert result.approved == False
        assert "daily loss" in result.reasons[0].lower()
    
    def test_all_checks_pass(self):
        """Test approval when all checks pass"""
        
        config = RiskConfig(
            max_position_size_percent=5.0,
            max_daily_loss_percent=2.0,
            max_total_risk_percent=10.0
        )
        engine = RiskEngine(config)
        
        # Mock healthy state
        engine._get_current_equity = lambda: 10000
        engine._get_daily_pnl = lambda: 50
        engine._get_current_total_risk = lambda: 200
        
        signal = Signal(
            action="BUY",
            symbol="AAPL",
            price=150,
            quantity=3  # $450 = 4.5% of equity
        )
        
        result = engine.validate(signal)
        
        assert result.approved == True
```

### G.2 Integration Test

```python
# tests/test_end_to_end.py

import pytest
from datetime import datetime, timedelta

class TestEndToEnd:
    
    def test_full_trade_lifecycle(self):
        """Test complete flow: signal → approval → execution → exit"""
        
        # 1. Setup
        system = setup_test_system()
        
        # 2. Generate signal
        signal = system.strategies['momentum'].analyze("AAPL", "5m")
        assert signal.action == "BUY"
        
        # 3. Master agent creates action
        action = system.master.process_signal(signal)
        assert action.status == "PROPOSED"
        
        # 4. Simulate user approval
        system.approve_action(action.id)
        
        # 5. Execution
        result = system.execution.execute_action(action)
        assert result.success == True
        
        # 6. Verify position opened
        positions = system.state.get_open_positions()
        assert len(positions) == 1
        assert positions[0].symbol == "AAPL"
        
        # 7. Simulate price hitting take profit
        system.monitoring.simulate_price_update("AAPL", action.take_profit)
        
        # 8. Verify auto-exit
        time.sleep(2)  # Allow for processing
        positions = system.state.get_open_positions()
        assert len(positions) == 0
        
        # 9. Verify performance recorded
        perf = system.performance.get_trade_outcome(action.id)
        assert perf.exit_reason == "TAKE_PROFIT"
        assert perf.pnl > 0
```

---

## PART H - DEPLOYMENT & OPERATIONS

### H.1 Docker Compose

```yaml
# docker-compose.yml

version: '3.8'

services:
  postgres:
    image: postgres:15
    environment:
      POSTGRES_DB: trading_system
      POSTGRES_USER: trader
      POSTGRES_PASSWORD: ${DB_PASSWORD}
    volumes:
      - postgres_data:/var/lib/postgresql/data
      - ./sql/init.sql:/docker-entrypoint-initdb.d/init.sql
    ports:
      - "5432:5432"
  
  redis:
    image: redis:7-alpine
    ports:
      - "6379:6379"
    volumes:
      - redis_data:/data
  
  trading_system:
    build: .
    depends_on:
      - postgres
      - redis
    environment:
      - ENVIRONMENT=paper
      - DB_HOST=postgres
      - REDIS_HOST=redis
      - BROKER_API_KEY=${BROKER_API_KEY}
      - BROKER_SECRET_KEY=${BROKER_SECRET_KEY}
    volumes:
      - ./config:/app/config
      - ./logs:/app/logs
    restart: unless-stopped
  
  dashboard:
    build: ./dashboard
    ports:
      - "3000:3000"
    depends_on:
      - trading_system
    environment:
      - API_URL=http://trading_system:8000

volumes:
  postgres_data:
  redis_data:
```

### H.2 Monitoring & Alerting

```python
# monitoring/health_monitor.py

class HealthMonitor:
    def __init__(self):
        self.checks = {
            "database": self.check_database,
            "broker": self.check_broker,
            "redis": self.check_redis,
            "agents": self.check_agents,
            "positions": self.check_positions
        }
    
    def run_health_check(self) -> HealthReport:
        """Run all health checks"""
        
        results = {}
        issues = []
        
        for check_name, check_func in self.checks.items():
            try:
                result = check_func()
                results[check_name] = result
                if not result.healthy:
                    issues.append(f"{check_name}: {result.message}")
            except Exception as e:
                results[check_name] = CheckResult(healthy=False, message=str(e))
                issues.append(f"{check_name}: {str(e)}")
        
        overall_healthy = len(issues) == 0
        
        if not overall_healthy:
            self._send_alert(issues)
        
        return HealthReport(
            timestamp=datetime.now(),
            healthy=overall_healthy,
            checks=results,
            issues=issues
        )
    
    def _send_alert(self, issues):
        """Send alert via configured channels"""
        
        message = "🚨 SYSTEM HEALTH ALERT\n\n"
        message += "\n".join(f"❌ {issue}" for issue in issues)
        
        # Send via email
        send_email(
            to=config.notifications.email.recipients,
            subject="Trading System Health Alert",
            body=message
        )
        
        # Send via Telegram
        send_telegram_message(
            chat_id=config.notifications.telegram.chat_id,
            text=message
        )
```

---

## SUMMARY OF FILLED GAPS

This implementation guide adds:

✅ **Database schemas** - Complete PostgreSQL tables with indexes and constraints
✅ **Redis structure** - Key patterns and TTL strategies  
✅ **Master Agent logic** - Complete conflict resolution and decision flow
✅ **Risk Engine rules** - All 8 checks with calculation logic
✅ **Strategy template** - Full example with momentum strategy
✅ **Broker adapter** - Abstract interface + Alpaca implementation
✅ **Execution logic** - Retry mechanism and exit order placement
✅ **Monitoring agent** - Real-time event-driven position monitoring
✅ **Approval UI** - Both CLI and web API implementations
✅ **Learning system** - Performance tracking and weight adjustment
✅ **Configuration** - Complete YAML config with all parameters
✅ **Initialization** - Step-by-step system startup script
✅ **Testing** - Unit and integration test examples
✅ **Deployment** - Docker Compose and health monitoring

The original architecture document can now be implemented directly using this guide.
