# TA-Lib's statistic functions. VAR, AVGDEV (S3), CORREL and PERCENTILE (S4)
# are CausalFrames' `Variance(corrected = false)`, `MeanAbsDev`, `Correlation`
# and `Quantile(; interpolation = :nearestrank)` under a `Bars` window, so they
# are not defined here. StdDev, the LINEARREG family, TSF and PercentRank100 are
# dependents over CausalFrames accumulators; Beta is a plain summarizer, since
# it windows the bar-to-bar returns.

# A formula scaling its argument by `K`, a fieldless singleton so that it can be
# a dependent's formula with the factor as a type parameter.
struct Scaled{K} end
@inline (::Scaled{K})(x) where {K} = x * K

"""
    StdDev(column::ColumnSpec; nbdev = 1) -> Summarizer

TA-Lib's `STDDEV`, `nbdev` times the population standard deviation of `column`
over the window, in `:{column}_stddev`. It is a dependent over CausalFrames'
`Std(column; corrected = false)` (Group tier). TA-Lib's
`STDDEV(period = p, nbdev = k)` is `StdDev(:x; nbdev = k)` under `Bars(p)`.

CausalFrames bakes `corrected` into the state type, not the output name, so
`StdDev` cannot share a call with a corrected `Std` or `Variance` over the same
column; put them in separate calls.

TA-Lib: `ta_codegen/input/stddev/stddev.yaml`, `stddev.md`.
"""
struct StdDev{C,K} <: GroupSummarizer end
StdDev(column::ColumnSpec; nbdev::Real = 1) =
    withterms(StdDev{colname(column),Float64(nbdev)}(), column)

CausalFrames.dependencies(::StdDev{C}) where {C} = (Std(C; corrected = false),)
CausalFrames.emptyvalue(::StdDev{C}) where {C} =
    missings((Symbol(C, :_stddev),))
CausalFrames.fresh(::StdDev{C,K}, ::NamedTuple) where {C,K} =
    derivedvalue(Symbol(C, :_stddev), (Symbol(C, :_std),), lifted(Scaled{K}()))

# ---------------------------------------------------------------------------
# Linear regression on the bar position

"""
    LinearRegFit{K,C,I}

The dependent behind [`LinearReg`](@ref), [`LinearRegSlope`](@ref),
[`LinearRegIntercept`](@ref), [`LinearRegAngle`](@ref) and [`TSF`](@ref): the
least-squares line through the window's values of column `C` against the bar
position, reported as `K`. The position is the bar's age when `I` is
`nothing`, else the row-number column `I`.
"""
struct LinearRegFit{K,C,I} <: GroupSummarizer end

linearregfit(K, column, ::Nothing) =
    withterms(LinearRegFit{K,colname(column),nothing}(), column)
linearregfit(K, column, index) =
    withterms(LinearRegFit{K,colname(column),colname(index)}(), column, index)

CausalFrames.dependencies(::LinearRegFit{K,C,nothing}) where {K,C} =
    (Count(), Sum(C), AgeWeightedSum(C))
CausalFrames.dependencies(::LinearRegFit{K,C,I}) where {K,C,I} =
    (Count(), Sum(C), Covariance(I, C; corrected = false))
CausalFrames.emptyvalue(::LinearRegFit{K,C}) where {K,C} =
    missings((Symbol(C, :_, K),))
CausalFrames.fresh(::LinearRegFit{K,C,nothing}, ::NamedTuple) where {K,C} =
    derivedvalue(Symbol(C, :_, K),
        (:count, Symbol(C, :_sum), Symbol(C, :_ageweightedsum)), lifted(regvalue(Val(K))))
CausalFrames.fresh(::LinearRegFit{K,C,I}, ::NamedTuple) where {K,C,I} =
    derivedvalue(Symbol(C, :_, K),
        (:count, Symbol(C, :_sum), Symbol(I, :_, C, :_covariance)),
        lifted(indexedregvalue(Val(K))))

# ta_LINEARREG.c's closed forms over the `n` bars of the window, with `x` the
# bar's age (0 for the newest), so `Σx·y` is CausalFrames' `AgeWeightedSum`.
# The divisor `(Σx)² − n·Σx²` is negated, so `m` is the slope per bar forward in
# time, and `b` is the line's value at the oldest bar.
@inline function regline(n, s, a)
    sx = n * (n - 1) / 2
    sxx = n * (n - 1) * (2n - 1) / 6
    m = (n * a - sx * s) / (sx * sx - n * sxx)
    return m, (s - m * sx) / n
end

linearregvalue(n, s, a) = ((m, b) = regline(n, s, a); b + m * (n - 1))
linearregslopevalue(n, s, a) = first(regline(n, s, a))
linearreginterceptvalue(n, s, a) = last(regline(n, s, a))
linearreganglevalue(n, s, a) = atan(first(regline(n, s, a))) * (180 / π)
tsfvalue(n, s, a) = ((m, b) = regline(n, s, a); b + m * n)
regvalue(::Val{:linearreg}) = linearregvalue
regvalue(::Val{:linearregslope}) = linearregslopevalue
regvalue(::Val{:linearregintercept}) = linearreginterceptvalue
regvalue(::Val{:linearregangle}) = linearreganglevalue
regvalue(::Val{:tsf}) = tsfvalue

# The same line from the window's mean and the uncorrected covariance `c` of
# the values with a row number that steps by one, whose own variance is
# exactly (n² − 1)/12, so `m` is again the slope per bar forward in time. The
# co-moment is folded from a shift, so the slope does not cancel on a level;
# the value at the window's centre is its mean.
@inline function indexedregline(n, s, c)
    m = float(n)
    return c / ((m * m - 1) / 12), s / n, (m - 1) / 2
end
indexedlinearregvalue(n, s, c) = ((m, y, h) = indexedregline(n, s, c); y + m * h)
indexedlinearregslopevalue(n, s, c) = first(indexedregline(n, s, c))
indexedlinearreginterceptvalue(n, s, c) = ((m, y, h) = indexedregline(n, s, c); y - m * h)
indexedlinearreganglevalue(n, s, c) = atan(first(indexedregline(n, s, c))) * (180 / π)
indexedtsfvalue(n, s, c) = ((m, y, h) = indexedregline(n, s, c); y + m * (h + 1))
indexedregvalue(::Val{:linearreg}) = indexedlinearregvalue
indexedregvalue(::Val{:linearregslope}) = indexedlinearregslopevalue
indexedregvalue(::Val{:linearregintercept}) = indexedlinearreginterceptvalue
indexedregvalue(::Val{:linearregangle}) = indexedlinearreganglevalue
indexedregvalue(::Val{:tsf}) = indexedtsfvalue

const LINEARREG_DOC = """
The line is fitted by least squares to the window's values against their bar
positions. It is a dependent over CausalFrames' `Count`, `Sum` and
`AgeWeightedSum` (Group tier), so it shares them with [`WMA`](@ref) and the rest
of the family over the same column. It is window-agnostic: TA-Lib's
`period = p` is `Bars(p)`, and its lookback `p − 1` is the window's
partial-window rule. A window of one bar has no line and gives `NaN`.

The line's sums are rounded at the values' scale, so on a small spread at a
high level the slope cancels: about 1e-9 of it for a spread of 1e-7 of the
level. With `index`, a column that numbers the rows by one (a running
`Count()`), the fit reads `Covariance(index, column; corrected = false)`
instead of `AgeWeightedSum`. That co-moment is folded from a shift, so the
slope holds to about 1e-16 there, and the line's values to the rounding of the
window's mean (CausalFrames.jl#157):

```julia
p |> addsummarycolumns(Count()) |>
    addrollingcolumns((w = Bars(14),), LinearRegSlope(:close; index = :count))
```

The index must number every row of the series, so with `key` the `Count` takes
the same key as the window. CausalFrames bakes `corrected` into the state
type, so the index form cannot share a call with a corrected `Covariance` of
the same two columns.
"""

"""
    LinearReg(column::ColumnSpec; index = nothing) -> Summarizer

TA-Lib's `LINEARREG`, the least-squares line's value at the newest bar of the
window, in `:{column}_linearreg`.

$LINEARREG_DOC
TA-Lib: `ta_codegen/input/linearreg/linearreg.yaml`, `linearreg.md`.
"""
LinearReg(column::ColumnSpec; index::Union{Nothing,ColumnSpec} = nothing) =
    linearregfit(:linearreg, column, index)

"""
    LinearRegSlope(column::ColumnSpec; index = nothing) -> Summarizer

TA-Lib's `LINEARREG_SLOPE`, the least-squares line's slope per bar over the
window, in `:{column}_linearregslope`.

$LINEARREG_DOC
TA-Lib: `ta_codegen/input/linearreg_slope/linearreg_slope.yaml`,
`linearreg_slope.md`.
"""
LinearRegSlope(column::ColumnSpec; index::Union{Nothing,ColumnSpec} = nothing) =
    linearregfit(:linearregslope, column, index)

"""
    LinearRegIntercept(column::ColumnSpec; index = nothing) -> Summarizer

TA-Lib's `LINEARREG_INTERCEPT`, the least-squares line's value at the oldest
bar of the window, in `:{column}_linearregintercept`.

$LINEARREG_DOC
TA-Lib: `ta_codegen/input/linearreg_intercept/linearreg_intercept.yaml`,
`linearreg_intercept.md`.
"""
LinearRegIntercept(column::ColumnSpec; index::Union{Nothing,ColumnSpec} = nothing) =
    linearregfit(:linearregintercept, column, index)

"""
    LinearRegAngle(column::ColumnSpec; index = nothing) -> Summarizer

TA-Lib's `LINEARREG_ANGLE`, the least-squares line's slope as an angle in
degrees, `atan(slope)·180/π`, in `:{column}_linearregangle`.

$LINEARREG_DOC
TA-Lib: `ta_codegen/input/linearreg_angle/linearreg_angle.yaml`,
`linearreg_angle.md`.
"""
LinearRegAngle(column::ColumnSpec; index::Union{Nothing,ColumnSpec} = nothing) =
    linearregfit(:linearregangle, column, index)

"""
    TSF(column::ColumnSpec; index = nothing) -> Summarizer

TA-Lib's `TSF`, the time series forecast: the least-squares line extended one
bar past the newest bar of the window, in `:{column}_tsf`.

$LINEARREG_DOC
TA-Lib: `ta_codegen/input/tsf/tsf.yaml`, `tsf.md`.
"""
TSF(column::ColumnSpec; index::Union{Nothing,ColumnSpec} = nothing) =
    linearregfit(:tsf, column, index)

# ---------------------------------------------------------------------------
# PercentRank100

"""
    PercentRank100(column::ColumnSpec) -> Summarizer

TA-Lib's `PERCENTRANK`, the percentage of the bars before the newest one whose
value is strictly below it, in `:{column}_percentrank100`. It is
`100 · PercentRank` (Group tier): CausalFrames' `PercentRank` ranks the newest
bar against the window's other bars. TA-Lib counts the `period` bars before
the current one, so the window holds `period + 1`: TA-Lib's `period = p` is
`Bars(p + 1)`, and its lookback `p` is the window's partial-window rule.

A NaN in the window gives `NaN` until it leaves, where TA-Lib's comparisons
silently skip it.

TA-Lib: `ta_codegen/input/percentrank/percentrank.yaml`, `percentrank.md`.
"""
struct PercentRank100{C} <: GroupSummarizer end
PercentRank100(column::ColumnSpec) = withterms(PercentRank100{colname(column)}(), column)

CausalFrames.dependencies(::PercentRank100{C}) where {C} = (PercentRank(C),)
CausalFrames.emptyvalue(::PercentRank100{C}) where {C} =
    missings((Symbol(C, :_percentrank100),))
# ta_PERCENTRANK.c divides, then scales: `(count/period)·100`, as PercentRank's
# `count/(n − 1)` times 100.
CausalFrames.fresh(::PercentRank100{C}, ::NamedTuple) where {C} =
    derivedvalue(Symbol(C, :_percentrank100), (Symbol(C, :_percentrank),),
        lifted(Scaled{100.0}()))

# ---------------------------------------------------------------------------
# Beta

# The window moments Beta reads, as one tuple from an internal dependent: the
# population covariance of the returns `:x` and `:y` and the variance of `:x`.
struct BetaMoments <: GroupSummarizer end

CausalFrames.dependencies(::BetaMoments) =
    (Covariance(:x, :y; corrected = false), Variance(:x; corrected = false))
CausalFrames.emptyvalue(::BetaMoments) = (; betamoments = missing)
CausalFrames.fresh(::BetaMoments, ::NamedTuple) =
    derivedvalue(:betamoments, (:x_y_covariance, :x_variance), tuple)

struct BetaSpec
    period::Int
end

mutable struct BetaKernel{W,T}
    const window::W
    n::Int
    preva::T
    prevb::T
end

barkernel(s::BetaSpec, ::Type{T}) where {T} =
    BetaKernel(CausalFrames.barwindow(BetaMoments(), s.period, (x = T, y = T)), 0, zero(T),
        zero(T))
function CausalFrames.fresh!(k::BetaKernel{W,T}) where {W,T}
    fresh!(k.window)
    k.n = 0
    k.preva = k.prevb = zero(T)
    return k
end

# ta_BETA.c's return: 0 over a zero previous price.
@inline barreturn(p, prev) = prev != 0 ? (p - prev) / prev : zero(p / one(prev))

@inline function barstep!(k::BetaKernel, pa::T, pb::T) where {T}
    n = k.n += 1
    x, y = barreturn(pa, k.preva), barreturn(pb, k.prevb)
    k.preva, k.prevb = pa, pb
    n == 1 && return nothing
    update!(k.window, (x = x, y = y))
    moments = value(k.window).betamoments
    ismissing(moments) && return nothing
    return (betavalue(moments...),)
end

# ta_BETA.c: `cov/var`, or 0 where `n·S_xx − S_x²` is not above 1e-14 of
# `n·S_xx`. beta.c's sums run over returns measured from a shift it re-anchors
# at the window mean (#242), where `S_x` is 0 and the test is `var > 1e-14·var`.
# CausalFrames' co-moments are measured from a shift too, and a flat window's
# variance is exactly 0, so the test is `var > 0`. A NaN variance gives 0, as
# in beta.c.
betavalue(cov, var) = var > 0 ? cov / var : zero(cov)

"""
    Beta(x::ColumnSpec, y::ColumnSpec; period = 5, name = :beta) -> Summarizer

TA-Lib's `BETA` in `:{x}_{y}_beta`: the least-squares slope of `y`'s bar-to-bar
returns on `x`'s over the last `period` returns, `cov(x, y)/var(x)`. TA-Lib's
`inReal0` is `x` (the market, say) and `inReal1` is `y`. A return over a zero
previous price is 0, and a window whose `x` returns TA-Lib finds to have no
variance gives 0. The lookback is `period`, one bar for the first return.

The window moments are CausalFrames' `Covariance`, `Variance` and `Mean` under
`CausalFrames.barwindow`, so a NaN return leaves the output NaN only until it
leaves the window.

$PLAIN_DOC$SKIP_DOC
TA-Lib: `ta_codegen/input/beta/beta.yaml`, `beta.md`.
"""
function Beta(x::ColumnSpec, y::ColumnSpec; period::Integer = 5, name::Symbol = :beta)
    checkrange("Beta", "period", period, 1, 100_000)
    return barindicator(BetaSpec(period), (Symbol(colname(x), :_, colname(y), :_, name),),
        x, y)
end
