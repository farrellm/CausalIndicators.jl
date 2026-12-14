# TA-Lib's volatility indicators (S3). TRange and ADR are dependents over
# CausalFrames accumulators; ATR, NATR, CVI, MassIndex and RVI are plain
# summarizers over the recursive kernels, with their windows embedded through
# `CausalFrames.barwindow`.

# ---------------------------------------------------------------------------
# Structured dependents

"""
    TRange(; high = :high, low = :low, close = :close) -> Summarizer

TA-Lib's `TRANGE`, the true range `max(h − l, |c₋₁ − h|, |c₋₁ − l|)`, in
`:trange`, where `c₋₁` is the previous bar's close. It is a dependent over
`Last` of the high and low and `First` of the close (Group tier), so it must run
under `Bars(2)`, where `First` is the previous close. TA-Lib's lookback of 1 is
the window's partial-window rule.

TA-Lib: `ta_codegen/input/trange/trange.yaml`, `trange.md`.
"""
struct TRange{H,L,C} <: GroupSummarizer end
TRange(; high::ColumnSpec = :high, low::ColumnSpec = :low, close::ColumnSpec = :close) =
    withterms(TRange{colname(high),colname(low),colname(close)}(), high, low, close)

CausalFrames.dependencies(::TRange{H,L,C}) where {H,L,C} = (Last(H), Last(L), First(C))
CausalFrames.emptyvalue(::TRange) = (; trange = missing)
CausalFrames.fresh(::TRange{H,L,C}, ::NamedTuple) where {H,L,C} =
    derivedvalue(:trange, (lastname(H), lastname(L), Symbol(C, :_first)),
        lifted(truerange))

# The bar's range `high − low`, ADR's hidden row term.
struct BarRange{H,L} <: Function end
@inline (::BarRange{H,L})(r) where {H,L} = getproperty(r, H) - getproperty(r, L)

"""
    ADR(; high = :high, low = :low) -> Summarizer

TA-Lib's `ADR`, the average daily range, the mean of `high − low` over the
window, in `:adr`. It is a dependent over CausalFrames' `Mean` of the row term
`:adr_range` (Group tier). TA-Lib's `ADR(period = p)` is `ADR()` under
`Bars(p)`. Two `ADR`s over different columns cannot share a call, since their
terms share the name.

TA-Lib: `ta_codegen/input/adr/adr.yaml`, `adr.md`.
"""
struct ADR{H,L} <: GroupSummarizer end
ADR(; high::ColumnSpec = :high, low::ColumnSpec = :low) = adr(colname(high),
    colname(low), high, low)
adr(H, L, specs...) = withterms(ADR{H,L}(), specs..., :adr_range => BarRange{H,L}())

CausalFrames.dependencies(::ADR) = (Mean(:adr_range),)
CausalFrames.emptyvalue(::ADR) = (; adr = missing)
CausalFrames.fresh(::ADR, ::NamedTuple) = derivedvalue(:adr, (:adr_range_mean,), identity)

# ---------------------------------------------------------------------------
# ATR and NATR

struct ATRSpec{K}
    period::Int
    unstable::Unstable
end

mutable struct ATRIndicatorKernel{K,A}
    const atr::A
    const unstable::Int
end

function barkernel(s::ATRSpec{K}, ::Type{T}) where {K,T}
    a = ATRKernel(T, s.period)
    return ATRIndicatorKernel{K,typeof(a)}(
        a,
        unstablecount(s.unstable, atrrule(K), s.period),
    )
end

# ATR's own id has Wilder's rule; NATR's divides by the ATR, so it has the
# ratio rule.
atrrule(K) = K === :natr ? autoratio : autowilder
CausalFrames.fresh!(k::ATRIndicatorKernel) = (fresh!(k.atr); k)

@inline function barstep!(k::ATRIndicatorKernel{K}, h::T, l::T, c::T) where {K,T}
    a = k.atr
    step!(a, h, l, c)
    nseen(a) > lookback(a) + k.unstable || return nothing
    return (atrvalue(Val(K), a.wilder.period, a.wilder.prev, c),)
end

atrvalue(::Val{:atr}, p, atr, c) = atr
# ta_NATR.c: `atr/close·100`, 0 at a zero close, and the bare ATR at period 1.
atrvalue(::Val{:natr}, p, atr, c) = p <= 1 ? atr : c != 0 ? (atr / c) * 100 : zero(atr)

function atrsummarizer(fn, K, high, low, close, period, unstable, name)
    checkrange(fn, "period", period, 1, 100_000)
    unstable = checkunstable(unstable)
    return barindicator(ATRSpec{K}(period, unstable), (name,), high, low, close)
end

"""
    ATR(; high = :high, low = :low, close = :close, period = 14, unstable = 0,
        name = :atr)

TA-Lib's `ATR`, Wilder's average true range, in `:atr`. Each bar's true range
against the previous close is smoothed by Wilder's method, seeded with the mean
of the first `period` true ranges. The lookback is `period`, plus `unstable`,
TA-Lib's unstable period. At period 1 it is the true range.

$PRICEBAR_DOC

$DAILY_DOC
$AUTO_DOC
TA-Lib: `ta_codegen/input/atr/atr.yaml`, `atr.md`.
"""
ATR(; high::ColumnSpec = :high, low::ColumnSpec = :low, close::ColumnSpec = :close,
    period::Integer = 14, unstable::UnstableArg = 0, name::Symbol = :atr) =
    atrsummarizer("ATR", :atr, high, low, close, period, unstable, name)

"""
    NATR(; high = :high, low = :low, close = :close, period = 14, unstable = 0,
         name = :natr)

TA-Lib's `NATR`, the normalized ATR `ATR/close·100`, in `:natr`, with 0 at a
zero close. The lookback is `period`, plus `unstable`, TA-Lib's unstable
period. At period 1 TA-Lib does not normalize, so it is the true range.

$PRICEBAR_DOC

$DAILY_DOC
$AUTO_DOC
TA-Lib: `ta_codegen/input/natr/natr.yaml`, `natr.md`.
"""
NATR(; high::ColumnSpec = :high, low::ColumnSpec = :low, close::ColumnSpec = :close,
    period::Integer = 14, unstable::UnstableArg = 0, name::Symbol = :natr) =
    atrsummarizer("NATR", :natr, high, low, close, period, unstable, name)

# ---------------------------------------------------------------------------
# CVI

struct CVISpec
    period::Int
    rocperiod::Int
    unstable::Unstable
end

mutable struct CVIKernel{E,W}
    const ema::E
    const lag::W
    const unstable::Int
end

barkernel(s::CVISpec, ::Type{T}) where {T} =
    CVIKernel(EMAKernel(T, s.period), lagged(s.rocperiod + 1, T),
        unstablecount(s.unstable, autoema, s.period))
CausalFrames.fresh!(k::CVIKernel) = (fresh!(k.ema); fresh!(k.lag); k)

# ta_CVI.c: the rate of change, in percent, of the EMA of the range from
# `rocperiod` bars back, 0 where that EMA is exactly 0.
@inline function barstep!(k::CVIKernel, h::T, l::T) where {T}
    e = step!(k.ema, h - l)
    emitted(k.ema, k.unstable) || return nothing
    update!(k.lag, (x = e::T,))
    old = value(k.lag).x_first
    ismissing(old) && return nothing
    return (old != 0 ? 100 * ((e::T - old) / old) : zero(T),)
end

"""
    CVI(; high = :high, low = :low, period = 10, rocperiod = 10, unstable = 0,
        name = :cvi)

TA-Lib's `CVI`, Chaikin's volatility, in `:cvi`: the percentage change over
`rocperiod` bars of the `period`-bar EMA of the range `high − low`, or 0 where
the earlier EMA is exactly 0. The lookback is `period − 1 + rocperiod`, plus
`unstable`, the EMA unstable period TA-Lib's CVI inherits. The earlier EMA is
read from a CausalFrames `First` under `CausalFrames.barwindow`.

$PRICEBAR_DOC

$DAILY_DOC
$AUTO_DOC
TA-Lib: `ta_codegen/input/cvi/cvi.yaml`, `cvi.md`.
"""
function CVI(; high::ColumnSpec = :high, low::ColumnSpec = :low, period::Integer = 10,
    rocperiod::Integer = 10, unstable::UnstableArg = 0, name::Symbol = :cvi)
    checkrange("CVI", "period", period, 2, 100_000)
    checkrange("CVI", "rocperiod", rocperiod, 1, 100_000)
    unstable = checkunstable(unstable)
    return barindicator(CVISpec(period, rocperiod, unstable), (name,), high, low)
end

# ---------------------------------------------------------------------------
# MassIndex

struct MassIndexSpec
    fastperiod::Int
    slowperiod::Int
    unstable::Unstable
end

mutable struct MassIndexKernel{E,W}
    const e1::E
    const e2::E
    const window::W
    const unstable::Int
end

function barkernel(s::MassIndexSpec, ::Type{T}) where {T}
    e = EMAKernel(T, s.fastperiod)
    w = CausalFrames.barwindow(Sum(:x), s.slowperiod, (x = T,))
    return MassIndexKernel(e, fresh(e), w, unstablecount(s.unstable, autoema, s.fastperiod))
end
CausalFrames.fresh!(k::MassIndexKernel) = (fresh!(k.e1); fresh!(k.e2); fresh!(k.window); k)

# ta_MASSI.c: the EMA of the range over the EMA of that EMA, each stage passing
# its unstable bars before feeding the next as ta_DEMA.c's do, summed over
# `slowperiod` bars. A second EMA of exactly 0 gives the ratio 1.
@inline function barstep!(k::MassIndexKernel, h::T, l::T) where {T}
    v1 = step!(k.e1, h - l)
    emitted(k.e1, k.unstable) || return nothing
    v2 = step!(k.e2, v1::T)
    emitted(k.e2, k.unstable) || return nothing
    ratio = v2::T == 0 ? one(T) : v1::T / v2::T
    update!(k.window, (x = ratio,))
    s = value(k.window).x_sum
    return ismissing(s) ? nothing : (s,)
end

"""
    MassIndex(; high = :high, low = :low, fastperiod = 9, slowperiod = 25,
              unstable = 0, name = :massi)

TA-Lib's `MASSI`, Dorsey's mass index, in `:massi`: the ratio of the
`fastperiod`-bar EMA of the range `high − low` to the EMA of that EMA, summed
over the last `slowperiod` bars. A second EMA of exactly 0 counts the ratio as
1, so a flat market gives exactly `slowperiod`. The lookback is
`2(fastperiod − 1) + slowperiod − 1`, plus twice `unstable`, the EMA unstable
period TA-Lib's MASSI inherits for each EMA. The sum is a CausalFrames `Sum`
under `CausalFrames.barwindow`.

$PRICEBAR_DOC

$DAILY_DOC
$AUTO_DOC
TA-Lib: `ta_codegen/input/massi/massi.yaml`, `massi.md`.
"""
function MassIndex(; high::ColumnSpec = :high, low::ColumnSpec = :low,
    fastperiod::Integer = 9, slowperiod::Integer = 25, unstable::UnstableArg = 0,
    name::Symbol = :massi)
    checkrange("MassIndex", "fastperiod", fastperiod, 2, 100_000)
    checkrange("MassIndex", "slowperiod", slowperiod, 2, 100_000)
    unstable = checkunstable(unstable)
    return barindicator(MassIndexSpec(fastperiod, slowperiod, unstable), (name,), high,
        low)
end

# ---------------------------------------------------------------------------
# RVI

struct RVISpec
    period::Int
    sdperiod::Int
    unstable::Unstable
end

mutable struct RVIKernel{S,W,T}
    const std::S
    const up::W
    const dn::W
    const unstable::Int
    started::Bool
    prevx::T
end

function barkernel(s::RVISpec, ::Type{T}) where {T}
    sd = CausalFrames.barwindow(Std(:x; corrected = false), s.sdperiod, (x = T,))
    w = WilderKernel(T, s.period)
    u = unstablecount(s.unstable, autoratio, s.period)
    return RVIKernel(sd, w, fresh(w), u, false, zero(T))
end
function CausalFrames.fresh!(k::RVIKernel{S,W,T}) where {S,W,T}
    fresh!(k.std)
    fresh!(k.up)
    fresh!(k.dn)
    k.started = false
    k.prevx = zero(T)
    return k
end

# ta_RVI.c: the window's population standard deviation goes to the up leg on a
# rising bar and to the down leg on a falling one (a flat bar feeds 0 to both),
# each leg Wilder-smoothed; the index is the up leg's share, 50 when both are 0.
@inline function barstep!(k::RVIKernel{S,W,T}, x::T) where {S,W,T}
    d = x - k.prevx
    started = k.started
    k.started = true
    k.prevx = x
    update!(k.std, (x = x,))
    sigma = value(k.std).x_std
    ismissing(sigma) && return nothing
    !started && return nothing
    step!(k.up, d > 0 ? sigma : zero(T))
    step!(k.dn, d < 0 ? sigma : zero(T))
    nseen(k.up) > lookback(k.up) + k.unstable || return nothing
    up, dn = k.up.prev, k.dn.prev
    total = up + dn
    return (total == 0 ? T(50) : 100 * (up / total),)
end

"""
    RVI(column::ColumnSpec; period = 14, stddevperiod = 10, unstable = 0, name = :rvi)

TA-Lib's `RVI`, Dorsey's relative volatility index, in `:{column}_rvi`. Each
bar's `stddevperiod`-bar population standard deviation counts as up volatility
on a rising bar and down volatility on a falling one (a flat bar counts 0 for
both). Each is smoothed by Wilder's method over `period` bars, and the index is
`100·up/(up + down)`, or 50 where both are 0. The lookback is
`stddevperiod − 1 + period − 1`, plus `unstable`, TA-Lib's unstable period. The
standard deviation is a CausalFrames `Std(corrected = false)` under
`CausalFrames.barwindow`.

$PLAIN_DOC$SKIP_DOC

$DAILY_DOC
$AUTO_DOC
$AUTO_FLAT_DOC
TA-Lib: `ta_codegen/input/rvi/rvi.yaml`, `rvi.md`.
"""
function RVI(column::ColumnSpec; period::Integer = 14, stddevperiod::Integer = 10,
    unstable::UnstableArg = 0, name::Symbol = :rvi)
    checkrange("RVI", "period", period, 1, 100_000)
    checkrange("RVI", "stddevperiod", stddevperiod, 2, 100_000)
    unstable = checkunstable(unstable)
    return barindicator(RVISpec(period, stddevperiod, unstable),
        (outname(colname(column), name),), column)
end

# ---------------------------------------------------------------------------
# Bollinger BandWidth and %B (S11)

# Both are read off BBANDS' own bands, rounded as ta_BBANDS.c rounds them
# (`bbandsvalues`), as ta_BBW.c and ta_PERCENTB.c read them.
@inline bbwvalue(u, m, l) = m == 0 ? zero(m) : (u - l) / m * 100
@inline function percentbvalue(x, u, l)
    den = u - l
    return den == 0 ? oftype(den, 0.5) : (x - l) / den
end

# The formulas over the SMA form's `Mean`, `Std` (and `Last` for %B).
struct BBWFormula{U,D} end
@inline function (::BBWFormula{U,D})(mid, sd) where {U,D}
    u, m, l = bbandsvalues(mid, sd, U, D)
    return bbwvalue(u, m, l)
end
struct PercentBFormula{U,D} end
@inline function (::PercentBFormula{U,D})(mid, sd, x) where {U,D}
    u, _, l = bbandsvalues(mid, sd, U, D)
    return percentbvalue(x, u, l)
end

# The SMA form: a dependent over the accumulators `BollingerBands(:x)` reads,
# so they share them in one call.
struct BollingerStat{K,C,U,D} <: GroupSummarizer end

CausalFrames.dependencies(::BollingerStat{:bbw,C}) where {C} =
    (Mean(C), Std(C; corrected = false))
CausalFrames.dependencies(::BollingerStat{:percentb,C}) where {C} =
    (Mean(C), Std(C; corrected = false), Last(C))
CausalFrames.emptyvalue(::BollingerStat{K,C}) where {K,C} = missings((Symbol(C, :_, K),))
CausalFrames.fresh(::BollingerStat{:bbw,C,U,D}, ::NamedTuple) where {C,U,D} =
    derivedvalue(Symbol(C, :_bbw), (Symbol(C, :_mean), Symbol(C, :_std)),
        lifted(BBWFormula{U,D}()))
CausalFrames.fresh(::BollingerStat{:percentb,C,U,D}, ::NamedTuple) where {C,U,D} =
    derivedvalue(Symbol(C, :_percentb), (Symbol(C, :_mean), Symbol(C, :_std), lastname(C)),
        lifted(PercentBFormula{U,D}()))

# The `matype` form: BBANDS' plain kernel, read off its bands.
struct BollingerStatSpec{K,M}
    bands::BollingerSpec{M}
end

mutable struct BollingerStatKernel{K,B}
    const bands::B
end

barkernel(s::BollingerStatSpec{K}, ::Type{T}) where {K,T} =
    (b = barkernel(s.bands, T); BollingerStatKernel{K,typeof(b)}(b))
CausalFrames.fresh!(k::BollingerStatKernel) = (fresh!(k.bands); k)

@inline function barstep!(k::BollingerStatKernel{K}, x) where {K}
    b = barstep!(k.bands, x)
    b === nothing && return nothing
    u, m, l = b
    return (K === :bbw ? bbwvalue(u, m, l) : percentbvalue(x, u, l),)
end

function bollingerstat(fn, K, column, nbdevup, nbdevdn, matype, period, unstable, name)
    C = colname(column)
    up, dn = Float64(nbdevup), Float64(nbdevdn)
    if matype === nothing
        period === nothing && unstable == 0 && name === K || throw(
            ArgumentError(
                "$fn without matype takes its window from the transform; " *
                "period, unstable and name need a matype"))
        return withterms(BollingerStat{K,C,up,dn}(), column)
    end
    p = something(period, 20)
    checkrange(fn, "period", p, 2, 100_000)
    checkmatype(fn, "matype", matype)
    unstable = checkunstable(unstable)
    spec = BollingerStatSpec{K,matype}(BollingerSpec{matype}(p, up, dn, unstable))
    return barindicator(spec, (outname(C, name),), column)
end

const BOLLINGERSTAT_DOC = """
- **Without `matype`** the middle band is the simple average, and the indicator
  is a dependent over CausalFrames' `Mean` and `Std(corrected = false)` (Group
  tier), which it shares with [`BollingerBands`](@ref) in the same call. It is
  window-agnostic: TA-Lib's `period = p` with the SMA is a `Bars(p)` window. It
  takes no `period`.
- **With `matype`** (any `matype` symbol of [`MA`](@ref)) it is a plain
  summarizer over [`BollingerBands`](@ref)'s `matype` state, with its lookback
  and its `unstable`. `name` replaces the output suffix.

The bands are rounded as `BollingerBands` rounds them, and the value is read
off them. The deviation stays the population standard deviation about the
simple mean under every `matype`, as in TA-Lib. CausalFrames bakes `corrected`
into the state type, so the structured form cannot share a call with a
corrected `Std` or `Variance` over the same column.
"""

"""
    BBW(column::ColumnSpec; nbdevup = 2, nbdevdn = 2) -> Summarizer
    BBW(column::ColumnSpec; matype, period = 20, nbdevup = 2, nbdevdn = 2,
        unstable = 0, name = :bbw) -> Summarizer

TA-Lib's `BBW`, Bollinger BandWidth, in `:{column}_bbw`: the distance between
[`BollingerBands`](@ref)' upper and lower bands as a percentage of the middle
band, `100·(upper − lower)/middle`, or 0 where the middle band is 0. Low values
mark Bollinger's squeeze. The input is assumed positive.

$BOLLINGERSTAT_DOC
$DAILY_DOC
$AUTO_DOC
TA-Lib: `ta_codegen/input/bbw/bbw.yaml`, `bbw.md`.
"""
BBW(column::ColumnSpec; nbdevup::Real = 2, nbdevdn::Real = 2,
    matype::Union{Nothing,Symbol} = nothing, period::Union{Nothing,Integer} = nothing,
    unstable::UnstableArg = 0, name::Symbol = :bbw) =
    bollingerstat("BBW", :bbw, column, nbdevup, nbdevdn, matype, period, unstable, name)

"""
    PercentB(column::ColumnSpec; nbdevup = 2, nbdevdn = 2) -> Summarizer
    PercentB(column::ColumnSpec; matype, period = 20, nbdevup = 2, nbdevdn = 2,
             unstable = 0, name = :percentb) -> Summarizer

TA-Lib's `PERCENTB`, Bollinger's %B, in `:{column}_percentb`: where the input
sits between [`BollingerBands`](@ref)' lower band (0) and upper band (1),
`(x − lower)/(upper − lower)`, or 0.5 where the two bands are equal. Values
outside [0, 1] are outside the bands.

$BOLLINGERSTAT_DOC
$DAILY_DOC
$AUTO_DOC
TA-Lib: `ta_codegen/input/percentb/percentb.yaml`, `percentb.md`.
"""
PercentB(column::ColumnSpec; nbdevup::Real = 2, nbdevdn::Real = 2,
    matype::Union{Nothing,Symbol} = nothing, period::Union{Nothing,Integer} = nothing,
    unstable::UnstableArg = 0, name::Symbol = :percentb) =
    bollingerstat("PercentB", :percentb, column, nbdevup, nbdevdn, matype, period,
        unstable, name)

# ---------------------------------------------------------------------------
# Rogers-Satchell volatility and RVIR (S13)

# Rogers and Satchell's one-bar variance estimate (eq. 2), ROGERSSATCHELL's
# hidden row term: `ln(H/C)·ln(H/O) + ln(L/C)·ln(L/O)`, two products added
# unfused as ta_ROGERSSATCHELL.c adds them, and 0 for a bar with a price at or
# below zero, which still counts toward the window.
@inline function rogerssatchellterm(o, h, l, c)
    z = zero(h / c)
    o > 0 && h > 0 && l > 0 && c > 0 || return z
    p1 = log(h / c) * log(h / o)
    p2 = log(l / c) * log(l / o)
    return p1 + p2
end

struct RogersSatchellTerm{O,H,L,C} <: Function end
@inline (::RogersSatchellTerm{O,H,L,C})(r) where {O,H,L,C} =
    lifted(rogerssatchellterm)(getproperty(r, O), getproperty(r, H), getproperty(r, L),
        getproperty(r, C))

# The root of the window's mean term, scaled by `√annualization` last, or 0
# where the mean is not positive (ta_ROGERSSATCHELL.c).
struct RogersSatchellFormula{S} end
@inline (::RogersSatchellFormula{S})(m) where {S} = m > 0 ? S * sqrt(m) : zero(m)

"""
    RogersSatchell(; open = :open, high = :high, low = :low, close = :close,
                   annualization = 252) -> Summarizer

TA-Lib's `ROGERSSATCHELL`, Rogers and Satchell's range-based volatility, in
`:rogerssatchell`. Each bar's term `ln(H/C)·ln(H/O) + ln(L/C)·ln(L/O)` is an
estimate of that bar's variance that is unbiased whatever the drift. The output
is `√annualization · √mean` of the window's terms, in log-return units (not
percent), or 0 where the mean is not positive, which only a bar whose high or
low lies strictly inside its open and close can cause. A bar with a price at or
below zero contributes 0 and still counts. `annualization = 1` gives the
per-bar figure. Overnight gaps are invisible to it: no term reads the previous
close.

It is a dependent over CausalFrames' `Mean` of the row term
`:rogerssatchell_term` (Group tier). TA-Lib's `ROGERSSATCHELL(period = p)` is
`RogersSatchell()` under `Bars(p)`, its lookback `p − 1` the partial-window
rule. A window of flat bars gives exactly 0: CausalFrames' compensated sums
leave no residue once a term has left, where ta_ROGERSSATCHELL.c rebuilds its
running sum to the same end. Two `RogersSatchell`s over different columns
cannot share a call, since their terms share the name.

$DAILY_DOC
TA-Lib: `ta_codegen/input/rogerssatchell/rogerssatchell.yaml`, `rogerssatchell.md`.
"""
struct RogersSatchell{S} <: GroupSummarizer end
function RogersSatchell(; open::ColumnSpec = :open, high::ColumnSpec = :high,
    low::ColumnSpec = :low, close::ColumnSpec = :close, annualization::Real = 252)
    checkrange("RogersSatchell", "annualization", annualization, 0, Inf)
    O, H, L, C = colname(open), colname(high), colname(low), colname(close)
    return withterms(RogersSatchell{sqrt(Float64(annualization))}(), open, high, low,
        close, :rogerssatchell_term => RogersSatchellTerm{O,H,L,C}())
end

CausalFrames.dependencies(::RogersSatchell) = (Mean(:rogerssatchell_term),)
CausalFrames.emptyvalue(::RogersSatchell) = (; rogerssatchell = missing)
CausalFrames.fresh(::RogersSatchell{S}, ::NamedTuple) where {S} =
    derivedvalue(:rogerssatchell, (:rogerssatchell_term_mean,),
        lifted(RogersSatchellFormula{S}()))

struct RVIRSpec
    rvi::RVISpec
end

mutable struct RVIRKernel{K}
    const high::K
    const low::K
end

barkernel(s::RVIRSpec, ::Type{T}) where {T} =
    RVIRKernel(barkernel(s.rvi, T), barkernel(s.rvi, T))
CausalFrames.fresh!(k::RVIRKernel) = (fresh!(k.high); fresh!(k.low); k)

# ta_RVIR.c: RVI over the highs and over the lows at the same parameters, which
# warm on the same bar, averaged; each leg has resolved its own 50 already.
@inline function barstep!(k::RVIRKernel, h::T, l::T) where {T}
    a = barstep!(k.high, h)
    b = barstep!(k.low, l)
    a === nothing && return nothing
    b === nothing && return nothing
    return (T(0.5) * (a[1] + b[1]),)
end

"""
    RVIR(; high = :high, low = :low, period = 14, stddevperiod = 10, unstable = 0,
         name = :rvir)

TA-Lib's `RVIR`, Dorsey's 1995 refined relative volatility index, in `:rvir`:
the mean of [`RVI`](@ref) over the highs and RVI over the lows, both at
`period` and `stddevperiod`, in [0, 100]. The lookback is
`stddevperiod − 1 + period − 1`, plus `unstable`, RVI's unstable period, which
TA-Lib's RVIR inherits.

$PRICEBAR_DOC

$DAILY_DOC
$AUTO_DOC
$AUTO_FLAT_DOC
TA-Lib: `ta_codegen/input/rvir/rvir.yaml`, `rvir.md`.
"""
function RVIR(; high::ColumnSpec = :high, low::ColumnSpec = :low, period::Integer = 14,
    stddevperiod::Integer = 10, unstable::UnstableArg = 0, name::Symbol = :rvir)
    checkrange("RVIR", "period", period, 1, 100_000)
    checkrange("RVIR", "stddevperiod", stddevperiod, 2, 100_000)
    unstable = checkunstable(unstable)
    return barindicator(RVIRSpec(RVISpec(period, stddevperiod, unstable)), (name,), high,
        low)
end
