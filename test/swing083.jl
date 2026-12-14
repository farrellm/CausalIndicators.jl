# S13, TA-Lib 0.8.3's volatility, volume and swing-state additions: the
# structured ROGERSSATCHELL and SI, and the plain ASI, RVIR, CKSP, EMV, KVO and
# ZIGZAG, against TA-Lib's goldens, tables and oracles. The table helpers
# (`tarr`, `trows`, `samebits`) are additions083.jl's, `firstbar` is
# momentum083.jl's.

# One of each plain S13 state, for the missing, streaming, allocation and JET
# checks.
const PLAIN_S13 = [
    ASI(), ASI(; limitmove = 0.37),
    RVIR(; period = 3, stddevperiod = 4, unstable = 1),
    ChandeKrollStop(; period = 4, multiplier = 1.5, stopperiod = 3, unstable = 1),
    EMV(; period = 4), EMV(; period = 1, volumedivisor = 1),
    KVO(; fastperiod = 3, slowperiod = 5, signalperiod = 2, unstable = 1),
]

# ZigZag reads the bar's time, so it has its own state; its checks run beside
# PLAIN_S13's.
const ZIGZAG_S13 = [ZigZag(), ZigZag(; sensitivity = 2, mintrendlength = 3)]

# The pivot's `:time` under foldseries, whose times are 1:n, as TA-Lib's
# absolute (0-based) pivot index.
pivotindex(ts) = [ismissing(t) ? missing : t - 1 for t in ts]

# Equal to `want` within `rel` of it, or within `abs` where it is 0.
near(got, want; rel, abs = 0.0) =
    !ismissing(got) && Base.abs(got - want) <= max(rel * Base.abs(want), abs)

rs(d, n; a = 1.0) =
    foldseries(RogersSatchell(; annualization = a), d; window = Bars(n)).w_rogerssatchell

# test_rogerssatchell.c's term and window, summed afresh on every bar: the
# reference its rebuild legs hold the running sum to. 1-based, `missing` before
# the first full window.
rsterm(o, h, l, c) =
    o > 0 && h > 0 && l > 0 && c > 0 ? log(h / c) * log(h / o) + log(l / c) * log(l / o) :
    0.0
function rsfresh(d, n; a = 1.0)
    t = rsterm.(d.open, d.high, d.low, d.close)
    out = Vector{Union{Missing,Float64}}(missing, length(t))
    for i in n:length(t)
        s = 0.0
        for j in (i-n+1):i
            s += t[j]
        end
        out[i] = s > 0 ? sqrt(a) * sqrt(s / n) : 0.0
    end
    return out
end

# test_rogerssatchell.c's 300-bar synthetic series with a 50-bar stretch at
# `flat` from the 0-based bar `from`: shape 1 makes it drift-only bars (open at
# the low, close at the high), shape 2 puts one inconsistent bar mid-stretch.
function rsseries(flat, from; shape = 0)
    o, h, l, c = (zeros(300) for _ in 1:4)
    to = from + 49
    for i in 0:299
        k = i + 1
        if from <= i <= to
            o[k] = h[k] = l[k] = c[k] = flat
            if shape == 1
                h[k] = flat * (1.0 + 0.001 * (1 + i % 7))
                c[k] = h[k]
            elseif shape == 2 && i == from + 25
                h[k], l[k], c[k] = flat * 1.005, flat * 0.9999, flat * 1.01
            end
            continue
        end
        p = 100.0 + 10.0 * sin(i / 7.0) + 0.15 * i
        q = i == 0 ? p : c[k-1]
        c[k], o[k] = p, q
        h[k], l[k] = max(q, p) + 0.5, min(q, p) - 0.5
    end
    return (open = o, high = h, low = l, close = c)
end

# A shock of 20% at bar 150 in a series of 1e-6 bars.
function rsshock()
    p = [100.0 + 0.01 * i for i in 0:299]
    w = [i == 150 ? 0.20 : 1e-6 for i in 0:299]
    return (open = p, high = p .* (1.0 .+ w), low = p .* (1.0 .- w),
        close = p .* (1.0 .+ w .* 0.25))
end

# Agreement with a fresh-sum reference from the first full window, to 1e-12
# relative (absolute where it is 0).
rsagrees(got, want, n) = all(i -> near(got[i], want[i]; rel = 1e-12, abs = 1e-12),
    n:length(want))

si(d; limitmove = 3.0) =
    foldseries(SwingIndex(; limitmove), d; window = Bars(2)).w_si
asi(d; limitmove = 3.0) = foldseries(ASI(; limitmove), d).asi

rvir(d, n, sd; u = 0) =
    foldseries(RVIR(; period = n, stddevperiod = sd, unstable = u), d).rvir
rvi(x, n, sd; u = 0) =
    series1(RVI(:close; period = n, stddevperiod = sd, unstable = u), x)

cksp(d, p, x, q; u = 0) = foldseries(
    ChandeKrollStop(; period = p, multiplier = x, stopperiod = q, unstable = u), d)

# test_cksp.c's composition: the stops off ATR and the `p`-bar extremes, then
# their `q`-bar extremes, each from its first full window. 1-based.
function ckspref(d, p, x, q; u = 0)
    atr = only(foldseries(ATR(; period = p, unstable = u), d))
    N = length(atr)
    fh, fl, rh, rl = (Vector{Union{Missing,Float64}}(missing, N) for _ in 1:4)
    for t in p:N
        ismissing(atr[t]) && continue
        fh[t] = maximum(d.high[(t-p+1):t]) - x * atr[t]
        fl[t] = minimum(d.low[(t-p+1):t]) + x * atr[t]
    end
    for t in q:N
        any(ismissing, fh[(t-q+1):t]) && continue
        rh[t] = maximum(fh[(t-q+1):t])
        rl[t] = minimum(fl[(t-q+1):t])
    end
    return rh, rl
end

emv(d, n; divisor = 10000.0) =
    foldseries(EMV(; period = n, volumedivisor = divisor), d).emv
# test_emv.c's composition of one bar: MEDPRICE's momentum over the box ratio.
function emvraw(d, divisor)
    mid = (d.high .+ d.low) ./ 2
    box = (d.volume ./ divisor) ./ (d.high .- d.low)
    return [missing; (mid[2:end] .- mid[1:(end-1)]) ./ box[2:end]]
end
# The `n`-bar mean of `raw` (1-based, `raw[1]` missing) from the first full
# window.
windowmean(raw, n) = [i <= n ? missing : sum(raw[(i-n+1):i]) / n for i in eachindex(raw)]

kvo(d, f, s, g; u = 0) = foldseries(
    KVO(; fastperiod = f, slowperiod = s, signalperiod = g, unstable = u), d)

# ZigZag's three outputs over `d`, the pivot as TA-Lib's 0-based index.
function zz(d, s, m)
    r = foldseries(ZigZag(; sensitivity = s, mintrendlength = m), d)
    return r.zigzag_zigzag, r.zigzag_trend, pivotindex(r.zigzag_pivottime)
end

# test_zigzag.c's bridge from per-bar state to talipp's pivot list: a pivot is
# confirmed where the trend changes, and the last, open one is the final bar's;
# a reversal on the first output bar confirms the seed.
function zzpivots(d, m, z, tr, pv)
    f = m + 1
    out = Tuple{Int,Float64,Int}[]
    tr[f] == 1 && push!(out, (0, d.low[1], -1))
    for i in (f+1):length(tr)
        tr[i] != tr[i-1] && push!(out, (pv[i-1], z[i-1], tr[i-1]))
    end
    push!(out, (pv[end], z[end], tr[end]))
    return out
end

@testset "S13 volatility, volume and swing state" begin
    ref = loadref()

    @testset "goldens" begin
        # Its outputs are fractions near 0.3, not prices.
        checkgoldens("ROGERSSATCHELL"; outputs = (:outReal,), atol = 1e-12,
            accepts = WINDOW) do p, data
            s = RogersSatchell(; annualization = get(p, :optInAnnualization, 252.0))
            r = foldseries(s, data; window = Bars(get(p, :optInTimePeriod, 10)))
            (r.w_rogerssatchell,)
        end
        checkgoldens("SI"; outputs = (:outReal,)) do p, data
            s = SwingIndex(; limitmove = get(p, :optInLimitMove, 3.0))
            (foldseries(s, data; window = Bars(2)).w_si,)
        end
        checkgoldens("ASI"; outputs = (:outReal,)) do p, data
            (foldseries(ASI(; limitmove = get(p, :optInLimitMove, 3.0)), data).asi,)
        end
        checkgoldens("RVIR"; outputs = (:outReal,)) do p, data
            s = RVIR(; period = get(p, :optInTimePeriod, 14),
                stddevperiod = get(p, :optInStdDevPeriod, 10),
                unstable = get(p, :unstable, 0))
            (foldseries(s, data).rvir,)
        end
        checkgoldens("CKSP"; outputs = (:outHighStop, :outLowStop)) do p, data
            s = ChandeKrollStop(; period = get(p, :optInTimePeriod, 10),
                multiplier = get(p, :optInMultiplier, 1.0),
                stopperiod = get(p, :optInStopPeriod, 9),
                unstable = get(p, :unstable, 0))
            Tuple(foldseries(s, data))
        end
        # Its outputs are of order 1e-3 at the default divisor, so the
        # tolerance is scaled to them rather than to the prices.
        checkgoldens("EMV"; outputs = (:outReal,), atol = 1e-15) do p, data
            s = EMV(; period = get(p, :optInTimePeriod, 14),
                volumedivisor = get(p, :optInVolumeDivisor, 10000.0))
            (foldseries(s, data).emv,)
        end
        # The volume force is of order 1e7, so the tolerance is scaled to it.
        checkgoldens("KVO"; outputs = (:outKVO, :outKVOSignal), input = :volume) do p,
        data
            s = KVO(; fastperiod = get(p, :optInFastPeriod, 34),
                slowperiod = get(p, :optInSlowPeriod, 55),
                signalperiod = get(p, :optInSignalPeriod, 13),
                unstable = get(p, :unstable, 0))
            Tuple(foldseries(s, data))
        end
        checkgoldens("ZIGZAG"; outputs = (:outZigZag, :outTrend, :outPivotIdx)) do p,
        data
            s = ZigZag(; sensitivity = get(p, :optInSensitivity, 5.0),
                mintrendlength = get(p, :optInMinTrendLength, 1))
            r = foldseries(s, data)
            (r.zigzag_zigzag, r.zigzag_trend, pivotindex(r.zigzag_pivottime))
        end
    end

    @testset "test_rogerssatchell.c" begin
        t = loadtable("test_rogerssatchell")
        # The 60-digit goldens; the drift-only row is exactly 0.
        for r in trows(t, "rsGolden")
            got = rs(ref, r["period"]; a = r["annualization"])[r["bar"]+1]
            @test r["value"] == 0 ? got === 0.0 :
                  near(got, r["value"]; rel = 1e-13)
        end
        # The annualization multiplies the finished value, bit for bit, and 0
        # gives 0.
        for n in (1, 10, 20)
            base = rs(ref, n)
            @test all(i -> samebits(rs(ref, n; a = 252.0)[i], sqrt(252.0) * base[i]),
                n:252)
            @test all(==(0.0), rs(ref, n; a = 0.0)[n:end])
        end
        # A bar that opens at its low and closes at its high reads exactly 0,
        # and at n = 1 only those do.
        drift = Int.(tarr(t, "rsDriftBar"))
        for b in drift
            @test ref.open[b+1] == ref.low[b+1] && ref.close[b+1] == ref.high[b+1]
        end
        @test findall(==(0.0), rs(ref, 1)) == drift .+ 1
        # Out-of-range annualizations are refused, NaN included.
        for a in (-1e-300, NaN)
            @test_throws ArgumentError RogersSatchell(; annualization = a)
        end
        # A fresh sum of the same terms, at the corpus's periods.
        for n in (8, 10, 14, 20)
            @test rsagrees(rs(ref, n; a = 252.0), rsfresh(ref, n; a = 252.0), n)
        end
        # The synthetic legs: an all-flat window is exactly 0, a window of
        # drift-only bars too, one whose sum is below zero answers 0, and every
        # bar is within 1e-12 of a fresh sum. CausalFrames' windowed sums are
        # compensated, so this holds without TA-Lib's rebuild.
        for from in (170, 185, 200, 215, 230), flat in (100.0, 87.5, 250.25)
            d = rsseries(flat, from)
            for n in (5, 9, 14, 20, 50)
                got = rs(d, n)
                @test all(==(0.0), got[(from+n):(from+50)])
                @test rsagrees(got, rsfresh(d, n), n)
            end
        end
        d = rsshock()
        for n in (9, 20)
            @test rsagrees(rs(d, n), rsfresh(d, n), n)
        end
        for flat in (100.0, 87.5, 250.25)
            d = rsseries(flat, 200; shape = 1)
            for n in (5, 9, 14, 20)
                @test all(==(0.0), rs(d, n)[(200+n):250])
            end
        end
        d = rsseries(100.0, 200; shape = 2)
        for n in (5, 9, 14, 20)
            got = rs(d, n)
            @test got[226] === 0.0
            @test rsagrees(got, rsfresh(d, n), n)
        end
        # A price at or below zero zeroes its bar's term, and the bar still
        # counts.
        clean = rs(ref, 10)
        for bad in (0.0, -ref.low[51])
            d = merge(ref, (low = [i == 51 ? bad : x for (i, x) in enumerate(ref.low)],))
            got = rs(d, 10)
            for (b, v) in zip(Int.(tarr(t, "rsGuardBar")), tarr(t, "rsGuardValue"))
                @test near(got[b+1], v; rel = 1e-13)
            end
            @test near(got[61], clean[61]; rel = 1e-13)
        end
        # Whichever price is bad, the bar reads as a flat bar, bit for bit.
        for bar in (4, 51), k in (:open, :high, :low, :close), neg in (false, true)
            c = ref.close[bar]
            flat = map(x -> [i == bar ? c : v for (i, v) in enumerate(x)], ref)
            want = rs(flat, 10)
            x = ref[k]
            d = merge(
                ref,
                (; k => [i == bar ? (neg ? -v : 0.0) : v
                         for (i, v) in enumerate(x)]),
            )
            @test all(samebits.(rs(d, 10)[10:end], want[10:end]))
        end
        # A bar whose high sits inside its open and close has a negative term:
        # at n = 1 that is 0, not the root of a negative number.
        d = map(copy, ref)
        d.open[51], d.high[51], d.low[51], d.close[51] = 100.0, 100.5, 99.99, 101.0
        @test rs(d, 1)[51] === 0.0
    end

    @testset "test_si.c" begin
        sheet = loadtable("test_si")["arrays"]["sheet"]["values"]
        bars(rows) =
            (open = Float64[r[1] for r in rows], high = Float64[r[2] for r in rows],
                low = Float64[r[3] for r in rows], close = Float64[r[4] for r in rows])
        sh = bars(sheet)
        # Wilder's book: the p.91 up day, the p.92 down day, the exact sheet
        # days, every printed day to 1 (but 23 and 28, misprinted) and ASI's
        # to 5.
        for (b, want) in (([50.5, 52.0, 50.0, 51.5], [51.8, 53.0, 51.3, 52.8]) =>
            0x1.a48348348346ep+4,
            ([53.5, 54.0, 52.0, 52.5], [52.0, 52.0, 51.0, 51.0]) => -37.5)
            @test near(si(bars(b))[2], want; rel = 1e-13)
        end
        got = si(sh)
        for (day, want) in ((2, 37.5), (3, -12.777777777777763), (7, -44.954128440366894),
            (18, 100.0), (20, -56.13496932515337), (36, -75.0), (44, 9.0),
            (47, 21.572327044025254))
            @test near(got[day], want; rel = 1e-13)
        end
        @test all(d -> abs(got[d] - sheet[d][5]) < 1, setdiff(2:47, (23, 28)))
        a = asi(sh)
        @test samebits(a[1], 0.0)
        @test all(d -> abs(a[d] - sheet[d][6]) < 5, 2:47)
        # trading-signals 8.3.0: SI bit for bit, each bar one an alternative
        # operation order moves. ASI is its running total, which is
        # compensated here and naive there, so it is held to 1e-12.
        spots = Dict(
            (:si, 3.0) => [1 => 0x1.1e22f1e8c74c6p+6, 2 => -0x1.688b89b23569ap-7,
                15 => 0x1.20c9bd06f87acp+5, 21 => -0x1.0acc4dc04f679p+4,
                22 => -0x1.d3c4e734193a4p+5, 39 => -0x1.676c242d9db00p+3,
                50 => -0x1.1c5d1745d1741p+5, 56 => 0x1.be0f83e0f83efp+3,
                70 => -0x1.7f8cc46b603e1p+4, 251 => -0x1.43a8e2d335d29p+4],
            (:si, 8.0) => [1 => 0x1.ad346add2af29p+4, 2 => -0x1.0e68a745a80f3p-8,
                4 => -0x1.f24306002f439p+2, 5 => 0x1.b33f9cb3f9c9bp+0,
                9 => 0x1.c1db1e5f75277p+3, 14 => 0x1.049bb8eb97c45p+1,
                19 => -0x1.213092c320855p+3, 21 => -0x1.903274a0771b4p+2,
                50 => -0x1.aa8ba2e8ba2e2p+3, 251 => -0x1.e57d543cd0bbdp+2],
            (:asi, 3.0) => [1 => 0x1.1e22f1e8c74c6p+6, 2 => 0x1.1e17ad8c79babp+6,
                15 => -0x1.ddb7ceb8d202ep+5, 21 => -0x1.4d7cc323c9ef5p+7,
                22 => -0x1.c26dfcf0d03dep+7, 39 => -0x1.c156ca038c4d9p+7,
                50 => -0x1.1de4210fcf87ep+7, 56 => -0x1.cd81b521f9aaap+7,
                70 => -0x1.2621632fb565cp+7, 251 => 0x1.d8a384684d996p+3],
            (:asi, 8.0) => [1 => 0x1.ad346add2af29p+4, 2 => 0x1.ad238452b6981p+4,
                4 => 0x1.74fd5a8f3a872p+4, 5 => 0x1.9031545a7a23cp+4,
                9 => 0x1.40e1d81187bd2p+2, 14 => -0x1.1f709467ebef2p+5,
                19 => -0x1.61a4ceafd0f65p+5, 21 => -0x1.f43b24b5aee72p+5,
                50 => -0x1.acd63197b74bep+5, 251 => 0x1.627aa34e3a19bp+2])
        for ((f, lim), ss) in spots
            got = (f === :si ? si : asi)(ref; limitmove = lim)
            for (bar, want) in ss
                @test f === :si ? samebits(got[bar+1], want) :
                      near(got[bar+1], want; rel = 0.0, abs = 1e-12)
            end
        end
        # ASI is +0.0 at its first bar, then the running total of SI over the
        # same bars, wherever it starts; started later, it differs.
        for (d, lim) in ((sh, 3.0), (ref, 3.0), (ref, 0.37))
            e = length(d.close)
            for s in unique((1, 2, 3, min(38, e ÷ 2 + 1), e - 1, e))
                part = map(c -> c[s:e], d)
                a = asi(part; limitmove = lim)
                @test samebits(a[1], 0.0)
                s == e && continue
                want = cumsum(big.(si(part; limitmove = lim)[2:end]))
                @test all(near.(a[2:end], Float64.(want); rel = 1e-15, abs = 1e-13))
            end
        end
        @test !all(samebits.(asi(map(c -> c[38:end], ref)), asi(ref)[38:end]))
        # The degenerate bars, the sign of zero included.
        for (b, negzero) in (([10, 10, 10, 10], [10, 10, 10, 10]) => false,
            ([10, 10, 10, 10], [11, 10, 10, 12]) => false,
            ([11, 11, 9, 10], [10, 10, 10, 10]) => true,
            ([9, 11, 9, 10], [10, 10, 10, 10]) => false)
            d = bars(Float64.(x) for x in b)
            @test samebits(si(d)[2], negzero ? -0.0 : 0.0)
            @test samebits(asi(d)[1], 0.0) && samebits(asi(d)[2], 0.0)
        end
        # One ulp of range is a tiny value, not 0.
        u = nextfloat(10.0)
        d = bars(([10.0, 10.0, 10.0, 10.0], [10.0, u, 10.0, u]))
        @test samebits(si(d)[2], 75.0 * ((u - 10.0) / 3.0))
        @test si(d)[2] != 0
        # A flat run inside a moving series: +0.0 on each flat bar, ASI holds.
        d = bars(([10.0, 11.0, 9.0, 10.5], [10.5, 10.5, 10.5, 10.5],
            [10.5, 10.5, 10.5, 10.5], [10.5, 10.5, 10.5, 10.5],
            [10.4, 12.0, 10.0, 11.7],
            [11.7, 11.7, 11.7, 11.7]))
        s, a = si(d), asi(d)
        for (i, flat) in zip(2:6, (true, true, true, false, true))
            @test flat ? samebits(s[i], 0.0) && samebits(a[i], a[i-1]) : s[i] != 0
        end
        # The limit move: refused out of range, a pure scale (halving is
        # exact), and finite at both ends of its range.
        for bad in (0.0, -3.0, 0.0000000099, NaN)
            @test_throws ArgumentError SwingIndex(; limitmove = bad)
            @test_throws ArgumentError ASI(; limitmove = bad)
        end
        for d in (ref, sh)
            s3 = si(d)
            @test all(samebits.(si(d; limitmove = 6.0)[2:end], 0.5 .* s3[2:end]))
            @test all(isfinite, si(d; limitmove = 1e-8)[2:end])
            @test all(isfinite, si(d; limitmove = floatmax(Float64))[2:end])
        end
        # SI starts at bar 1 and reads two bars, so a later start is a slice;
        # ASI over one bar is 0.
        full = si(ref)
        @test ismissing(full[1]) && !ismissing(full[2])
        for s in (2, 3, 38)
            @test all(samebits.(si(map(c -> c[(s-1):end], ref))[2:end], full[s:end]))
        end
        @test samebits(only(asi(map(c -> c[18:18], ref))), 0.0)
        @test firstbar(ASI(), ref) == 0
    end

    @testset "test_rvir.c" begin
        t = loadtable("test_rvir")
        # trading-signals' composed arm (a leg over the highs, one over the
        # lows, averaged) and pandas-ta-classic's converged tail.
        for r in trows(t, "rvirTradingSignals")
            got = rvir(ref, r["period"], r["sdPeriod"])[r["bar"]+1]
            @test near(got, r["want"]; rel = 1e-10, abs = 1e-12)
        end
        for r in trows(t, "rvirPandas")
            got = rvir(ref, r["length"], r["length"])[r["bar"]+1]
            @test near(got, r["want"]; rel = 1e-9, abs = 1e-9)
        end
        # The average of RVI over the highs and over the lows, bit for bit,
        # and RVI itself where the two are the same series, warm-up included.
        for sd in Int.(tarr(t, "rvirSdPeriods")), n in Int.(tarr(t, "rvirTimePeriods"))
            got = rvir(ref, n, sd)
            hi, lo = rvi(ref.high, n, sd), rvi(ref.low, n, sd)
            @test isequal(ismissing.(got), ismissing.(hi))
            @test all(i -> ismissing(got[i]) || samebits(got[i], 0.5 * (hi[i] + lo[i])),
                eachindex(got))
            for u in (0, 2, 4)
                same = rvir((high = ref.high, low = ref.high), n, sd; u)
                want = rvi(ref.high, n, sd; u)
                @test isequal(ismissing.(same), ismissing.(want))
                @test all(i -> ismissing(want[i]) || samebits(same[i], want[i]),
                    eachindex(want))
            end
        end
        # At period 1 each leg is decided by its own bar's sign, so the
        # average is a quarter-point; the six single-series ties are the
        # 25s and 75s.
        got = rvir(ref, 1, 10)
        @test firstbar(RVIR(; period = 1, stddevperiod = 10), ref) == 9
        @test [count(==(25.0 * k), got[10:end]) for k in 0:4] == [88, 2, 47, 4, 102]
        # A flat series reads exactly 50 through each leg's zero-total guard.
        f = fill(42.0, 300)
        for sd in 2:20, n in 1:20
            got = rvir((high = f, low = f), n, sd)
            @test count(ismissing, got) == n - 1 + sd - 1
            @test all(==(50.0), skipmissing(got))
        end
    end

    @testset "test_cksp.c" begin
        t = loadtable("test_cksp")
        cfgs = [(r["p"], r["x"], r["q"]) for r in trows(t, "ckspCfg")]
        # Bit for bit the composition over ATR and the extremes, at unstable
        # periods 0 and 7, and the lookback ATR's plus q − 1.
        for (p, x, q) in cfgs, u in (0, 1, 7)
            got = cksp(ref, p, x, q; u)
            @test firstbar(
                ChandeKrollStop(; period = p, multiplier = x, stopperiod = q,
                    unstable = u), ref) == p + u + q - 1
            u == 1 && continue
            rh, rl = ckspref(ref, p, x, q; u)
            @test isequal(ismissing.(got.cksp_highstop), ismissing.(rh))
            @test all(
                i ->
                    ismissing(rh[i]) ||
                    samebits(got.cksp_highstop[i], rh[i]) &&
                    samebits(got.cksp_lowstop[i], rl[i]), eachindex(rh))
        end
        # At a multiplier of 0 the two windows are one of p + q − 1 bars.
        for p in (2, 5, 10, 22), q in (1, 3, 9, 20)
            got = cksp(ref, p, 0.0, q)
            w = p + q - 1
            for i in (p+q):252
                @test samebits(got.cksp_highstop[i], maximum(ref.high[(i-w+1):i]))
                @test samebits(got.cksp_lowstop[i], minimum(ref.low[(i-w+1):i]))
            end
        end
        # A series that never moves: both stops are the price.
        for level in (130.0, 130.7)
            f = fill(level, 40)
            got = cksp((high = f, low = f, close = f), 10, 3.0, 9)
            @test all(==(level), skipmissing(got.cksp_highstop))
            @test all(==(level), skipmissing(got.cksp_lowstop))
            @test count(!ismissing, got.cksp_highstop) == 40 - 18
        end
        # pandas-ta-classic's tvmode, to 1e-14.
        for r in trows(t, "ckspGolden")
            got = cksp(ref, r["p"], r["x"], r["q"])
            @test near(got.cksp_highstop[r["bar"]+1], r["high"]; rel = 1e-14)
            @test near(got.cksp_lowstop[r["bar"]+1], r["low"]; rel = 1e-14)
        end
    end

    @testset "test_emv.c" begin
        t = loadtable("test_emv")
        # The composition: one bar bit for bit at n = 1, its window mean
        # (compensated here, TA_SMA's running sum there) to 1e-12.
        for d in (1.0, 10000.0, 1e8)
            raw = emvraw(ref, d)
            @test all(samebits.(emv(ref, 1; divisor = d)[2:end], raw[2:end]))
            for n in (2, 14, 50, 251)
                got, want = emv(ref, n; divisor = d), windowmean(raw, n)
                @test isequal(ismissing.(got), ismissing.(want))
                @test all(
                    i ->
                        ismissing(want[i]) ||
                        near(got[i], want[i]; rel = 1e-12, abs = 1e-18), eachindex(want))
            end
        end
        for r in trows(t, "emvSrefRow")
            @test near(emv(ref, r["n"])[r["bar"]+1], r["value"]; rel = 1e-12, abs = 1e-18)
        end
        # Achelis p.132 (via Tulip), to his four decimals.
        h = [23.75, 23.75, 23.75, 25.0625, 26.25, 26.875, 27, 26.875, 28, 28.1875, 27.6875,
            27.1875, 26.25, 26.5, 26, 25.875, 25.375, 25.5]
        l = [23, 23.1875, 23.25, 23.5, 25, 25.8125, 25.875, 25.75, 26.3125, 27.375, 27.125,
            26, 25.1875, 25.375, 24.875, 24.3125, 24.25, 24.75]
        v = [125733, 83819, 111390, 211366, 240664, 219933, 155943, 138913, 226220,
            164528, 132053, 109900, 138313, 143421, 106053, 141425, 96921, 93208]
        want = [0.0063, 0.0014, 0.0578, 0.0698, 0.0347, 0.0068, -0.0101, 0.0629, 0.0309,
            -0.0160, -0.0878, -0.0672, 0.0172, -0.0530, -0.0380, -0.0326, 0.0251]
        got = emv((high = Float64.(h), low = Float64.(l), volume = Float64.(v)), 1)
        @test ismissing(got[1]) && all(abs.(got[2:end] .- want) .<= 5e-5)
        # LEAN's spy_emv.txt, to its nine decimals.
        h = [63.74, 64.51, 64.57, 64.31, 63.43, 62.85, 62.7, 63.18, 62.47, 64.16, 64.38,
            64.89, 65.25, 64.69, 64.26, 64.51, 63.46, 62.69, 63.52, 63.52, 63.74, 64.58,
            65.31, 65.1, 63.68, 63.66, 62.95, 63.73, 64.99, 65.31]
        l = [62.63, 63.85, 63.81, 62.62, 62.73, 61.95, 62.06, 62.69, 61.54, 63.21, 63.87,
            64.29, 64.48, 63.65, 63.68, 63.12, 62.5, 61.86, 62.56, 62.95, 62.63, 63.39,
            64.72, 64.21, 62.51, 62.55, 62.15, 62.97, 63.64, 64.6]
        v = [32178836, 36461672, 51372680, 42476356, 29504176, 33098600, 30577960,
            35693928, 49768136, 44759968, 33425504, 15895085, 37015388, 40672116,
            35627200,
            47337336, 43373576, 57651752, 32357184, 27620876, 42467704, 44460240,
            52992592,
            40561552, 48636228, 57230032, 46260856, 41926492, 42620976, 37809176]
        want = [0.000180107, 0.000001479, -0.000288455, -0.000091343, -0.000184902,
            -0.000004186, 0.000076189, -0.000173786, 0.000356569, 0.000067134,
            0.000175526,
            0.000057206, -0.000177714, -0.000032559, -0.000045514, -0.000184813,
            -0.000101497, 0.000226967, 0.000040241, -0.000013069, 0.000214124,
            0.000114676,
            -0.000078991, -0.000375276, 0.000001940, -0.000095977, 0.000145016,
            0.000305659,
            0.000120182]
        got = emv((high = h, low = l, volume = Float64.(v)), 1)
        @test all(abs.(got[2:end] .- want) .<= 5e-10)
        # A flat bar (100), a zero-volume bar (150) and both (200) answer +0.0,
        # and the next bar is measured from the guarded bar's midpoint:
        # trading-signals' bits at n = 1, their window mean at n = 14.
        d = (high = copy(ref.high), low = copy(ref.low), volume = copy(ref.volume))
        for b in (101, 201)
            d.high[b] = d.low[b] = ref.close[b]
        end
        d.volume[151] = d.volume[201] = 0.0
        ts = [missing; frombits.(t["arrays"]["emvTsDegenerate"]["values"])]
        got = emv(d, 1)
        @test all(samebits.(got[2:end], ts[2:end]))
        @test all(b -> samebits(got[b], 0.0), (101, 151, 201))
        got, want = emv(d, 14), windowmean(ts, 14)
        @test all(i -> near(got[i], want[i]; rel = 1e-12, abs = 1e-18), 15:252)
        # A box ratio that underflows to 0 takes the guard.
        got = emv(
            (high = [1.0, 2e10, 3e10], low = [0.0, 0.0, 1e10],
                volume = [1.0, 1e-300, 1e40]), 1; divisor = 1e20)
        @test samebits(got[2], 0.0) && isfinite(got[3])
        for n in (1, 2, 14)
            @test firstbar(EMV(; period = n), ref) == n
        end
    end

    @testset "test_kvo.c" begin
        t = loadtable("test_kvo")
        # The 60-digit goldens, to 1e-12 of max(|v|, 1); fast == slow exactly 0.
        rel(got, want) = abs(got - want) / max(abs(want), 1.0) <= 1e-12
        for r in trows(t, "kvoGolden")
            got = kvo(ref, r["fast"], r["slow"], r["signal"])
            i = r["bar"] + 1
            @test firstbar(
                KVO(; fastperiod = r["fast"], slowperiod = r["slow"],
                    signalperiod = r["signal"]), ref) ==
                  max(r["fast"], r["slow"], r["signal"])
            if r["kvo"] == 0
                @test got.kvo_kvo[i] === 0.0 && got.kvo_signal[i] === 0.0
            else
                @test rel(got.kvo_kvo[i], r["kvo"]) && rel(got.kvo_signal[i], r["sig"])
            end
        end
        # fast == slow cancels exactly, trigger included.
        got = kvo(ref, 20, 20, 7)
        @test count(!ismissing, got.kvo_kvo) == 232
        @test all(==(0.0), skipmissing(got.kvo_kvo))
        @test all(==(0.0), skipmissing(got.kvo_signal))
        # Swapping fast and slow negates both outputs bit for bit.
        a, b = kvo(ref, 34, 55, 13), kvo(ref, 55, 34, 13)
        @test count(!ismissing, a.kvo_kvo) == 197
        @test all(
            i ->
                ismissing(a.kvo_kvo[i]) ||
                samebits(a.kvo_kvo[i], -b.kvo_kvo[i]) &&
                samebits(a.kvo_signal[i], -b.kvo_signal[i]), 1:252)
        # The tie rule on a built series: every third bar repeats the
        # high-low-close sum with a different range.
        i = 0:71
        half = 1.0 .+ (i .% 5)
        drift = [isodd(k ÷ 12) ? 3.0 : -3.0 for k in i]
        moves = i .% 3 .!= 0
        d = (high = 300.0 .+ half .+ moves .* drift, low = 300.0 .- half .+ moves .* drift,
            close = 300.0 .+ moves .* drift, volume = 1000.0 .+ 17.0 .* (i .% 7))
        hlc = d.high .+ d.low .+ d.close
        @test count(k -> hlc[k] == hlc[k-1], 2:72) == 24
        got = kvo(d, 5, 11, 3)
        @test firstbar(KVO(; fastperiod = 5, slowperiod = 11, signalperiod = 3), d) == 11
        @test all(isfinite, skipmissing(got.kvo_kvo))
        @test all(isfinite, skipmissing(got.kvo_signal))
        for r in trows(t, "kvoTieGolden")
            @test rel(got.kvo_kvo[r["bar"]+1], r["kvo"])
            @test rel(got.kvo_signal[r["bar"]+1], r["sig"])
        end
        # The lookback: one EMA's, plus the reference bar, plus the unstable
        # period.
        for (f, s, g) in ((34, 55, 13), (10, 20, 5), (2, 2, 2), (55, 34, 13)),
            u in (0, 1, 3, 7)

            k = KVO(; fastperiod = f, slowperiod = s, signalperiod = g, unstable = u)
            @test firstbar(k, ref) == max(f, s, g) + u
        end
    end

    @testset "test_zigzag.c" begin
        t = loadtable("test_zigzag")
        golden = [(r["bar"], r["price"], r["trend"]) for r in trows(t, "zzGolden")]
        # talipp's pivot lists, rebuilt from the per-bar state.
        for c in trows(t, "zzCases")
            s, m = c["sensitivity"], c["minTrendLength"]
            z, tr, pv = zz(ref, s, m)
            @test firstbar(ZigZag(; sensitivity = s, mintrendlength = m), ref) == m
            @test zzpivots(ref, m, z, tr, pv) == golden[(c["off"]+1):(c["off"]+c["nb"])]
        end
        # LEAN's per-bar table: trend · (pivot + 1), the price the pivot bar's
        # high on an up leg and its low on a down one.
        perbar = t["arrays"]["zzPerBar"]["values"]
        for (k, c) in enumerate(trows(t, "zzBarCases"))
            m = c["minTrendLength"]
            z, tr, pv = zz(ref, c["sensitivity"], m)
            @test all(ismissing, z[1:m])
            for i in (m+1):252
                cell = perbar[k][i]
                tw, iw = sign(cell), abs(cell) - 1
                @test tr[i] == tw && pv[i] == iw &&
                      z[i] == (tw > 0 ? ref.high[iw+1] : ref.low[iw+1])
            end
        end
        # An outside bar that clears the threshold and makes a new low
        # reverses the leg rather than extending it.
        z, tr, pv = zz(
            (high = [100.0, 100.5, 120.0, 120.0, 121.0, 121.0, 121.0, 121.0],
                low = [100.0, 100.0, 90.0, 119.0, 120.0, 120.0, 120.0, 120.0]), 5.0, 1)
        @test (tr[3], z[3], pv[3], tr[2]) == (1, 120.0, 2, -1)
        # A flat run: the price holds, the pivot moves to every later bar.
        f = fill(50.0, 64)
        z, tr, pv = zz((high = f, low = f), 5.0, 1)
        @test all(==(50.0), z[2:end]) && all(==(-1), tr[2:end])
        @test pv[2:end] == 1:63
        # The lookback is the trend length whatever the sensitivity, and the
        # seed's own bar counts toward the first gate.
        for m in 1:4
            h, l = [100.0; fill(101.0, 63)], [100.0; fill(101.0, 63)]
            h[m+1] = 130.0
            for s in (0.0, 50.0, 100.0)
                @test firstbar(ZigZag(; sensitivity = s, mintrendlength = m),
                    (high = h, low = l)) == m
            end
            z, tr, pv = zz((high = h, low = l), 5.0, m)
            @test (z[m+1], tr[m+1], pv[m+1]) == (130.0, 1, m)
        end
        # Path dependence: TA-Lib's call from bar 5 seeds on bar 5 − m = 1. It
        # differs from the full run from its first output bar on, and
        # re-synchronises.
        a = zz(ref, 2.0, 4)
        b = zz(map(c -> c[2:end], ref), 2.0, 4)
        diffs = [
            j for j in 5:251 if (a[1][j+1], a[2][j+1], a[3][j+1]) !=
            (b[1][j], b[2][j], b[3][j] + 1)
        ]
        @test first(diffs) == 5 && last(diffs) < 251
        # The edges: at 0 every bar is the pivot; at 100 an up leg never turns
        # back; a zero trend length is refused.
        z, tr, pv = zz(ref, 0.0, 1)
        @test pv[2:end] == 1:251
        z, tr, pv = zz((high = [100.0, 250.0, 250.0, 250.0],
            low = [100.0, 240.0, 1.0, 0.5]), 100.0, 1)
        @test z[2:4] == [250.0, 250.0, 250.0] && tr[2:4] == [1, 1, 1] && pv[2:4] == 1:3
        @test_throws ArgumentError ZigZag(; mintrendlength = 0)
        # A move of exactly the sensitivity reverses, in both directions.
        z, tr, pv = zz((high = [100.0, 125.0, 125.0], low = [100.0, 110.0, 93.75]), 25.0,
            1)
        @test z[2:3] == [125.0, 93.75] && tr[2:3] == [1, -1] && pv[2:3] == [1, 2]
    end

    @testset "missing bars are skipped" begin
        n = 80
        base = map(c -> c[1:n], ref)
        withgaps = map(
            c -> (v = Union{Missing,Float64}[]; foreach(x -> push!(v, missing, x), c); v),
            base,
        )
        for s in PLAIN_S13
            want = foldseries(s, base)
            got = foldseries(s, withgaps)
            for o in keys(want)
                @test all(ismissing, got[o][1:2:end])
                @test isequal(got[o][2:2:end], want[o])
            end
        end
        # ZigZag's pivot is a time, so it lands on the gapped series' times.
        for s in ZIGZAG_S13
            want = foldseries(s, base)
            got = foldseries(s, withgaps)
            @test all(ismissing, got.zigzag_trend[1:2:end])
            @test isequal(got.zigzag_zigzag[2:2:end], want.zigzag_zigzag)
            @test isequal(got.zigzag_trend[2:2:end], want.zigzag_trend)
            @test isequal(got.zigzag_pivottime[2:2:end], 2 .* want.zigzag_pivottime)
        end
    end

    @testset "streaming properties" begin
        t = map(c -> c[1:120], ref)
        for s in vcat(PLAIN_S13, ZIGZAG_S13)
            checkstreaming(s, t)
        end
        checkstreaming(RogersSatchell(), t; window = Bars(10), timewindow = 9)
        checkstreaming(SwingIndex(), t; window = Bars(2), timewindow = 1)
    end

    @testset "zero allocations" begin
        rng = Random.MersenneTwister(5)
        mkrow(x) = (time = 1, open = x, high = x + 1, low = x - 1, close = x, volume = 1e5)
        intypes = merge((time = Int,), S2_INTYPES,
            (high = Union{Missing,Float64}, low = Union{Missing,Float64}))
        for s in vcat(PLAIN_S13, ZIGZAG_S13)
            st = CausalFrames.fresh(s, intypes)
            for x in 100.0 .+ randn(rng, 60)
                CausalFrames.update!(st, mkrow(x))
            end
            @test allocs(CausalFrames.update!, st, mkrow(101.5)) == 0
            @test allocs(CausalFrames.update!, st,
                merge(mkrow(101.5), (high = missing, close = missing))) == 0
            @test allocs(CausalFrames.value, st) == 0
            @test allocs(fresh!, st) == 0
        end
    end

    @testset "parameter ranges" begin
        @test_throws ArgumentError RogersSatchell(; annualization = -1)
        @test_throws ArgumentError RVIR(; period = 0)
        @test_throws ArgumentError RVIR(; stddevperiod = 1)
        @test_throws ArgumentError ChandeKrollStop(; period = 1)
        @test_throws ArgumentError ChandeKrollStop(; stopperiod = 0)
        @test_throws ArgumentError ChandeKrollStop(; multiplier = -1)
        @test_throws ArgumentError EMV(; period = 0)
        @test_throws ArgumentError EMV(; volumedivisor = 0.5)
        @test_throws ArgumentError KVO(; fastperiod = 1)
        @test_throws ArgumentError KVO(; unstable = :auto5)
        @test_throws ArgumentError ZigZag(; sensitivity = 100.5)
        @test_throws ArgumentError ZigZag(; mintrendlength = 100_001)
    end
end
