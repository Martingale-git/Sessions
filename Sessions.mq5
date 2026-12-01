//+------------------------------------------------------------------+
//|                                                      Sessions.mq5 |
//|                    Independent session momentum Expert Advisor   |
//+------------------------------------------------------------------+
#property copyright "Martingale-git"
#property version   "1.00"
#property strict

//=== INSTRUMENTS ===
input string TradeSymbol1 = "BTCUSD";
input string TradeSymbol2 = "ETHUSD";
input string TradeSymbol3 = "NAS100";
input string TradeSymbol4 = "GDX.US";

//=== SESSION AND ENTRY ===
input int    EntryDelayMinutes = 5;
input int    EntryWindowMinutes = 2;
input int    MinimumMinutesBeforeSessionClose = 10;
input int    TopInstruments = 3;
input int    MinHistorySessions = 10;
input int    BrokerGmtOffsetHours = 99;
input int    SessionAtrPeriod = 5;
input double EntryNoiseAtrFraction = 0.05;
input double EntryMomentumPercentile = 0.0;
input int    MaxTradesPerSymbolPerSession = 2;
input int    ReentryDelayMinutes = 5;

//=== REVERSAL AND TRAILING ===
input int    ReversalBars = 2;
input double ReversalAtrFraction = 0.25;
input int    Aligned24hReversalBars = 3;
input double Aligned24hReversalAtrFraction = 0.50;
input int    Aligned7DReversalBars = 4;
input double Aligned7DReversalAtrFraction = 0.75;
input double TrailAtrFraction = 0.50;

//=== EXECUTION AND RISK ===
input ulong  MagicNumber = 20261201;
input double RiskPerTradeUSD = 50.0;
input double InitialStopAtr = 1.10;
input double ImmediateCostLimitUSD = 10.0;
input double MarginCapPercent = 50.0;
input double MaxDailyLossPercent = 5.0;
input double MaxDrawdownPercent = 50.0;
input int    MaxTickAgeSeconds = 300;
input int    DeviationPoints = 20;
input int    MachineGunSeconds = 60;
input double FridayCloseMinutes = 20.0;
input double SpreadExitMultiple = 2.5;
input bool   UseBrokerStop = true;

#include "Include\SessionsStats.mqh"
#include "Include\SessionsRisk.mqh"

struct SInstrumentState {
    string   symbol;
    datetime sessionStart;
    datetime sessionEnd;
    int      session;
    bool     activeSessionSeen;
    bool     entryWindowProcessed;
    bool     ranked;
    int      trades;
    datetime lastOrderTime;
    datetime reentryAt;

    ulong    positionTicket;
    int      direction;
    double   entryPrice;
    double   entryAtr;
    double   expectedRangePrice;
    double   bestPrice;
    double   initialStop;
    double   entrySpread;
    bool     trailingActive;
    double   rolling24Pct;
    double   rolling7DPct;
};

CSessionsStatistics SessionStats;
CSessionsRisk Risk;
CTrade Trade;
string Symbols[];
SInstrumentState States[];
datetime LastHistoryRefreshDay = 0;

string DirectionName(int direction) {
    return direction > 0 ? "LONG" : "SHORT";
}

int FindState(string symbol) {
    for(int i = 0; i < ArraySize(States); i++)
        if(States[i].symbol == symbol) return i;
    return -1;
}

void ClearPositionState(int index) {
    States[index].positionTicket = 0;
    States[index].direction = 0;
    States[index].entryPrice = 0.0;
    States[index].entryAtr = 0.0;
    States[index].expectedRangePrice = 0.0;
    States[index].bestPrice = 0.0;
    States[index].initialStop = 0.0;
    States[index].entrySpread = 0.0;
    States[index].trailingActive = false;
    States[index].rolling24Pct = 0.0;
    States[index].rolling7DPct = 0.0;
}

void ResetSessionState(int index, SSessionSnapshot &snapshot) {
    ClearPositionState(index);
    States[index].sessionStart = snapshot.start;
    States[index].sessionEnd = snapshot.end;
    States[index].session = snapshot.session;
    States[index].activeSessionSeen = true;
    States[index].entryWindowProcessed = false;
    States[index].ranked = false;
    States[index].trades = 0;
    States[index].lastOrderTime = 0;
    States[index].reentryAt = 0;
    PrintFormat("[SESSIONS] %s %s started at %s; expected range60 %.3f%%",
                snapshot.symbol, SessionLabels[snapshot.session],
                TimeToString(snapshot.start, TIME_DATE | TIME_MINUTES),
                snapshot.expectedRangePct);
}

bool FindManagedPosition(string symbol, ulong &ticket) {
    ticket = 0;
    for(int i = PositionsTotal() - 1; i >= 0; i--) {
        ulong current = PositionGetTicket(i);
        if(current == 0) continue;
        if(PositionGetString(POSITION_SYMBOL) != symbol) continue;
        if((ulong)PositionGetInteger(POSITION_MAGIC) != MagicNumber) continue;
        ticket = current;
        return true;
    }
    return false;
}

int ManagedPositionCount() {
    int count = 0;
    for(int i = PositionsTotal() - 1; i >= 0; i--) {
        ulong ticket = PositionGetTicket(i);
        if(ticket == 0) continue;
        if((ulong)PositionGetInteger(POSITION_MAGIC) == MagicNumber) count++;
    }
    return count;
}

bool ClosePosition(int index, string reason) {
    ulong ticket = States[index].positionTicket;
    if(ticket == 0 || !PositionSelectByTicket(ticket)) {
        ClearPositionState(index);
        return true;
    }
    string symbol = States[index].symbol;
    if(!Trade.PositionClose(ticket, DeviationPoints)) {
        PrintFormat("[SESSIONS][EXIT-ERROR] %s ticket %I64u %s | %s",
                    symbol, ticket, reason, Trade.ResultRetcodeDescription());
        return false;
    }
    PrintFormat("[SESSIONS][EXIT] %s %s ticket %I64u | %s",
                symbol, DirectionName(States[index].direction), ticket, reason);
    datetime closedAt = TimeTradeServer();
    States[index].lastOrderTime = closedAt;
    ClearPositionState(index);
    States[index].reentryAt = closedAt + ReentryDelayMinutes * 60;
    return true;
}

bool OpenPosition(int index, SSessionSnapshot &snapshot, int direction) {
    string symbol = snapshot.symbol;
    if(States[index].trades >= MaxTradesPerSymbolPerSession) return false;
    if(ManagedPositionCount() >= TopInstruments) return false;
    if(States[index].lastOrderTime > 0 &&
       TimeTradeServer() - States[index].lastOrderTime < MachineGunSeconds) return false;
    if(snapshot.end - TimeTradeServer() <= MinimumMinutesBeforeSessionClose * 60)
        return false;

    ulong existing;
    if(FindManagedPosition(symbol, existing)) return false;

    MqlTick tick;
    if(!SymbolInfoTick(symbol, tick) ||
       TimeTradeServer() - tick.time > MaxTickAgeSeconds) return false;
    double entry = direction > 0 ? tick.ask : tick.bid;
    double stop = direction > 0
                ? entry - snapshot.liveAtr * InitialStopAtr
                : entry + snapshot.liveAtr * InitialStopAtr;
    stop = NormalizeDouble(stop, (int)SymbolInfoInteger(symbol, SYMBOL_DIGITS));

    double volume = 0.0;
    if(!Risk.CanEnter(symbol, entry, stop, direction, volume)) return false;

    double expectedProfit = 0.0;
    double target = direction > 0
                  ? entry + snapshot.open * snapshot.expectedRangePct / 100.0
                  : entry - snapshot.open * snapshot.expectedRangePct / 100.0;
    ENUM_ORDER_TYPE orderType = direction > 0 ? ORDER_TYPE_BUY : ORDER_TYPE_SELL;
    if(!OrderCalcProfit(orderType, symbol, volume, entry, target, expectedProfit) ||
       !MathIsValidNumber(expectedProfit) || expectedProfit <= 0.0) return false;

    double tickSize = SymbolInfoDouble(symbol, SYMBOL_TRADE_TICK_SIZE);
    double tickValue = SymbolInfoDouble(symbol, SYMBOL_TRADE_TICK_VALUE_LOSS);
    if(tickValue <= 0.0) tickValue = SymbolInfoDouble(symbol, SYMBOL_TRADE_TICK_VALUE);
    double immediateCost = (tick.ask - tick.bid) / tickSize * tickValue * volume;
    if(expectedProfit < immediateCost * 3.0) {
        PrintFormat("[SESSIONS][BLOCK] %s expected/session-cost ratio %.2f < 3.00",
                    symbol, expectedProfit / immediateCost);
        return false;
    }

    Trade.SetTypeFillingBySymbol(symbol);
    bool sent = direction > 0
              ? Trade.Buy(volume, symbol, 0.0, UseBrokerStop ? stop : 0.0, 0.0,
                          "Sessions")
              : Trade.Sell(volume, symbol, 0.0, UseBrokerStop ? stop : 0.0, 0.0,
                           "Sessions");
    if(!sent) {
        PrintFormat("[SESSIONS][ORDER-ERROR] %s %s vol %.2f | %s",
                    symbol, DirectionName(direction), volume,
                    Trade.ResultRetcodeDescription());
        return false;
    }

    ulong ticket = 0;
    if(!FindManagedPosition(symbol, ticket)) {
        PrintFormat("[SESSIONS][ORDER-ERROR] %s submitted but no managed position found", symbol);
        return false;
    }

    PositionSelectByTicket(ticket);
    double actualEntry = PositionGetDouble(POSITION_PRICE_OPEN);
    double actualStop = direction > 0
                      ? actualEntry - snapshot.liveAtr * InitialStopAtr
                      : actualEntry + snapshot.liveAtr * InitialStopAtr;
    States[index].positionTicket = ticket;
    States[index].direction = direction;
    States[index].entryPrice = actualEntry;
    States[index].entryAtr = snapshot.liveAtr;
    States[index].expectedRangePrice = snapshot.open * snapshot.expectedRangePct / 100.0;
    States[index].bestPrice = actualEntry;
    States[index].initialStop = NormalizeDouble(actualStop,
                                                (int)SymbolInfoInteger(symbol, SYMBOL_DIGITS));
    States[index].entrySpread = tick.ask - tick.bid;
    States[index].trailingActive = false;
    States[index].rolling24Pct = snapshot.rolling24Pct;
    States[index].rolling7DPct = snapshot.rolling7DPct;
    States[index].trades++;
    States[index].lastOrderTime = TimeTradeServer();
    States[index].reentryAt = 0;
    PrintFormat("[SESSIONS][ENTRY] %s %s vol %.2f | change %.3f%% / threshold %.3f%% | ATR score %.2f | range60 %.3f%% | 24h %.3f%% | 7D %.3f%%",
                symbol, DirectionName(direction), volume, snapshot.changePct,
                snapshot.entryMoveThresholdPct,
                snapshot.atrScore, snapshot.expectedRangePct,
                snapshot.rolling24Pct, snapshot.rolling7DPct);
    return true;
}

bool HasOpposingBars(string symbol, int direction, int count) {
    MqlRates rates[];
    ArraySetAsSeries(rates, true);
    if(CopyRates(symbol, PERIOD_M1, 1, count, rates) != count) return false;
    for(int i = 0; i < count; i++) {
        if(direction > 0 && rates[i].close >= rates[i].open) return false;
        if(direction < 0 && rates[i].close <= rates[i].open) return false;
    }
    return true;
}

void UpdateTrail(int index, MqlTick &tick) {
    SInstrumentState state = States[index];
    if(state.direction == 0 || state.expectedRangePrice <= 0.0) return;
    double current = state.direction > 0 ? tick.bid : tick.ask;
    if(state.direction > 0) state.bestPrice = MathMax(state.bestPrice, current);
    else state.bestPrice = MathMin(state.bestPrice, current);

    double favorableMove = state.direction > 0
                         ? current - state.entryPrice
                         : state.entryPrice - current;
    if(!state.trailingActive && favorableMove >= state.expectedRangePrice) {
        state.trailingActive = true;
        PrintFormat("[SESSIONS][TRAIL-ON] %s %s reached expected range %.5f",
                    state.symbol, DirectionName(state.direction),
                    state.expectedRangePrice);
    }

    if(state.trailingActive) {
        double desired = state.direction > 0
                       ? state.bestPrice - state.entryAtr * TrailAtrFraction
                       : state.bestPrice + state.entryAtr * TrailAtrFraction;
        int digits = (int)SymbolInfoInteger(state.symbol, SYMBOL_DIGITS);
        desired = NormalizeDouble(desired, digits);
        if(!PositionSelectByTicket(state.positionTicket)) return;
        double oldStop = PositionGetDouble(POSITION_SL);
        bool improve = state.direction > 0
                     ? desired > oldStop + SymbolInfoDouble(state.symbol, SYMBOL_POINT)
                     : oldStop == 0.0 ||
                       desired < oldStop - SymbolInfoDouble(state.symbol, SYMBOL_POINT);
        if(improve && Trade.PositionModify(state.positionTicket, desired, 0.0)) {
            PrintFormat("[SESSIONS][TRAIL] %s stop %.5f -> %.5f",
                        state.symbol, oldStop, desired);
        }
    }
    States[index] = state;
}

void ManagePosition(int index, SSessionSnapshot &snapshot) {
    SInstrumentState state = States[index];
    if(state.positionTicket == 0) return;
    if(!PositionSelectByTicket(state.positionTicket)) {
        ClearPositionState(index);
        States[index].reentryAt = TimeTradeServer() + ReentryDelayMinutes * 60;
        return;
    }

    datetime now = TimeTradeServer();
    if(now >= state.sessionEnd) {
        ClosePosition(index, "session close");
        return;
    }

    MqlDateTime dt;
    TimeToStruct(now, dt);
    if(dt.day_of_week == 5 && state.symbol != "BTCUSD" && state.symbol != "ETHUSD" &&
       state.sessionEnd - now <= (int)(FridayCloseMinutes * 60)) {
        ClosePosition(index, "Friday close");
        return;
    }

    MqlTick tick;
    if(!SymbolInfoTick(state.symbol, tick)) return;
    UpdateTrail(index, tick);
    state = States[index];

    double protectivePrice = state.direction > 0 ? tick.bid : tick.ask;
    bool internalStopHit = state.direction > 0
                         ? protectivePrice <= state.initialStop
                         : protectivePrice >= state.initialStop;
    if(internalStopHit) {
        ClosePosition(index, "ATR stop");
        return;
    }

    double spread = tick.ask - tick.bid;
    double profit = PositionGetDouble(POSITION_PROFIT);
    if(state.entrySpread > 0.0 && spread > state.entrySpread * SpreadExitMultiple &&
       profit > 0.0) {
        ClosePosition(index, "spread expansion");
        return;
    }

    bool aligned24 = state.direction * state.rolling24Pct > 0.0 &&
                     state.rolling24Pct != EMPTY_VALUE;
    bool aligned7D = state.direction * state.rolling7DPct > 0.0 &&
                     state.rolling7DPct != EMPTY_VALUE;
    int requiredBars = ReversalBars;
    double requiredRetracement = state.entryAtr * ReversalAtrFraction;
    string mode = "early";
    if(aligned24) {
        requiredBars = Aligned24hReversalBars;
        requiredRetracement = state.entryAtr * Aligned24hReversalAtrFraction;
        mode = "24h-aligned";
    }
    if(aligned24 && aligned7D) {
        requiredBars = Aligned7DReversalBars;
        requiredRetracement = state.entryAtr * Aligned7DReversalAtrFraction;
        mode = "24h+7D-aligned";
    }

    double current = state.direction > 0 ? tick.bid : tick.ask;
    double retracement = state.direction > 0
                       ? state.bestPrice - current
                       : current - state.bestPrice;
    if(retracement >= requiredRetracement &&
       HasOpposingBars(state.symbol, state.direction, requiredBars)) {
        ClosePosition(index, "momentum flip (" + mode + ")");
    }
}

void CollectInitialEntries(int candidateCount, SSessionSnapshot &snapshots[]) {
    int selected = MathMin(TopInstruments, candidateCount);
    bool used[];
    ArrayResize(used, candidateCount);
    ArrayInitialize(used, false);

    for(int rank = 0; rank < selected; rank++) {
        int best = -1;
        for(int i = 0; i < candidateCount; i++) {
            if(used[i]) continue;
            if(best < 0 || snapshots[i].atrScore > snapshots[best].atrScore) best = i;
        }
        if(best < 0) break;
        used[best] = true;
        int index = FindState(snapshots[best].symbol);
        if(index < 0) continue;
        States[index].ranked = true;
        int direction = snapshots[best].changePct > 0.0 ? 1 : -1;
        if(!OpenPosition(index, snapshots[best], direction))
            PrintFormat("[SESSIONS][SKIP] %s ranked #%d could not enter",
                        snapshots[best].symbol, rank + 1);
    }
}

void Process() {
    if(Risk.IsShutdown()) return;
    datetime now = TimeTradeServer();
    datetime today = now - now % 86400;
    if(LastHistoryRefreshDay == 0) LastHistoryRefreshDay = today;
    if(today != LastHistoryRefreshDay) {
        for(int i = 0; i < ArraySize(Symbols); i++)
            SessionStats.RefreshAtNewSession(Symbols[i]);
        LastHistoryRefreshDay = today;
    }

    SSessionSnapshot snapshots[];
    ArrayResize(snapshots, ArraySize(Symbols));
    bool available[];
    ArrayResize(available, ArraySize(Symbols));
    ArrayInitialize(available, false);
    for(int i = 0; i < ArraySize(Symbols); i++) {
        if(!SessionStats.GetActive(Symbols[i], snapshots[i])) continue;
        available[i] = true;
        if(States[i].sessionStart != snapshots[i].start)
            ResetSessionState(i, snapshots[i]);
        ManagePosition(i, snapshots[i]);
    }

    SSessionSnapshot candidates[];
    for(int i = 0; i < ArraySize(Symbols); i++) {
        if(!available[i]) continue;
        SSessionSnapshot snapshot = snapshots[i];
        int elapsed = (int)(now - snapshot.start);
        int entryDelay = EntryDelayMinutes * 60;
        int entryDeadline = entryDelay + EntryWindowMinutes * 60;
        if(States[i].entryWindowProcessed || elapsed < entryDelay || elapsed > entryDeadline)
            continue;
        if(snapshot.end - now <= MinimumMinutesBeforeSessionClose * 60) continue;
        double noise = snapshot.liveAtrPct * EntryNoiseAtrFraction;
        if(MathAbs(snapshot.changePct) < noise) continue;
        if(MathAbs(snapshot.changePct) + 0.0000001 <
           snapshot.entryMoveThresholdPct) continue;
        int n = ArraySize(candidates);
        ArrayResize(candidates, n + 1);
        candidates[n] = snapshot;
    }

    if(ArraySize(candidates) > 0) {
        for(int i = 0; i < ArraySize(candidates); i++) {
            int stateIndex = FindState(candidates[i].symbol);
            if(stateIndex >= 0) States[stateIndex].entryWindowProcessed = true;
        }
        CollectInitialEntries(ArraySize(candidates), candidates);
    } else {
        for(int i = 0; i < ArraySize(Symbols); i++) {
            if(!available[i] || States[i].entryWindowProcessed) continue;
            if(now - snapshots[i].start > (EntryDelayMinutes + EntryWindowMinutes) * 60)
                States[i].entryWindowProcessed = true;
        }
    }

    for(int i = 0; i < ArraySize(Symbols); i++) {
        if(!available[i] || !States[i].ranked || States[i].positionTicket != 0)
            continue;
        if(States[i].trades == 0 || States[i].reentryAt == 0 ||
           now < States[i].reentryAt) continue;
        if(States[i].trades >= MaxTradesPerSymbolPerSession) continue;
        SSessionSnapshot snapshot = snapshots[i];
        if(snapshot.end - now <= MinimumMinutesBeforeSessionClose * 60) continue;
        if(snapshot.atrScore <= 0.0) continue;
        double noise = snapshot.liveAtrPct * EntryNoiseAtrFraction;
        if(MathAbs(snapshot.changePct) < noise) continue;
        int direction = snapshot.changePct > 0.0 ? 1 : -1;
        OpenPosition(i, snapshot, direction);
    }
}

void CloseAllManaged(string reason) {
    for(int i = 0; i < ArraySize(States); i++)
        if(States[i].positionTicket != 0) ClosePosition(i, reason);
}

int OnInit() {
    if(EntryDelayMinutes < 1 || EntryWindowMinutes < 1 ||
       MinimumMinutesBeforeSessionClose < 1 ||
       TopInstruments < 1 || TopInstruments > 4 ||
       MinHistorySessions < 5 || SessionAtrPeriod < 3 ||
       EntryMomentumPercentile < 0.0 || EntryMomentumPercentile > 100.0 ||
       ReversalBars < 1 || Aligned24hReversalBars < ReversalBars ||
       Aligned7DReversalBars < Aligned24hReversalBars ||
       InitialStopAtr <= 0.0 || TrailAtrFraction <= 0.0 ||
       RiskPerTradeUSD <= 0.0 || MaxTradesPerSymbolPerSession < 1) {
        Print("[SESSIONS] Invalid input parameters");
        return INIT_PARAMETERS_INCORRECT;
    }

    ArrayResize(Symbols, 4);
    Symbols[0] = TradeSymbol1;
    Symbols[1] = TradeSymbol2;
    Symbols[2] = TradeSymbol3;
    Symbols[3] = TradeSymbol4;
    ArrayResize(States, ArraySize(Symbols));
    for(int i = 0; i < ArraySize(States); i++) {
        States[i].symbol = Symbols[i];
        States[i].sessionStart = 0;
        States[i].sessionEnd = 0;
        States[i].session = -1;
        States[i].activeSessionSeen = false;
        States[i].entryWindowProcessed = false;
        States[i].ranked = false;
        States[i].trades = 0;
        States[i].lastOrderTime = 0;
        States[i].reentryAt = 0;
        ClearPositionState(i);
    }

    Trade.SetExpertMagicNumber(MagicNumber);
    Trade.SetDeviationInPoints(DeviationPoints);
    Risk.Initialize();
    SessionStats.Initialize(Symbols);
    for(int i = 0; i < ArraySize(Symbols); i++)
        Print("[SESSIONS] " + SessionStats.Summary(Symbols[i]));

    EventSetTimer(1);
    PrintFormat("[SESSIONS] Initialized | top %d | entry +%d min | max %d trades/session/symbol",
                TopInstruments, EntryDelayMinutes, MaxTradesPerSymbolPerSession);
    return INIT_SUCCEEDED;
}

void OnDeinit(const int reason) {
    EventKillTimer();
}

void OnTimer() {
    Process();
    if(Risk.IsShutdown()) {
        PrintFormat("[SESSIONS][SHUTDOWN] %s", Risk.ShutdownReason());
        CloseAllManaged("risk shutdown");
    }
}

void OnTick() {
    Process();
}
