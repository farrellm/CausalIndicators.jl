# TA-Lib regression tests

`tables/*.toml` are extracted from TA-Lib 0.8.3 (commit `62021c1`)
`src/tools/ta_regtest/ta_test_func/test_*.c` by `gen/extract_talib_tests.jl`;
`../data/*.csv` by `gen/extract_talib_data.jl`; `../golden/*.csv.gz` by
`gen/golden/generate.jl`; `candles/mcdc.txt.gz` by `gen/candles/capture.jl`.
See the repository README for regenerating them, and DESIGN.md "Testing" for
how they are used. Like `../data` and `../golden`, they are derived from
TA-Lib and distributed under its BSD 3-Clause license; see
[THIRD_PARTY_NOTICES.md](../../THIRD_PARTY_NOTICES.md).

## Hand-ported tests

Checks that are code rather than file-scope tables are ported by hand, in the
stage that implements the function. Each entry is ticked when its port lands.

These files have no file-scope tables at all:

- [x] `test_beta.c`, in part: a two-pass oracle over TA_SREF at periods 1, 2,
      5 and 20, a series against itself, the flat index (flat and varying
      other series), the zero previous price and price-scale invariance (S4).
      The Wilkinson, NIST Norris and outlier-transit legs are in
      `test/reference.jl`, Wilkinson BIG and LITTLE (W.IV.B) among them.
- [x] `test_cmou.c`: the Tulip/pandas oracle at 1e-12, the all-up, all-down,
      flat and hand-computed windows, and the empty window over the spiked
      LCG corpus (`lcgsym`), exactly 0 at all 18,096 flat bars (S5)
- [x] `test_correl.c`, in part: a two-pass oracle, the [−1, 1] range,
      self-correlation, affine invariance with the sign of the scale, and the
      flat window, which gives `NaN` where TA-Lib gives 0 (DESIGN.md,
      "Testing") (S4). The pandas, NIST Norris, exact-identity, range and
      small-scale legs are in `test/reference.jl`.
- [x] `test_linearreg.c`, in part: a direct least-squares fit of every window,
      the internal consistency of the five outputs, the affine identity, the
      constant window, an exact line and the large print leaving no residue
      (S4), in both forms (the bar's age, and `index = :count`). An offset leg
      (spread 1e-7 of the level) holds the `index` slope to 1e-15 against a
      BigFloat fit (CausalFrames.jl#157). The Wilkinson, ladder and NIST NumAcc legs are in
      `test/reference.jl`, to the C test's error model. The reseed legs test
      TA-Lib's running sums, which CausalFrames' compensated sums replace.
- [x] `test_mavp.c`: the per-bar oracle (MAVP equals `MA(p)` started at
      MAVP's first output) for every MA type, with and without an unstable
      period, and the min/max/NaN clamping (S1). The in-place and truncation
      legs have no counterpart in a stream.
- [x] `test_reference.c`, with `ta_test_reference.c` and its goldens, extracted
      to `tables/ta_test_reference.toml`. `test/reference.jl` referees with an
      exact oracle (`Rational{BigInt}` sums, rounded once) in place of TA-Lib's
      double-double one. It checks every golden against that oracle at 1e-15 (all
      726, counted), the Norris certificate, NumAcc1–4 and the three generators'
      pins. The legs of the files below that wait on this battery are there too.
- [x] `test_wma.c`: W2 (drift does not grow down an 8000-bar series) and W3
      (a 1000× print does not contaminate later windows), against an exact
      per-window WMA (S1). W1, Wilkinson and the ladder against the goldens, is
      in `test/reference.jl`.

These files have checks outside their extracted tables:

- [x] `test_candlestick.c` (S7). The `cdlGlobalsMatrix` settings rows are
      oracled by goldens: every CDL* golden also runs at rows 1–4 on both
      datasets (`cdlrow=r`), since the C test only compares languages with
      each other there. The MC/DC pattern builders (`pb_*`, the Hikkake and
      marquee predicate gates) are not ported. Instead `gen/candles/capture.c`
      links the C test with every `TA_CDL*` entry point wrapped and records
      each builder call's bars and TA-Lib's answers in
      `candles/mcdc.txt.gz`, which `test/candles.jl` replays exactly. Its
      `tableTest` rows (bar 0 alone, no output) are checked too. Not ported:
      `doRangeTest`, the per-setting coverage sweep and the server legs, which
      have no stream counterpart.
- [x] `test_period_boundary.c`. Its abstract sweep (`testMinBoundarySweep`)
      is part of the goldens: `gen/golden/generate.jl` derives each function's
      boundary grid from TA-Lib's metadata, so every in-range value is checked
      bar by bar, and `checkgoldens` requires an `ArgumentError` for each set
      TA-Lib rejects. The exceptions are the periods a structured indicator
      takes as its `Bars` window (`accepts = WINDOW`), and TA_MAType_DISABLED
      and TA_MAType_DEFAULT, which have no `matype`. `test/boundary.jl` ports
      the rest: the period-1 lookbacks, every moving average copying its input
      at period 1 on the reference and both hostile series, the MACD family at
      signal period 1 (with the hostile grid), the period-1 pins and the
      LINEARREG ramp at period 1025, VWMA's period-1 copy among them. CORREL(1)
      gives `NaN` where TA-Lib gives 0, as for every flat window. The in-place,
      `doRangeTest` and stream-surface legs have no counterpart in a fold.
- [x] `test_rolling_extremum.c`: the block-scan oracle for MIN, MAX, MINMAX,
      MIDPOINT, MIDPRICE and WILLR, ported as a naive window scan over periods
      straddling the block edges (S1; WILLR in S2).
- [x] `test_mfi.c`: the Tulip/pandas-ta oracle at 2e-12 with natural and
      2^-60 volume, the bit-exact power-of-two volume-scale invariance, the
      [0, 100] range over periods 2–60, and the exact-zero empty window
      (flat and halted shapes, 24 phases) (S2).
- [x] `test_po.c`: APO and PPO default to EMA (S2).
- [x] `test_zlema.c`: the pandas and Tulip oracles at 1e-12, period 1 and the
      inherited EMA unstable period (S1). Its arrays use anonymous structs,
      which the extractor does not read, so the values are copied into
      `test/overlap.jl`.
- [x] `test_cumsum.c`: the C40 golden and the (3, 7) slice (S1)
- [x] `test_adx.c`, `test_trange.c`, `test_sar.c`, `test_bbands.c`,
      `test_avgdev.c`: their tables (S3). Not ported: in-place aliasing,
      `checkDataSame` and the `doRangeTest` sub-range sweeps, which a stream
      has no counterpart for. test_bbands.c's legs built on
      `ta_test_reference.c` data (NumAcc, pandas, ladder, tick ladder) are in
      `test/reference.jl`.
- [x] `test_bbands.c` MAMA alignment (#99): at periods 20, 33, 34, 40, 50 and
      100 the bands start at `max(32, period − 1)` and the middle band is
      `MA(:mama)` (S6). The `startIdx` cases re-anchor TA-Lib's MAMA, which a
      stream has no counterpart for.
- [x] `test_stddev.c`: its table, STDDEV and VAR non-negativity, shift
      invariance, the exactly constant window, scale invariance at periods 2,
      10 and 25, and the flat tail. The flat tail is held to var.c's relative floor rather than exact
      0 (DESIGN.md, "Testing"). The legs run on the C test's own LCG data
      (`lcgsym`) (S3). The `ta_test_reference.c` legs (pandas, the two-pass
      oracle, NIST StRD, the small-scale ladder) are in `test/reference.jl`.
- [x] `test_kc.c`: the gData and TA_SREF shapes and ta4j oracles, the
      composition (middle = EMA of the typical price from the first output,
      bands = middle ± nbdev·ATR) and nbdev 0 (S3)
- [x] `test_supertrend.c`: the shapes and ta4j oracles, the complete flip
      lists, the seed band and trend, the seed-upper construction, and the
      multiplier-0 and flat edges (S3)
- [x] `test_donchian.c`: the pandas and ta4j goldens bitwise, the identity
      with Max/Min/MidPrice, the flat series and period = length (S3)
- [x] `test_adr.c`: the kand vector, the TA_SREF oracle, period 1, a flat
      series giving +0.0 and `high < low` (S3)
- [x] `test_cvi.c`: the pandas/Tulip oracle, the n = 3 decay edge and the
      all-flat zero (S3)
- [x] `test_massi.c`: the pandas/Tulip/trading-signals oracle, the flat and
      constant-range edges (exactly `slowperiod`) and 2^-100 scale
      invariance (S3)
- [x] `test_rvi.c`: the trading-signals oracle, pandas-ta's converged tail,
      the period-1 tie counts and the flat 50 (S3)
- [x] `test_rma.c`: ATR equals RMA of TRange bit for bit, periods 1 to 100 (S3)
- [x] `test_period_boundary.c`, S3 part: ATR(1) and NATR(1) are TRange, and
      ±DI(1) is DM/TR without the factor 100. The abstract sweep is not ported.
- [x] `test_quote_unit.c`, S3 part: the 2^-60 oracles for NATR, ADX, ADXR,
      DX, ±DI and ACCBANDS, and the [0, 100] range of the DI family. The
      power-of-two invariance leg is not ported.

- [x] `test_per_hlcv.c`, `test_per_hl.c`, `test_per_cv.c`: the AD, ADOSC,
      BETA, CORREL, NVI, PVI and PVT rows, the PVT oracle at 1e-12 and the
      zero-previous-close and overflow edges (S4)
- [x] `test_cmf.c`: the shapes and range, the oracle at 1e-13, TA-Lib's own
      pinned output at 1e-15 (it pins it bitwise), and the zero-volume, flat,
      malformed, close-at-high/low/middle, full-window and short-input edges
      (S4)
- [x] `test_marketfi.c`: the pins at 1e-12 and the zero-volume bar (S4)
- [x] `test_percentile.c`: the oracle bit for bit, the textbook example, the
      exact integer rank against sorted windows and the 0/100 extremes (S4)
- [x] `test_percentrank.c`: the oracle bit for bit, the count map and the
      strict tie rule (S4)
- [x] `test_rvol.c`: the oracle at 1e-13 and the dead window (S4)
- [x] `test_vwap.c`: both shapes' oracle and pinned values at 1e-14 relative,
      the leading zero volume, the zero-volume and non-finite bars, and the
      session reset by key (S4)

- [x] `test_dpo.c`: the Tulip/pandas oracle at 1e-12, the Tulip and Achelis
      book vectors, both arms of the lookback and the constants of a line (S5)
- [x] `test_fosc.c`: the Achelis and Tulip book vectors, the Tulip and
      trading-signals oracles at 1e-10, FOSC as TSF one bar earlier, and the
      zero close (S5)
- [x] `test_vhf.c`: the oracle at 1e-12, the book vectors, a direct scan of
      every window with the [0, 1] bound, and the flat 0 (S5)
- [x] `test_eri.c`: the pins at 1e-12, the shared EMA, the period-1 copy on
      the non-Sterbenz pair, and the unstable grid (S5)
- [x] `test_vortex.c`: the pins at 1e-12, TRange and the movements through
      window sums at every grid period, and the halt after a spread bar (S5)
- [x] `test_tsi.c`: the oracle and the trading-signals tail at 1e-12, the
      unstable grid's lookback, and the flat 0 (S5)
- [x] `test_imi.c`: its table, and the flat (50), all-up and all-down windows
      (S5)
- [x] `test_kdj.c`: the Tulip (RMA) and trading-signals (SMA) oracles at
      2e-12, and the delegation to Stoch with J = 3K − 2D over the grid and
      three MA types (S5)
- [x] `test_fractal.c`: the corpus and synthetic flag lists in full, the bars
      where both fire, and the flat and monotone shapes (S5)
- [x] `test_ha.c`: both oracles exactly, the signed zeros' sign bits and the
      unstable period (S5)
- [x] `test_composite1.c`, S5 part: AO and AC against SMAs of the median price,
      QStick's book vectors and its SMA of the body (S5)
- [x] `test_composite2.c`, S5 part: Coppock as the WMA of two ROCs, SMI from
      the window's extremes and chained EMAs, and ER as the ratio KAMA adapts
      to (S5)
- [x] `test_quote_unit.c`, S5 part: the 2^-60 CMOU and SMI oracles and their
      [−100, 100] range (S5)
- [x] `test_per_hlc.c` WAD: its table rows and the book and Tulip vectors (S5)
- [x] `test_1in_1out.c`, `test_1in_2out.c` and `test_ma.c`'s MAMA/FAMA rows:
      the tables, on the median price as the C tests feed them (S6)

The legs TA-Lib 0.8.3 added to the files above (S9):

- [x] `test_rsi.c` flat start (#480): RSI exactly 50 and CMO exactly 0 on a
      series that has not moved, exactly 100 or 0 one-sided and held after one
      move, at three periods and two unstable periods
- [x] `test_po.c` dead slow window (#454): PPO and PVO exactly 0 once the
      slow window holds only zero bars after fractional values, under SMA, WMA,
      TRIMA and HMA, and the plain ratio under EMA. The fusion legs (#459)
      prove TA-Lib's one-pass MAs equal its two-call path, which has no
      counterpart.
- [x] `test_cmf.c`, `test_rvol.c`, `test_composite1.c` dead volume window
      (#446): CMF 0, RVOL NaN then Inf, VWMA NaN on a window that goes dead
      after fractional volume, and every later bar equal, bit for bit, to a
      run seeded on the zeros
- [x] `test_minmax.c` index forms (#503): the table rows and a tied series
      against a window scan, newest tie first
- [x] `test_period_boundary.c` signed zeros: the Sterbenz-hostile series'
      -0.0 bars, held by value for every MA at period 1 and by bit for EMA,
      DEMA, TEMA and ZLEMA; EFI(1) and ERI(1) over -0.0 bars; and the MACD
      family's signal=1 line on the subnormal series, bit for bit. That series
      puts no -0.0 on this package's MACD line (its compensated EMAs do not
      round to -0.0 there), so it cannot see the copy keep a sign. `test_eri.c` and
      `test_zlema.c` add their own -0.0 bars at period 1.
- [x] `test_kc.c`: the lookback is the longer of the EMA and ATR paths under
      an unstable period. Its cells with EMA's and ATR's unstable periods set
      apart have no counterpart, since `unstable` is one value.
- [x] `test_percentile.c` wide periods (#435): periods 2 to 2049 at five
      percentiles over seven of its corpora, against the sorted window by value
      (a -0.0 and a +0.0 tie), including the falls onto ±0 ties at the window
      minimum. Corpus 6 targets TA-Lib's merge-sorted first window and is
      left out, since it tests TA-Lib's own structure.
- [x] `test_stddev.c` and `test_correl.c` peg history (#434): VAR, STDDEV and
      CORREL over an EMA settling onto a peg (`ta_test_ref_peg_ema`), against
      the exact oracle, in `test/reference.jl`. `test_rvi.c`'s and
      `test_bbands.c`'s peg legs check TA-Lib's private copies of var.c's step
      against its own STDDEV; RVI and BollingerBands read `Variance` and hold
      no copies, so those have no counterpart.
- [x] `test_per_cv.c`: NVI and PVI rows at 1e-12 relative
- [x] `test_adx.c`: the period-1 rows under an unstable period (table rows)
- [x] `test_candlestick.c` value set: its sweep of every pattern over three
      seeded random series is captured with the builders, and replayed from
      `candles/mcdc.txt.gz`
- Not ported, having no counterpart: the display-shift legs of `test_dpo.c`
  and `test_fractal.c` (#489; the docstrings state the offset), `test_mavp.c`'s
  stream bank (#445), `test_composite2.c`'s FMA EMA reference, `test_eri.c`'s
  single-precision call, `test_percentrank.c`'s 10000 cap (a `Bars` window
  takes any period) and the C stream, server and in-place legs throughout.

The files of the functions TA-Lib 0.8.3 adds, in the stage that implements
them (S11 so far, in `test/additions083.jl`). The C stream (`Open`, `Peek`,
`Update`), server, in-place and `doRangeTest` legs have no counterpart in a
fold and are not listed again:

- [x] `test_median.c`: numpy's goldens at periods 7, 8 and 20 bit for bit, the
      ramp's mid-window value and the constant, MEDIAN as PERCENTILE at odd
      periods and not at even ones. `Median` is CausalFrames', so the large-
      window and stream legs, which test ta_MEDIAN.c's own sorted buffer, are
      not ported.
- [x] `test_kurtosis.c`: the 60-digit goldens over TA_SREF, the benign and
      near-degenerate corpora at 1e-12, Excel's example, the arithmetic
      progression's −6/5, `NaN` on exactly the flat windows after a varied
      lead-in at six levels, and the one-ulp series, against a BigFloat
      oracle. The reseed, regime and starvation legs test ta_KURTOSIS.c's
      running sums, which CausalFrames' `CentralMoments` replaces.
- [x] `test_cg.c`: the edge windows exactly (impulses, flats, zero sums, signed
      zeros, 2^50), the flat 0.1 at periods 10 and 1000, negation, and the
      [−n, −1] range. The limb, integer and locality legs test ta_CG.c's exact
      sums, which CausalFrames' compensated `Sum` and `AgeWeightedSum` stand in
      for.
- [x] `test_cti.c`, in part: the exact goldens over TA_SREF at 1e-12, exact ±1
      on lines, exactly 0 once a window goes flat (three levels, periods 2–60),
      the two-bar sign and the [−1, 1] range. The cancellation corpus (spread
      1e-5 on 100) holds to the C test's 1e-9 with `index = :count` over a
      running `Count()` (CausalFrames.jl#157), and to 1e-8 in the default form,
      whose cross term `AgeWeightedSum − Sum·(n − 1)/2` is two sums rounded at
      price scale. The index form also passes the goldens and the flat legs,
      and lands within 4 eps of ±1 on lines. The reseed and long-series legs
      test ta_CTI.c's shifted running sums.
- [x] `test_bbw.c` and `test_percentb.c`: every golden case over the C tests'
      corpora (TA_SREF, its negation and floor, the LCG tick, 1e8, fine, eps
      and 100,500-bar series, the flats, zero, alternating and step series,
      the sub-ulp series and Bollinger's 20 bars), SMA, EMA, WMA and DEMA,
      `startIdx` and EMA's unstable period, k at ±TA_REAL_MAX: BBW to each
      row's tolerance or bitwise, %B to test_percentb.c's error model measured
      against this package's own deviation and middle band, and the zero-width
      0.5 bitwise. Both are read off BBANDS bit for bit in both forms. The PEG
      series (`ta_test_ref_peg_ema`) is left out.
- [x] `test_alma.c`: its goldens at 1e-14, the SPY vector, Tulip's
      beta/alma.c over the whole grid bit for bit, period 1's signed zeros, the
      corners (in-range outputs, the one-bar kernel exactly), the rejected
      parameters and `MA(:alma)` bit for bit. The 100,000-bar corner is not
      ported.
- [x] `test_vidya.c`: its goldens and tails at 1e-13, ta4j's CMO, LEAN's
      lookback, the composite over CMOU on the whole grid at 1e-13 (TA-Lib's
      bit-exact composite is over its own running CMOU), the flat hold, the
      constant, the ramp bit for bit, period 1 with and without the unstable
      delay, `MA(:vidya)` at Chande's ratio bit for bit and BBANDS' middle band.
      The MAVP leg is covered by the goldens' matype sets.
- [x] `test_mcgd.c`: its goldens and LEAN's at 1e-14, McGinley's worked
      example, the zero price held in and after the warm-up, and the
      cancellation rows. The sweep compares TA-Lib's batch and stream paths.
- [x] `test_frama.c`: its goldens at 1e-12, the collapsed bars, Ehlers' own
      printed filter and trendline to the cent (622 and 616 rows), a
      brute-force scan over flat stretches bit for bit, odd periods refused and
      the lookback under unstable periods.
- [x] `test_ichimoku.c`: its goldens bit for bit, each line as MIDPRICE over
      its own window and span A as their mean for every compose and lookback
      triple, span A's discrimination against the four-extreme average, the
      tenkan/span B swap and the flat series. The display-shift leg (#489) has
      no counterpart.

The S12 files, in `test/momentum083.jl`:

- [x] `test_ibs.c`: the degenerate bars (the NaN high included), TA_SREF's
      rows bit for bit, the composition with BOP's quotient and 2^k scale
      invariance.
- [x] `test_chop.c`: both boxes against a re-summed window scan at periods
      2–100 over TA_SREF, the synthetic and the staircase, the published
      vector, Skender's and the synthetic goldens, and the exact edges (flat,
      gap into flat, no clamp, staircase 0, 2^-60, off-contract closes). The
      constant box at period 61 is held to 1e-12 of 100, not exactly: the
      compensated sliding sum is the correctly rounded 61·TR.
- [x] `test_crsi.c`: trading-signals' goldens at 1e-12 (the anchored row by
      starting the series at TA-Lib's anchor), flat/rising/falling exactly,
      the zero close and its exact arm, and the unstable period dropping only
      leading bars, bit for bit.
- [x] `test_dosc.c`: LEAN's goldens at 1e-12, the flat run's exact 0 and its
      transient, and the lookback. The composition leg's independent RSI and
      EMA unstable periods have no counterpart (one keyword).
- [x] `test_fisher.c`: the 50-digit goldens (clamp included), Tulip's and
      LEAN's vectors, the flat run and flat series, and the unstable period's
      first trigger.
- [x] `test_kst.c`, `test_kstext.c`: LEAN's rows (KST's near-zero row at 2e-13,
      DESIGN.md "Testing"), the grid against a naive ROC/mean composite over
      TA_SREF, a zero price and negative values, flat 0, KSTEXT's SMA as KST,
      its LEAN rows per MA type and the lookback pins.
- [x] `test_pso.c`: the 60-digit, LEAN, trading-signals and #473 series rows,
      the exact-zero flat run, the machine-flat run bit for bit, the lookback.
- [x] `test_stc.c`: LEAN's rows, the start-anchored early rows, the trend's
      held 100, the flat runs down to the subnormal halving bit for bit, the
      swap and equal periods, the lookback.
- [x] `test_wavetrend.c`: LEAN's goldens, the flat run's decay, the lookback.
      The subnormal-divisor series is not ported.
- [x] `test_sqzmom.c`: the lookback cases, pandas' and ta4j's captures
      (momentum to 1e-13 of the close, levels exactly), the exact ties, flat,
      nbdev 0 and the short series. The composition legs restate TA-Lib's own
      calls.

The S13 files, in `test/swing083.jl`:

- [x] `test_rogerssatchell.c`: the 60-digit goldens at 1e-13 (the drift-only
      row exactly 0), the annualization as a factor bit for bit (0 gives 0),
      the drift-only bars exactly 0 and the only zeros at n = 1, the refused
      annualizations (NaN included), and the rebuild legs: all-flat and
      drift-only windows exactly 0, the shock, the negative window sum, and
      every bar to 1e-12 of a fresh sum. CausalFrames' windowed `Mean` is
      compensated, so these hold without TA-Lib's rebuild, and the legs that
      pin the rebuild's own bits (and the composite over TA_SUM) compare to
      the fresh sum instead. The guard legs (a bad price is a flat bar, bit
      for bit) and the inconsistent bar are ported. TA-Lib's upper limit on
      the annualization (`TA_REAL_MAX`) is unbounded here, as elsewhere.
- [x] `test_si.c`: Wilder's book examples and sheet, trading-signals' SI bits
      (ASI's to 1e-12: it is a compensated total here), ASI as +0.0 then the
      total of SI from any start, the degenerate bars with the sign of zero,
      the one-ulp range, the flat run, the limit move's range and scale, the
      sub-range slice and path dependence. The stream and aliasing legs have
      no counterpart.
- [x] `test_rvir.c`: trading-signals' and pandas' goldens, the average of RVI
      over the highs and lows bit for bit on the whole grid, RVI itself where
      high equals low (unstable 0, 2 and 4), the quarter-point census at
      period 1 and the flat 50s. The TA_STDDEV/TA_RMA differential is RVI's
      own test (test_rvi.c), which the composite rests on.
- [x] `test_cksp.c`: the composition over ATR and the extremes bit for bit at
      unstable 0 and 7, the lookback, a zero multiplier as one window of
      p + q − 1 bars, the flat series and pandas' goldens at 1e-14.
- [x] `test_emv.c`: the composition (one bar bit for bit, the window mean to
      1e-12, as this mean is compensated), the reference rows, Achelis and
      LEAN, trading-signals' degenerate bits, the underflowing box and the
      lookback.
- [x] `test_kvo.c`: the 60-digit goldens, fast = slow exactly 0, the swap
      negating bit for bit, the built tie series and its goldens, and the
      lookback under unstable periods.
- [x] `test_zigzag.c`: talipp's pivot lists (through the C test's bridge),
      LEAN's per-bar table, reversal before extension, ties, the lookback and
      the seed counted toward the first gate, path dependence (TA-Lib's
      later start seeds `m` bars before it), the sensitivity edges, the
      refused zero trend length and the exact threshold. The gate leg checks
      the C test's own table, and aliasing has no counterpart.

Not ported, being out of scope:

- `test_div_zero.c` covers `DIV`, an element-wise operator
- `test_stream_finite.c` covers the C API's rejection of non-finite single
  values, which has no counterpart here

These files have no counterpart here, so nothing is ported:

- `test_open_contract.c`: a rejected streaming `Open` must leave the caller's
  output buffers untouched. A summarizer writes no caller buffers, and its first
  value's bar is what every golden's lookback rows already pin.
- `test_s_overflow.c`: the single-precision (`TA_S_`) vector arithmetic. The
  element-wise math functions are out of scope (DESIGN.md, "Scope"), and there
  are no float entry points.
- `test_variants.c`: `TA_S_<N>` equals `TA_<N>` on widened inputs. There is
  one generic method per indicator, not a float twin of it.
