#ifndef SESSIONS_RISK_MQH
#define SESSIONS_RISK_MQH

#property strict

#include <Trade\Trade.mqh>

class CSessionsRisk {
private:
    double   m_startEquity;
    double   m_peakBalance;
    double   m_dailyHighBalance;
    datetime m_dailyReset;
    bool     m_shutdown;
    string   m_shutdownReason;

    void ResetDayIfNeeded() {
        MqlDateTime now, reset;
        TimeToStruct(TimeTradeServer(), now);
        TimeToStruct(m_dailyReset, reset);
        if(now.year != reset.year || now.mon != reset.mon || now.day != reset.day) {
            m_dailyHighBalance = AccountInfoDouble(ACCOUNT_BALANCE);
            m_dailyReset = TimeTradeServer();
            PrintFormat("[SESSIONS][DAY] Balance reset to %.2f", m_dailyHighBalance);
        }
    }

public:
    void Initialize() {
        m_startEquity = AccountInfoDouble(ACCOUNT_EQUITY);
        m_peakBalance = AccountInfoDouble(ACCOUNT_BALANCE);
        m_dailyHighBalance = AccountInfoDouble(ACCOUNT_BALANCE);
        m_dailyReset = TimeTradeServer();
        m_shutdown = false;
        m_shutdownReason = "";
    }

    bool IsShutdown() {
        return m_shutdown;
    }

    string ShutdownReason() {
        return m_shutdownReason;
    }

    bool CanEnter(string symbol, double entry, double stop, int direction, double &volume) {
        volume = 0.0;
        if(m_shutdown) return false;
        ResetDayIfNeeded();

        double balance = AccountInfoDouble(ACCOUNT_BALANCE);
        double equity = AccountInfoDouble(ACCOUNT_EQUITY);
        if(!MathIsValidNumber(balance) || balance <= 0.0 ||
           !MathIsValidNumber(equity) || equity <= 0.0) return false;

        if(balance > m_peakBalance) m_peakBalance = balance;
        if(balance > m_dailyHighBalance) m_dailyHighBalance = balance;

        double dailyLossPct = (m_dailyHighBalance - balance) / m_dailyHighBalance * 100.0;
        if(dailyLossPct >= MaxDailyLossPercent) {
            PrintFormat("[SESSIONS][BLOCK] %s daily loss %.2f%% >= %.2f%%",
                        symbol, dailyLossPct, MaxDailyLossPercent);
            return false;
        }

        double drawdownPct = (m_peakBalance - equity) / m_peakBalance * 100.0;
        if(drawdownPct >= MaxDrawdownPercent) {
            m_shutdown = true;
            m_shutdownReason = StringFormat("equity drawdown %.2f%%", drawdownPct);
            PrintFormat("[SESSIONS][SHUTDOWN] %s", m_shutdownReason);
            return false;
        }

        MqlTick tick;
        if(!SymbolInfoTick(symbol, tick) ||
           TimeTradeServer() - tick.time > MaxTickAgeSeconds) return false;

        double spread = tick.ask - tick.bid;
        if(spread <= 0.0) return false;

        double riskPerLot = 0.0;
        ENUM_ORDER_TYPE orderType = direction > 0 ? ORDER_TYPE_BUY : ORDER_TYPE_SELL;
        if(!OrderCalcProfit(orderType, symbol, 1.0, entry, stop, riskPerLot))
            return false;
        riskPerLot = MathAbs(riskPerLot);
        if(riskPerLot <= 0.0) return false;

        double rawVolume = RiskPerTradeUSD / riskPerLot;
        double minimum = SymbolInfoDouble(symbol, SYMBOL_VOLUME_MIN);
        double maximum = SymbolInfoDouble(symbol, SYMBOL_VOLUME_MAX);
        double step = SymbolInfoDouble(symbol, SYMBOL_VOLUME_STEP);
        if(minimum <= 0.0 || step <= 0.0) return false;
        volume = MathFloor(rawVolume / step) * step;
        volume = MathMin(volume, maximum);
        if(volume < minimum) {
            PrintFormat("[SESSIONS][BLOCK] %s minimum volume %.2f exceeds risk budget",
                        symbol, minimum);
            return false;
        }

        double tickSize = SymbolInfoDouble(symbol, SYMBOL_TRADE_TICK_SIZE);
        double tickValue = SymbolInfoDouble(symbol, SYMBOL_TRADE_TICK_VALUE_LOSS);
        if(tickValue <= 0.0)
            tickValue = SymbolInfoDouble(symbol, SYMBOL_TRADE_TICK_VALUE);
        if(tickSize <= 0.0 || tickValue <= 0.0) return false;
        double immediateCost = spread / tickSize * tickValue * volume;
        if(immediateCost > ImmediateCostLimitUSD) {
            PrintFormat("[SESSIONS][BLOCK] %s spread cost $%.2f > $%.2f",
                        symbol, immediateCost, ImmediateCostLimitUSD);
            return false;
        }

        double requiredMargin = 0.0;
        if(!OrderCalcMargin(orderType, symbol, volume, entry, requiredMargin) ||
           requiredMargin < 0.0) return false;
        double projectedMarginPct =
            (AccountInfoDouble(ACCOUNT_MARGIN) + requiredMargin) / balance * 100.0;
        if(projectedMarginPct > MarginCapPercent) {
            PrintFormat("[SESSIONS][BLOCK] %s projected margin %.2f%% > %.2f%%",
                        symbol, projectedMarginPct, MarginCapPercent);
            return false;
        }
        return true;
    }
};

#endif
