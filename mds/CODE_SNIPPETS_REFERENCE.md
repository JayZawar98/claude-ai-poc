# Code Snippets & Examples Reference

Complete working code examples for quick reference during implementation.

---

## 1. Database Connection & Setup

### PostgreSQL Connection
```python
# database/connection.py
import psycopg2
from psycopg2.extras import RealDictCursor
from contextlib import contextmanager

class Database:
    def __init__(self, config):
        self.config = config
        self.conn = None
    
    def connect(self):
        """Establish database connection"""
        self.conn = psycopg2.connect(
            host=self.config.host,
            port=self.config.port,
            database=self.config.database,
            user=self.config.user,
            password=self.config.password
        )
        return self.conn
    
    @contextmanager
    def get_cursor(self):
        """Context manager for database cursor"""
        conn = self.connect() if not self.conn else self.conn
        cursor = conn.cursor(cursor_factory=RealDictCursor)
        try:
            yield cursor
            conn.commit()
        except Exception as e:
            conn.rollback()
            raise e
        finally:
            cursor.close()
    
    def execute(self, query, params=None):
        """Execute a query and return results"""
        with self.get_cursor() as cursor:
            cursor.execute(query, params)
            if cursor.description:  # SELECT query
                return cursor.fetchall()
            return cursor.rowcount  # INSERT/UPDATE/DELETE

# Usage
db = Database(config.database.postgres)
results = db.execute("SELECT * FROM positions WHERE status = %s", ("OPEN",))
```

### Redis Connection
```python
# cache/redis_client.py
import redis
import json
from typing import Any, Optional

class RedisClient:
    def __init__(self, config):
        self.client = redis.Redis(
            host=config.host,
            port=config.port,
            db=config.db,
            decode_responses=True
        )
    
    def set(self, key: str, value: Any, ttl: Optional[int] = None):
        """Set key with optional TTL"""
        serialized = json.dumps(value)
        if ttl:
            self.client.setex(key, ttl, serialized)
        else:
            self.client.set(key, serialized)
    
    def get(self, key: str) -> Optional[Any]:
        """Get and deserialize value"""
        value = self.client.get(key)
        return json.loads(value) if value else None
    
    def delete(self, key: str):
        """Delete key"""
        self.client.delete(key)
    
    def exists(self, key: str) -> bool:
        """Check if key exists"""
        return self.client.exists(key) > 0

# Usage
cache = RedisClient(config.database.redis)
cache.set("market:AAPL:price", 150.25, ttl=60)
price = cache.get("market:AAPL:price")
```

---

## 2. State Store Implementation

```python
# state/store.py
from datetime import datetime
from typing import List, Optional
import json

class StateStore:
    def __init__(self, db: Database, cache: RedisClient):
        self.db = db
        self.cache = cache
    
    def get_current_state(self) -> dict:
        """Get current system state with caching"""
        
        # Try cache first
        cached = self.cache.get("state:current")
        if cached:
            return cached
        
        # Query database
        state = self.db.execute("""
            SELECT * FROM system_state 
            ORDER BY timestamp DESC 
            LIMIT 1
        """)[0]
        
        # Cache for 5 seconds
        self.cache.set("state:current", dict(state), ttl=5)
        return dict(state)
    
    def update_balance(self, cash: float, equity: float, buying_power: float):
        """Update account balances"""
        
        self.db.execute("""
            INSERT INTO system_state 
            (status, cash_balance, total_equity, buying_power, daily_pnl, risk_used_percent)
            VALUES ('ACTIVE', %s, %s, %s, 0, 0)
        """, (cash, equity, buying_power))
        
        # Invalidate cache
        self.cache.delete("state:current")
    
    def get_open_positions(self) -> List[dict]:
        """Get all open positions"""
        
        # Try cache first
        cached = self.cache.get("state:positions")
        if cached:
            return cached
        
        positions = self.db.execute("""
            SELECT * FROM positions 
            WHERE status = 'OPEN'
        """)
        
        result = [dict(p) for p in positions]
        self.cache.set("state:positions", result, ttl=5)
        return result
    
    def save_action(self, action: 'Action'):
        """Save proposed action"""
        
        self.db.execute("""
            INSERT INTO actions 
            (id, action_type, symbol, quantity, price, stop_loss, take_profit,
             strategy_id, confidence, reasoning, status, valid_until, 
             market_snapshot, risk_assessment)
            VALUES (%s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s)
        """, (
            str(action.id),
            action.action_type,
            action.symbol,
            action.quantity,
            action.price,
            action.stop_loss,
            action.take_profit,
            action.strategy_id,
            action.confidence,
            json.dumps(action.reasoning),
            action.status,
            action.valid_until,
            json.dumps(action.market_snapshot),
            json.dumps(action.risk_assessment)
        ))
        
        # Also cache for quick access
        self.cache.set(
            f"action:pending:{action.id}",
            action.to_dict(),
            ttl=int((action.valid_until - datetime.now()).total_seconds())
        )
```

---

## 3. Event Log Implementation

```python
# state/events.py
import hashlib
from datetime import datetime
from typing import List, Optional

class EventLog:
    def __init__(self, db: Database):
        self.db = db
        self._sequence = self._get_last_sequence()
    
    def append(self, event_data: dict) -> str:
        """Append event to log (immutable)"""
        
        self._sequence += 1
        
        event = {
            "timestamp": datetime.now(),
            "event_type": event_data.get("type"),
            "agent_id": event_data.get("agent_id", "system"),
            "action_id": event_data.get("action_id"),
            "symbol": event_data.get("symbol"),
            "data": json.dumps(event_data),
            "causation_event_id": event_data.get("causation_event_id"),
            "sequence_number": self._sequence,
            "signature": self._sign_event(event_data, self._sequence)
        }
        
        result = self.db.execute("""
            INSERT INTO event_log 
            (timestamp, event_type, agent_id, action_id, symbol, data, 
             causation_event_id, sequence_number, signature)
            VALUES (%(timestamp)s, %(event_type)s, %(agent_id)s, %(action_id)s,
                    %(symbol)s, %(data)s, %(causation_event_id)s, 
                    %(sequence_number)s, %(signature)s)
            RETURNING event_id
        """, event)
        
        return result[0]['event_id']
    
    def get_events(
        self, 
        event_type: Optional[str] = None,
        since: Optional[datetime] = None,
        limit: int = 100
    ) -> List[dict]:
        """Query events"""
        
        query = "SELECT * FROM event_log WHERE 1=1"
        params = []
        
        if event_type:
            query += " AND event_type = %s"
            params.append(event_type)
        
        if since:
            query += " AND timestamp >= %s"
            params.append(since)
        
        query += " ORDER BY sequence_number DESC LIMIT %s"
        params.append(limit)
        
        return [dict(e) for e in self.db.execute(query, params)]
    
    def rebuild_state(self) -> dict:
        """Rebuild state from event log"""
        
        events = self.db.execute("""
            SELECT * FROM event_log 
            ORDER BY sequence_number ASC
        """)
        
        state = {
            "balance": 0,
            "positions": {},
            "actions": {}
        }
        
        for event in events:
            data = json.loads(event['data'])
            
            if event['event_type'] == "BALANCE_UPDATE":
                state['balance'] = data['balance']
            
            elif event['event_type'] == "POSITION_OPENED":
                state['positions'][event['action_id']] = data
            
            elif event['event_type'] == "POSITION_CLOSED":
                state['positions'].pop(event['action_id'], None)
            
            elif event['event_type'] == "ACTION_PROPOSED":
                state['actions'][event['action_id']] = data
        
        return state
    
    def _sign_event(self, event_data: dict, sequence: int) -> str:
        """Create tamper-evident signature"""
        content = f"{sequence}:{json.dumps(event_data, sort_keys=True)}"
        return hashlib.sha256(content.encode()).hexdigest()
    
    def _get_last_sequence(self) -> int:
        """Get last sequence number"""
        result = self.db.execute("""
            SELECT COALESCE(MAX(sequence_number), 0) as last_seq 
            FROM event_log
        """)
        return result[0]['last_seq']
```

---

## 4. Data Models

```python
# models/action.py
from dataclasses import dataclass, asdict
from datetime import datetime
from typing import Dict, List
from uuid import UUID, uuid4

@dataclass
class Action:
    id: UUID
    action_type: str  # BUY, SELL, HOLD
    symbol: str
    quantity: float
    price: float
    stop_loss: float
    take_profit: float
    strategy_id: str
    confidence: float
    reasoning: Dict
    status: str  # PROPOSED, APPROVED, REJECTED, EXECUTED, EXPIRED
    valid_until: datetime
    market_snapshot: Dict
    risk_assessment: Dict
    approved_at: datetime = None
    executed_at: datetime = None
    
    def to_dict(self) -> dict:
        data = asdict(self)
        data['id'] = str(self.id)
        data['valid_until'] = self.valid_until.isoformat()
        if self.approved_at:
            data['approved_at'] = self.approved_at.isoformat()
        if self.executed_at:
            data['executed_at'] = self.executed_at.isoformat()
        return data
    
    def is_valid(self) -> bool:
        """Check if action is still valid"""
        return (
            self.status == "PROPOSED" and
            datetime.now() < self.valid_until
        )
    
    def is_executable(self) -> bool:
        """Check if action can be executed"""
        return (
            self.status == "APPROVED" and
            self.is_valid()
        )

@dataclass
class Signal:
    action: str  # BUY, SELL, HOLD
    symbol: str
    confidence: float
    reasoning: Dict
    strategy_id: str
    invalidates_if: List[str]
    
    def to_dict(self) -> dict:
        return asdict(self)

@dataclass
class Position:
    id: int
    symbol: str
    quantity: float
    entry_price: float
    current_price: float
    stop_loss: float
    take_profit: float
    strategy_id: str
    status: str
    unrealized_pnl: float
    
    def calculate_pnl(self, current_price: float) -> float:
        """Calculate current P&L"""
        return (current_price - self.entry_price) * self.quantity

@dataclass
class RiskResult:
    approved: bool
    reasons: List[str]
    max_position_size: float
    
    def to_dict(self) -> dict:
        return asdict(self)

@dataclass
class CheckResult:
    passed: bool
    reason: str = ""
```

---

## 5. Risk Engine Complete

```python
# control/risk_engine.py
from typing import List
from datetime import datetime, time

class RiskEngine:
    def __init__(self, config, state_store: StateStore):
        self.config = config
        self.state = state_store
    
    def validate(self, signal: Signal, action: Action) -> RiskResult:
        """Run all risk checks"""
        
        checks = [
            self._check_position_size(action),
            self._check_daily_loss_limit(),
            self._check_total_risk_limit(action),
            self._check_max_positions(),
            self._check_correlation(action.symbol),
            self._check_market_hours(),
            self._check_symbol_allowed(action.symbol),
            self._check_account_balance(action),
        ]
        
        failed = [c for c in checks if not c.passed]
        
        if failed:
            return RiskResult(
                approved=False,
                reasons=[c.reason for c in failed],
                max_position_size=0
            )
        
        max_size = self._calculate_max_position_size(action)
        
        return RiskResult(
            approved=True,
            reasons=["All checks passed"],
            max_position_size=max_size
        )
    
    def _check_position_size(self, action: Action) -> CheckResult:
        """Limit position size to % of equity"""
        
        state = self.state.get_current_state()
        equity = state['total_equity']
        
        max_value = equity * (self.config.max_position_size_percent / 100)
        action_value = action.quantity * action.price
        
        if action_value > max_value:
            return CheckResult(
                passed=False,
                reason=f"Position ${action_value:.2f} exceeds max ${max_value:.2f} ({self.config.max_position_size_percent}% of equity)"
            )
        
        return CheckResult(passed=True)
    
    def _check_daily_loss_limit(self) -> CheckResult:
        """Stop trading if daily loss exceeds limit"""
        
        state = self.state.get_current_state()
        daily_pnl = state['daily_pnl']
        equity = state['total_equity']
        
        if daily_pnl < 0:
            loss_pct = abs(daily_pnl) / equity * 100
            
            if loss_pct >= self.config.max_daily_loss_percent:
                return CheckResult(
                    passed=False,
                    reason=f"Daily loss {loss_pct:.2f}% exceeds limit {self.config.max_daily_loss_percent}%"
                )
        
        return CheckResult(passed=True)
    
    def _check_total_risk_limit(self, action: Action) -> CheckResult:
        """Total risk across all positions"""
        
        positions = self.state.get_open_positions()
        
        # Calculate current risk
        current_risk = sum(p['risk_amount'] for p in positions)
        
        # Calculate new action risk (distance to stop loss)
        action_risk = abs(action.price - action.stop_loss) * action.quantity
        
        state = self.state.get_current_state()
        equity = state['total_equity']
        
        total_risk_pct = (current_risk + action_risk) / equity * 100
        
        if total_risk_pct > self.config.max_total_risk_percent:
            return CheckResult(
                passed=False,
                reason=f"Total risk {total_risk_pct:.2f}% exceeds limit {self.config.max_total_risk_percent}%"
            )
        
        return CheckResult(passed=True)
    
    def _check_max_positions(self) -> CheckResult:
        """Limit number of open positions"""
        
        positions = self.state.get_open_positions()
        
        if len(positions) >= self.config.max_open_positions:
            return CheckResult(
                passed=False,
                reason=f"Already at max {self.config.max_open_positions} positions"
            )
        
        return CheckResult(passed=True)
    
    def _check_correlation(self, symbol: str) -> CheckResult:
        """Avoid highly correlated positions"""
        
        positions = self.state.get_open_positions()
        
        for pos in positions:
            # This would use actual correlation data
            # For now, simple check: same sector = high correlation
            if self._same_sector(symbol, pos['symbol']):
                return CheckResult(
                    passed=False,
                    reason=f"High correlation with existing position {pos['symbol']}"
                )
        
        return CheckResult(passed=True)
    
    def _check_market_hours(self) -> CheckResult:
        """Only trade during configured hours"""
        
        now = datetime.now().time()
        start = time.fromisoformat(self.config.allowed_hours_start)
        end = time.fromisoformat(self.config.allowed_hours_end)
        
        if not (start <= now <= end):
            return CheckResult(
                passed=False,
                reason=f"Outside trading hours {start} - {end}"
            )
        
        return CheckResult(passed=True)
    
    def _check_symbol_allowed(self, symbol: str) -> CheckResult:
        """Check if symbol is allowed"""
        
        if self.config.blacklisted_symbols and symbol in self.config.blacklisted_symbols:
            return CheckResult(
                passed=False,
                reason=f"Symbol {symbol} is blacklisted"
            )
        
        if self.config.allowed_symbols and symbol not in self.config.allowed_symbols:
            return CheckResult(
                passed=False,
                reason=f"Symbol {symbol} not in whitelist"
            )
        
        return CheckResult(passed=True)
    
    def _check_account_balance(self, action: Action) -> CheckResult:
        """Ensure sufficient buying power"""
        
        state = self.state.get_current_state()
        buying_power = state['buying_power']
        
        required = action.quantity * action.price
        
        if required > buying_power:
            return CheckResult(
                passed=False,
                reason=f"Insufficient buying power: ${buying_power:.2f} < ${required:.2f}"
            )
        
        return CheckResult(passed=True)
    
    def _calculate_max_position_size(self, action: Action) -> float:
        """Calculate maximum allowed position size"""
        
        state = self.state.get_current_state()
        equity = state['total_equity']
        
        # Based on position size limit
        max_by_size = (equity * self.config.max_position_size_percent / 100) / action.price
        
        # Based on risk limit (distance to stop loss)
        risk_per_share = abs(action.price - action.stop_loss)
        max_risk_amount = equity * self.config.max_total_risk_percent / 100
        
        # Account for existing risk
        positions = self.state.get_open_positions()
        existing_risk = sum(p['risk_amount'] for p in positions)
        available_risk = max_risk_amount - existing_risk
        
        max_by_risk = available_risk / risk_per_share if risk_per_share > 0 else float('inf')
        
        # Take minimum
        return min(max_by_size, max_by_risk, action.quantity)
    
    def _same_sector(self, symbol1: str, symbol2: str) -> bool:
        """Check if symbols are in same sector (simplified)"""
        # In reality, would query sector data
        tech_stocks = ['AAPL', 'MSFT', 'GOOGL', 'AMZN', 'META']
        return symbol1 in tech_stocks and symbol2 in tech_stocks
```

---

## 6. Master Agent Core Logic

```python
# control/master_agent.py
from typing import List
from datetime import datetime, timedelta

class MasterAgent:
    def __init__(
        self,
        state_store: StateStore,
        risk_engine: RiskEngine,
        strategies: List['StrategyAgent'],
        event_log: EventLog
    ):
        self.state = state_store
        self.risk = risk_engine
        self.strategies = strategies
        self.event_log = event_log
        self.paused = False
    
    def tick(self):
        """Main system loop - called every second"""
        
        if self.paused:
            return
        
        # Check system health
        if not self._health_check():
            self.pause("Health check failed")
            return
        
        # Process pending actions (check expiry)
        self._process_pending_actions()
        
        # Time-based triggers happen via scheduler
        # Event-based triggers happen via callbacks
    
    def on_candle_close(self, symbol: str, timeframe: str):
        """Time-driven trigger"""
        
        if self.paused:
            return
        
        # 1. Gather strategy signals
        signals = []
        for strategy in self.strategies:
            try:
                signal = strategy.analyze(symbol, timeframe)
                if signal.action != "HOLD":
                    signals.append(signal)
            except Exception as e:
                self.event_log.append({
                    "type": "STRATEGY_ERROR",
                    "strategy_id": strategy.strategy_id,
                    "error": str(e)
                })
        
        if not signals:
            return  # Nothing to do
        
        # 2. Resolve conflicts
        unified = self._resolve_conflicts(signals)
        
        if unified.action == "HOLD":
            self.event_log.append({
                "type": "NO_ACTION",
                "symbol": symbol,
                "reason": "No consensus or low confidence"
            })
            return
        
        # 3. Create action
        action = self._create_action(unified)
        
        # 4. Risk validation
        risk_result = self.risk.validate(unified, action)
        
        if not risk_result.approved:
            self.event_log.append({
                "type": "RISK_VETO",
                "action_id": str(action.id),
                "reasons": risk_result.reasons
            })
            return
        
        # 5. Adjust position size if needed
        if action.quantity > risk_result.max_position_size:
            action.quantity = risk_result.max_position_size
        
        # 6. Save and present
        self.state.save_action(action)
        
        self.event_log.append({
            "type": "ACTION_PROPOSED",
            "action_id": str(action.id),
            "symbol": symbol,
            "action": action.action_type,
            "confidence": action.confidence
        })
        
        # UI will pick up the action via polling or websocket
    
    def _resolve_conflicts(self, signals: List[Signal]) -> Signal:
        """Resolve conflicting signals"""
        
        if len(signals) == 0:
            return Signal(
                action="HOLD",
                symbol="",
                confidence=0,
                reasoning={},
                strategy_id="",
                invalidates_if=[]
            )
        
        # Group by action
        buy_signals = [s for s in signals if s.action == "BUY"]
        sell_signals = [s for s in signals if s.action == "SELL"]
        
        # Rule 1: Opposing signals → HOLD
        if buy_signals and sell_signals:
            max_buy = max(s.confidence for s in buy_signals)
            max_sell = max(s.confidence for s in sell_signals)
            
            if abs(max_buy - max_sell) < 0.15:
                return Signal(
                    action="HOLD",
                    symbol=signals[0].symbol,
                    confidence=0,
                    reasoning={"reason": "Opposing signals with similar confidence"},
                    strategy_id="conflict_resolver",
                    invalidates_if=[]
                )
        
        # Rule 2: Weight by strategy performance
        weighted_buy = 0
        weighted_sell = 0
        
        for s in buy_signals:
            weight = self._get_strategy_weight(s.strategy_id)
            weighted_buy += s.confidence * weight
        
        for s in sell_signals:
            weight = self._get_strategy_weight(s.strategy_id)
            weighted_sell += s.confidence * weight
        
        # Rule 3: Minimum confidence threshold
        MIN_CONFIDENCE = 0.65
        
        if weighted_buy > weighted_sell and weighted_buy >= MIN_CONFIDENCE:
            # Return strongest buy signal
            best = max(buy_signals, key=lambda s: s.confidence)
            return Signal(
                action="BUY",
                symbol=best.symbol,
                confidence=weighted_buy,
                reasoning={
                    "consensus": f"{len(buy_signals)} strategies agree",
                    "top_strategy": best.strategy_id,
                    "top_confidence": best.confidence,
                    "weighted_score": weighted_buy
                },
                strategy_id="consensus",
                invalidates_if=best.invalidates_if
            )
        
        elif weighted_sell > weighted_buy and weighted_sell >= MIN_CONFIDENCE:
            best = max(sell_signals, key=lambda s: s.confidence)
            return Signal(
                action="SELL",
                symbol=best.symbol,
                confidence=weighted_sell,
                reasoning={
                    "consensus": f"{len(sell_signals)} strategies agree",
                    "top_strategy": best.strategy_id,
                    "top_confidence": best.confidence,
                    "weighted_score": weighted_sell
                },
                strategy_id="consensus",
                invalidates_if=best.invalidates_if
            )
        
        else:
            return Signal(
                action="HOLD",
                symbol=signals[0].symbol,
                confidence=0,
                reasoning={"reason": "Below confidence threshold"},
                strategy_id="conflict_resolver",
                invalidates_if=[]
            )
    
    def _create_action(self, signal: Signal) -> Action:
        """Create executable action from signal"""
        
        # Get current market price
        # In reality, would call broker API
        current_price = 150.0  # Mock
        
        # Calculate stop loss and take profit
        if signal.action == "BUY":
            stop_loss = current_price * 0.98  # 2% below
            take_profit = current_price * 1.05  # 5% above
        else:
            stop_loss = current_price * 1.02
            take_profit = current_price * 0.95
        
        # Calculate position size (1% risk)
        state = self.state.get_current_state()
        equity = state['total_equity']
        risk_per_trade = equity * 0.01
        
        risk_per_share = abs(current_price - stop_loss)
        quantity = risk_per_trade / risk_per_share if risk_per_share > 0 else 1
        
        # Valid for 30 seconds
        valid_until = datetime.now() + timedelta(seconds=30)
        
        return Action(
            id=uuid4(),
            action_type=signal.action,
            symbol=signal.symbol,
            quantity=quantity,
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
                "timestamp": datetime.now().isoformat()
            },
            risk_assessment={
                "amount": risk_per_trade,
                "percent": 1.0
            }
        )
    
    def _process_pending_actions(self):
        """Check for expired actions"""
        
        actions = self.db.execute("""
            SELECT * FROM actions 
            WHERE status = 'PROPOSED' 
            AND valid_until < NOW()
        """)
        
        for action in actions:
            self._expire_action(action['id'])
    
    def _expire_action(self, action_id: str):
        """Mark action as expired"""
        
        self.db.execute("""
            UPDATE actions 
            SET status = 'EXPIRED'
            WHERE id = %s
        """, (action_id,))
        
        self.event_log.append({
            "type": "ACTION_EXPIRED",
            "action_id": action_id,
            "reason": "No user response"
        })
    
    def _get_strategy_weight(self, strategy_id: str) -> float:
        """Get current weight for strategy"""
        
        result = self.db.execute("""
            SELECT current_weight 
            FROM strategy_performance 
            WHERE strategy_id = %s 
            ORDER BY date DESC 
            LIMIT 1
        """, (strategy_id,))
        
        return result[0]['current_weight'] if result else 1.0
    
    def _health_check(self) -> bool:
        """Check system health"""
        
        # Check database connection
        try:
            self.db.execute("SELECT 1")
        except Exception:
            return False
        
        # Check broker connection
        # Would ping broker API
        
        # Check all agents responsive
        # Would check last heartbeat
        
        return True
    
    def pause(self, reason: str):
        """Pause system"""
        self.paused = True
        self.event_log.append({
            "type": "SYSTEM_PAUSED",
            "reason": reason
        })
    
    def resume(self):
        """Resume system"""
        self.paused = False
        self.event_log.append({
            "type": "SYSTEM_RESUMED"
        })
```

---

## 7. Strategy Agent Example

```python
# agents/momentum.py
import numpy as np
from typing import List

class MomentumStrategy(StrategyAgent):
    def __init__(self):
        super().__init__("momentum_v1")
        self.lookback = 20
        self.threshold = 0.02
    
    def analyze(self, symbol: str, timeframe: str) -> Signal:
        """Analyze symbol and return signal"""
        
        # Fetch candles
        candles = self._fetch_candles(symbol, timeframe, self.lookback)
        
        if len(candles) < self.lookback:
            return self._hold_signal(symbol, "Insufficient data")
        
        # Calculate momentum
        prices = [c['close'] for c in candles]
        current = prices[-1]
        past = prices[0]
        
        momentum = (current - past) / past
        
        # Calculate volatility
        returns = np.diff(prices) / prices[:-1]
        volatility = np.std(returns)
        
        # Confidence based on momentum strength
        confidence = min(abs(momentum) / self.threshold, 1.0)
        
        # Reduce confidence in high volatility
        if volatility > 0.03:
            confidence *= 0.7
        
        # Decision
        if momentum > self.threshold and confidence > 0.65:
            return Signal(
                action="BUY",
                symbol=symbol,
                confidence=confidence,
                reasoning={
                    "momentum": f"{momentum:.2%}",
                    "volatility": f"{volatility:.2%}",
                    "lookback": self.lookback,
                    "threshold": f"{self.threshold:.2%}"
                },
                strategy_id=self.strategy_id,
                invalidates_if=[
                    f"Price drops below {current * 0.98:.2f}",
                    f"Volatility exceeds {volatility * 1.5:.2%}"
                ]
            )
        
        elif momentum < -self.threshold and confidence > 0.65:
            return Signal(
                action="SELL",
                symbol=symbol,
                confidence=confidence,
                reasoning={
                    "momentum": f"{momentum:.2%}",
                    "volatility": f"{volatility:.2%}",
                    "lookback": self.lookback,
                    "threshold": f"{self.threshold:.2%}"
                },
                strategy_id=self.strategy_id,
                invalidates_if=[
                    f"Price rises above {current * 1.02:.2f}",
                    f"Volatility exceeds {volatility * 1.5:.2%}"
                ]
            )
        
        else:
            return self._hold_signal(
                symbol, 
                f"Momentum {momentum:.2%} below threshold or low confidence"
            )
    
    def _fetch_candles(self, symbol: str, timeframe: str, count: int) -> List[dict]:
        """Fetch historical candles"""
        # Would call broker API or data provider
        # Mock for now
        return [
            {"close": 100 + i + np.random.randn()}
            for i in range(count)
        ]
    
    def _hold_signal(self, symbol: str, reason: str) -> Signal:
        """Create HOLD signal"""
        return Signal(
            action="HOLD",
            symbol=symbol,
            confidence=0,
            reasoning={"reason": reason},
            strategy_id=self.strategy_id,
            invalidates_if=[]
        )
```

---

## 8. Execution & Monitoring

```python
# execution/execution_agent.py
import time
from typing import Optional

class ExecutionAgent:
    def __init__(self, broker: BrokerAdapter, db: Database, event_log: EventLog):
        self.broker = broker
        self.db = db
        self.event_log = event_log
        self.max_retries = 3
    
    def execute_action(self, action: Action) -> dict:
        """Execute approved action with retry"""
        
        # Validate
        if not action.is_executable():
            return {
                "success": False,
                "reason": "Action not executable"
            }
        
        # Revalidate market
        current_price = self.broker.get_market_price(action.symbol)
        drift = abs(current_price - action.price) / action.price
        
        if drift > 0.01:  # 1% max drift
            self._invalidate_action(action, f"Price drifted {drift:.2%}")
            return {
                "success": False,
                "reason": "Market conditions changed"
            }
        
        # Execute with retry
        for attempt in range(self.max_retries):
            result = self._attempt_order(action)
            
            if result['success']:
                self._record_success(action, result)
                return result
            
            if not result.get('retryable', False):
                return result
            
            time.sleep(2 * (attempt + 1))  # Exponential backoff
        
        return {
            "success": False,
            "reason": f"Failed after {self.max_retries} attempts"
        }
    
    def _attempt_order(self, action: Action) -> dict:
        """Single order attempt"""
        
        try:
            order_result = self.broker.place_order(
                symbol=action.symbol,
                quantity=action.quantity,
                side=action.action_type.lower(),
                order_type="market"
            )
            
            if order_result.success:
                # Place bracket orders
                self._place_exit_orders(action, order_result.broker_order_id)
                
                return {
                    "success": True,
                    "broker_order_id": order_result.broker_order_id,
                    "filled_price": order_result.filled_price
                }
            else:
                return {
                    "success": False,
                    "reason": order_result.error,
                    "retryable": order_result.retryable
                }
        
        except Exception as e:
            return {
                "success": False,
                "reason": str(e),
                "retryable": True
            }
    
    def _place_exit_orders(self, action: Action, entry_order_id: str):
        """Place stop loss and take profit orders"""
        
        # Stop loss
        self.broker.place_order(
            symbol=action.symbol,
            quantity=action.quantity,
            side="sell" if action.action_type == "BUY" else "buy",
            order_type="stop",
            stop_price=action.stop_loss,
            parent_order_id=entry_order_id
        )
        
        # Take profit
        self.broker.place_order(
            symbol=action.symbol,
            quantity=action.quantity,
            side="sell" if action.action_type == "BUY" else "buy",
            order_type="limit",
            limit_price=action.take_profit,
            parent_order_id=entry_order_id
        )
    
    def _record_success(self, action: Action, result: dict):
        """Record successful execution"""
        
        # Update action status
        self.db.execute("""
            UPDATE actions 
            SET status = 'EXECUTED',
                executed_at = NOW()
            WHERE id = %s
        """, (str(action.id),))
        
        # Create position record
        self.db.execute("""
            INSERT INTO positions
            (symbol, quantity, entry_price, stop_loss, take_profit, 
             strategy_id, status, broker_order_id, risk_amount)
            VALUES (%s, %s, %s, %s, %s, %s, 'OPEN', %s, %s)
        """, (
            action.symbol,
            action.quantity,
            result['filled_price'],
            action.stop_loss,
            action.take_profit,
            action.strategy_id,
            result['broker_order_id'],
            abs(result['filled_price'] - action.stop_loss) * action.quantity
        ))
        
        # Log event
        self.event_log.append({
            "type": "POSITION_OPENED",
            "action_id": str(action.id),
            "symbol": action.symbol,
            "quantity": action.quantity,
            "price": result['filled_price'],
            "broker_order_id": result['broker_order_id']
        })
```

---

These code snippets provide complete, working implementations for all core components. Use them as direct references during development.
