#ifndef SESSIONS_STATS_MQH
#define SESSIONS_STATS_MQH

#property strict

#define SESSION_COUNT 4
#define SESSION_SAMPLES 30
#define SESSION_HISTORY_DAYS 50

const int    SessionOpenHourGmt[SESSION_COUNT] = {0, 8, 13, 22};
const int    SessionLengthHours[SESSION_COUNT] = {8, 5, 9, 2};
const string SessionLabels[SESSION_COUNT]      = {"TOKYO", "LONDON", "NY", "SYDNEY"};

struct SSessionSnapshot {
    bool     valid;
    string   symbol;
    int      session;
    datetime start;
    datetime end;
    double   open;
    double   price;
    double   changePct;
    double   liveAtr;
    double   liveAtrPct;
    double   atrBaselinePct;
    double   atrScore;
    double   entryMovePct;
    double   entryMoveThresholdPct;
    double   expectedRangePct;
    double   rolling24Pct;
    double   rolling7DPct;
};

struct SSessionStatSlot {
    string symbol;
    bool   built;
    datetime lastBuild;
    int      rangeCount[SESSION_COUNT];
    int      atrCount[SESSION_COUNT];
    int      positiveEntryCount[SESSION_COUNT];
    int      negativeEntryCount[SESSION_COUNT];
    double   ranges[SESSION_COUNT * SESSION_SAMPLES];
    double   atrs[SESSION_COUNT * SESSION_SAMPLES];
    double   positiveEntryMoves[SESSION_COUNT * SESSION_SAMPLES];
    double   negativeEntryMoves[SESSION_COUNT * SESSION_SAMPLES];
    double   rangeP60[SESSION_COUNT];
    double   atrMedian[SESSION_COUNT];
    int      validSessions[SESSION_COUNT];
};

class CSessionsStatistics {
private:
    SSessionStatSlot m_slots[];

    int SlotIndex(string symbol) {
        for(int i = 0; i < ArraySize(m_slots); i++)
            if(m_slots[i].symbol == symbol) return i;

        int n = ArraySize(m_slots);
        ArrayResize(m_slots, n + 1);
        m_slots[n].symbol = symbol;
        m_slots[n].built = false;
        m_slots[n].lastBuild = 0;
        for(int s = 0; s < SESSION_COUNT; s++) {
            m_slots[n].rangeCount[s] = 0;
            m_slots[n].atrCount[s] = 0;
            m_slots[n].positiveEntryCount[s] = 0;
            m_slots[n].negativeEntryCount[s] = 0;
            m_slots[n].rangeP60[s] = 0.0;
            m_slots[n].atrMedian[s] = 0.0;
            m_slots[n].validSessions[s] = 0;
        }
        return n;
    }

    bool IsCrypto(string symbol) {
        return symbol == "BTCUSD" || symbol == "ETHUSD";
    }

    bool Applies(string symbol, int session, datetime gmtDay) {
        if(IsCrypto(symbol)) return true;
        if(session != 1 && session != 2) return false;
        MqlDateTime dt;
        TimeToStruct(gmtDay, dt);
        return dt.day_of_week >= 1 && dt.day_of_week <= 5;
    }

    bool UsDst(datetime gmtDay) {
        MqlDateTime dt;
        TimeToStruct(gmtDay, dt);
        if(dt.mon < 3 || dt.mon > 11) return false;
        if(dt.mon > 3 && dt.mon < 11) return true;
        int sunday = dt.day - dt.day_of_week;
        if(dt.mon == 3) return sunday >= 8;
        return sunday < 1;
    }

    int BrokerOffsetFor(datetime gmtDay) {
        int live = (int)MathRound((double)(TimeTradeServer() - TimeGMT()) / 1800.0) * 1800;
        int winter = live;
        if(live == 0 && BrokerGmtOffsetHours != 99)
            winter = BrokerGmtOffsetHours * 3600;
        else
            winter -= UsDst(TimeGMT()) ? 3600 : 0;
        return winter + (UsDst(gmtDay) ? 3600 : 0);
    }

    datetime GmtDay(datetime nowGmt) {
        return nowGmt - (nowGmt % 86400);
    }

    bool Window(string symbol, int session, datetime gmtDay, datetime &start, datetime &end) {
        datetime nominalStart = gmtDay + SessionOpenHourGmt[session] * 3600
                              + BrokerOffsetFor(gmtDay);
        datetime nominalEnd = nominalStart + SessionLengthHours[session] * 3600;
        datetime lo = 0;
        datetime hi = 0;
        bool hasSchedule = false;
        datetime firstDay = nominalStart - nominalStart % 86400;

        for(datetime d = firstDay; d < nominalEnd; d += 86400) {
            MqlDateTime dt;
            TimeToStruct(d, dt);
            datetime from, to;
            for(int i = 0; SymbolInfoSessionTrade(symbol, (ENUM_DAY_OF_WEEK)dt.day_of_week,
                                                   i, from, to); i++) {
                hasSchedule = true;
                long rawEnd = (long)to;
                if(rawEnd <= (long)from) rawEnd += 86400;
                datetime tradeStart = (datetime)((long)d + (long)from);
                datetime tradeEnd = (datetime)((long)d + rawEnd);
                datetime overlapStart = MathMax(tradeStart, nominalStart);
                datetime overlapEnd = MathMin(tradeEnd, nominalEnd);
                if(overlapEnd <= overlapStart) continue;
                if(lo == 0 || overlapStart < lo) lo = overlapStart;
                if(overlapEnd > hi) hi = overlapEnd;
            }
        }

        if(!hasSchedule) {
            lo = nominalStart;
            hi = nominalEnd;
        }
        if(lo == 0 || hi <= lo) return false;

        int seconds = PeriodSeconds(PERIOD_M1);
        start = lo + (seconds - lo % seconds) % seconds;
        end = hi - hi % seconds;
        return end > start;
    }

    int LowerBound(MqlRates &rates[], int count, datetime target) {
        int lo = 0;
        int hi = count;
        while(lo < hi) {
            int mid = (lo + hi) / 2;
            if(rates[mid].time < target) lo = mid + 1;
            else hi = mid;
        }
        return lo;
    }

    double Percentile(double &values[], int count, double percentile) {
        if(count <= 0) return 0.0;
        double copy[];
        ArrayResize(copy, count);
        for(int i = 0; i < count; i++) copy[i] = values[i];
        ArraySort(copy);
        double position = (count - 1) * percentile / 100.0;
        int lo = (int)MathFloor(position);
        int hi = MathMin(lo + 1, count - 1);
        return copy[lo] + (copy[hi] - copy[lo]) * (position - lo);
    }

    void RebuildSlot(int index) {
        SSessionStatSlot slot = m_slots[index];
        string symbol = slot.symbol;
        for(int s = 0; s < SESSION_COUNT; s++) {
            slot.rangeCount[s] = 0;
            slot.atrCount[s] = 0;
            slot.positiveEntryCount[s] = 0;
            slot.negativeEntryCount[s] = 0;
            slot.rangeP60[s] = 0.0;
            slot.atrMedian[s] = 0.0;
            slot.validSessions[s] = 0;
        }
        slot.lastBuild = TimeCurrent();

        MqlRates rates[];
        ArraySetAsSeries(rates, false);
        datetime now = TimeTradeServer();
        int copied = CopyRates(symbol, PERIOD_M1,
                               now - (datetime)SESSION_HISTORY_DAYS * 86400, now, rates);
        if(copied <= 0) {
            slot.built = false;
            m_slots[index] = slot;
            return;
        }

        datetime gmtToday = GmtDay(TimeGMT());
        for(int back = 0; back <= SESSION_HISTORY_DAYS; back++) {
            datetime gmtDay = gmtToday - back * 86400;
            for(int session = 0; session < SESSION_COUNT; session++) {
                if(slot.rangeCount[session] >= SESSION_SAMPLES) continue;
                if(!Applies(symbol, session, gmtDay)) continue;

                datetime start, end;
                if(!Window(symbol, session, gmtDay, start, end) || end > now) continue;
                int expectedBars = (int)(end - start) / 60;
                int first = LowerBound(rates, copied, start);
                if(expectedBars <= 0 || first + expectedBars > copied) continue;
                if(rates[first].time != start ||
                   rates[first + expectedBars - 1].time != end - 60 ||
                   rates[first].open <= 0.0) continue;

                bool complete = true;
                double high = rates[first].high;
                double low = rates[first].low;
                for(int i = first; i < first + expectedBars; i++) {
                    if(rates[i].time != start + (i - first) * 60) {
                        complete = false;
                        break;
                    }
                    high = MathMax(high, rates[i].high);
                    low = MathMin(low, rates[i].low);
                }
                if(!complete) continue;

                double rangePct = (high - low) / rates[first].open * 100.0;
                slot.ranges[session * SESSION_SAMPLES + slot.rangeCount[session]] = rangePct;
                slot.rangeCount[session]++;
                slot.validSessions[session]++;

                int entryBar = EntryDelayMinutes - 1;
                if(entryBar >= 0 && entryBar < expectedBars) {
                    double entryMove =
                        (rates[first + entryBar].close - rates[first].open) /
                        rates[first].open * 100.0;
                    if(entryMove > 0.0 &&
                       slot.positiveEntryCount[session] < SESSION_SAMPLES) {
                        int position = session * SESSION_SAMPLES +
                                       slot.positiveEntryCount[session];
                        slot.positiveEntryMoves[position] = entryMove;
                        slot.positiveEntryCount[session]++;
                    } else if(entryMove < 0.0 &&
                              slot.negativeEntryCount[session] < SESSION_SAMPLES) {
                        int position = session * SESSION_SAMPLES +
                                       slot.negativeEntryCount[session];
                        slot.negativeEntryMoves[position] = -entryMove;
                        slot.negativeEntryCount[session]++;
                    }
                }

                int atrBars = MathMin(SessionAtrPeriod, expectedBars);
                if(atrBars < 1) continue;
                double trSum = 0.0;
                for(int i = 0; i < atrBars; i++) {
                    double tr = rates[first + i].high - rates[first + i].low;
                    if(i > 0) {
                        double previousClose = rates[first + i - 1].close;
                        tr = MathMax(tr, MathMax(MathAbs(rates[first + i].high - previousClose),
                                                 MathAbs(rates[first + i].low - previousClose)));
                    }
                    trSum += tr;
                }
                double atrPct = trSum / atrBars / rates[first].open * 100.0;
                slot.atrs[session * SESSION_SAMPLES + slot.atrCount[session]] = atrPct;
                slot.atrCount[session]++;
            }
        }

        for(int session = 0; session < SESSION_COUNT; session++) {
            double values[];
            ArrayResize(values, slot.rangeCount[session]);
            for(int i = 0; i < slot.rangeCount[session]; i++)
                values[i] = slot.ranges[session * SESSION_SAMPLES + i];
            slot.rangeP60[session] = Percentile(values, slot.rangeCount[session], 60.0);

            ArrayResize(values, slot.atrCount[session]);
            for(int i = 0; i < slot.atrCount[session]; i++)
                values[i] = slot.atrs[session * SESSION_SAMPLES + i];
            slot.atrMedian[session] = Percentile(values, slot.atrCount[session], 50.0);
        }

        slot.built = true;
        m_slots[index] = slot;
    }

    double RollingPct(string symbol, int hours, datetime now) {
        MqlRates rates[];
        ArraySetAsSeries(rates, false);
        datetime target = now - hours * 3600;
        if(CopyRates(symbol, PERIOD_M1, target, 1, rates) != 1 || rates[0].close <= 0.0)
            return EMPTY_VALUE;
        MqlTick tick;
        if(!SymbolInfoTick(symbol, tick)) return EMPTY_VALUE;
        double price = (tick.bid + tick.ask) / 2.0;
        return (price - rates[0].close) / rates[0].close * 100.0;
    }

public:
    bool Initialize(string &symbols[]) {
        for(int i = 0; i < ArraySize(symbols); i++) {
            if(!SymbolSelect(symbols[i], true)) {
                PrintFormat("[SESSIONS] Cannot select %s", symbols[i]);
                continue;
            }
            RebuildSlot(SlotIndex(symbols[i]));
            int index = SlotIndex(symbols[i]);
            if(!m_slots[index].built)
                PrintFormat("[SESSIONS] %s history unavailable; symbol will remain disabled", symbols[i]);
        }
        return true;
    }

    void RefreshAtNewSession(string symbol) {
        RebuildSlot(SlotIndex(symbol));
    }

    bool GetActive(string symbol, SSessionSnapshot &snapshot) {
        snapshot.valid = false;
        snapshot.symbol = symbol;
        int index = SlotIndex(symbol);
        if(!m_slots[index].built) return false;

        datetime nowServer = TimeTradeServer();
        datetime nowGmt = TimeGMT();
        datetime today = GmtDay(nowGmt);
        for(int back = 0; back <= 1; back++) {
            datetime day = today - back * 86400;
            for(int session = 0; session < SESSION_COUNT; session++) {
                if(!Applies(symbol, session, day)) continue;
                datetime start, end;
                if(!Window(symbol, session, day, start, end)) continue;
                if(nowServer < start || nowServer >= end) continue;

                MqlRates opening[];
                ArraySetAsSeries(opening, false);
                if(CopyRates(symbol, PERIOD_M1, start, 1, opening) != 1 ||
                   opening[0].time != start || opening[0].open <= 0.0)
                    return false;

                MqlTick tick;
                if(!SymbolInfoTick(symbol, tick)) return false;
                double price = (tick.bid + tick.ask) / 2.0;
                MqlRates sessionRates[];
                ArraySetAsSeries(sessionRates, false);
                int bars = CopyRates(symbol, PERIOD_M1, start, nowServer - 60, sessionRates);
                if(bars < 1) return false;
                int atrBars = MathMin(SessionAtrPeriod, bars);
                double trSum = 0.0;
                int atrStart = bars - atrBars;
                for(int i = atrStart; i < bars; i++) {
                    double tr = sessionRates[i].high - sessionRates[i].low;
                    if(i > 0) {
                        double previousClose = sessionRates[i - 1].close;
                        tr = MathMax(tr, MathMax(MathAbs(sessionRates[i].high - previousClose),
                                                 MathAbs(sessionRates[i].low - previousClose)));
                    }
                    trSum += tr;
                }
                double atr = trSum / atrBars;
                if(atr <= 0.0) return false;

                if(m_slots[index].rangeCount[session] < MinHistorySessions ||
                   m_slots[index].atrCount[session] < MinHistorySessions ||
                   m_slots[index].rangeP60[session] <= 0.0 ||
                   m_slots[index].atrMedian[session] <= 0.0)
                    return false;

                snapshot.valid = true;
                snapshot.session = session;
                snapshot.start = start;
                snapshot.end = end;
                snapshot.open = opening[0].open;
                snapshot.price = price;
                snapshot.changePct = (price - opening[0].open) / opening[0].open * 100.0;
                snapshot.entryMovePct = snapshot.changePct;
                double entryValues[];
                int sideCount = snapshot.changePct >= 0.0
                              ? m_slots[index].positiveEntryCount[session]
                              : m_slots[index].negativeEntryCount[session];
                ArrayResize(entryValues, sideCount);
                for(int i = 0; i < sideCount; i++) {
                    int position = session * SESSION_SAMPLES + i;
                    entryValues[i] = snapshot.changePct >= 0.0
                                   ? m_slots[index].positiveEntryMoves[position]
                                   : m_slots[index].negativeEntryMoves[position];
                }
                snapshot.entryMoveThresholdPct =
                    EntryMomentumPercentile > 0.0
                    ? Percentile(entryValues, sideCount, EntryMomentumPercentile)
                    : 0.0;
                if(EntryMomentumPercentile > 0.0 &&
                   (sideCount < MinHistorySessions ||
                    snapshot.entryMoveThresholdPct <= 0.0))
                    return false;
                snapshot.liveAtr = atr;
                snapshot.liveAtrPct = atr / price * 100.0;
                snapshot.atrBaselinePct = m_slots[index].atrMedian[session];
                snapshot.atrScore = snapshot.liveAtrPct / snapshot.atrBaselinePct;
                snapshot.expectedRangePct = m_slots[index].rangeP60[session];
                snapshot.rolling24Pct = RollingPct(symbol, 24, nowServer);
                snapshot.rolling7DPct = RollingPct(symbol, 7 * 24, nowServer);
                return true;
            }
        }
        return false;
    }

    string Summary(string symbol) {
        int index = SlotIndex(symbol);
        if(!m_slots[index].built) return symbol + ": history unavailable";
        string text = symbol + ":";
        for(int session = 0; session < SESSION_COUNT; session++) {
            if(m_slots[index].validSessions[session] == 0) continue;
            text += StringFormat(" %s n=%d range60=%.3f%% atr50=%.3f%% |",
                                 SessionLabels[session],
                                 m_slots[index].validSessions[session],
                                 m_slots[index].rangeP60[session],
                                 m_slots[index].atrMedian[session]);
        }
        return text;
    }
};

#endif
