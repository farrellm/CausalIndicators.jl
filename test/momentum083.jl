# S12, TA-Lib 0.8.3's momentum and oscillator additions: the bar-local IBS and
# the plain CHOP, CHOPTR, CRSI, DOSC, FISHER, KST, KSTEXT, PSO, STC, WAVETREND
# and SQZMOM, against TA-Lib's goldens, tables and oracles. The table helpers
# (`tarr`, `trows`, `series1`, `samebits`) are additions083.jl's.

using CausalIndicators: MATYPES

# One of each plain S12 state, for the missing, streaming, allocation and JET
# checks.
const PLAIN_S12 = [
    CHOP(; period = 5), CHOPTR(; period = 4),
    ConnorsRSI(:close; period = 3, streakperiod = 2, rankperiod = 6, unstable = 1),
    DOSC(:close; period = 4, firstperiod = 3, secondperiod = 2, signalperiod = 3,
        unstable = 1),
    FisherTransform(; period = 5, unstable = 2),
    KST(:close; roc1period = 2, roc2period = 3, roc3period = 4, roc4period = 5,
        sma1period = 2, sma2period = 2, sma3period = 3, sma4period = 3, signalperiod = 3,
    ),
    KSTExt(:close; roc1period = 2, roc2period = 3, roc3period = 4, roc4period = 5,
        ma1period = 2, ma2period = 2, ma3period = 3, ma4period = 3, signalperiod = 3,
        rocmatype = :ema, signalmatype = :kama, unstable = 1),
    PSO(; fastkperiod = 4, emaperiod = 3, unstable = 1),
    STC(:close; fastperiod = 3, slowperiod = 6, cycleperiod = 4, unstable = 1),
    WaveTrend(; channelperiod = 3, averageperiod = 4, signalperiod = 2, unstable = 1),
    SqueezeMomentum(; bbperiod = 6, kcperiod = 5),
]

kstperiods(p, ma) = (
    roc1period = get(p, :optInROC1Period, 10),
    roc2period = get(p, :optInROC2Period, 15),
    roc3period = get(p, :optInROC3Period, 20),
    roc4period = get(p, :optInROC4Period, 30),
    Symbol(ma, 1, :period) =>
        get(p, Symbol(:optIn, uppercase(string(ma)), 1, :Period), 10),
    Symbol(ma, 2, :period) =>
        get(p, Symbol(:optIn, uppercase(string(ma)), 2, :Period), 10),
    Symbol(ma, 3, :period) =>
        get(p, Symbol(:optIn, uppercase(string(ma)), 3, :Period), 10),
    Symbol(ma, 4, :period) =>
        get(p, Symbol(:optIn, uppercase(string(ma)), 4, :Period), 15),
    signalperiod = get(p, :optInSignalPeriod, 9))

# The C tests' 1200-bar synthetic close (test_chop.c, test_kst.c, test_pso.c,
# test_stc.c), with test_chop.c's and test_pso.c's high and low.
synthclose(n) =
    [100.0 + 10.0 * sin(i / 7.0) + 0.15 * i + 2.0 * sin(i / 2.3) for i in 0:(n-1)]
function synthbars(n)
    c = synthclose(n)
    i = 0:(n-1)
    return (high = c .+ 1.0 .+ 0.5 .* abs.(sin.(i ./ 3.0)),
        low = c .- 1.0 .- 0.5 .* abs.(cos.(i ./ 5.0)), close = c)
end

# A bit-pattern table value (an `unsigned long long`, kept as its Int64 bits).
frombits(v) = reinterpret(Float64, Int64(v))

# A tie on SQZMOM's squeeze ladder at the bar `i` of a golden: a band within
# rounding of a channel edge, where TA-Lib's running sums and CausalFrames'
# compensated ones may fall on either side. The margins are taken in BigFloat
# from the window's values.
function squeezetie(data, p, i)
    b = get(p, :optInBBPeriod, 20)
    k = get(p, :optInKCPeriod, 20)
    nb = get(p, :optInNbDev, 2.0)
    fs = (get(p, :optInFactorWide, 2.0), get(p, :optInFactorNormal, 1.5),
        get(p, :optInFactorNarrow, 1.0))
    (i <= b || i <= k + 1) && return false
    c, h, l = big.(data.close), big.(data.high), big.(data.low)
    w = c[(i-b+1):i]
    mid = sum(w) / b
    sd = sqrt(sum((w .- mid) .^ 2) / b)
    kcm = sum(c[(i-k+1):i]) / k
    band =
        sum(max(h[j] - l[j], abs(c[j-1] - h[j]), abs(c[j-1] - l[j])) for j in (i-k+1):i) / k
    up, lo = mid + nb * sd, mid - nb * sd
    tol = 1e-12 * (abs(kcm) + band)
    return any(
        m -> abs(lo - (kcm - m * band)) < tol || abs(up - (kcm + m * band)) < tol,
        fs,
    )
end

# A naive CHOP or CHOPTR: every window re-summed and re-scanned, as ta_CHOP.c
# does, 1-based, `missing` for the first `n` bars.
function chopnaive(h, l, c, n, truebox)
    out = Vector{Union{Missing,Float64}}(missing, length(c))
    for t in (n+1):length(c)
        js = (t-n+1):t
        s = sum(max(h[j], c[j-1]) - min(l[j], c[j-1]) for j in js)
        r =
            truebox ?
            maximum(max(h[j], c[j-1]) for j in js) -
            minimum(min(l[j], c[j-1]) for j in js) :
            maximum(h[js]) - minimum(l[js])
        out[t] =
            (truebox ? s <= 0 : (r <= 0 || s <= 0)) ? 100.0 :
            100.0 * (log10(s / r) / log10(n))
    end
    return out
end

chopof(truebox, d, n) = only(foldseries((truebox ? CHOPTR : CHOP)(; period = n), d))

# A naive KST: each leg's ROC smoothed by the window mean at TA-Lib's start,
# 1-based.
function kstnaive(x, p)
    rocs, smas, sig = p[1:4], p[5:8], p[9]
    N = length(x)
    roc(t, r) = x[t-r] != 0 ? (x[t] / x[t-r] - 1) * 100 : 0.0
    lb = maximum(rocs .+ smas .- 1) + sig - 1
    line = Vector{Union{Missing,Float64}}(missing, N)
    for t in (lb-sig+2):N
        legs = [sum(roc(u, rocs[k]) for u in (t-smas[k]+1):t) / smas[k] for k in 1:4]
        line[t] = legs[1] + 2 * legs[2] + 3 * legs[3] + 4 * legs[4]
    end
    signal = Vector{Union{Missing,Float64}}(missing, N)
    for t in (lb+1):N
        signal[t] = sum(line[(t-sig+1):t]) / sig
    end
    line[1:lb] .= missing
    return line, signal
end

# The 0-based bar of the first value of `s`'s first output over `data`.
firstbar(s, data) = findfirst(!ismissing, first(foldseries(s, data))) - 1

# test_stc.c's walk: integer state plus one IEEE add per bar.
function stcwalk(n)
    x = UInt64(20260924)
    c = zeros(n)
    c[1] = 100.0
    for i in 2:n
        x = 0x5851f42d4c957f2d * x + 0x14057b7ef767814f
        c[i] = c[i-1] + (Float64(x >> 11) / 9007199254740992.0 - 0.5)
    end
    return c
end

stc(x; fast = 23, slow = 50, cycle = 10, u = 0) =
    series1(
        STC(:close; fastperiod = fast, slowperiod = slow, cycleperiod = cycle,
            unstable = u), x)

@testset "S12 momentum additions" begin
    ref = loadref()

    @testset "goldens" begin
        checkgoldens("IBS"; outputs = (:outReal,)) do p, data
            (foldseries(IBS(), data).ibs,)
        end
        for (fn, ctor, out) in (("CHOP", CHOP, :chop), ("CHOPTR", CHOPTR, :choptr))
            checkgoldens(fn; outputs = (:outReal,)) do p, data
                (foldseries(ctor(; period = get(p, :optInTimePeriod, 14)), data)[out],)
            end
        end
        checkgoldens("CRSI"; outputs = (:outReal,)) do p, data
            s = ConnorsRSI(:close; period = get(p, :optInTimePeriod, 3),
                streakperiod = get(p, :optInStreakPeriod, 2),
                rankperiod = get(p, :optInRankPeriod, 100),
                unstable = get(p, :unstable, 0))
            (foldseries(s, data).close_crsi,)
        end
        checkgoldens("DOSC"; outputs = (:outReal,)) do p, data
            s = DOSC(:close; period = get(p, :optInTimePeriod, 14),
                firstperiod = get(p, :optInFirstPeriod, 5),
                secondperiod = get(p, :optInSecondPeriod, 3),
                signalperiod = get(p, :optInSignalPeriod, 9),
                unstable = get(p, :unstable, 0))
            (foldseries(s, data).close_dosc,)
        end
        checkgoldens("FISHER"; outputs = (:outFisher, :outTrigger)) do p, data
            s = FisherTransform(; period = get(p, :optInTimePeriod, 10),
                unstable = get(p, :unstable, 0))
            Tuple(foldseries(s, data))
        end
        checkgoldens("KST"; outputs = (:outKST, :outKSTSignal)) do p, data
            Tuple(foldseries(KST(:close; kstperiods(p, :sma)...), data))
        end
        checkgoldens("KSTEXT"; outputs = (:outKST, :outKSTSignal)) do p, data
            s = KSTExt(:close; kstperiods(p, :ma)...,
                rocmatype = matypecode(get(p, :optInROCMAType, 0)),
                signalmatype = matypecode(get(p, :optInSignalMAType, 0)),
                unstable = get(p, :unstable, 0))
            Tuple(foldseries(s, data))
        end
        checkgoldens("PSO"; outputs = (:outReal,)) do p, data
            s = PSO(; fastkperiod = get(p, :optInFastK_Period, 8),
                emaperiod = get(p, :optInEMAPeriod, 5), unstable = get(p, :unstable, 0))
            (foldseries(s, data).pso,)
        end
        checkgoldens("STC"; outputs = (:outReal,)) do p, data
            s = STC(:close; fastperiod = get(p, :optInFastPeriod, 23),
                slowperiod = get(p, :optInSlowPeriod, 50),
                cycleperiod = get(p, :optInCyclePeriod, 10),
                unstable = get(p, :unstable, 0))
            (foldseries(s, data).close_stc,)
        end
        checkgoldens("WAVETREND"; outputs = (:outWT1, :outWT2)) do p, data
            s = WaveTrend(; channelperiod = get(p, :optInChannelPeriod, 10),
                averageperiod = get(p, :optInAveragePeriod, 21),
                signalperiod = get(p, :optInSignalPeriod, 4),
                unstable = get(p, :unstable, 0))
            Tuple(foldseries(s, data))
        end
        # A squeeze level on a band exactly at a channel edge in real arithmetic
        # is TA-Lib's rounding, which CausalFrames' compensated sums need not
        # share (DESIGN.md, "Testing"); those bars are skipped.
        checkgoldens("SQZMOM"; outputs = (:outMomentum, :outSqueeze),
            skip = squeezetie) do p, data
            s = SqueezeMomentum(; bbperiod = get(p, :optInBBPeriod, 20),
                nbdev = get(p, :optInNbDev, 2.0), kcperiod = get(p, :optInKCPeriod, 20),
                factorwide = get(p, :optInFactorWide, 2.0),
                factornormal = get(p, :optInFactorNormal, 1.5),
                factornarrow = get(p, :optInFactorNarrow, 1.0))
            Tuple(foldseries(s, data))
        end
    end

    @testset "test_ibs.c" begin
        t = loadtable("test_ibs")
        ibs(d) = foldseries(IBS(), d).ibs
        # The degenerate bars, exactly; the last row's high is NaN.
        hand = trows(t, "ibsHand")
        d = (high = [r["high"] for r in hand], low = [r["low"] for r in hand],
            close = [r["close"] for r in hand])
        d.high[end] = NaN
        got = ibs(d)
        for (k, r) in enumerate(hand)
            @test r["wantNaN"] == 1 ? isnan(got[k]) : samebits(got[k], r["want"])
        end
        # TA_SREF's rows as IEEE bits, and the composition through BOP's
        # quotient: (C − L)/(H − L), or 0.5 where the bar has no range.
        got = ibs(ref)
        for r in trows(t, "ibsSrefRow")
            @test samebits(got[r["bar"]+1], frombits(r["bits"]))
        end
        bop = foldseries(BOP(; open = :low), ref).bop
        @test all(i -> samebits(got[i], ref.high[i] > ref.low[i] ? bop[i] : 0.5),
            eachindex(got))
        # Scaled by 2^k, the same bits.
        for k in (-60, -1, 1, 40)
            s = map(c -> ldexp.(c, k), ref)
            @test all(samebits.(ibs(s), got))
        end
        @test firstbar(IBS(), ref) == 0
    end

    @testset "test_chop.c" begin
        t = loadtable("test_chop")
        syn = synthbars(1200)
        # A staircase whose bars span exactly the close-to-close move.
        st = (
            c = [
                100.0 * prod(1.001 + 0.0005 * ((i * 37) % 11) / 11.0 for i in 1:k;
                    init = 1.0) for k in 0:599
            ],
        )
        stair =
            (high = st.c, low = [i == 1 ? 99.9 : st.c[i-1] for i in 1:600], close = st.c)
        for (k, tb) in ((false, "CHOP"), (true, "CHOPTR"))
            # The compose over TRANGE, SUM, MAX and MIN, periods 2 to 100.
            for d in (ref, syn, stair), n in 2:100
                got = chopof(k, d, n)
                want = chopnaive(d.high, d.low, d.close, n, k)
                @test count(ismissing, got) == n
                @test goldenmatch(got, want; rtol = 1e-12, atol = 1e-12)
                # On contract CHOP is at least 0, and CHOPTR at most 100.
                @test all(v -> v >= -1e-13 && (!k || v <= 100 + 1e-12), skipmissing(got))
            end
            # Futures, October 1993, p. 53: the printed values and the exact ones.
            pub = (high = tarr(t, "chopPubHigh"), low = tarr(t, "chopPubLow"),
                close = tarr(t, "chopPubClose"))
            got = chopof(k, pub, 14)[15:24]
            @test all(abs.(got .- tarr(t, "chopPubPrinted")) .<= 0.005)
            @test all(isapprox.(got, tarr(t, "chopPubExact"); rtol = 1e-14, atol = 1e-13))
            # Skender's SPY bars, each contiguous run fed as its own series.
            rows = trows(t, "chopSkender")
            gold = trows(t, "chopSkenderGold")
            ncheck = 0
            s = 1
            while s <= length(rows)
                e = s
                while e < length(rows) && rows[e+1]["bar"] == rows[e]["bar"] + 1
                    e += 1
                end
                run = rows[s:e]
                d = (high = [r["high"] for r in run], low = [r["low"] for r in run],
                    close = [r["close"] for r in run])
                got = chopof(k, d, 14)
                for g in gold
                    rel = g["bar"] - run[1]["bar"]
                    0 <= rel < length(run) || continue
                    @test isapprox(got[rel+1], g["want"][k+1]; rtol = 1e-14, atol = 1e-13)
                    ncheck += 1
                end
                s = e + 1
            end
            @test ncheck == length(gold)
            got = chopof(k, syn, 14)
            for g in trows(t, "chopSynGold")
                @test isapprox(got[g["bar"]+1], g["want"][k+1]; rtol = 1e-14, atol = 1e-13)
            end

            # The exact edges. All bars identical: 100 on every window.
            flat = (high = fill(100.0, 40), low = fill(100.0, 40), close = fill(100.0, 40))
            @test all(==(100.0), skipmissing(chopof(k, flat, 14)))
            # A gap into a flat window: the raw box empties while the sum holds
            # the gap (100); the true box still spans it (0). Then 0/0, 100.
            g = [i < 5 ? 100.0 : 120.0 for i in 0:34]
            got = chopof(k, (high = g, low = g, close = g), 14)
            last0 = k ? 18 : 17
            @test all(==(0.0), got[15:(last0+1)])
            @test all(==(100.0), got[(last0+2):35])
            # The same gap into a 0.01 box: the raw box is not bounded by 100.
            h = [i < 5 ? 100.0 : 120.01 for i in 0:34]
            l = [i < 5 ? 100.0 : 120.0 for i in 0:34]
            c = [i < 5 ? 100.0 : 120.005 for i in 0:34]
            m = maximum(skipmissing(chopof(k, (high = h, low = l, close = c), 14)))
            @test k ? m <= 100 : 288.2 <= m <= 288.4
            # A staircase of 0.25 steps: exactly 0 at every period.
            c = [100.0 + 0.25 * i for i in 0:59]
            sc = (high = c, low = [i == 1 ? 99.75 : c[i-1] for i in 1:60], close = c)
            for n in 2:40
                @test all(==(0.0), skipmissing(chopof(k, sc, n)))
            end
            # The published bars scaled by 2^-60, bit for bit.
            tiny = map(x -> ldexp.(x, -60), pub)
            @test all(samebits.(chopof(k, tiny, 14)[15:end], chopof(k, pub, 14)[15:end]))
            # Off contract: a close outside its own bar is negative, unclamped.
            h = [100.0; 100.0; fill(151.0, 18)]
            l = [100.0; 100.0; fill(150.0, 18)]
            c = [100.0; 150.0; fill(150.5, 18)]
            got = chopof(k, (high = h, low = l, close = c), 14)
            @test isapprox(got[15], -51.79411071990855; rtol = 1e-14, atol = 1e-13)
            @test all(==(100.0), got[16:20])
            # Off contract, a zero sum under an open box: 100, not log10(0).
            h = [100.0; 100.0; fill(200.0, 18)]
            c = [100.0; 200.0; fill(200.0, 18)]
            @test all(==(100.0),
                skipmissing(chopof(k, (high = h, low = h, close = c), 14)))
            # The lookback is the period.
            for n in (2, 14, 100)
                @test firstbar((k ? CHOPTR : CHOP)(; period = n), syn) == n
            end
        end
        # A constant box: the sum over the box is the period. ta_CHOP.c's
        # re-summed window gives exactly 100 at period 61; the compensated
        # sliding sum is the correctly rounded 61·TR, one rounding away.
        c = fill(100.0, 128)
        box = (high = fill(100.0 * (1 + 1e-3), 128), low = fill(100.0 * (1 - 1e-3), 128),
            close = c)
        @test all(
            v -> isapprox(v, 100.0; atol = 1e-12),
            skipmissing(chopof(false, box, 61)),
        )
    end

    @testset "test_crsi.c" begin
        t = loadtable("test_crsi")
        series = Dict("CRSI_CORPUS" => ref.close, "CRSI_TICKS" => tarr(t, "crsiTicks"),
            "CRSI_STREAK" => tarr(t, "crsiStreak"))
        crsi(x, m1, m2, P; u = 0) = series1(
            ConnorsRSI(:close; period = m1,
                streakperiod = m2, rankperiod = P, unstable = u), x)
        bits(name) = frombits.(t["arrays"][name]["values"])
        # trading-signals' goldens at 1e-12, from bar 0 or from the anchor a
        # start index puts the legs at.
        for r in trows(t, "crsiGoldens")
            tag, ser, m1, m2, P, s, e, beg, w = r["values"]
            want = bits(match(r"\((.*)\)", w)[1] |> strip)
            x = series[ser]
            if s == 0
                got = crsi(x, m1, m2, P)
                @test count(!ismissing, got) == length(want)
                @test firstbar(
                    ConnorsRSI(:close; period = m1, streakperiod = m2,
                        rankperiod = P), (close = x,)) == beg
                @test all(isapprox.(got[(beg+1):end], want; rtol = 1e-12, atol = 1e-12))
            else
                a = s - max(m1, m2 + 1, P + 1)
                got = crsi(x[(a+1):(e+1)], m1, m2, P)
                @test all(isapprox.(got[(s-a+1):end], want; rtol = 1e-12, atol = 1e-12))
            end
        end
        tuples = [Tuple(v) for v in t["arrays"]["crsiTuples"]["values"]]
        # Flat, rising and falling: exactly 100/3, 200/3 and 0.
        for (x, want) in ((fill(100.0, 400), frombits(0x4040aaaaaaaaaaab)),
            ([(10000 + 37i) / 100 for i in 0:399], frombits(0x4050aaaaaaaaaaab)),
            ([(40000 - 37i) / 100 for i in 0:399], 0.0))
            for (m1, m2, P) in tuples
                got = crsi(x, m1, m2, P)
                @test count(ismissing, got) == max(m1, m2 + 1, P + 1)
                @test all(==(want), skipmissing(got))
            end
        end
        # A zero close: every value finite and in [0, 100], and the exact arm
        # around it.
        z = copy(ref.close)
        z[151] = 0.0
        for (k, (m1, m2, P)) in enumerate(tuples)
            got = collect(skipmissing(crsi(z, m1, m2, P)))
            @test all(v -> isfinite(v) && 0 <= v <= 100, got)
            name = k == 3 ? "crsiZero2_2_2" : k == 4 ? "crsiZero3_2_5" : nothing
            name === nothing && continue
            full = crsi(z, m1, m2, P)
            @test all(isapprox.(full[149:161], bits(name); rtol = 1e-12, atol = 1e-12))
        end
        # The unstable period only drops leading outputs, bit for bit.
        for (m1, m2, P) in ((3, 2, 100), (20, 2, 5), (3, 20, 5), (14, 14, 20), (2, 2, 2))
            base = crsi(ref.close, m1, m2, P)
            for u in (0, 1, 3, 98, 99, 140)
                lb = max(m1 + u, m2 + u + 1, P + 1)
                got = crsi(ref.close, m1, m2, P; u)
                @test count(ismissing, got) == min(lb, 252)
                @test all(samebits.(got[(lb+1):end], base[(lb+1):end]))
            end
        end
        @test_throws ArgumentError ConnorsRSI(:close; period = 1)
        @test_throws ArgumentError ConnorsRSI(:close; streakperiod = 1)
        @test_throws ArgumentError ConnorsRSI(:close; rankperiod = 1)
        @test_throws ArgumentError ConnorsRSI(:close; rankperiod = 10_001)
        @test firstbar(ConnorsRSI(:close; rankperiod = 10_000),
            (close = 100.0 .+ sin.(1:10_010),)) == 10_001
    end

    @testset "test_dosc.c" begin
        t = loadtable("test_dosc")
        dosc(x, a, b, c, d; u = 0) = series1(
            DOSC(:close; period = a, firstperiod = b,
                secondperiod = c, signalperiod = d, unstable = u), x)
        # LEAN's DerivativeOscillator over TA_SREF, at 1e-12.
        for r in trows(t, "doscGolden")
            got = dosc(ref.close, r["t"], r["f"], r["s"], r["g"])
            @test abs(got[r["bar"]+1] - r["value"]) <= 1e-12
        end
        # Flat for 100 bars, then TA_SREF: exactly 0 inside the run, then the
        # transient TA_RSI's neutral 50 sets.
        x = [i <= 100 ? 100.0 : ref.close[i] for i in 1:252]
        got = dosc(x, 14, 5, 3, 9)
        @test firstbar(DOSC(:close), (close = x,)) == 28
        @test all(==(0.0), got[29:100])
        for r in trows(t, "doscTransient")
            @test abs(got[r["bar"]+1] - r["value"]) <= 1e-12
        end
        # The lookback: RSI's, each EMA's and the signal's, each stage under
        # its unstable period.
        for (a, b, c, d) in ((14, 5, 3, 9), (2, 2, 2, 2), (21, 9, 5, 13)), u in (0, 1, 4)
            @test firstbar(
                DOSC(:close; period = a, firstperiod = b, secondperiod = c,
                    signalperiod = d, unstable = u), ref) ==
                  a + (b - 1) + (c - 1) + (d - 1) + 3u
        end
        @test_throws ArgumentError DOSC(:close; signalperiod = 1)
    end

    @testset "test_fisher.c" begin
        t = loadtable("test_fisher")
        fish(d, n; u = 0) = foldseries(FisherTransform(; period = n, unstable = u), d)
        close(a, b) = abs(a - b) <= 1e-12 * max(1, abs(b))
        # The 50-digit transcription of Ehlers' listing over TA_SREF, at
        # periods 10, 20 (the clamp fires) and 50.
        for r in trows(t, "fishGolden")
            o = fish(ref, r["period"])
            @test close(o.fisher_fisher[r["bar"]+1], r["fisher"])
            @test close(o.fisher_trigger[r["bar"]+1], r["trigger"])
        end
        # Tulip's vector, printed to three decimals.
        o = fish((high = tarr(t, "tulipHigh"), low = tarr(t, "tulipLow")), 5)
        @test all(abs.(o.fisher_fisher[5:15] .- tarr(t, "tulipFisher")) .<= 1e-3)
        @test all(abs.(o.fisher_trigger[5:15] .- tarr(t, "tulipTrigger")) .<= 1e-3)
        # LEAN's spy_with_fisher.txt column, nine decimals.
        o = fish((high = tarr(t, "leanHigh"), low = tarr(t, "leanLow")), 10)
        for r in trows(t, "fishLean")
            @test abs(o.fisher_fisher[r["bar"]+1] - r["fisher"]) <= 1e-9
        end
        # A flat run inside moving data, and a flat series.
        h, l = copy(ref.high), copy(ref.low)
        h[101:140] .= 50.0
        l[101:140] .= 50.0
        o = fish((high = h, low = l), 10)
        for r in trows(t, "fishFlatRun")
            @test close(o.fisher_fisher[r["bar"]+1], r["fisher"])
            @test close(o.fisher_trigger[r["bar"]+1], r["trigger"])
        end
        o = fish((high = fill(7.5, 252), low = fill(7.5, 252)), 10)
        @test all(==(0.0), skipmissing(o.fisher_fisher))
        @test all(==(0.0), skipmissing(o.fisher_trigger))
        # The unstable period only delays the output; its first trigger is the
        # fisher of the bar before, not the zero seed.
        base = fish(ref, 10)
        for u in (0, 1, 5, 40)
            o = fish(ref, 10; u)
            @test count(ismissing, o.fisher_fisher) == 9 + u
            @test isequal(o.fisher_fisher[(10+u):end], base.fisher_fisher[(10+u):end])
            @test o.fisher_trigger[10+u] == (u == 0 ? 0.0 : base.fisher_fisher[9+u])
        end
        @test_throws ArgumentError FisherTransform(; period = 1)
        @test firstbar(FisherTransform(; period = 2), ref) == 1
    end

    @testset "test_kst.c" begin
        t = loadtable("test_kst")
        kst(x, p) = Tuple(
            foldseries(
                KST(:close; roc1period = p[1], roc2period = p[2],
                    roc3period = p[3], roc4period = p[4], sma1period = p[5],
                    sma2period = p[6], sma3period = p[7], sma4period = p[8],
                    signalperiod = p[9]), (close = x,)),
        )
        def = (10, 15, 20, 30, 10, 10, 10, 15, 9)
        # LEAN's rows over TA_SREF and over the synthetic series. The C test
        # holds TA-Lib's running sums to 1e-13 absolute; the near-zero row
        # (bar 147, −0.0266) cancels legs of order 100, where the compensated
        # window means land 1.3e-13 from LEAN's decimal, so 2e-13 here.
        k, s = kst(ref.close, def)
        @test firstbar(KST(:close), ref) == 52
        for r in trows(t, "kstSrefRows")
            @test isapprox(k[r["bar"]+1], r["kst"]; rtol = 1e-14, atol = 2e-13)
            @test isapprox(s[r["bar"]+1], r["sig"]; rtol = 1e-14, atol = 2e-13)
        end
        k, s = kst(synthclose(1200), def)
        for r in trows(t, "kstSynthRows")
            @test isapprox(k[r["bar"]+1], r["kst"]; rtol = 1e-14, atol = 1e-12)
            @test isapprox(s[r["bar"]+1], r["sig"]; rtol = 1e-14, atol = 1e-12)
        end
        # The composite of ROCs and window means, over the grid, on TA_SREF, a
        # zero price and negative values.
        zp = [100.0 + (i % 13) * 0.37 - (i % 5) * 0.11 for i in 0:299]
        zp[101] = 0.0
        neg = [(i % 11) * 0.73 - 3.1 - (i % 4) * 0.29 for i in 0:299]
        for x in (ref.close, zp, neg), r in trows(t, "kstGrid")
            p = Tuple(r["p"])
            got = kst(x, p)
            want = kstnaive(x, p)
            scale = 1e-9 * maximum(v -> abs(v), skipmissing(want[1]); init = 1.0)
            @test all(o -> goldenmatch(got[o], want[o]; rtol = 1e-9, atol = scale), 1:2)
        end
        @test all(v -> isfinite(v), skipmissing(kst(zp, def)[1]))
        # Flat: exactly 0 on both outputs.
        k, s = kst(fill(42.25, 300), def)
        @test all(==(0.0), skipmissing(k)) && all(==(0.0), skipmissing(s))
        @test_throws ArgumentError KST(:close; roc1period = 0)
        @test_throws ArgumentError KST(:close; signalperiod = 0)
    end

    @testset "test_kstext.c" begin
        t = loadtable("test_kstext")
        kstext(x, p, rm, sm; u = 0) =
            Tuple(
                foldseries(
                    KSTExt(:close; roc1period = p[1], roc2period = p[2],
                        roc3period = p[3], roc4period = p[4], ma1period = p[5],
                        ma2period = p[6], ma3period = p[7], ma4period = p[8],
                        signalperiod = p[9], rocmatype = rm, signalmatype = sm, unstable = u,
                    ),
                    (close = x,)),
            )
        grid = [Tuple(r["p"]) for r in trows(t, "kstextGrid")]
        # Every type SMA is KST.
        for p in grid
            want = Tuple(
                foldseries(
                    KST(:close; roc1period = p[1], roc2period = p[2],
                        roc3period = p[3], roc4period = p[4], sma1period = p[5],
                        sma2period = p[6], sma3period = p[7], sma4period = p[8],
                        signalperiod = p[9]), ref),
            )
            @test all(o -> isequal(kstext(ref.close, p, :sma, :sma)[o], want[o]), 1:2)
        end
        # LEAN's KnowSureThing per MA type, on the synthetic series.
        syn = synthclose(1200)
        for r in trows(t, "kstextLeanRows")
            m = tablematype(r["type"])
            k, s = kstext(syn, grid[r["grid"]+1], m, m)
            @test abs(k[r["bar"]+1] - r["kst"]) <= 2e-11 + 1e-12 * abs(r["kst"])
            @test abs(s[r["bar"]+1] - r["sig"]) <= 2e-11 + 1e-12 * abs(r["sig"])
        end
        # The lookback pins (TA_MAType_DISABLED has no matype).
        def = (10, 15, 20, 30, 10, 10, 10, 15, 9)
        for (p, rm, sm, u, want) in ((def, :sma, :sma, 0, 52), (def, :ema, :ema, 0, 52),
            (def, :ema, :ema, 5, 62), (def, :ema, :sma, 5, 57), (def, :sma, :ema, 5, 57),
            (def, :dema, :tema, 0, 82), (def, :mama, :mama, 0, 94),
            ((50, 1, 1, 1, 40, 2, 3, 4, 1), :wma, :wma, 0, 89),
            ((1, 50, 1, 1, 2, 40, 3, 4, 1), :wma, :wma, 0, 89),
            ((1, 1, 50, 1, 2, 3, 40, 4, 1), :wma, :wma, 0, 89),
            ((1, 1, 1, 50, 2, 3, 4, 40, 1), :wma, :wma, 0, 89),
            ((50, 1, 1, 1, 2, 3, 4, 40, 1), :wma, :wma, 0, 51),
            ((1, 1, 1, 50, 40, 3, 4, 2, 1), :wma, :wma, 0, 51))
            x = synthclose(300)
            @test findfirst(!ismissing, kstext(x, p, rm, sm; u)[1]) - 1 == want
        end
        # Flat: exactly 0 for every type.
        for m in MATYPES
            k, s = kstext(fill(42.25, 300), def, m, m)
            @test all(==(0.0), skipmissing(k)) && all(==(0.0), skipmissing(s))
        end
        @test_throws ArgumentError KSTExt(:close; rocmatype = :nope)
        @test_throws ArgumentError KSTExt(:close; ma1period = 0)
    end

    @testset "test_pso.c" begin
        t = loadtable("test_pso")
        pso(d, n, m) = foldseries(PSO(; fastkperiod = n, emaperiod = m), d).pso
        rows(d, name, tol) =
            for r in trows(t, name)
                @test abs(pso(d, r["n"], r["m"])[r["bar"]+1] - r["value"]) <= tol
            end
        # The 60-digit evaluation over TA_SREF, LEAN, and trading-signals past
        # its seed's decay.
        rows(ref, "psoGolden", 2e-15)
        rows(ref, "psoLean", 1e-13)
        rows(ref, "psoTs", 2e-15)
        # #473's series, built from sin and cos, and its flat run.
        syn = synthbars(1200)
        rows(syn, "psoSeriesGolden", 1e-13)
        fl = map(c -> c[1:200], syn)
        foreach(c -> (c[61:120] .= 130.7), fl)
        rows(fl, "psoTsFlat", 1e-13)
        # Started inside a flat run, every output is exactly 0; a machine-flat
        # window (a one-ulp range) reads the same, bit for bit.
        flat = map(c -> c[1:200], ref)
        foreach(c -> (c[61:120] .= 130.7), flat)
        @test all(==(0.0), skipmissing(pso(map(c -> c[61:120], flat), 8, 5)))
        mach = map(copy, flat)
        mach.high[81:99] .= nextfloat(130.7)
        mach.close[81:99] .= nextfloat(130.7)
        @test all(samebits.(pso(mach, 8, 5)[16:end], pso(flat, 8, 5)[16:end]))
        # The lookback: the %K window and both EMA passes, each under EMA's
        # unstable period.
        for (n, m) in ((8, 5), (5, 1), (14, 3), (1, 1)), u in (0, 2)
            @test firstbar(PSO(; fastkperiod = n, emaperiod = m, unstable = u), ref) ==
                  n - 1 + 2 * (m - 1 + u)
        end
        @test_throws ArgumentError PSO(; fastkperiod = 0)
    end

    @testset "test_stc.c" begin
        t = loadtable("test_stc")
        w = stcwalk(1200)
        @test w[2] == 99.8127323702862 && w[1200] == 98.4624711415217
        # LEAN's SchaffTrendCycle on the walk, and bar 73 from bar 0.
        got = stc(w)
        for r in trows(t, "stcLean")
            @test abs(got[r["bar"]+1] - r["want"]) <= 2e-10
        end
        @test abs(got[74] - 1.2058547348130355) <= 5e-12
        # TA-Lib's startIdx 73 anchors the chain at bar 6: the smoothers seed
        # on their first value.
        a = 73 - 67
        got = stc(w[(a+1):end])
        for r in trows(t, "stcEarly")
            @test abs(got[r["bar"]-a+1] - r["want"]) <= 5e-12
        end
        # A sustained trend reads exactly 100 once PF saturates (the hold).
        c = stcwalk(200)
        append!(c, [c[200] + 0.002 * k^2 for k in 1:400])
        @test all(==(100.0), stc(c)[265:end])
        # Flat runs: the line is an exact constant.
        @test all(==(0.0), skipmissing(stc(fill(123.45, 1000))))
        c = stcwalk(300)
        append!(c, [c[300] - 0.2 * k for k in 1:60])
        append!(c, fill(c[end], 1640))
        @test all(==(100.0), stc(c)[416:end])
        # Halving toward 0 through the subnormals: the fused step reaches +0.0.
        for p in (130.0, 130.7, 101.3)
            w3 = stcwalk(300)
            c = [(w3 .- w3[300]) .+ p; fill(p, 2700)]
            got = stc(c)
            @test samebits(got[1388], 2 * nextfloat(0.0))
            @test samebits(got[1389], nextfloat(0.0))
            @test all(v -> samebits(v, 0.0), got[1390:end])
        end
        # Fast and slow swap; equal periods hold 0.
        for (f, s, cy) in ((50, 23, 10), (3, 2, 2), (26, 12, 40))
            a = stc(w; fast = f, slow = s, cycle = cy)
            @test isequal(a, stc(w; fast = s, slow = f, cycle = cy))
            @test count(ismissing, a) == max(f, s) - 1 + 2 * (cy - 1)
        end
        for (f, cy) in ((23, 10), (2, 2), (40, 40))
            @test all(==(0.0), skipmissing(stc(w; fast = f, slow = f, cycle = cy)))
        end
        # The lookback: the line's EMA, both windows and STC's own id.
        for tp in trows(t, "stcTuples"), u in (0, 5)
            f, s, cy = tp["fast"], tp["slow"], tp["cycle"]
            @test count(ismissing, stc(w; fast = f, slow = s, cycle = cy, u)) ==
                  s - 1 + u + 2 * (cy - 1) + u
        end
        @test_throws ArgumentError STC(:close; cycleperiod = 1)
    end

    @testset "test_wavetrend.c" begin
        t = loadtable("test_wavetrend")
        wt(d, a, b, c) = foldseries(WaveTrend(; channelperiod = a, averageperiod = b,
            signalperiod = c), d)
        # LEAN's WaveTrendOscillator over TA_SREF.
        for r in trows(t, "wtGolden")
            o = wt(ref, r["n1"], r["n2"], r["n3"])
            @test abs(o.wavetrend_wt1[r["bar"]+1] - r["wt1"]) <=
                  1e-11 * max(abs(r["wt1"]), 1)
            @test abs(o.wavetrend_wt2[r["bar"]+1] - r["wt2"]) <=
                  1e-11 * max(abs(r["wt2"]), 1)
        end
        # The flat run: 150 bars of TA_SREF, then 450 at the last close. Every
        # output finite and never above where the run started; channel 10
        # freezes and settles, where the unguarded form sits at 66.67.
        p = ref.close[150]
        d = map(
            c -> [c[1:150]; fill(p, 450)],
            (high = ref.high, low = ref.low,
                close = ref.close),
        )
        for (a, b, c) in ((10, 21, 4), (100, 40, 8))
            o = wt(d, a, b, c)
            beg = findfirst(!ismissing, o.wavetrend_wt1)
            @test all(isfinite, skipmissing(o.wavetrend_wt1))
            @test all(isfinite, skipmissing(o.wavetrend_wt2))
            first = abs(o.wavetrend_wt1[max(151, beg)])
            @test all(v -> abs(v) <= first, o.wavetrend_wt1[max(151, beg):end])
            a == 10 && @test abs(o.wavetrend_wt1[end]) < 1e-9
        end
        # The lookback, with EMA's unstable period on each of its three stages.
        for (a, b, c) in ((10, 21, 4), (2, 1, 1), (9, 12, 3)), u in (0, 2)
            @test firstbar(
                WaveTrend(; channelperiod = a, averageperiod = b,
                    signalperiod = c, unstable = u), ref) ==
                  2 * (a - 1 + u) + (b - 1 + u) + (c - 1)
        end
        @test_throws ArgumentError WaveTrend(; channelperiod = 1)
    end

    @testset "test_sqzmom.c" begin
        t = loadtable("test_sqzmom")
        g = loadgdata()
        sq(d; kw...) = foldseries(SqueezeMomentum(; kw...), d)
        # The lookback cases.
        for r in trows(t, "sqzCases")
            s = SqueezeMomentum(; bbperiod = r["bbPeriod"], nbdev = r["nbDev"],
                kcperiod = r["kcPeriod"], factorwide = r["wide"],
                factornormal = r["normal"], factornarrow = r["narrow"])
            @test firstbar(
                s,
                (open = g.open[1:400], high = g.high[1:400],
                    low = g.low[1:400], close = g.close[1:400]),
            ) == r["wantLookback"]
        end
        # pandas-ta-classic's and ta4j's captures: the momentum to 1e-13 of
        # the largest close, the level exactly (ta4j has no −1).
        for (name, gd, b, k, merge) in (("P2020", false, 20, 20, false),
            ("P1420", false, 14, 20, false), ("P2014", false, 20, 14, false),
            ("J2020", false, 20, 20, true), ("GP2020", true, 20, 20, false),
            ("GJ2020", true, 20, 20, true))
            d = gd ? map(c -> c[1:252], g) : ref
            o = sq(d; bbperiod = b, kcperiod = k)
            mom = tarr(t, "sqzOracleMom" * name)
            lvl = only(t["arrays"]["sqzOracleLvl"*name]["values"])
            n = length(lvl)
            @test count(!ismissing, o.sqzmom_momentum) == n
            tol = 1e-13 * maximum(abs, d.close)
            @test all(abs.(o.sqzmom_momentum[(end-n+1):end] .- mom) .<= tol)
            want = [ch == 'm' ? -1 : ch - '0' for ch in lvl]
            got = o.sqzmom_squeeze[(end-n+1):end]
            merge && (got = max.(got, 0))
            @test got == want
        end
        # The exact ties, on ramps at b = 2 and k = 4.
        for (rising, nb, wide, normal, narrow, want) in ((true, 2.0, 3.0, 2.0, 1.0, 1),
            (true, 2.0, 3.0, 2.5, 2.0, 2), (true, 2.0, 2.0, 1.0, 0.5, 0),
            (false, 2.0, 3.0, 2.0, 1.0, 1), (false, 2.0, 3.0, 2.5, 2.0, 2),
            (false, 2.0, 2.0, 1.0, 0.5, 0), (false, 6.0, 2.0, 1.0, 0.5, 0),
            (true, 6.0, 2.0, 1.0, 0.5, 0))
            r = [rising ? 100.0 + i : 1000.0 - i for i in 0:39]
            o = sq((high = r, low = r, close = r); bbperiod = 2, nbdev = nb, kcperiod = 4,
                factorwide = wide, factornormal = normal, factornarrow = narrow)
            @test count(ismissing, o.sqzmom_squeeze) == 6
            @test all(==(want), skipmissing(o.sqzmom_squeeze))
        end
        # Flat: no test is strictly met, level 0 and momentum 0. nbdev 0 puts
        # the bands on the middle band, inside every channel: level 3.
        f = fill(50.0, 100)
        o = sq((high = f, low = f, close = f))
        @test all(==(0), skipmissing(o.sqzmom_squeeze))
        @test all(==(0.0), skipmissing(o.sqzmom_momentum))
        @test all(==(3), skipmissing(sq(ref; nbdev = 0).sqzmom_squeeze))
        # A series one bar short gives no output, the next bar one.
        @test all(ismissing, sq(map(c -> c[1:38], ref)).sqzmom_momentum)
        @test count(!ismissing, sq(map(c -> c[1:39], ref)).sqzmom_momentum) == 1
        @test_throws ArgumentError SqueezeMomentum(; bbperiod = 1)
        @test_throws ArgumentError SqueezeMomentum(; factornormal = 2.5)
        @test_throws ArgumentError SqueezeMomentum(; factornarrow = 1.6)
        @test SqueezeMomentum(; factorwide = 1.5) isa CausalFrames.Summarizer
    end

    @testset "missing bars are skipped" begin
        n = 80
        base = map(c -> c[1:n], ref)
        withgaps = map(
            c -> (v = Union{Missing,Float64}[]; foreach(x -> push!(v, missing, x), c); v),
            base,
        )
        for s in PLAIN_S12
            want = foldseries(s, base)
            got = foldseries(s, withgaps)
            for o in keys(want)
                @test all(ismissing, got[o][1:2:end])
                @test isequal(got[o][2:2:end], want[o])
            end
        end
    end

    @testset "streaming properties" begin
        t = map(c -> c[1:120], ref)
        for s in PLAIN_S12
            checkstreaming(s, t)
        end
        checkstreaming(IBS(), t; window = Bars(3), timewindow = 2)
        checkstreaming(IBS(), t)
    end

    @testset "zero allocations" begin
        rng = Random.MersenneTwister(5)
        mkrow(x) = (time = 1, open = x, high = x + 1, low = x - 1, close = x, volume = 1e5)
        for s in PLAIN_S12
            st = CausalFrames.fresh(s, S2_INTYPES)
            for x in 100.0 .+ randn(rng, 60)
                CausalFrames.update!(st, mkrow(x))
            end
            @test allocs(CausalFrames.update!, st, mkrow(101.5)) == 0
            @test allocs(
                CausalFrames.update!,
                st,
                merge(mkrow(101.5), (close = missing,)),
            ) == 0
            @test allocs(CausalFrames.value, st) == 0
            @test allocs(fresh!, st) == 0
        end
    end

    @testset "parameter ranges" begin
        @test_throws ArgumentError CHOP(; period = 1)
        @test_throws ArgumentError CHOPTR(; period = 100_001)
        @test_throws ArgumentError DOSC(:close; unstable = -1)
        @test_throws ArgumentError FisherTransform(; unstable = :auto5)
        @test_throws ArgumentError PSO(; emaperiod = 0)
        @test_throws ArgumentError WaveTrend(; averageperiod = 0)
        @test_throws ArgumentError SqueezeMomentum(; nbdev = -1)
        @test_throws ArgumentError KSTExt(:close; signalmatype = :nope)
    end
end
