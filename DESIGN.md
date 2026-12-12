# CausalIndicators.jl — Design

CausalIndicators provides the technical indicators of
[TA-Lib](https://github.com/TA-Lib/ta-lib) as causal, streaming building blocks
for [CausalFrames.jl](https://github.com/farrellm/CausalFrames.jl) pipelines.
An indicator here is a CausalFrames `Summarizer`. The transforms CausalFrames
already has fold it one bar at a time, per key, across chunk boundaries. The
package adds no pipeline machinery. Everything generic it needs, including the
bar-count window and the context-widening `warmup`, is added to CausalFrames
first (see "Upstream prerequisites").

This document is the source of truth for the design. It is written ahead of the
code and governs the staged implementation PRs listed under "Staging". Any API
or semantics change must update it in the same commit.

```julia
using CausalFrames, CausalIndicators, Dates

bars = readcsv("ticks.csv";
            types = Dict(:time => DateTime, :symbol => String,
                         :price => Float64, :size => Float64)) |>
    intervalize(clock(Minute(1)),
        [First(:price), Max(:price), Min(:price), Last(:price), Sum(:size)];
        key = :symbol) |>
    addcolumns(r -> (; open = r.price_first, high = r.price_max,
                       low = r.price_min, close = r.price_last,
                       volume = r.size_sum))

indicators(p) = p |>
    addrollingcolumns((b20 = Bars(20),),
        [Mean(:close), Std(:close; corrected = false), MidPrice(), WillR()];
        key = :symbol) |>
    addsummarycolumns([RSI(:close), MACD(:close), ATR()]; key = :symbol)

frame = load(Context(DateTime(2026, 1, 5), DateTime(2026, 2, 1)),
             bars |> warmup(Day(3), indicators))
```

This emits `:b20_close_mean`, `:b20_close_std`, `:b20_midprice`, `:b20_willr`,
`:close_rsi`, the three `:close_macd_*` columns and `:atr`.

The structured indicators (sums, extrema, and their dependents) go under
`addrollingcolumns` with a bar-count window, where CausalFrames' running and
tree fast paths apply. The recursive ones go under `addsummarycolumns`. They are
kept in separate calls because a plain summarizer under `addrollingcolumns`
re-folds every window from a fresh state, a cold start per window.

## Scope

**In scope:** every function of the pinned TA-Lib except the element-wise math
ones. TA-Lib 0.8.1's 182 (121 indicators plus 61 candlestick patterns) and the
31 of TA-Lib 0.8.3's additions that S11 to S13 land are implemented, and all
213 are listed under "Name table". The other 5 of the 36 that 0.8.3 adds land
in stage S14 (see "Staging").

**Non-goals.**

- **Element-wise math**, meaning TA-Lib's *Math Transform* group (`ACOS`,
  `ASIN`, `ATAN`, `CEIL`, `COS`, `COSH`, `EXP`, `FLOOR`, `LN`, `LOG10`, `SIN`,
  `SINH`, `SQRT`, `TAN`, `TANH`) and the arithmetic operators `ADD`, `SUB`,
  `MULT`, `DIV`. Each of these is a one-line row function:
  `addcolumns(r -> (; logclose = log(r.close)))`,
  `addcolumns(r -> (; spread = r.ask - r.bid))`.
- **TA-Lib's MetaStock compatibility mode**, which changes EMA seeding. Only the
  default mode is reproduced.
- **TA-Lib's global unstable-period setting.** It becomes a per-indicator
  `unstable` keyword (see "Warm-up").
- **Bit-for-bit agreement with TA-Lib.** Every sum is a CausalFrames compensated
  sum (see "Warm-up"), so values match TA-Lib to the golden tolerance, not
  exactly.
- **Acausal variants.** TA-Lib is causal throughout. For example, `FRACTAL`
  reports a pivot on its confirmation bar, and `DPO` is written at the bar whose
  average produced it. So nothing here belongs in CausalFrames' `Acausal`
  submodule. If the caller wants a centred or shifted plotting convention, they
  apply `Acausal.lead` themselves.
- **TA-Lib's display shift** (0.8.3, #489). `TA_<NAME>_DisplayShift` only tells
  a charting app how many bars to shift an output it draws (`FRACTAL`, `DPO`,
  and `ICHIMOKU`'s lines); the values are not shifted. There is nothing to
  port, and the `DPO` and `Fractal` docstrings state the offset.

**Pinned reference.** TA-Lib 0.8.3, commit
[`62021c1`](https://github.com/TA-Lib/ta-lib/tree/62021c1d14ef5499505af5547384cab509adf3fc)
(the `v0.8.3` tag). Stages S0–S8 were written against 0.8.1 (`2aa8eb0`); S9
moved the pin.
Each function's contract comes from two files, and each docstring cites both:

- `ta_codegen/input/<fn>/<fn>.yaml`: inputs, parameter ranges and defaults,
  outputs, and the `unstable_period`/`path_dependent` flags
- `<fn>.md`: the formula and edge cases

Moving to a later TA-Lib is a deliberate PR that regenerates the extracted tests
and goldens (see "Testing").

## No duplication with CausalFrames

**No summarizer, state or kernel in this package may compute something
CausalFrames already computes.** Every TA-Lib function that overlaps CausalFrames
is resolved in exactly one of three ways. The "Relation" column of the name
table records which:

1. **CausalFrames only.** If the value is *identical* to a CausalFrames
   summarizer under some window, that summarizer is the implementation. This
   package contributes only the TA-Lib tests for it, and **no constructor**.
   Structured indicators take their window from the transform (see "Windows"),
   so a TA-Lib-named constructor would be a bare alias: `SMA(:x)` would just be
   `Mean(:x)`. The name table maps each such function to its CausalFrames
   spelling, and the README gives the same list.
   - `SMA` → `Mean`, `SUM` → `Sum`, `MAX`/`MIN`/`MINMAX` → `Max`/`Min`,
     `MAXINDEX`/`MININDEX`/`MINMAXINDEX` → `MaxIndex`/`MinIndex`,
     `VAR` → `Variance(corrected = false)`, `CORREL` → `Correlation`,
     `PERCENTILE` → `Quantile(percentile / 100; interpolation = :nearestrank)`,
     `AVGDEV` → `MeanAbsDev`, `MEDIAN` → `Median`, `KURTOSIS` → `Kurtosis`
     (G2, the default `corrected = true`), all under `Bars(period)`
   - `CUMSUM` → `Sum` under `addsummarycolumns`, with no window

   CausalFrames bakes `corrected` into the state type, not the output name. So
   `VAR` (and `StdDev`, through its hidden `Std(corrected = false)`) cannot sit
   in the same call as a user's corrected `Variance(:x)` or `Std(:x)` over the
   same column. The docstrings say so, and the fix is a second call.
2. **TA-Lib-named dependent summarizer.** If the value is *derived* from
   CausalFrames values, the indicator is a fieldless dependent summarizer
   (CausalFrames DESIGN.md, "Dependent summarizers"). It declares those
   summarizers in `dependencies` and computes its value in the two-argument
   `value(st, vals)`. It folds no rows itself, so its accumulators are shared with
   every other summarizer in the call through CausalFrames' name-keyed
   deduplication.
   - `StdDev` is `nbdev · Std(corrected = false)`.
   - `MidPoint` is `(Max + Min) / 2`.
   - `WillR` reads `Max(:high)`, `Min(:low)`, `Last(:close)`.
   - `ROC` reads `First` and `Last` over its window.
   - `TRange` reads `Last(:high)`, `Last(:low)` and `First(:close)` over
     `Bars(2)`.
   - `AvgPrice` reads `Last` of four columns.
   - `PercentRank100` is `100 · PercentRank` over `Bars(period + 1)`.
   - `CCI` reads `Mean`, `MeanAbsDev` and `Last` of the typical price.
   - `Donchian` reads `Max(:high)` and `Min(:low)`, which `MidPrice` shares.
   - `ADR` and `AccBands` read `Mean`s of namespaced row terms
     (`:adr_range`, `:accbands_up`, `:accbands_dn`).
   - `BollingerBands()` reads `Mean` and `Std(corrected = false)`.
   - The `LINEARREG` family and `TSF` read `Count`, `Sum` and
     `AgeWeightedSum`, or with `index` (a running `Count()` column)
     `Covariance(index, x; corrected = false)` in place of `AgeWeightedSum`.
   - `AD`, `CMF` and `VWAP` read `Sum`s of namespaced row terms (`:ad_mfv`,
     shared by `AD` and `CMF`, and `:vwap_pv`, `:vwap_v`), `RVOL` reads
     `Count`, `Sum` and `Last`, and `MarketFI` reads `Last`.
   - `QStick` reads the `Mean` of the row term `:qstick_body`, and `IMI` the
     `Sum`s of `:imi_up` and `:imi_dn`.
   - `FOSC` reads `Count`, `Sum`, `AgeWeightedSum` and `Last` over
     `Bars(period + 1)`: the `TSF` of the window's older bars, against the
     newest.
   - `CG` reads `Count`, `Sum` and `AgeWeightedSum`, and `CTI` those and
     `Variance(corrected = false)`. `CTI(:x; index = :count)`, over a running
     `Count()` column, reads `Correlation(:count, :x)` and the `Variance`
     instead.
   - `BBW` and `PercentB` without `matype` read what `BollingerBands()` reads,
     and `PercentB` also `Last`.
   - `IBS` reads `Last` of the high, low and close.
   - `RogersSatchell` reads the `Mean` of the row term
     `:rogerssatchell_term`, and `SwingIndex` `First` of the open and close
     and `Last` of all four over `Bars(2)`, as `TRange` does.
3. **Move it into CausalFrames.** If an indicator needs a *generic* accumulator
   or operator that CausalFrames lacks, it is first added to CausalFrames as a
   prerequisite PR, with its own tests, docs and DESIGN.md entry. The indicator
   here then becomes case 2. The upstream additions are listed under
   "Upstream prerequisites". The rule also runs the other way: if a CausalFrames
   summarizer ever turns out to be indicator-specific, it moves here instead of
   being mirrored.

The rule also binds internal code:

- **Windows inside recursive indicators.** Some recursive indicators need a
  window sum, mean or extremum, such as KAMA's volatility sum, MFI's flow sums,
  AO's two means and Stoch's %K range. They embed CausalFrames states through
  `CausalFrames.barwindow` (g). They never hand-roll a compensated sum, a ring
  buffer or a monotone deque.
- **Linear regression.** CausalFrames already has `LinearRegression`, but it
  regresses on predictor *columns*. The `LINEARREG` family regresses on the bar
  position, which is not a column. Its closed forms in `n` (`Σx`, `Σx²`) are
  therefore the only regression code here, and they sit on the upstream
  `AgeWeightedSum`.

### Upstream prerequisites

Items (a)–(g) were added to CausalFrames as stage S0, which is complete as of
CausalFrames `1e1442d`. Item (h) was added ahead of S2, and item (i) as stage
S10. Each entry gives the public name it landed under.

a. **`warmup(lookback, f)`** (#84). This is a transform of transforms: it runs
   `f(p)` over `[start − lookback, stop)` and drops the output rows with
   `time < start`.
   - **Causality.** An output row at `t` still depends only on input rows at or
     before `t`.
   - **Why it is generic.** Every stateful transform loses the
     chunk-concatenation property over split contexts, not only indicators.
     This includes `addsummarycolumns` (a running `Mean`), `forwardfill` and
     bar-count windows. `warmup` restores the property once `lookback` covers
     the state's effective memory.
   - **Composition.** Nested warm-ups add their lookbacks.

b. **`Bars(n)`, a bar-count look-back for `addrollingcolumns`** (#81), as in
   `(b20 = Bars(20),)`. It can be mixed with time look-backs in one call.
   - **Membership.** The window holds the last `n` summarized rows with
     `time ≤ t` under the row's key.
   - **Ties.** Rows sharing a timestamp share a window, as they do under time
     look-backs. This matches TA-Lib only when times are unique per key, which
     bar data gives.
   - **Partial windows.** A window holding fewer than `n` rows emits `missing`
     for every output, even for `Sum` and `Count`, whose empty value is `0`.
     This is exactly TA-Lib's lookback, and it makes the columns
     `Union{Missing, T}`.
   - **Context.** A bar count has no time span, so it does not widen the
     context, and `warmup` is the remedy. A time look-back in the same call
     does widen it, and the `Bars` window then counts those earlier rows too.
   - **Why a look-back rather than a summarizer wrapper.** Dependency
     expansion and name-keyed deduplication work unchanged, so `Mean(:x)` and
     `Std(:x)` under the same `Bars(20)` share one `Sum(:x)`.

c. **The oldest-first `downdate!` law, and per-accumulator tiers** (#74).
   `downdate!` now only ever removes the oldest folded row, and a group may
   rely on that. The window transforms choose their algorithm per accumulator,
   not per call: groups slide running states, other monoids use a segment
   tree, plain summarizers re-fold, and dependents sit in no tier. The weakest
   summarizer in a call therefore slows only itself. Under the law:
   - **`AgeWeightedSum(:y)`** folds `Σₖ k·yₖ` into `:y_ageweightedsum`, where
     `k` is the row's age in bars (0 for the newest). It uses the sum family's
     representation, compensated and counting nonfinite and `missing` terms,
     so rolling windows recover. With `Count` and `Sum` it gives `WMA` and the
     whole `LINEARREG` family, including `TSF`, as dependents.
   - **`Min`, `Max`, `First`, `Last` and `CountDistinct` are groups.** A
     summarizer can give the running tier its own windowed state
     (`freshwindowed`). `Min` and `Max` slide a monotone deque, `First` keeps
     the window's values (O(window) memory), and `Last` keeps a live-row count
     and the newest value.

   Every window extremum and every `First`/`Last` dependent is therefore in the
   Group tier (see "Structure and fast paths").

d. **`MaxIndex`/`MinIndex`** (#85), with `MaxWithIndex`/`MinWithIndex`, which
   emit the extreme and its index from one state. Each reports the `Int` bars
   since the extreme (0 for the newest), and all four are groups.
   - **Tie-break: most recent wins.** Since TA-Lib 0.8.3 (#503), `MAXINDEX`,
     `MININDEX` and `MINMAXINDEX` name the most recent of tied extremes from
     any start, which is the upstream rule, so they match exactly. Up to
     0.8.1 the rule depended on the path: a new bar took over the extreme on
     `>=`, but a rescan when the extreme left the window took the oldest tie,
     and no summarizer of the window's contents can reproduce that. The tests
     skipped tied windows then, and skip nothing now.
   - **Users.** `MAXINDEX`, `MININDEX` and `MINMAXINDEX` are CausalFrames only:
     `MaxIndex`/`MinIndex` emit exactly their value (as bars since the
     extreme) under `Bars(n)`, so a TA-Lib-named constructor would be an
     alias. `Aroon` and `AroonOsc` are dependents over them.
   - **Aroon matches exactly.** aroon.c and aroonosc.c take a tie with `<=`
     and `>=` both when they rescan and when they step, so the newest tie
     always wins. That is the upstream rule, so no Aroon row is skipped.

e. **Row terms** (#80). Every summarizer that reads a column also accepts a
   named row function (`Sum(:mfv => r -> clv(r) * r.volume)`). The output is
   named after the given name.
   - **Accumulator type.** The term is typed from `Base.promote_op(f, rowtype)`
     and formed at accumulator width.
   - **Deduplication.** It is by output name, so two row terms with the same
     name and different functions are an `ArgumentError`.
   - **Names.** The dependents here namespace their hidden terms (`:cmf_mfv`)
     so that they never collide with the user's.

   This keeps `CMF`, `AD`, `VWAP`, `ADR`, `QStick`, `IMI` and `AccBands` as
   pure dependents, with no sum states of their own and no `addcolumns` step
   before them.

f. **`CausalFrames.SortedValues`, a sorted-multiset group** (#76), with
   dependents `Quantile`, `Median` and `PercentRank`. Its state is O(window),
   and emitting its borrowed value does not allocate.
   - **`Quantile(:x, p; interpolation = :nearestrank)`** is exactly TA-Lib's
     `PERCENTILE` at `p = percentile / 100`. `PERCENTILE` is therefore
     CausalFrames only (case 1).
   - **`PercentRank(:x)`** is `count(< newest) / (n − 1)`, reading the newest
     value from `Last`. TA-Lib's `PERCENTRANK` counts the `period` bars
     *before* the current one and scales by 100, so it equals
     `100 · PercentRank` under `Bars(period + 1)`. That is not an identical
     value, so it is a dependent here (case 2) named `PercentRank100`, after
     TA-Lib's `ROCR100`, to keep clear of the CausalFrames export.

g. **`CausalFrames.barwindow(s, n, intypes)`, a count-window state** (#81),
   unexported extension API for embedding inside other states. It wraps any
   `MonoidSummarizer` `s` over the last `n` rows folded, expanding and sharing
   its dependencies as the window transforms do.
   - **Cost.** Groups slide over a ring of the live rows in O(1) per row, and
     other monoids use a two-stack queue in O(1) amortized. Neither allocates.
   - **Missing.** Every value column is `missing` until `n` rows have arrived.
   - **Type.** The state's type depends on `s`, `n` and `intypes`, so an outer
     state holding one takes its type as a type parameter.

   Recursive states cannot get a window through a transform, so they use this.
   Its users are KAMA and ER, MFI, ULTOSC, AO and AC, CMOU and VIDYA, VHF,
   Vortex, DPO, ALMA (`WindowValues`), FRAMA and Ichimoku (`Max`/`Min`, and
   FRAMA a `First` of its newer half's extremes), Coppock, SMI, Fractal,
   TRIMA, the Stoch family's %K,
   `MAKernel`'s `:sma` and `:wma`, `BollingerBands(; matype)` and RVI (a
   `Std`), CVI and ADXR (a `First` of their own earlier values), MassIndex (a
   `Sum`), Beta (`Covariance` and `Variance` of the returns), the
   Hilbert family and MAMA (`WindowValues` as lag lines, and the `WMA`
   smoother) and the candlesticks' `CandleKernel` (a `Mean` per setting, and
   `WindowValues` as lag lines).

h. **`MeanAbsDev(column)`**, the mean absolute deviation about the mean,
   `Σ|x − mean| / n`. It is a fieldless dependent over `Mean` and
   `CausalFrames.WindowValues`, the window's values in arrival order, so it
   stays a group. Each emission scans the window once, which is TA-Lib's cost
   too. It does not read `SortedValues` (f): the scan needs no order, and
   keeping one more than doubled the cost at indicator windows. It is exactly
   TA-Lib's `AVGDEV`, which is therefore CausalFrames only (case 1), and it is
   the deviation `CCI` reads (case 2). Without it, both would have needed a
   hand-rolled ring of the window's values.

i. **`Skewness(column)` and `Kurtosis(column)`** (#138), exported dependents
   over an unexported windowed fourth central moment, `CentralMoments`. It
   folds shifted `Σdᵏ`, `k = 1…4`, as `CoMoment` does, with the deviation and
   the recentring move as exact `twosum` pairs (a rounded `x − K` left an
   accumulating `eps·(D/s)⁴` residue on series that cross zero), and refolds
   when `max d⁴ > 2^20·Σd⁴`. `corrected = true` (the default) is G1/G2, as
   pandas, Excel and TA-Lib give, and `false` g1/g2. Both are NaN with no
   spread, and for fewer than 3 or 4 rows when corrected. `Kurtosis` is
   exactly TA-Lib 0.8.3's `KURTOSIS`, which is therefore CausalFrames only
   (case 1), NaN on a flat window as TA-Lib is.

## Model

- **Defaults assume daily bars, the code does not.** Every period counts bars,
  so any bar size works. TA-Lib's defaults, which the keywords keep, are mostly
  their authors' daily-chart parameters, and a few constants are too (the
  Hilbert family's 6–50-bar cycle clamp, `HTTrendMode`'s 1.5% threshold). The
  docstrings of the indicators concerned say so, through a shared paragraph.
- **One row is one bar.** Indicators never look at `:time` except through the
  transform folding them, and `ZigZag`, which emits a bar's time as its
  pivot. Bars come from anywhere, whether a bar file, or
  `intervalize`/`summarizecycles` over ticks, as in the example above. Under
  `addsummarycolumns`, rows sharing a timestamp are distinct bars. Under a
  `Bars` window they share a window (see (b)). With `key`, each key has its own
  series.
- **An indicator is a `Summarizer`.** The configuration is immutable.
  - Its input column names are type parameters, so output names are known to
    the compiler, and its numeric parameters are fields.
  - Parameters are validated at construction against the YAML `range`s, with an
    `ArgumentError` naming the TA-Lib limit.
  - States are typed from the input schema (`fresh(s, intypes)`) and reset in
    place (`fresh!`), exactly per CausalFrames' summarizer interface.
- **Inputs.** A single-series indicator takes the column positionally:
  `RSI(:close)`, `MidPoint(:close)`. A price-bar indicator takes its columns as
  keywords defaulting to the conventional names:
  `ATR(; high = :high, low = :low, close = :close)`,
  `CMF(; high, low, close, volume = :volume)`.
- **Parameters** are lowercase keywords with the TA-Lib defaults.
  - **Naming.** `TimePeriod` becomes `period`, and the rest lose their `optIn`
    prefix and underscores (`fastperiod`, `nbdevup`, `slowkmatype`).
  - **Structured indicators have no window parameter.** Their TA-Lib
    `TimePeriod` is the transform's window, and the name table gives the
    default as `window: Bars(n)`.
  - **MA types** are symbols (`:sma`, `:ema`, `:wma`, `:dema`, `:tema`,
    `:trima`, `:kama`, `:mama`, `:t3`, `:hma`, `:zlema`, `:rma`, `:vidya`,
    `:alma`). They are
    dispatched at construction into a type parameter so that the fold never
    branches on them.
- **Output names** follow CausalFrames' suffixing rule.
  - A single-series indicator suffixes its input: `RSI(:close)` gives
    `:close_rsi`.
  - A price-bar indicator uses its bare lowercase name: `:atr`.
  - A multi-output indicator appends each output's suffix from the name table:
    `:close_macd_macd`, `:close_macd_macdsignal`, `:close_macd_macdhist`.
  - Under `addrollingcolumns`, the window name is prefixed, as for every
    summarizer: `:b14_willr`.
  - A `name` keyword on a plain indicator replaces the indicator's suffix and
    keeps the input prefix, which is how two periods of the same indicator
    coexist in one call: `RSI(:close; period = 7, name = :rsi7)` gives
    `:close_rsi7`. A price-bar indicator has no prefix, so
    `ATR(; name = :atr7)` gives `:atr7`. Structured indicators do not need
    one, because two periods are two windows.
- **Integer inputs** are widened to `Float64` (or to the column's float type if
  it is wider).
- **Integer outputs.**
  - Candlestick patterns emit `Int`: 100 (bullish), −100 (bearish) or 0, as
    TA-Lib does. Its weaker forms add ±80 (`Engulfing`, `Harami`,
    `HaramiCross`, where one end of the bodies matches) and ±200 (a Hikkake
    confirmation).
  - The index forms emit `Int` *bars since* the extreme (0 = this bar), not
    TA-Lib's absolute array index, which is meaningless in a stream. The tests
    convert between the two.
  - `SuperTrend`'s trend emits `Int` 1 (up) or −1 (down).
  - `HTTrendMode` emits `Int` 1 (trend) or 0 (cycle).
  - `ZigZag`'s trend emits `Int` 1 (up leg) or −1 (down leg), and its pivot
    is the pivot bar's `:time` (`:zigzag_pivottime`, the frame's time type),
    not TA-Lib's absolute `outPivotIdx`: a time is constant along a leg, as
    the index is, but does not move with where the context starts or with
    how a keyed frame interleaves. The tests map one to the other through the
    bar times.

## Semantics

### Warm-up

An indicator emits `missing` until it has folded its **lookback** plus
`unstable` further bars. The lookback is TA-Lib's `TA_<FN>_Lookback` at the
given parameters.

- **`unstable`.** The keyword defaults to 0. It exists on every function whose
  YAML carries `unstable_period`, and on every function whose lookback
  inherits one through TA-Lib's calls.
  - `DEMA`, `TEMA`, `ZLEMA`, `MACD`, `MACDFix` and `TRIX` inherit EMA's.
  - `MA`, `MAVP`, `MACDExt`, `APO`, `PPO`, `Stoch`, `StochF`, `StochRSI` and
    `BollingerBands(; matype)` inherit the dispatched types'. `StochRSI` also
    inherits RSI's.
  - `ADXR` inherits ADX's, `KeltnerChannels` EMA's and ATR's, `SuperTrend`
    ATR's, and `CVI` and `MassIndex` EMA's (`MassIndex` once per EMA stage).
  - `ADOSC` and `EFI` inherit EMA's, and `PVO` its dispatched type's. TA-Lib's
    YAML flags none of the three, but each lookback calls one that has it.
  - `ERI`, `SMI` and `TSI` inherit EMA's, and `KDJ` its dispatched types', in
    the same way. `HeikinAshi` has its own, which only delays the output.
  - The Hilbert family (`HTDCPeriod`, `HTDCPhase`, `HTPhasor`, `HTSine`,
    `HTTrendline`, `HTTrendMode`) and `MAMA` have their own, which also only
    delays the output: TA-Lib always starts their price smoother at the first
    bar (`trailingWMAIdx = 0`), whatever the unstable period.
  - `ATR`, `NATR`, `PlusDM`, `MinusDM`, `PlusDI`, `MinusDI`, `DX`, `ADX` and
    `RVI` have their own. At period 1 the DMs and DIs ignore it, as TA-Lib's
    period-1 arms do.
  - `VIDYA`, `McGinley` and `FRAMA` have their own (S11), and so do
    `FisherTransform` and `STC` (S12), which only delays the output.
    Others inherit their stages' unstable periods, each stage passing its
    unstable bars before it feeds the next: `ConnorsRSI` and `DOSC` inherit
    RSI's; `DOSC`, `PSO`, `WaveTrend` and the MACD line inside `STC` inherit
    EMA's; and `KSTExt` inherits those of its dispatched MA types. VIDYA's period 1 is
    a copy that it still delays, as `TA_VIDYA` does; `MA`'s period 1 is not
    delayed. `BBW` and `PercentB` with `matype` inherit the dispatched type's,
    as `BollingerBands` does.
  - S13's `RVIR` inherits RVI's, `ChandeKrollStop` ATR's and `KVO` EMA's
    (its three averages share one anchor, so EMA's count at the longest
    period). For `ChandeKrollStop` and `KVO` it only delays the output.
  - One keyword sets them all, as `TA_FUNC_UNST_ALL` does.
  - For the chained EMAs (`DEMA`, `TEMA`, `MACD`, `TRIX`, `SMI`, `TSI`) the inherited period
    changes the values, not only the first bar: each EMA stage passes its
    unstable bars before it feeds the next.

  Setting `unstable = k` reproduces exactly the rows TA-Lib emits under
  `TA_SetUnstablePeriod(…, k)`, which is how the unstable-period test rows are
  checked.
- **Auto-Stabilization (`unstable = :auto4` or `:auto8`).** TA-Lib 0.8.3's
  `TA_UNSTABLE_AUTO_PREC_4` and `_8` drop leading bars until 4 (or 8)
  significant digits no longer depend on where the data starts. The count is
  not data-dependent. It is each id's closed form in the call's parameters,
  the `c4`/`c8` of its `TA_GLOBALS_UNSTABLE` read: EMA(n), n > 1, drops
  `(10n + 1) ÷ 2` bars at `:auto4` and `(19n + 1) ÷ 2` at `:auto8`, so EMA(30)
  has a lookback of 179.
  - A level is an `AutoLevel` (kernels/common.jl), with TA-Lib's `K` (e-folds:
    10, 19) and `X` (digits: 4, 8). Each rule is a function of it, transcribed
    from `ta_codegen/input/helpers/auto_stabilization.c` and each lookback:
    `autoema`, `autowilder`, `autoratio`, `autoadx`, `autokama`, `autot3`,
    `autoha`, `autohilbert`, `autohttrend`, `automama`, `autovidya`,
    `automcgd`, `autoframa`, `autofisher`, `autostc` and the offsets
    `autoadosc` (ADOSC's), `autocksp` (CKSP's on ATR's id: a stop rests on one
    `stopperiod − 1` bars older) and `autokvo` (KVO's on EMA's id). `:vidya` as an
    `matype` resolves VIDYA's at `TA_MA`'s CMO period.
  - It resolves at construction (`barkernel`, `MAKernel`), so the per-row path
    is the same as under a count. Every kernel resolves its own id at its own
    parameters, as each TA-Lib callee reads its id. So `MACD` drops EMA's
    count at the slow and the signal periods, `KeltnerChannels` EMA's at
    `period` and ATR's at `atrperiod`, `StochRSI` RSI's and its `fastdmatype`'s,
    `TSI` and `SMI` each EMA stage's at its own period, and `ADXR` ADX's.
    `matype` resolves through `MAKernel`, so `MA(; matype = :ema)` under
    `:auto4` drops what `TA_MA` does.
  - `ADOSC` adds its own offset on top of EMA's (`TA_GLOBALS_UNSTABLE_OFFSET`):
    what its two EMAs, seeded on one value, can cancel. `ChandeKrollStop` and
    `KVO` add theirs in the same way. Under a count the offset is 0, as in
    TA-Lib.
  - A count is still one number for every id, as `TA_FUNC_UNST_ALL` sets it;
    a level gives each id its own count.
  - **Limits.** TA-Lib's spec states where a level is a target and not a
    guarantee: flat or steadily trending series, and the state machines that
    get no rule (`website/src/spec/auto-stabilization/`). The counts are
    TA-Lib's; nothing here improves on them.
- **Output types.** Output columns are therefore `Union{Missing, T}`. This
  matches CausalFrames' empty-summary convention, and `forwardfill` and
  `fillmissing` apply directly.
- **Structured indicators.** The partial-window rule of `Bars` produces their
  lookback (see (b)).

Seeding follows TA-Lib's rules exactly, meaning which bars seed and in what
order:

- EMA is seeded with the SMA of its first `period` values.
- Wilder smoothing (RSI, ATR, ±DM, ±DI, DX, ADX) is seeded with the sum or mean
  of its first `period` values.
- T3, TEMA and similar chain their seeds in the same way.

**Every sum is a CausalFrames compensated sum,** including these seeds, which
come from embedded CausalFrames `Sum`/`Mean` states rather than a plain `+=`
loop. The exception is a scan recomputed from a window's values at each bar,
which is a plain loop, as CausalFrames' own `MeanAbsDev` scan is: the Hilbert
family's DC-phase DFT and trendline mean, in TA-Lib's order. There is one summation implementation across both packages, with no
sliding-sum drift. Values therefore agree with TA-Lib to the golden tolerance,
usually more accurately than TA-Lib's own running sums, but they are not
bit-identical.

### Split contexts and `warmup`

An indicator's state starts at the context's first bar, so loading `[a, c)` is
not the concatenation of `[a, b)` and `[b, c)`. The upstream `warmup` (see (a))
restores that property. Loading with `warmup(lookback, …)` concatenates over
split contexts once `lookback` spans at least the indicator's lookback plus its
effective memory in bars:

- for finite-window indicators, the concatenation is exact
- for recursive ones, it holds to the tolerance of the decayed seed

A bar count cannot be turned into a time span in general, so the caller chooses
`lookback`. No indicator widens its own context.

**Path-dependent indicators** are those TA-Lib flags `path_dependent`: `AD`,
`ADOSC`, `OBV`, `NVI`, `PVI`, `PVT`, `WAD`, `VWAP`, `CUMSUM` (a windowless
`Sum`), `SAR`, `SARExt` and `SuperTrend`.

- They are anchored at the first bar they see, so their values depend on where
  the context starts, and no finite `warmup` makes them split-invariant. Their
  docstrings say so.
- The idiomatic session reset is a key. For example, `VWAP()` under
  `key = [:symbol, :date]` restarts each day.

### Missing and non-finite inputs

- **`missing` in recursive states.** A `missing` input bar leaves a recursive
  state **unchanged** and emits `missing` for that row. It is skipped, not
  treated as poison.
  - The CausalFrames accumulators poison on `missing`, because a sum with an
    unknown term is unknown.
  - A recursive state has no inverse, though, so poison would be permanent.
    Skipping is the only recoverable choice.
- **`missing` in structured indicators.** They inherit CausalFrames' own
  `missing` rules unchanged, since their state *is* the CausalFrames state.
- **`NaN` and `±Inf`** propagate as IEEE arithmetic and TA-Lib do.
  - The `RVOL` and `VWMA` zero-volume cases follow their YAML notes.
  - `VWAP` leaves out a bar whose typical price or volume is not finite, as
    ta_VWAP.c does: its row terms are 0 there, so the sums stay finite.
  - Structured indicators recover once a nonfinite bar leaves the window,
    because CausalFrames' sums are compensated and count nonfinite terms.
  - Recursive ones do not recover, as in TA-Lib.
  - The Hilbert family and `MAMA` poison their state at a non-finite input,
    as TA-Lib's running WMA sums do, though the CausalFrames smoother itself
    would recover: every later real output is NaN, and `HTTrendMode` emits 1,
    as TA-Lib's comparisons with NaN give.
  - A candlestick pattern emits 0 while a non-finite price, or a non-finite
    average, is among the bars and thresholds it reads, as TA-Lib's
    comparisons with NaN are false. Its averages are CausalFrames `Mean`s, so
    they recover once the bar leaves their window, and so does the pattern.
    TA-Lib's running totals stay NaN for good, so there every pattern that reads
    an average emits 0 from then on. The goldens hold no NaN, and
    `test/candles.jl` pins the recovery.

## Structure and fast paths

Every indicator is placed in the most structured tier it can lawfully claim.
The name table's "Tier" column records it.

- **Group** (`GroupSummarizer`, running O(1) amortized with `downdate!`). The
  value is a function of invertible sums, the sorted multiset, the windowed
  extrema or `First`/`Last` (c):
  - `SMA`, `SUM`, `VAR`, `StdDev`, `CORREL` (`Correlation`), `VWMA`
  - `WMA`, the `LINEARREG` family
  - `CMF`, `ADR`, `QStick`, `IMI`, `AccBands`, `AD`, `VWAP`
  - `BollingerBands(:x)`, without `matype` (SMA middle band)
  - `PERCENTILE` (`Quantile`), `PercentRank100`
  - `CCI` and `AVGDEV` (`MeanAbsDev`)
  - `RVOL` (`Count`, `Sum` and `Last`)
  - the bar-local price transforms (`AvgPrice`, `MedPrice`, `TypPrice`,
    `WclPrice`, `BOP`, `MarketFI`), which are `Last`-dependents
  - `MAX`/`MIN`/`MINMAX` and the index forms
  - `MidPoint`, `MidPrice`, `Donchian`, `WillR`
  - `Aroon`/`AroonOsc` (`MaxIndex`/`MinIndex` and `Count`)
  - `MOM`/`ROC*` (`First`/`Last`)
  - `FOSC` (`Count`, `Sum`, `AgeWeightedSum`, `Last` under `Bars(period + 1)`)
  - `TRange` (`First`/`Last` under `Bars(2)`)
  - `MEDIAN` (`Median`) and `KURTOSIS` (`Kurtosis`)
  - `CG` and `CTI` (`Count`, `Sum`, `AgeWeightedSum`, and `CTI` `Variance`;
    `CTI` with `index`, `Correlation` and `Variance`)
  - `BBW` and `PercentB` without `matype`, as `BollingerBands(:x)`
  - `IBS` (`Last`), bar-local
  - `RogersSatchell` (`Mean` of a row term) and `SwingIndex` (`First`/`Last`
    under `Bars(2)`, as `TRange`)

  By the no-duplication rule, each of these is a CausalFrames summarizer or a
  dependent over CausalFrames accumulators. A dependent is automatically a
  group, because its effective structure is its dependencies'.
- **Monoid** (`MonoidSummarizer`, segment tree O(log n) with `combine!`). No
  indicator is currently in this tier: every CausalFrames accumulator the
  structured indicators read is a group. CausalFrames tiers per accumulator, so
  a monoid in a call would slow only itself.
- **Plain** (`Summarizer`). These have no lawful `combine!`, so they are folded
  row by row:
  - recursive filters: the EMA family, Wilder smoothing, `MACD`, `KAMA`, `T3`,
    `MAMA`, the Hilbert family, `ERI`, `SMI`, `TSI`, `HeikinAshi`, `VIDYA`,
    `McGinley`, `FRAMA`
  - everything with an `matype` keyword: `MA`, `MACDExt`, `APO`/`PPO`/`PVO`,
    `Stoch*`, `KDJ`, and `BollingerBands`, `BBW` and `PercentB` with `matype`.
    Passing `matype` at all selects the plain form; without it, those three
    are the Group-tier SMA form under a `Bars` window.
  - `ALMA`, whose Gaussian weights TA-Lib fixes from `period` once, rather
    than from the window's count as a dependent would have to at every
    emission, and which is also `matype = :alma`, which needs the kernel
  - `Ichimoku`, whose three lines need three windows of different lengths
  - S12's oscillators: `CHOP` and `CHOPTR` (each true range reads the
    previous close, and `lag` shifts by time, not by a bar), `ConnorsRSI`,
    `DOSC`, `FisherTransform`, `KST`, `KSTExt`, `PSO`, `STC`, `WaveTrend` and
    `SqueezeMomentum`, recursions or windows over derived series
  - S13's `RVIR` (two `RVI` legs), `ChandeKrollStop` (ATR and two levels of
    extremes), `EMV` (the previous midpoint) and `KVO` (the trend and its
    cumulative range)
  - path-dependent states: `SAR`, `SARExt`, `SuperTrend`, `OBV`, `PVT`, `NVI`,
    `PVI`, `ADOSC`, `WAD`, `ASI`, `ZigZag`
  - indicators that feed a per-row term needing the previous bar into a window
    or a recursion: `RSI`/`CMO`, `ATR`/`NATR`, the ±DM/±DI/DX/ADX family, `CVI`,
    `MassIndex`, `RVI`, `KeltnerChannels`, `MFI`, `ULTOSC`, `Beta` returns,
    `EFI`, `Vortex`, `CMOU`, `ER`, `VHF`
  - indicators with two windows of different lengths, or a window over a
    derived series: `AO`, `AC`, `DPO`, `Coppock`, `Fractal`
  - candlesticks

  A plain indicator that needs a window takes TA-Lib's `period` keyword and
  embeds it through `CausalFrames.barwindow` (g).

### Windows

A structured indicator is **window-agnostic**. It is defined once, with no
period, and the transform supplies the window:

- a *bar count*, through `addrollingcolumns((b14 = Bars(14),), …)`, which is
  TA-Lib's windowing
- a *time* window, through `addrollingcolumns((h1 = Hour(1),), MidPrice())` or
  `summarizewindows`
- an *interval*, through `intervalize`

In every case CausalFrames' running and tree fast paths apply. The same
implementation serves all three, and the tests hold the bar-count and
uniformly-spaced time forms against each other.

TA-Lib's default window is listed as `window: Bars(n)` in the name table.

- **Previous-bar functions.** The functions that compare with the bar `period`
  back (`MOM`, the `ROC` family) read `First`/`Last` over the whole window.
  `RVOL`, which compares the current bar with the mean of the `period` bars
  before it, reads `Count`, `Sum` and `Last` and computes that mean as
  `(Sum − Last) / period`, with `period` the window's `Count` minus one. `FOSC`
  compares the current bar with the forecast from the `period` bars before it.
  `PercentRank100` ranks the current bar against the
  `period` bars before it. `Aroon` and `AroonOsc` find the extremes over the
  current bar and the `period` before it, and read `period` back as the
  window's `Count` minus one. In every case the window includes the current
  bar, so TA-Lib's `period = p` is `Bars(p + 1)`, and their docstrings say so.
- **`TRange`** is fixed at `Bars(2)`. Its TA-Lib lookback of 1 comes from the
  partial-window rule.

A plain indicator can still be passed to `addrollingcolumns`, which re-folds
each window from a fresh state. That is correct but means a cold start per
window, which is rarely what a recursive indicator wants. Its docstring says so.

## Implementation architecture

- **Kernels** (`src/kernels/`) cover only what CausalFrames does not:
  - `EMAKernel` and `WilderKernel`, seeded through an embedded CausalFrames
    `Sum` state. `EMAKernel` at period 1 with a smoothing factor below 1 is an
    EMA seeded with its first bar, ADOSC's two averages. `WilderKernel` has TA-Lib's two forms: `:mean` (RMA, RSI, ATR)
    seeds with the average and steps `fma(β, prev, α·x)`, and `:sum` (±DM and
    the TR sum) seeds with the sum of `seedn` bars and steps
    `prev − prev·(1/period) + x`, multiplying as ta_PLUS_DM.c does.
  - `SMAKernel`: `barwindow` around `Mean`.
  - `GainLossKernel` (S2): the Wilder-smoothed gains and losses behind RSI, CMO
    and StochRSI, two `:mean` `WilderKernel`s over the bar-to-bar moves.
  - `FastKKernel` (S2): the stochastic %K, a `barwindow` around an internal
    dependent over `Max`, `Min` and `Last`. It is not `WillR`'s value: %K is
    `(c − l)/(h − l)·100` with no clamp, where WillR is `(h − c)/(h − l)·−100`
    clamped to [−100, 0]. It shares their accumulators, though.
  - `ATRKernel` (S3): the true range against the previous close, smoothed by a
    `:mean` `WilderKernel`. ATR, NATR, KeltnerChannels and SuperTrend read it,
    and sharing `WilderKernel` with RMA keeps TA-Lib's identity
    `RMA(TRANGE) == ATR`.
  - `DMKernel` (S3): +DM, −DM and the true range, each smoothed by a `:sum`
    `WilderKernel` seeded with `period − 1` bars, or kept raw at period 1. The
    ±DM, ±DI, DX, ADX and ADXR states read it. DX repeats its previous value
    where it is undefined, and ADX holds, as TA-Lib does.
  - `HilbertKernel` (S6): Ehlers' Hilbert-transform core behind the HT family
    and MAMA. Its 4-bar price smoother is a `WMAKernel`. Each of the four
    FIRs (detrender, Q1, jI, jQ) reads lags 2, 4 and 6 of its input, which is
    all TA-Lib's odd/even three-slot buffers hold. Those lag lines are
    `barwindow`s over `CausalFrames.WindowValues`, prefilled with TA-Lib's
    zeros. The DC-phase DFT (`HTDCPhase`, `HTSine`, `HTTrendMode`) reads a
    50-bar window of the smoothed price, and the trendline (`HTTrendline`,
    `HTTrendMode`) a 50-bar window of the raw price, both in the same way.
    `MAMAKernel` adds MAMA and FAMA on top, and `MAKernel{:mama}` embeds it.
  - `CMOUKernel` (S5, a kernel since S11): Chande's unsmoothed CMO over
    `barwindow` `Sum`s of the up and down moves. `CMOU` emits it, and
    `VIDYAKernel` embeds one prefilled with zero moves, so through the warm-up
    it is the CMO of the changes seen so far, as ta_VIDYA.c takes it.
  - `VIDYAKernel` and `ALMAKernel` (S11): the two MA types TA-Lib 0.8.3 adds.
    VIDYA steps `fma(x − v, α·|CMO|/100, v)` from the first bar. ALMA keeps a
    `barwindow` `WindowValues` and fixed Gaussian weights, and each bar's dot
    product is a plain loop oldest first, as ta_ALMA.c's is (the scan
    exception under "Warm-up"); a NaN in the window gives NaN.
  - `ERKernel` (S5): Kaufman's efficiency ratio, a `barwindow` `Sum` of `|Δx|`
    and a `First` of the bar `period` back, with ta_ER.c's flat-window guard.
    `ER` emits it, and `KAMAKernel` embeds it, so the two stay one computation.
  - `MAKernel{M}`: the moving-average family behind a type parameter.
    - It is used by `MA`, `MACDExt`, `APO`/`PPO`/`PVO`, `Stoch*`, `KDJ` and
      non-SMA `BollingerBands`.
    - Its `:sma` form is `SMAKernel`, `:ema` is `EMAKernel` and `:rma` is
      `WilderKernel`. S1 adds `WMAKernel` (`barwindow` around the `WMA`
      dependent), `DEMAKernel`, `TEMAKernel` and `T3Kernel` (chained
      `EMAKernel`s), `TRIMAKernel` (two `SMAKernel`s), `KAMAKernel`
      (`barwindow`s around `Sum` and `First`), `HMAKernel` (three
      `WMAKernel`s) and `ZLEMAKernel` (`barwindow` around `First`, then an
      `EMAKernel`). S6 adds `:mama`, a `MAMAKernel` at TA_MA's limits (0.5,
      0.05), which ignores the period and has lookback `32 + unstable`. S11
      adds `:vidya` (`VIDYAKernel` at `TA_MA`'s CMO period
      `(3·period + 2) ÷ 4`, lookback that plus `unstable`) and `:alma`
      (`ALMAKernel` at sigma 6 and offset 0.85, lookback `period − 1`).
    - Unlike the other kernels, its `lookback` is TA-Lib's whole lookback for
      the type, unstable period included, and `step!` gates its own output.
      Its `identity` keyword selects `TA_MA`'s period-1 rule, a copy with
      lookback 0 whatever the unstable period is. Without it, a named
      function keeps its own period-1 lookback (`TA_DEMA` delays by twice the
      unstable period).
    - Every kernel copies its input at period 1 (TA-Lib's
      `period1_identity`).
  - Every plain indicator but `MAVP` and `ZigZag` is one summarizer, `BarIndicator` (in
    `src/barindicator.jl`). It reads the input columns, skips a bar with any
    `missing`, and steps a per-indicator kernel built from an immutable spec
    by `barkernel(spec, T)`. The kernel's `barstep!` returns the outputs, or
    `nothing` during the lookback. A fresh state rebuilds its kernel from the
    spec, so these top-level kernels define `fresh!` but not `fresh`. Their
    windows go through internal dependents under `barwindow` (in
    `src/shared.jl`): `Sums` (the window sums of several columns), `Extremes`
    (the highest high and lowest low) and `Firsts` (several delayed values).
    `MAVP` keeps its own state, because a `missing` period must still step
    its averages, and `ZigZag` its own, because it reads the bar's `:time`
    and types its pivot output from the schema's time type.
  - `CandleKernel` and its `CandleAverage`s (S7, `src/kernels/candle.jl`):
    the bars and thresholds a candlestick pattern reads back.
    - TA-Lib compares a candle part with `factor` times the average of the
      setting's measure over the `avgperiod` bars **before** the candle
      (`TA_CANDLEAVERAGE`). With `avgperiod` 0 it compares with the candle's own
      measure.
    - Each setting a pattern reads is one `CandleAverage`. It holds a
      `barwindow` `Mean` of the measure and a lag line of each bar's threshold.
      The threshold is formed before the bar's own measure is folded. A pattern
      reading the setting at bar `i − ℓ` reads the lag line `ℓ` back, which is
      the average TA-Lib keeps a separate running total for.
    - The prices are four more lag lines. The lag lines are the Hilbert
      family's `lagwindow`s (`src/kernels/common.jl`): `WindowValues` under
      `barwindow`, prefilled with zeros.
    - `WindowValues` counts NaN rather than storing it, so a lag line is fed
      0 for a NaN. The kernel remembers the last bar with a non-finite price
      or threshold instead (see "Missing and non-finite inputs").
    - The Hikkake pair adds `HikkakeState`, the countdown and the saved
      high and low of TA-Lib's pattern state.

  Window sums, extrema and the ring buffer are never kernels. They are
  CausalFrames states and `CausalFrames.barwindow`.
- **Kernel interface.** A kernel is a mutable struct, not a summarizer:
  - `step!(k, x)` folds one bar and returns the value after it, `missing`
    until seeded. A `missing` bar leaves the kernel unchanged and returns
    `missing`, which is the skip rule under "Missing and non-finite inputs".
  - `current(k)` is the latest value.
  - `nseen(k)` counts the bars folded, so an indicator emits from
    `nseen(k) > lookback(k) + unstable`. (`MAKernel` already includes
    `unstable` in its `lookback`.)
  - `fresh!(k)` extends the CausalFrames function, and every kernel defines
    it. A kernel defines `fresh(k)` only when something copies it fresh: the
    MA family (`MAKernel` refreshes its inner average, and `MAVP` its
    `MAKernel`s), and the
    `WilderKernel` and `EMAKernel` that other kernels' constructors duplicate.
    A state built by `barkernel` rebuilds its kernel instead, so the other
    kernels (`GainLossKernel`, `ATRKernel`, `DMKernel`, `FastKKernel`,
    `ERKernel`, `HilbertKernel` and the top-level ones) define `fresh!` alone.
  - Kernels compute in `floattype(T)`: `Float64`, or a wider float input type.
- **State layout.** States compose kernels as concrete fields, with no `Any` and
  no abstract field types.
  - `update!` allocates nothing, and `fresh!` zeroes everything in place.
    Allocation tests pin both.
  - A kernel returns early on each `missing` value in its own statement
    (`ismissing(a) && return nothing`), never as `(ismissing(a) ||
    ismissing(b)) && return nothing`. JuliaLowering, the default lowering
    since Julia 1.14.0-beta2, stores `a || b` in a slot before branching, so
    inference no longer narrows `a` and `b` after the joined form; the
    returned tuple then holds a `Union{Missing,T}` and is boxed
    ([JuliaLang/julia#65448](https://github.com/JuliaLang/julia/issues/65448)).
    Once a 1.14 release fixes it, the joined form is safe again, but the split
    one costs nothing, so there is no need to revert it.
  - The per-row work sits behind CausalFrames' existing function barriers, so no
    new barrier is needed.
- **`MA(:x; period, matype)`** is a constructor function mirroring TA-Lib's
  `MA` dispatch. It always returns a plain summarizer over `MAKernel`. The
  window-agnostic SMA is `Mean`, under a `Bars` window.
  - The named recursive MAs (`EMA`, `DEMA`, `TEMA`, `TRIMA`, `KAMA`, `T3`,
    `HMA`, `ZLEMA`, `RMA`) are constructor functions too, over the same
    `BarIndicator` with an `MASpec{M}`: one implementation, with the type as a
    type parameter.
  - TA-Lib's `TA_MAType_DISABLED` and `TA_MAType_DEFAULT` have no `matype`
    symbol.
  - **`MAVP`** keeps one `MAKernel` per period in `minperiod:maxperiod` and
    steps them all, as TA-Lib computes each over the whole series. Each is
    anchored where ta_MAVP.c anchors it, `lookback(maxperiod) − lookback(p)`
    bars in, so the recursive types agree with TA-Lib too.
- **Candlesticks** live in the `CausalIndicators.Candles` submodule.
  - It re-exports nothing into the top level. That keeps 61 pattern names out of
    user namespaces: users write `using CausalIndicators.Candles` or
    `Candles.Hammer()`.
  - The 11 TA-Lib candle settings form an immutable `CandleSettings`, passed as
    the `settings` keyword and defaulting to TA-Lib's defaults. They are
    `bodylong`, `bodyverylong`, `bodyshort`, `bodydoji`, `shadowlong`,
    `shadowverylong`, `shadowshort`, `shadowveryshort`, `near`, `far` and
    `equal`. Each is a `CandleSetting(range, avgperiod, factor)`, with
    `range` one of `:realbody`, `:highlow` and `:shadows`, validated as
    `TA_SetCandleSettings` validates it. No pattern reads `bodyverylong`, in
    TA-Lib either.
  - TA-Lib has a global settings table instead, which is not reproduced.
  - Every pattern is a `BarIndicator` over a `CandleSpec{P}` (the settings and
    `penetration`), with `P` the pattern's Julia name. Per pattern, the files
    `src/candles/{single,double,triple,multi}.jl` give four things:
    - `candleshape`: the settings it reads and the bars it reads back
    - `candlelookback`: its `TA_CDL*_Lookback`, in the settings' periods
    - `candle`: its condition, copied term by term from `ta_CDL<P>.c` in
      TA-Lib's operation order, `fma` included
    - for the Hikkake pair, `hikkakepattern`
  - The state is a `CandleKernel` (see "Kernels"). A pattern's output is
    `:cdl<name>`, TA-Lib's name in lowercase, as for `:ha` and `:kc`.
  - The Hikkake state steps from bar `lookback − 3`, where TA-Lib's loop
    starts it.
  - The seven patterns with `optInPenetration` take `penetration`, in
    [0, ∞) for TA-Lib's [0, `TA_REAL_MAX`].

### Module layout

| File | Content |
|---|---|
| `src/CausalIndicators.jl` | module, includes, exports |
| `src/kernels/*.jl` | `EMAKernel`, `WilderKernel`, `SMAKernel`, `MAKernel`, `ERKernel`, `CMOUKernel`, `VIDYAKernel`, `ALMAKernel`, `GainLossKernel`, `FastKKernel`, `ATRKernel`, `DMKernel`, `HilbertKernel`, `MAMAKernel`, `CandleKernel` (with `CandleSettings`) |
| `src/shared.jl` | the dependent states, the internal window dependents, argument checks, output names, docstring paragraphs |
| `src/barindicator.jl` | `BarIndicator`, the plain summarizer behind every plain indicator but `MAVP` and `ZigZag` |
| `src/overlap.jl` | moving averages and bands |
| `src/momentum.jl` | momentum indicators |
| `src/volatility.jl` | volatility indicators |
| `src/statistics.jl` | statistic functions |
| `src/volume.jl` | volume indicators |
| `src/price.jl` | price transforms |
| `src/rolling.jl` | reserved: the TA-Lib *Math Operators* group is CausalFrames only (S1), so it has no file yet |
| `src/cycle.jl` | the Hilbert-transform family and `MAMA` |
| `src/candles/*.jl` | the `Candles` submodule: `Candles.jl` (the module, `CandleSpec`, the constructors) and the patterns by bar count |
| `test/foldseries.jl` | the test-only batch driver |
| `test/helpers.jl` | loaders for the data, tables and goldens; allocation and streaming-property helpers |
| `gen/` | the TA-Lib test extractor and golden generator (not part of the package) |

The file groups follow TA-Lib's own `group` field, so the YAML says where a
function lives.

## Testing

TA-Lib's own regression suite is the oracle. It is taken over in two
complementary forms, both pinned to the reference commit.

**`foldseries`.** `foldseries(s, table; window = nothing) -> NamedTuple` is a
test-only helper in `test/foldseries.jl`, not part of the package.

- It adds a synthetic integer `:time` column and runs the table through
  `readtable`. It then applies `addsummarycolumns(s)`, or
  `addrollingcolumns((w = window,), s)` when a window is given, and returns one
  plain vector per output column.
- It has no fold logic of its own, so what the tests check is exactly what
  pipelines run.

**Extracted test tables.**

- `gen/extract_talib_tests.jl` parses each
  `src/tools/ta_regtest/ta_test_func/test_*.c`. From each file it reads:
  - every file-scope struct typedef's field list, which differs from file to
    file (`TA_Test`, and oracle structs such as `RmaGolden`)
  - every file-scope initialized array: struct arrays (`tableTest[]`,
    `rmaPandasClose[]`, …) become `[tables.<name>]` with one row per
    initializer, and scalar arrays become `[arrays.<name>]`
  - the `TA_*_TEST` and `TA_MAType_*` identifiers, kept as strings

  It evaluates the rows' constant expressions (`252-14`, `#define`d sizes,
  `sizeof` ratios, casts), tags each row inside a preprocessor conditional with
  `cond` (and the `TA_FUNC_NO_RANGE_CHECK` rows with `rangecheck = true`), and
  writes `test/talib/tables/<file>.toml`. That file is committed with the
  source path and commit.
- A small hand-written adapter per file maps each test identifier to a Julia
  summarizer and, for structured indicators, a `Bars` window. Each row asserts:
  - the value at `expectedBegIdx + index` matches to the precision the C test
    uses (the expected values are rounded to 2–4 decimals)
  - the first non-`missing` row is `expectedBegIdx` (lookback + `unstable`)
  - the number of non-`missing` rows is `expectedNbElement`

  Rows exercising `startIdx`/`endIdx` sub-ranges run over the corresponding
  slice. Rows asserting TA-Lib error codes become constructor `ArgumentError`
  tests.
- C tests that are not tables are ported by hand and listed in
  `test/talib/README.md`. These include the candlestick settings matrix, the
  division-by-zero cases and the stream/finite-value checks.
- The reference data is extracted once to `test/data/*.csv` by
  `gen/extract_talib_data.jl`, which copies the C literals verbatim. It is
  `TA_SREF_*_daily_ref_0_PRIV` (`ref252.csv`, 252 OHLCV bars) and the 10,000-bar
  `gData*` set (`gdata10000.csv`, OHLC only: TA-Lib has no volume for it).

**Full-series goldens.** The tables check a handful of points per function, so
the goldens check every bar.

- **Generator.** `gen/golden/dump_golden.c` links a pinned TA-Lib build and
  uses its abstract interface (`TA_GetFuncHandle`, `TA_CallFunc`).
  `gen/golden/generate.jl FN…` drives it and writes `test/golden/<FN>.csv.gz`.
  - **Parameter sets.** Each function runs at its defaults over both datasets.
    It also runs at every parameter set `gen/golden/paramsets.toml` lists for
    it, over the 252-bar set only. The list holds the sets the tables use, and
    `unstable = k` among them is `TA_SetUnstablePeriod`. `unstable = "auto4"`
    and `"auto8"` are the Auto-Stabilization levels.
  - **Auto levels.** Every function whose output `TA_UNSTABLE_AUTO_PREC_8`
    changes at its defaults also runs at both levels at its defaults, over
    both datasets, since a level can drop more bars than the 252-bar set holds.
    `paramsets.toml` adds levels at short periods and over the `matype`s. The
    goldens check the lookback exactly (the `missing` rows) and the values
    within tolerance.
  - **Boundary sweep.** Every function also runs test_period_boundary.c's
    parameter grid over the 252-bar set, derived from TA-Lib's own metadata
    (`dump_golden --meta`): each integer range at min, min+1, default±1 and a
    period past the data, each list value, and each real range's min, default
    and max within 1e6. The out-of-range min−1, max+1 and one past a list are
    run too. A set TA-Lib rejects has no rows, only a `# rejected:` header
    line, and the tests require an `ArgumentError` for it. Two exceptions: a
    structured indicator's period is its `Bars` window, which takes any n ≥ 1,
    and `TA_MAType_DISABLED` and `TA_MAType_DEFAULT` have no `matype`.
  - **Missing volume.** A function that needs volume runs on the 252-bar set
    only.
  - **Input binding.** A price input takes the columns its flags name. The
    k-th real input takes close, high, low, open in that order. `MAVP`'s
    `inPeriods` takes `2 + (i mod 29)`. The file header records the binding.
  - **File format.** One gzipped long-format CSV per function, with columns
    `dataset,params,index,<outputs…>`. Reals are written at `%.17g`, and the
    lookback rows are empty cells.
  - **Staging.** Goldens are generated per stage, for the functions that stage
    implements. S0′ commits `EMA` and `RMA`, which check the kernels, and S1
    commits the other 26 S1 functions plus `SMA`.
- **Comparison.** Every output is compared bar by bar, with the lookback rows
  required to be `missing`.
  - Float outputs use `rtol = 1e-9` together with an `atol` scaled to the
    magnitude of the function's inputs. A relative tolerance alone would fail on
    near-zero outputs: the variance of a flat window, a flat `LINEARREG` slope,
    `CORREL` at ±1. It would
    also fail on the gap between compensated sums and TA-Lib's drifting running
    sums.
  - Integer outputs must match exactly.
  - **`AgeWeightedSum` on a constant series.** Its windowed `downdate!` and
    `combine!` keep the rounding of `(n − 1)·x` (CausalFrames.jl#94, fixed by
    #95), so a constant series does not drift. Every full window gives the
    same flat `LINEARREG` slope, which is 0 up to the one rounding of the fit
    itself (`test/statistics.jl` holds it to 1e-13).
  - **SQZMOM's squeeze at a tie.** Where a Bollinger band lies exactly on a
    Keltner channel's edge in real arithmetic, the strict comparison's answer
    is TA-Lib's rounding, which CausalFrames' compensated sums need not
    share (one bar of the 2/2 set on TA_SREF). The goldens skip such bars,
    found by an exact BigFloat margin; test_sqzmom.c's exact ties on dyadic
    ramps all hold.
  - **KST near zero.** test_kst.c holds TA_SREF's rows to 1e-13 absolute;
    its near-zero row (−0.0266) cancels legs of order 100, and the
    compensated window means land 1.3e-13 from LEAN there, so the port holds
    2e-13.
  - **CTI's cross term.** `CTI` takes the value side's spread from
    `Variance`, which is measured from a shift, but its cross term is
    `AgeWeightedSum − Sum·(n − 1)/2`, two price-scale sums each rounded once.
    On a spread of 1e-5 at a level of 100, test_cti.c's cancellation corpus,
    that is about 1e-8 of the coefficient, where ta_CTI.c's shifted running
    sums meet the C test's 1e-9. Upstream chose not to add a shifted
    age-weighted sum (CausalFrames.jl#157, #158): with a running `Count()` as
    the row number, `Correlation(:count, :x)` folds the cross term as a
    co-moment from a shift. `CTI(:x; index = :count)` reads that instead, and
    the port holds the corpus to 1e-9 through it (5.6e-17 measured). The
    default form keeps `AgeWeightedSum`, so `CTI` needs no extra column, and
    gives exactly ±1 on an exact line, where the index form lands a few ulps
    short. The goldens hold both forms.
  - **The `LINEARREG` slope under an offset.** The same cancellation hits the
    family's slope, `n·Σk·x − Σk·Σx`: on a spread of 1e-7 of the level it is
    about 2e-9 of the slope. With `index = :count` the fit reads
    `Covariance(:count, :x; corrected = false)`, and the slope holds to about
    1.5e-16 (`test/statistics.jl`, "under an offset"). The line's values are
    bounded by the rounding of the window's mean at the level either way:
    about 2e-14 at a level of 100 with `index`, 1e-13 without. `FOSC` keeps
    only the default form. Its regression leaves out the window's newest bar,
    so it would downdate the co-moment, and that measured 3–4x better at an
    offset but up to 60x worse near zero.
  - **Correlation of a flat window.** TA-Lib's `CORREL` gives 0 where either
    series has no spread in the window. CausalFrames' `Correlation` gives `NaN`
    there (0/0). `CORREL` stays CausalFrames only, as `VAR` does with its flat
    windows, so the goldens skip those bars, and the `test_correl.c` port checks
    the `NaN`. Wanting TA-Lib's 0 is a `fillmissing`-style step on the output,
    or a `Correl` dependent if it is ever needed.
  - **Variance near zero.** TA-Lib's var.c floors a variance below 1e-12 of
    the window's mean square to exactly 0. CausalFrames' `Variance` does not, so
    a flat window can leave a residue (σ ≈ 1.3e-14 at a 1e-6 price level).
    TA-Lib's exact-zero flat-window checks are therefore held to that floor's
    bound, σ ≤ 1e-6·level, rather than to 0. RVI's and MassIndex's flat edges
    stay exact, because a flat series routes nothing to RVI's legs and gives
    MassIndex an exact ratio of 1.
  - **VWMA under `Bars(1)`.** TA-Lib's VWMA copies its input at period 1
    (#184), because on two-decimal prices with six-digit volumes (P·V)/V does
    not always give back P, and a zero-volume bar would give `NaN`. `VWMA`
    reads `Count` and `Last` too, and gives the newest value wherever its
    window holds one row, so test_period_boundary.c's hostile series pass.
  - **A large value leaving a window.** TA-Lib re-seeds its sums when a
    leaving term dwarfs them. CausalFrames' windowed sums and co-moments refold
    from the window's rows when that happens (CausalFrames.jl#123, fixing #97),
    so pandas GH#52407's `Variance`, `Correlation` after a 3e37 value and all 48
    of test_beta.c's outlier-transit rungs hold their bounds once the value has
    left.
  - **BETA's no-variance guard.** beta.c tests `n·S_xx − S_x²` against
    1e-14 of `n·S_xx`, over returns measured from a shift it re-anchors at the
    window mean (#242). There `S_x` is 0, and the test is `var > 1e-14·var`.
    CausalFrames' co-moments are measured from a shift too, and a flat
    window's variance is exactly 0, so `betavalue` states the guard on
    `Variance` alone, as `var > 0`. Returns of ~1e-8 that barely vary
    (Wilkinson BIG and LITTLE) give a slope of 1, as in TA-Lib. Returns that
    are constant up to rounding give the noise slope TA-Lib gives.
  - The index forms (`MAXINDEX`, `MININDEX`, `MINMAXINDEX`), `AROON` and
    `AROONOSC` share TA-Lib's tie rule, the most recent bar (see (d)), and skip
    nothing. As test_minmax.c does, the index forms' table rows are held to a
    window scan, since the rows carry no index value.
- **Candlesticks.** Every `CDL*` golden also runs at rows 1–4 of
  test_candlestick.c's `cdlGlobalsMatrix`, over both datasets, as the parameter
  set `cdlrow=r`. `dump_golden`'s `cdl.<Setting>=<range>:<avg>:<factor>`
  arguments set them. The C test checks the matrix only between languages, so
  these goldens are its oracle. Every candlestick golden matches exactly: the
  compensated averages flip no threshold.
- **The candlestick MC/DC builders.** test_candlestick.c builds bars by hand to
  sit on each pattern's decision boundaries, a 10,000-line condition model.
  Rather than port it, `gen/candles/capture.c` links the C test against the
  static library with `-Wl,--wrap` on every `TA_CDL*` entry point. It records
  each builder call (the bars, the settings in force, `startIdx`/`endIdx` and
  TA-Lib's outputs) to `test/talib/candles/mcdc.txt.gz`, and the test still
  has to pass. `test/candles.jl` replays every record exactly. Calls on the
  252-bar history are not recorded, since the goldens cover them. Since 0.8.3
  the records also hold `test_candle_value_set`'s sweep of every pattern over
  three seeded random series, which reaches the wrapped entry points through
  the abstract interface, and the C test routes its calls through
  `meta_ride.c`'s checks, which the capture links too.
- **Running it.** The generator runs by hand when the pin moves. It is not
  built in CI, so CI needs no C toolchain.

**Streaming properties**, tested for every indicator:

- `load` through the pipeline equals `foldseries`
- random re-chunkings of the input (via `readtable` over small partitions) give
  identical output
- a keyed run equals separate per-key runs, with keys interleaved
- a `warmup` smoke test: with a sufficient look-back, split contexts
  concatenate to the whole context (the operator's own property tests are
  upstream)
- for structured indicators:
  - under a `Bars` window, the running or tree path equals the re-fold path
  - on uniformly spaced bars, a time window equals the matching `Bars` window
- zero allocations per row in the fold, and JET cleanliness on the per-row path

Aqua runs as in CausalFrames.

## Staging

One PR per stage. Each lands its code, extracted tables, goldens, docs and
README rows together, and updates this document where reality differs.

- **S0, upstream prerequisites (CausalFrames PRs): complete** as of
  CausalFrames `1e1442d`. Items (a)–(g) under "Upstream prerequisites":
  - `warmup` (#84)
  - `Bars` (#81)
  - the oldest-first `downdate!` law, per-accumulator tiers, `AgeWeightedSum`
    and the windowed `Min`/`Max`/`First`/`Last` groups (#74)
  - `MaxIndex`/`MinIndex` (#85)
  - row terms (#80)
  - `SortedValues` with `Quantile`/`Median`/`PercentRank` (#76)
  - `barwindow` (#81)
- **S0′, scaffolding:**
  - the CausalFrames dependency. It is unregistered, so this uses `[sources]`
    on Julia ≥ 1.11 plus a CI `Pkg.develop(url = …)` step on 1.10. It stays
    unregistered (decided 2026-10-30), so both stay.
  - the core kernels: `EMAKernel`, `WilderKernel`, `SMAKernel`, and
    `MAKernel` with `:sma`, `:ema` and `:rma`. The other MA types land with
    their stages, and the candlesticks' `CandleKernel` landed in S7.
  - the data and table extractors, all extracted tables, the golden generator
    with the `EMA`/`RMA` goldens, `test/foldseries.jl` and the test helpers
  - CI with Aqua, JET and a JuliaFormatter check
- **S1:** moving averages, the rolling operators and price transforms (28
  functions, of which 9 are CausalFrames-only and need only tests: `SMA`,
  `SUM`, `CUMSUM`, `MAX`, `MIN`, `MINMAX`, `MAXINDEX`, `MININDEX`,
  `MINMAXINDEX`). **Complete.**
- **S2:** momentum I (23): the MOM/ROC family, RSI, CMO, the MACD family,
  APO/PPO, TRIX, the stochastics, WillR, CCI, BOP, Aroon, ULTOSC, MFI. It
  needed the upstream `MeanAbsDev` (h). **Complete.**
- **S3:** directional movement and volatility (24): TRange, ATR, NATR, ±DM,
  ±DI, DX, ADX, ADXR, SAR, SARExt, BollingerBands, StdDev, Var, AvgDev,
  AccBands, Keltner, Donchian, SuperTrend, ADR, CVI, MassIndex, RVI. VAR and
  AVGDEV are CausalFrames only. **Complete.**
- **S4:** statistics and volume (21): AD, ADOSC, Beta, CMF, CORREL, EFI, the
  LINEARREG family and TSF, MarketFI, NVI, OBV, PERCENTILE, PercentRank100,
  PVI, PVO, PVT, RVOL, VWAP. CORREL and PERCENTILE are CausalFrames only, and
  it needed no upstream addition. PVO is PPO's state over the volume.
  **Complete.**
- **S5:** the TA-Lib 0.8 additions (18): AC, AO, CMOU, Coppock, DPO, ERI, ER,
  FOSC, Fractal, IMI, KDJ, QStick, SMI, TSI, VHF, Vortex, WAD, HeikinAshi.
  FOSC claimed the Group tier, as a dependent under `Bars(period + 1)`, and
  ERI, SMI, TSI, KDJ and HeikinAshi gained `unstable`. It needed no upstream
  addition. **Complete.**
- **S6:** the Hilbert-transform cycle family and `MAMA` (7). They share one
  `HilbertKernel`, all seven gained `unstable` (a pure delay), and `:mama`
  became a `matype` everywhere. It needed no upstream addition. **Complete.**
- **S7:** the 61 candlestick patterns and `CandleSettings`, in the `Candles`
  submodule over one `CandleKernel`. It needed no upstream addition.
  **Complete.**
- **S8:** the 0.8.1 loose ends. VWMA copies its input under a one-row window
  (#18), BETA's no-variance guard is stated on `Variance` (#19), and
  CausalFrames stays unregistered. **Complete.**
- **S9:** the pin moves to TA-Lib 0.8.3. Every table, dataset, MC/DC record and
  golden is regenerated, and each golden diff is explained: floating-point
  reordering of at most ~2e-10 relative (#411, #505, #507, and VAR/STDDEV's
  rebuild at periods 2 to 5, 905dc958f), PERCENTILE's default (30 → 100), the
  period caps of PERCENTILE, PERCENTRANK and MAVP (100000 → 10000), the index
  tie-break (#503, see (d)) and the new `TA_MAType_VIDYA`/`ALMA` (14, 15). The
  behavior changes ported: RSI gives 50 on a series that has not moved (#480),
  PPO and PVO give 0 on a dead slow window under the windowed MA types (#454),
  and `MAVP` rejects periods over 10000. The 0.8.3 tests hold the sign of a
  zero at period 1, so `DEMA`, `TEMA` and `ZLEMA` (and those `matype`s) copy
  their input there, as TA-Lib's period-1 arms do, rather than compute
  `2x − x`, which turns a -0.0 into +0.0. `PercentRank100` keeps any `Bars`
  window (`accepts = WINDOW`). RVOL, VWMA and CMF on a dead volume window
  (#446) needed no change: CausalFrames' sums keep no residue there. The
  0.8.3 C-test legs for existing functions are ported (test/talib/README.md).
  The goldens' MA types 14 and 15 are skipped until S11 (`PENDING_MATYPES`).
  **Complete.**
- **S9′:** auto-stabilization. `unstable` accepts `:auto4` and `:auto8`, TA-Lib
  0.8.3's `TA_UNSTABLE_AUTO_PREC_4`/`_8`, on every function that has the
  keyword (see "Warm-up"). The 0.8.1 functions that own an id get its rule:
  ADX, ATR, CMO, DX, EMA, HA, the six HT_*, KAMA, MAMA, ±DI, ±DM, NATR, RMA,
  RSI, RVI and T3, and ADOSC its offset. The ones that inherit an id follow
  their callees. `dump_golden` takes `unstable=auto4|auto8`, and the
  regenerated goldens hold both levels for the 45 functions a level changes
  (test/golden grew from 24 to 36 MB). It needed no upstream addition.
  **Complete.**
- **S10:** the upstream prerequisite for S11, item (i): `Skewness` and
  `Kurtosis` over `CentralMoments` (CausalFrames.jl#138, merged 2026-11-03).
  **Complete.**
- **S11:** TA-Lib 0.8.3's overlap and statistics additions (11, plus two MA
  types). MEDIAN and KURTOSIS are CausalFrames only (`Median`, `Kurtosis`).
  CG and CTI are Group dependents, and BBW and PercentB split as
  BollingerBands does. ALMA, VIDYA, McGinley (`MCGD`), FRAMA and Ichimoku are
  plain, and VIDYA, McGinley and FRAMA own an unstable id with its
  Auto-Stabilization rule. `:vidya` and `:alma` are `matype`s everywhere, so
  the goldens' MA types 14 and 15 are checked for every `matype`-taking
  function. CMOU's kernel moved to `src/kernels/cmou.jl`, for VIDYA to embed.
  The extractor now drops a comment's newlines, as C does, so a multi-line
  comment inside a continued `#define` no longer hides the arrays after it
  (test_median.c's and test_kurtosis.c's goldens). CTI's cancellation corpus
  holds to 1e-8, not 1e-9, in the default form, and to 1e-9 with
  `index = :count` (CausalFrames.jl#157; see "Testing"). **Complete.**
- **S12:** TA-Lib 0.8.3's momentum and oscillator additions (12). IBS is a
  bar-local `Last` dependent; CHOP, CHOPTR, ConnorsRSI (`CRSI`), DOSC,
  FisherTransform (`FISHER`), KST, KSTExt, PSO, STC, WaveTrend and
  SqueezeMomentum (`SQZMOM`) are plain. FISHER and STC own an unstable id with
  its Auto-Stabilization rule. MACD's line is now `MACDLineKernel`, which STC
  reuses. The extractor now reads `unsigned long long` and string-initialized
  `char` arrays, and keeps a hex literal's trailing `f` digit (test_crsi.c's
  bit goldens, test_sqzmom.c's level strings). It needed no upstream
  addition. **Complete.**
- **S13:** TA-Lib 0.8.3's volatility, volume and swing-state additions (8).
  RogersSatchell (`ROGERSSATCHELL`, the `Mean` of a row term) and SwingIndex
  (`SI`, over `Bars(2)`) are Group dependents; ASI, RVIR, ChandeKrollStop
  (`CKSP`), EMV, KVO and ZigZag are plain. CKSP and KVO add their own
  Auto-Stabilization offsets on ATR's and EMA's ids. ZigZag emits its pivot
  as the pivot bar's `:time` and seeds on the first row of each key's
  context, as ASI does; it keeps its own state rather than a `BarIndicator`.
  RogersSatchell's all-flat windows read exactly 0 without TA-Lib's rebuild,
  CausalFrames' windowed sums leaving no residue. ASI is a compensated total,
  so trading-signals' bits hold for SI and ASI's to 1e-12. It needed no
  upstream addition. **Complete.**

A stage PR may find that an indicator can claim a stronger tier, or needs
another upstream addition. It then amends the name table and "Upstream
prerequisites" in the same PR.

## Open questions

None. Registering CausalFrames was decided against (see S0′).

## Name table

All 213 implemented TA-Lib functions: 0.8.1's 182, S11's 11, S12's 12 and S13's 8. The table is
generated from the pinned YAML.

- **Relation** is the no-duplication resolution:
  - *CausalFrames only* (case 1)
  - *dependent* (case 2)
  - *dependent (upstream)* (case 2, over an S0 addition)
  - *new state* (no CausalFrames equivalent)
  - *constructor* (dispatch only)
- **Tier** only applies under a window; a *no window* row runs under
  `addsummarycolumns`.
- **Keywords** are the Julia keywords with TA-Lib's defaults. For a structured
  indicator, `window: Bars(n)` is TA-Lib's default window, supplied by the
  transform rather than a keyword (see "Windows").
- **Julia** is the CausalFrames summarizer itself for *CausalFrames only* rows;
  no TA-Lib-named constructor exists for them.
- **Output suffixes** name the columns of a multi-output indicator.

| TA-Lib | Julia | Stage | Relation to CausalFrames | Tier | Inputs | Keywords (defaults) | Output suffixes |
|---|---|---|---|---|---|---|---|
| `AVGPRICE` | `AvgPrice` | S1 | dependent: `Last` | Group | open, high, low, close | any window (bar-local) | (one column) |
| `CUMSUM` | `Sum(:x)` | S1 | CausalFrames only: `Sum` (no window) | Group | real | no window (`addsummarycolumns`) | (one column) |
| `DEMA` | `DEMA` | S1 | new state | plain | real | period=30, unstable=0 | (one column) |
| `EMA` | `EMA` | S1 | new state | plain | real | period=30, unstable=0 | (one column) |
| `HMA` | `HMA` | S1 | new state | plain | real | period=20 | (one column) |
| `KAMA` | `KAMA` | S1 | new state | plain | real | period=30, unstable=0 | (one column) |
| `MA` | `MA` | S1 | constructor (dispatches on `matype`) | plain | real | period=30, matype=:sma, unstable=0 | (one column) |
| `MAVP` | `MAVP` | S1 | new state | plain | real, periods | minperiod=2, maxperiod=30, matype=:sma, unstable=0 | (one column) |
| `MAX` | `Max(:x)` | S1 | CausalFrames only: `Max` | Group | real | window: Bars(30) | (one column) |
| `MAXINDEX` | `MaxIndex(:x)` | S1 | CausalFrames only: `MaxIndex` | Group | real | window: Bars(30) | (one column) |
| `MEDPRICE` | `MedPrice` | S1 | dependent: `Last` | Group | high, low | any window (bar-local) | (one column) |
| `MIDPOINT` | `MidPoint` | S1 | dependent: `Max`, `Min` | Group | real | window: Bars(14) | (one column) |
| `MIDPRICE` | `MidPrice` | S1 | dependent: `Max`, `Min` | Group | high, low | window: Bars(14) | (one column) |
| `MIN` | `Min(:x)` | S1 | CausalFrames only: `Min` | Group | real | window: Bars(30) | (one column) |
| `MININDEX` | `MinIndex(:x)` | S1 | CausalFrames only: `MinIndex` | Group | real | window: Bars(30) | (one column) |
| `MINMAX` | `Min(:x)`, `Max(:x)` | S1 | CausalFrames only: `Min`, `Max` | Group | real | window: Bars(30) | min, max |
| `MINMAXINDEX` | `MinIndex(:x)`, `MaxIndex(:x)` | S1 | CausalFrames only: `MinIndex`, `MaxIndex` | Group | real | window: Bars(30) | minidx, maxidx |
| `RMA` | `RMA` | S1 | new state | plain | real | period=30, unstable=0 | (one column) |
| `SMA` | `Mean(:x)` | S1 | CausalFrames only: `Mean` | Group | real | window: Bars(30) | (one column) |
| `SUM` | `Sum(:x)` | S1 | CausalFrames only: `Sum` | Group | real | window: Bars(30) | (one column) |
| `T3` | `T3` | S1 | new state | plain | real | period=5, vfactor=0.7, unstable=0 | (one column) |
| `TEMA` | `TEMA` | S1 | new state | plain | real | period=30, unstable=0 | (one column) |
| `TRIMA` | `TRIMA` | S1 | new state (nested `Mean` windows) | plain | real | period=30 | (one column) |
| `TYPPRICE` | `TypPrice` | S1 | dependent: `Last` | Group | high, low, close | any window (bar-local) | (one column) |
| `VWMA` | `VWMA` | S1 | dependent: `Count`, `DotProduct`, `Sum`, `Last` | Group | real, volume | window: Bars(30) | (one column) |
| `WCLPRICE` | `WclPrice` | S1 | dependent: `Last` | Group | high, low, close | any window (bar-local) | (one column) |
| `WMA` | `WMA` | S1 | dependent (upstream): `AgeWeightedSum`, `Sum`, `Count` | Group | real | window: Bars(30) | (one column) |
| `ZLEMA` | `ZLEMA` | S1 | new state | plain | real | period=30, unstable=0 | (one column) |
| `APO` | `APO` | S2 | new state | plain | real | fastperiod=12, slowperiod=26, matype=:ema, unstable=0 | (one column) |
| `AROON` | `Aroon` | S2 | dependent (upstream): `MaxIndex`, `MinIndex`, `Count` | Group | high, low | window: Bars(15) (period + 1) | aroondown, aroonup |
| `AROONOSC` | `AroonOsc` | S2 | dependent (upstream): `MaxIndex`, `MinIndex`, `Count` | Group | high, low | window: Bars(15) (period + 1) | (one column) |
| `BOP` | `BOP` | S2 | dependent: `Last` | Group | open, high, low, close | any window (bar-local) | (one column) |
| `CCI` | `CCI` | S2 | dependent (upstream): `Mean`, `MeanAbsDev`, `Last` of the typical price | Group | high, low, close | window: Bars(14) | (one column) |
| `CMO` | `CMO` | S2 | new state | plain | real | period=14, unstable=0 | (one column) |
| `MACD` | `MACD` | S2 | new state | plain | real | fastperiod=12, slowperiod=26, signalperiod=9, unstable=0 | macd, macdsignal, macdhist |
| `MACDEXT` | `MACDExt` | S2 | new state | plain | real | fastperiod=12, fastmatype=:sma, slowperiod=26, slowmatype=:sma, signalperiod=9, signalmatype=:sma, unstable=0 | macd, macdsignal, macdhist |
| `MACDFIX` | `MACDFix` | S2 | new state (fixed k = 0.15, 0.075) | plain | real | signalperiod=9, unstable=0 | macd, macdsignal, macdhist |
| `MFI` | `MFI` | S2 | new state | plain | high, low, close, volume | period=14 | (one column) |
| `MOM` | `MOM` | S2 | dependent: `First`, `Last` | Group | real | window: Bars(11) (period + 1) | (one column) |
| `PPO` | `PPO` | S2 | new state | plain | real | fastperiod=12, slowperiod=26, matype=:ema, unstable=0 | (one column) |
| `ROC` | `ROC` | S2 | dependent: `First`, `Last` | Group | real | window: Bars(11) (period + 1) | (one column) |
| `ROCP` | `ROCP` | S2 | dependent: `First`, `Last` | Group | real | window: Bars(11) (period + 1) | (one column) |
| `ROCR` | `ROCR` | S2 | dependent: `First`, `Last` | Group | real | window: Bars(11) (period + 1) | (one column) |
| `ROCR100` | `ROCR100` | S2 | dependent: `First`, `Last` | Group | real | window: Bars(11) (period + 1) | (one column) |
| `RSI` | `RSI` | S2 | new state | plain | real | period=14, unstable=0 | (one column) |
| `STOCH` | `Stoch` | S2 | new state (%K over `Max`, `Min`, `Last`) | plain | high, low, close | fastkperiod=5, slowkperiod=3, slowkmatype=:sma, slowdperiod=3, slowdmatype=:sma, unstable=0 | slowk, slowd |
| `STOCHF` | `StochF` | S2 | new state (%K over `Max`, `Min`, `Last`) | plain | high, low, close | fastkperiod=5, fastdperiod=3, fastdmatype=:sma, unstable=0 | fastk, fastd |
| `STOCHRSI` | `StochRSI` | S2 | new state | plain | real | period=14, fastkperiod=5, fastdperiod=3, fastdmatype=:sma, unstable=0 | fastk, fastd |
| `TRIX` | `TRIX` | S2 | new state | plain | real | period=30, unstable=0 | (one column) |
| `ULTOSC` | `ULTOSC` | S2 | new state | plain | high, low, close | timeperiod1=7, timeperiod2=14, timeperiod3=28 | (one column) |
| `WILLR` | `WillR` | S2 | dependent: `Max`, `Min`, `Last` | Group | high, low, close | window: Bars(14) | (one column) |
| `ACCBANDS` | `AccBands` | S3 | dependent (upstream): `Mean` of row terms and of the close | Group | high, low, close | window: Bars(20) | upperband, middleband, lowerband |
| `ADR` | `ADR` | S3 | dependent (upstream): `Mean` of a row term | Group | high, low | window: Bars(14) | (one column) |
| `ADX` | `ADX` | S3 | new state (`DMKernel`) | plain | high, low, close | period=14, unstable=0 | (one column) |
| `ADXR` | `ADXR` | S3 | new state (`DMKernel`, `First` of its ADX) | plain | high, low, close | period=14, unstable=0 | (one column) |
| `ATR` | `ATR` | S3 | new state (`ATRKernel`) | plain | high, low, close | period=14, unstable=0 | (one column) |
| `AVGDEV` | `MeanAbsDev(:x)` | S3 | CausalFrames only: `MeanAbsDev` | Group | real | window: Bars(14) | (one column) |
| `BBANDS` | `BollingerBands` | S3 | dependent: `Mean`, `Std` (no `matype`); new state with `matype` | Group / plain | real | window: Bars(20), nbdevup=2, nbdevdn=2; with `matype`: period=20, unstable=0 | upperband, middleband, lowerband |
| `CVI` | `CVI` | S3 | new state | plain | high, low | period=10, rocperiod=10, unstable=0 | (one column) |
| `DONCHIAN` | `Donchian` | S3 | dependent: `Max`, `Min` | Group | high, low | window: Bars(20) | upperband, middleband, lowerband |
| `DX` | `DX` | S3 | new state (`DMKernel`) | plain | high, low, close | period=14, unstable=0 | (one column) |
| `KC` | `KeltnerChannels` | S3 | new state | plain | high, low, close | period=20, atrperiod=10, nbdev=2, unstable=0 | upperband, middleband, lowerband |
| `MASSI` | `MassIndex` | S3 | new state | plain | high, low | fastperiod=9, slowperiod=25, unstable=0 | (one column) |
| `MINUS_DI` | `MinusDI` | S3 | new state (`DMKernel`) | plain | high, low, close | period=14, unstable=0 | (one column) |
| `MINUS_DM` | `MinusDM` | S3 | new state (`DMKernel`) | plain | high, low | period=14, unstable=0 | (one column) |
| `NATR` | `NATR` | S3 | new state (`ATRKernel`) | plain | high, low, close | period=14, unstable=0 | (one column) |
| `PLUS_DI` | `PlusDI` | S3 | new state (`DMKernel`) | plain | high, low, close | period=14, unstable=0 | (one column) |
| `PLUS_DM` | `PlusDM` | S3 | new state (`DMKernel`) | plain | high, low | period=14, unstable=0 | (one column) |
| `RVI` | `RVI` | S3 | new state (`Std` window, two `WilderKernel`s) | plain | real | period=14, stddevperiod=10, unstable=0 | (one column) |
| `SAR` | `SAR` | S3 | new state | plain | high, low | acceleration=0.02, maximum=0.2 | (one column) |
| `SAREXT` | `SARExt` | S3 | new state (shared with `SAR`) | plain | high, low | startvalue=0, offsetonreverse=0, accelerationinitlong=0.02, accelerationlong=0.02, accelerationmaxlong=0.2, accelerationinitshort=0.02, accelerationshort=0.02, accelerationmaxshort=0.2 | (one column) |
| `STDDEV` | `StdDev` | S3 | dependent: `Std(corrected=false)` | Group | real | window: Bars(5), nbdev=1 | (one column) |
| `SUPERTREND` | `SuperTrend` | S3 | new state (`ATRKernel`) | plain | high, low, close | period=10, multiplier=3.0, unstable=0 | supertrend, trend (`Int`) |
| `TRANGE` | `TRange` | S3 | dependent: `Last`, `First` | Group | high, low, close | window: Bars(2) (fixed) | (one column) |
| `VAR` | `Variance(:x; corrected=false)` | S3 | CausalFrames only: `Variance(corrected=false)` | Group | real | window: Bars(5) (TA-Lib ignores nbdev) | (one column) |
| `AD` | `AD` | S4 | dependent (upstream): row-term `Sum` (no window) | Group | high, low, close, volume | no window (`addsummarycolumns`) | (one column) |
| `ADOSC` | `ADOSC` | S4 | new state (A/D `Sum`, two first-value-seeded `EMAKernel`s) | plain | high, low, close, volume | fastperiod=3, slowperiod=10, unstable=0 | (one column) |
| `BETA` | `Beta` | S4 | new state (returns need the previous bar; `Covariance`, `Variance` under `barwindow`) | plain | real0, real1 | period=5 | (one column) |
| `CMF` | `CMF` | S4 | dependent (upstream): row-term `Sum` (shared with `AD`), `Sum` | Group | high, low, close, volume | window: Bars(20) | (one column) |
| `CORREL` | `Correlation(:a, :b)` | S4 | CausalFrames only: `Correlation` | Group | real0, real1 | window: Bars(30) | (one column) |
| `EFI` | `EFI` | S4 | new state (`EMAKernel` of the force) | plain | close, volume | period=13, unstable=0 | (one column) |
| `LINEARREG` | `LinearReg` | S4 | dependent (upstream): `AgeWeightedSum`, `Sum`, `Count`; with `index`, `Covariance(corrected=false)`, `Sum`, `Count` | Group | real | window: Bars(14) | (one column) |
| `LINEARREG_ANGLE` | `LinearRegAngle` | S4 | dependent (upstream): `AgeWeightedSum`, `Sum`, `Count`; with `index`, `Covariance(corrected=false)`, `Sum`, `Count` | Group | real | window: Bars(14) | (one column) |
| `LINEARREG_INTERCEPT` | `LinearRegIntercept` | S4 | dependent (upstream): `AgeWeightedSum`, `Sum`, `Count`; with `index`, `Covariance(corrected=false)`, `Sum`, `Count` | Group | real | window: Bars(14) | (one column) |
| `LINEARREG_SLOPE` | `LinearRegSlope` | S4 | dependent (upstream): `AgeWeightedSum`, `Sum`, `Count`; with `index`, `Covariance(corrected=false)`, `Sum`, `Count` | Group | real | window: Bars(14) | (one column) |
| `MARKETFI` | `MarketFI` | S4 | dependent: `Last` | Group | high, low, volume | any window (bar-local) | (one column) |
| `NVI` | `NVI` | S4 | new state | plain | close, volume | — | (one column) |
| `OBV` | `OBV` | S4 | new state (previous close, a `Sum`) | plain | real, volume | — | (one column) |
| `PERCENTILE` | `Quantile(:x, 0.5; interpolation=:nearestrank)` | S4 | CausalFrames only: `Quantile(percentile / 100; interpolation=:nearestrank)` | Group | real | window: Bars(100), percentile=50 | (one column) |
| `PERCENTRANK` | `PercentRank100` | S4 | dependent (upstream): `PercentRank` | Group | real | window: Bars(101) (period + 1) | (one column) |
| `PVI` | `PVI` | S4 | new state | plain | close, volume | — | (one column) |
| `PVO` | `PVO` | S4 | new state (`PPO`'s, over the volume) | plain | volume | fastperiod=12, slowperiod=26, matype=:ema, unstable=0 | (one column) |
| `PVT` | `PVT` | S4 | new state (previous close, a `Sum`) | plain | close, volume | — | (one column) |
| `RVOL` | `RVOL` | S4 | dependent: `Count`, `Sum`, `Last` over n+1 bars | Group | volume | window: Bars(21) (period + 1) | (one column) |
| `TSF` | `TSF` | S4 | dependent (upstream): `AgeWeightedSum`, `Sum`, `Count`; with `index`, `Covariance(corrected=false)`, `Sum`, `Count` | Group | real | window: Bars(14) | (one column) |
| `VWAP` | `VWAP` | S4 | dependent (upstream): row-term `Sum`, `Sum` (no window) | Group | high, low, close, volume | no window (`addsummarycolumns`) | (one column) |
| `AC` | `AC` | S5 | new state (three `Mean` windows) | plain | high, low | fastperiod=5, slowperiod=34, signalperiod=5 | (one column) |
| `AO` | `AO` | S5 | new state (two `Mean` windows) | plain | high, low | fastperiod=5, slowperiod=34 | (one column) |
| `CMOU` | `CMOU` | S5 | new state (previous bar; `Sum` windows) | plain | real | period=14 | (one column) |
| `COPPOCK` | `Coppock` | S5 | new state (`First` windows, `WMAKernel`) | plain | real | wmaperiod=10, roc1period=11, roc2period=14 | (one column) |
| `DPO` | `DPO` | S5 | new state (`Mean` and `First` windows) | plain | real | period=20 | (one column) |
| `ER` | `ER` | S5 | new state (`ERKernel`, shared with `KAMA`) | plain | real | period=10 | (one column) |
| `ERI` | `ERI` | S5 | new state (`EMAKernel`) | plain | high, low, close | period=13, unstable=0 | bullpower, bearpower |
| `FOSC` | `FOSC` | S5 | dependent (upstream): `AgeWeightedSum`, `Sum`, `Count`, `Last` | Group | real | window: Bars(6) (period + 1) | (one column) |
| `FRACTAL` | `Fractal` | S5 | new state (`Max`, `Min` and `First` windows) | plain | high, low | leftbars=2, rightbars=2 | swinghigh, swinglow (`Int`) |
| `HA` | `HeikinAshi` | S5 | new state | plain | open, high, low, close | unstable=0 | haopen, hahigh, halow, haclose |
| `IMI` | `IMI` | S5 | dependent (upstream): row-term `Sum`s | Group | open, close | window: Bars(14) | (one column) |
| `KDJ` | `KDJ` | S5 | new state (`Stoch`'s) | plain | high, low, close | fastkperiod=9, slowkperiod=3, slowkmatype=:rma, slowdperiod=3, slowdmatype=:rma, unstable=0 | k, d, j |
| `QSTICK` | `QStick` | S5 | dependent (upstream): row-term `Mean` | Group | open, close | window: Bars(10) | (one column) |
| `SMI` | `SMI` | S5 | new state (`Max`/`Min` window, chained `EMAKernel`s) | plain | high, low, close | period=13, fastperiod=2, slowperiod=25, signalperiod=9, unstable=0 | smi, smisignal |
| `TSI` | `TSI` | S5 | new state (previous bar, chained `EMAKernel`s) | plain | real | firstperiod=25, secondperiod=13, unstable=0 | (one column) |
| `VHF` | `VHF` | S5 | new state (previous bar; `Max`, `Min`, `Sum` windows) | plain | real | period=28 | (one column) |
| `VORTEX` | `Vortex` | S5 | new state (previous bar; `Sum` windows) | plain | high, low, close | period=14 | plusvi, minusvi |
| `WAD` | `WAD` | S5 | new state (previous close, a `Sum`) | plain | high, low, close | — | (one column) |
| `HT_DCPERIOD` | `HTDCPeriod` | S6 | new state (`HilbertKernel`) | plain | real | unstable=0 | (one column) |
| `HT_DCPHASE` | `HTDCPhase` | S6 | new state (`HilbertKernel`) | plain | real | unstable=0 | (one column) |
| `HT_PHASOR` | `HTPhasor` | S6 | new state (`HilbertKernel`) | plain | real | unstable=0 | inphase, quadrature |
| `HT_SINE` | `HTSine` | S6 | new state (`HilbertKernel`) | plain | real | unstable=0 | sine, leadsine |
| `HT_TRENDLINE` | `HTTrendline` | S6 | new state (`HilbertKernel`) | plain | real | unstable=0 | (one column) |
| `HT_TRENDMODE` | `HTTrendMode` | S6 | new state (`HilbertKernel`) | plain | real | unstable=0 | (one column, `Int`) |
| `MAMA` | `MAMA` | S6 | new state (`MAMAKernel`) | plain | real | fastlimit=0.5, slowlimit=0.05, unstable=0 | mama, fama |
| `CDL2CROWS` | `Candles.TwoCrows` | S7 | new state (`CandleKernel`) | plain | open, high, low, close | settings=CandleSettings() | (one column, `Int`) |
| `CDL3BLACKCROWS` | `Candles.ThreeBlackCrows` | S7 | new state (`CandleKernel`) | plain | open, high, low, close | settings=CandleSettings() | (one column, `Int`) |
| `CDL3INSIDE` | `Candles.ThreeInside` | S7 | new state (`CandleKernel`) | plain | open, high, low, close | settings=CandleSettings() | (one column, `Int`) |
| `CDL3LINESTRIKE` | `Candles.ThreeLineStrike` | S7 | new state (`CandleKernel`) | plain | open, high, low, close | settings=CandleSettings() | (one column, `Int`) |
| `CDL3OUTSIDE` | `Candles.ThreeOutside` | S7 | new state (`CandleKernel`) | plain | open, high, low, close | settings=CandleSettings() | (one column, `Int`) |
| `CDL3STARSINSOUTH` | `Candles.ThreeStarsInTheSouth` | S7 | new state (`CandleKernel`) | plain | open, high, low, close | settings=CandleSettings() | (one column, `Int`) |
| `CDL3WHITESOLDIERS` | `Candles.ThreeWhiteSoldiers` | S7 | new state (`CandleKernel`) | plain | open, high, low, close | settings=CandleSettings() | (one column, `Int`) |
| `CDLABANDONEDBABY` | `Candles.AbandonedBaby` | S7 | new state (`CandleKernel`) | plain | open, high, low, close | penetration=0.3, settings=CandleSettings() | (one column, `Int`) |
| `CDLADVANCEBLOCK` | `Candles.AdvanceBlock` | S7 | new state (`CandleKernel`) | plain | open, high, low, close | settings=CandleSettings() | (one column, `Int`) |
| `CDLBELTHOLD` | `Candles.BeltHold` | S7 | new state (`CandleKernel`) | plain | open, high, low, close | settings=CandleSettings() | (one column, `Int`) |
| `CDLBREAKAWAY` | `Candles.Breakaway` | S7 | new state (`CandleKernel`) | plain | open, high, low, close | settings=CandleSettings() | (one column, `Int`) |
| `CDLCLOSINGMARUBOZU` | `Candles.ClosingMarubozu` | S7 | new state (`CandleKernel`) | plain | open, high, low, close | settings=CandleSettings() | (one column, `Int`) |
| `CDLCONCEALBABYSWALL` | `Candles.ConcealingBabySwallow` | S7 | new state (`CandleKernel`) | plain | open, high, low, close | settings=CandleSettings() | (one column, `Int`) |
| `CDLCOUNTERATTACK` | `Candles.Counterattack` | S7 | new state (`CandleKernel`) | plain | open, high, low, close | settings=CandleSettings() | (one column, `Int`) |
| `CDLDARKCLOUDCOVER` | `Candles.DarkCloudCover` | S7 | new state (`CandleKernel`) | plain | open, high, low, close | penetration=0.5, settings=CandleSettings() | (one column, `Int`) |
| `CDLDOJI` | `Candles.Doji` | S7 | new state (`CandleKernel`) | plain | open, high, low, close | settings=CandleSettings() | (one column, `Int`) |
| `CDLDOJISTAR` | `Candles.DojiStar` | S7 | new state (`CandleKernel`) | plain | open, high, low, close | settings=CandleSettings() | (one column, `Int`) |
| `CDLDRAGONFLYDOJI` | `Candles.DragonflyDoji` | S7 | new state (`CandleKernel`) | plain | open, high, low, close | settings=CandleSettings() | (one column, `Int`) |
| `CDLENGULFING` | `Candles.Engulfing` | S7 | new state (`CandleKernel`) | plain | open, high, low, close | settings=CandleSettings() | (one column, `Int`) |
| `CDLEVENINGDOJISTAR` | `Candles.EveningDojiStar` | S7 | new state (`CandleKernel`) | plain | open, high, low, close | penetration=0.3, settings=CandleSettings() | (one column, `Int`) |
| `CDLEVENINGSTAR` | `Candles.EveningStar` | S7 | new state (`CandleKernel`) | plain | open, high, low, close | penetration=0.3, settings=CandleSettings() | (one column, `Int`) |
| `CDLGAPSIDESIDEWHITE` | `Candles.GapSideSideWhite` | S7 | new state (`CandleKernel`) | plain | open, high, low, close | settings=CandleSettings() | (one column, `Int`) |
| `CDLGRAVESTONEDOJI` | `Candles.GravestoneDoji` | S7 | new state (`CandleKernel`) | plain | open, high, low, close | settings=CandleSettings() | (one column, `Int`) |
| `CDLHAMMER` | `Candles.Hammer` | S7 | new state (`CandleKernel`) | plain | open, high, low, close | settings=CandleSettings() | (one column, `Int`) |
| `CDLHANGINGMAN` | `Candles.HangingMan` | S7 | new state (`CandleKernel`) | plain | open, high, low, close | settings=CandleSettings() | (one column, `Int`) |
| `CDLHARAMI` | `Candles.Harami` | S7 | new state (`CandleKernel`) | plain | open, high, low, close | settings=CandleSettings() | (one column, `Int`) |
| `CDLHARAMICROSS` | `Candles.HaramiCross` | S7 | new state (`CandleKernel`) | plain | open, high, low, close | settings=CandleSettings() | (one column, `Int`) |
| `CDLHIGHWAVE` | `Candles.HighWave` | S7 | new state (`CandleKernel`) | plain | open, high, low, close | settings=CandleSettings() | (one column, `Int`) |
| `CDLHIKKAKE` | `Candles.Hikkake` | S7 | new state (`CandleKernel`) | plain | open, high, low, close | settings=CandleSettings() | (one column, `Int`) |
| `CDLHIKKAKEMOD` | `Candles.HikkakeMod` | S7 | new state (`CandleKernel`) | plain | open, high, low, close | settings=CandleSettings() | (one column, `Int`) |
| `CDLHOMINGPIGEON` | `Candles.HomingPigeon` | S7 | new state (`CandleKernel`) | plain | open, high, low, close | settings=CandleSettings() | (one column, `Int`) |
| `CDLIDENTICAL3CROWS` | `Candles.IdenticalThreeCrows` | S7 | new state (`CandleKernel`) | plain | open, high, low, close | settings=CandleSettings() | (one column, `Int`) |
| `CDLINNECK` | `Candles.InNeck` | S7 | new state (`CandleKernel`) | plain | open, high, low, close | settings=CandleSettings() | (one column, `Int`) |
| `CDLINVERTEDHAMMER` | `Candles.InvertedHammer` | S7 | new state (`CandleKernel`) | plain | open, high, low, close | settings=CandleSettings() | (one column, `Int`) |
| `CDLKICKING` | `Candles.Kicking` | S7 | new state (`CandleKernel`) | plain | open, high, low, close | settings=CandleSettings() | (one column, `Int`) |
| `CDLKICKINGBYLENGTH` | `Candles.KickingByLength` | S7 | new state (`CandleKernel`) | plain | open, high, low, close | settings=CandleSettings() | (one column, `Int`) |
| `CDLLADDERBOTTOM` | `Candles.LadderBottom` | S7 | new state (`CandleKernel`) | plain | open, high, low, close | settings=CandleSettings() | (one column, `Int`) |
| `CDLLONGLEGGEDDOJI` | `Candles.LongLeggedDoji` | S7 | new state (`CandleKernel`) | plain | open, high, low, close | settings=CandleSettings() | (one column, `Int`) |
| `CDLLONGLINE` | `Candles.LongLine` | S7 | new state (`CandleKernel`) | plain | open, high, low, close | settings=CandleSettings() | (one column, `Int`) |
| `CDLMARUBOZU` | `Candles.Marubozu` | S7 | new state (`CandleKernel`) | plain | open, high, low, close | settings=CandleSettings() | (one column, `Int`) |
| `CDLMATCHINGLOW` | `Candles.MatchingLow` | S7 | new state (`CandleKernel`) | plain | open, high, low, close | settings=CandleSettings() | (one column, `Int`) |
| `CDLMATHOLD` | `Candles.MatHold` | S7 | new state (`CandleKernel`) | plain | open, high, low, close | penetration=0.5, settings=CandleSettings() | (one column, `Int`) |
| `CDLMORNINGDOJISTAR` | `Candles.MorningDojiStar` | S7 | new state (`CandleKernel`) | plain | open, high, low, close | penetration=0.3, settings=CandleSettings() | (one column, `Int`) |
| `CDLMORNINGSTAR` | `Candles.MorningStar` | S7 | new state (`CandleKernel`) | plain | open, high, low, close | penetration=0.3, settings=CandleSettings() | (one column, `Int`) |
| `CDLONNECK` | `Candles.OnNeck` | S7 | new state (`CandleKernel`) | plain | open, high, low, close | settings=CandleSettings() | (one column, `Int`) |
| `CDLPIERCING` | `Candles.Piercing` | S7 | new state (`CandleKernel`) | plain | open, high, low, close | settings=CandleSettings() | (one column, `Int`) |
| `CDLRICKSHAWMAN` | `Candles.RickshawMan` | S7 | new state (`CandleKernel`) | plain | open, high, low, close | settings=CandleSettings() | (one column, `Int`) |
| `CDLRISEFALL3METHODS` | `Candles.RiseFallThreeMethods` | S7 | new state (`CandleKernel`) | plain | open, high, low, close | settings=CandleSettings() | (one column, `Int`) |
| `CDLSEPARATINGLINES` | `Candles.SeparatingLines` | S7 | new state (`CandleKernel`) | plain | open, high, low, close | settings=CandleSettings() | (one column, `Int`) |
| `CDLSHOOTINGSTAR` | `Candles.ShootingStar` | S7 | new state (`CandleKernel`) | plain | open, high, low, close | settings=CandleSettings() | (one column, `Int`) |
| `CDLSHORTLINE` | `Candles.ShortLine` | S7 | new state (`CandleKernel`) | plain | open, high, low, close | settings=CandleSettings() | (one column, `Int`) |
| `CDLSPINNINGTOP` | `Candles.SpinningTop` | S7 | new state (`CandleKernel`) | plain | open, high, low, close | settings=CandleSettings() | (one column, `Int`) |
| `CDLSTALLEDPATTERN` | `Candles.StalledPattern` | S7 | new state (`CandleKernel`) | plain | open, high, low, close | settings=CandleSettings() | (one column, `Int`) |
| `CDLSTICKSANDWICH` | `Candles.StickSandwich` | S7 | new state (`CandleKernel`) | plain | open, high, low, close | settings=CandleSettings() | (one column, `Int`) |
| `CDLTAKURI` | `Candles.Takuri` | S7 | new state (`CandleKernel`) | plain | open, high, low, close | settings=CandleSettings() | (one column, `Int`) |
| `CDLTASUKIGAP` | `Candles.TasukiGap` | S7 | new state (`CandleKernel`) | plain | open, high, low, close | settings=CandleSettings() | (one column, `Int`) |
| `CDLTHRUSTING` | `Candles.Thrusting` | S7 | new state (`CandleKernel`) | plain | open, high, low, close | settings=CandleSettings() | (one column, `Int`) |
| `CDLTRISTAR` | `Candles.Tristar` | S7 | new state (`CandleKernel`) | plain | open, high, low, close | settings=CandleSettings() | (one column, `Int`) |
| `CDLUNIQUE3RIVER` | `Candles.UniqueThreeRiver` | S7 | new state (`CandleKernel`) | plain | open, high, low, close | settings=CandleSettings() | (one column, `Int`) |
| `CDLUPSIDEGAP2CROWS` | `Candles.UpsideGapTwoCrows` | S7 | new state (`CandleKernel`) | plain | open, high, low, close | settings=CandleSettings() | (one column, `Int`) |
| `CDLXSIDEGAP3METHODS` | `Candles.XSideGapThreeMethods` | S7 | new state (`CandleKernel`) | plain | open, high, low, close | settings=CandleSettings() | (one column, `Int`) |
| `MEDIAN` | `Median(:x)` | S11 | CausalFrames only: `Median` | Group | real | window: Bars(30) | (one column) |
| `KURTOSIS` | `Kurtosis(:x)` | S11 | CausalFrames only: `Kurtosis` (G2; NaN when flat, as TA-Lib) | Group | real | window: Bars(30) | (one column) |
| `CG` | `CG` | S11 | dependent (upstream): `AgeWeightedSum`, `Sum`, `Count` | Group | real | window: Bars(10) | (one column) |
| `CTI` | `CTI` | S11 | dependent (upstream): `AgeWeightedSum`, `Sum`, `Count`, `Variance(corrected=false)`; with `index`, `Correlation`, `Variance(corrected=false)` | Group | real | window: Bars(20) | (one column) |
| `BBW` | `BBW` | S11 | dependent: `Mean`, `Std` (no `matype`); new state with `matype` | Group / plain | real | window: Bars(20), nbdevup=2, nbdevdn=2; with `matype`: period=20, unstable=0 | (one column) |
| `PERCENTB` | `PercentB` | S11 | dependent: `Mean`, `Std`, `Last` (no `matype`); new state with `matype` | Group / plain | real | window: Bars(20), nbdevup=2, nbdevdn=2; with `matype`: period=20, unstable=0 | (one column) |
| `ALMA` | `ALMA` | S11 | new state (`ALMAKernel`, Gaussian weights over `WindowValues`) | plain | real | period=9, sigma=6, offset=0.85 | (one column) |
| `VIDYA` | `VIDYA` | S11 | new state (`VIDYAKernel` over `CMOUKernel`) | plain | real | period=12, cmoperiod=9, unstable=0 | (one column) |
| `MCGD` | `McGinley` | S11 | new state | plain | real | period=14, unstable=0 | (one column) |
| `FRAMA` | `FRAMA` | S11 | new state (`Max`/`Min` and `First` windows) | plain | high, low | period=16 (even), unstable=0 | (one column) |
| `ICHIMOKU` | `Ichimoku` | S11 | new state (three `Max`/`Min` windows) | plain | high, low | tenkanperiod=9, kijunperiod=26, senkoubperiod=52 | tenkansen, kijunsen, senkouspana, senkouspanb |
| `IBS` | `IBS` | S12 | dependent: `Last` | Group | high, low, close | any window (bar-local) | (one column) |
| `CHOP` | `CHOP` | S12 | new state (true range; `Sum`, `Max`, `Min` windows) | plain | high, low, close | period=14 | (one column) |
| `CHOPTR` | `CHOPTR` | S12 | new state (as CHOP, the box over true highs and lows) | plain | high, low, close | period=14 | (one column) |
| `CRSI` | `ConnorsRSI` | S12 | new state (two `GainLossKernel`s, streak, `PercentRank` window) | plain | real | period=3, streakperiod=2, rankperiod=100, unstable=0 | (one column) |
| `DOSC` | `DOSC` | S12 | new state (RSI → EMA → EMA − SMA) | plain | real | period=14, firstperiod=5, secondperiod=3, signalperiod=9, unstable=0 | (one column) |
| `FISHER` | `FisherTransform` | S12 | new state (`Max`/`Min` window of the midpoint) | plain | high, low | period=10, unstable=0 | fisher, trigger |
| `KST` | `KST` | S12 | new state (four `First` lags and `MAKernel{:sma}`s, signal) | plain | real | roc1..4period=10,15,20,30, sma1..4period=10,10,10,15, signalperiod=9 | kst, signal |
| `KSTEXT` | `KSTExt` | S12 | new state (KST's, with `matype`s) | plain | real | as KST (ma1..4period), rocmatype=:sma, signalmatype=:sma, unstable=0 | kst, signal |
| `PSO` | `PSO` | S12 | new state (%K over `Max`/`Min`, two `EMAKernel`s) | plain | high, low, close | fastkperiod=8, emaperiod=5, unstable=0 | (one column) |
| `STC` | `STC` | S12 | new state (`MACDLineKernel`, two `Max`/`Min` windows) | plain | real | fastperiod=23, slowperiod=50, cycleperiod=10, unstable=0 | (one column) |
| `WAVETREND` | `WaveTrend` | S12 | new state (three `EMAKernel`s, `SMAKernel`) | plain | high, low, close | channelperiod=10, averageperiod=21, signalperiod=4, unstable=0 | wt1, wt2 |
| `SQZMOM` | `SqueezeMomentum` | S12 | new state (`Mean`/`Std`, `Mean`, `Max`/`Min` windows, `LinearReg` window) | plain | high, low, close | bbperiod=20, nbdev=2, kcperiod=20, factorwide=2, factornormal=1.5, factornarrow=1 | momentum, squeeze (`Int`) |
| `ROGERSSATCHELL` | `RogersSatchell` | S13 | dependent (upstream): `Mean` of a row term | Group | open, high, low, close | window: Bars(10); annualization=252 | (one column) |
| `SI` | `SwingIndex` | S13 | dependent: `First`, `Last` | Group | open, high, low, close | window: Bars(2) (fixed); limitmove=3 | (one column) |
| `ASI` | `ASI` | S13 | new state (running total of SI) | plain | open, high, low, close | limitmove=3 | (one column) |
| `RVIR` | `RVIR` | S13 | new state (two RVI kernels, on the high and the low) | plain | high, low | period=14, stddevperiod=10, unstable=0 | (one column) |
| `CKSP` | `ChandeKrollStop` | S13 | new state (`ATRKernel`, two levels of `Max`/`Min` windows) | plain | high, low, close | period=10, multiplier=1, stopperiod=9, unstable=0 | highstop, lowstop |
| `EMV` | `EMV` | S13 | new state (previous midpoint, `SMAKernel`) | plain | high, low, volume | period=14, volumedivisor=10000 | (one column) |
| `KVO` | `KVO` | S13 | new state (trend, cumulative range, three `EMAKernel`s) | plain | high, low, close, volume | fastperiod=34, slowperiod=55, signalperiod=13, unstable=0 | kvo, signal |
| `ZIGZAG` | `ZigZag` | S13 | new state | plain | high, low | sensitivity=5, mintrendlength=1 | zigzag, trend (`Int`), pivottime (the time type) |
