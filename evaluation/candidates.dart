// Forecasting algorithms to compare with the one in the app.

import 'dart:math';

import 'package:waitinator/estimate_renderer.dart';
import 'package:waitinator/eta_state.dart';
import 'package:waitinator/observation.dart';

DateTime _after(Observation start, double ms) =>
    start.timestamp.add(Duration(microseconds: (ms * 1000).round()));

EstimateRenderer _result(EtaState state, double lowMs, double highMs) {
  final steps = (state.target - state[0].position).abs();
  return EstimateRenderer(
      state[0].timestamp,
      _after(state[0], lowMs),
      _after(state[0], highMs),
      state.target,
      Duration(microseconds: (1000 * lowMs / steps).round()),
      Duration(microseconds: (1000 * highMs / steps).round()));
}

/// The idea from README.md: Fit a line using least squares, with each
/// observation counting as both its own number and the next one. Then move that
/// line up and down until 90% of the points are in between.
EstimateRenderer? leastSquares(EtaState state) {
  final points = <(double, double)>[];
  for (final observation in state.observations) {
    final x =
        observation.timestamp.difference(state[0].timestamp).inMicroseconds /
            1000;
    final y = (observation.position - state[0].position).abs().toDouble();
    points.add((x, y));
    points.add((x, y + 1));
  }

  final meanX = points.map((p) => p.$1).reduce((a, b) => a + b) / points.length;
  final meanY = points.map((p) => p.$2).reduce((a, b) => a + b) / points.length;
  var xx = 0.0;
  var xy = 0.0;
  for (final (x, y) in points) {
    xx += (x - meanX) * (x - meanX);
    xy += (x - meanX) * (y - meanY);
  }
  if (xx == 0 || xy <= 0) return null;
  final slope = xy / xx;

  final distances = [
    for (final (x, y) in points) (y - meanY - slope * (x - meanX)).abs()
  ]..sort();
  final offset = distances[(distances.length * 0.9).ceil() - 1];

  final steps = (state.target - state[0].position).abs();
  final middle = meanX + (steps - meanY) / slope;
  return _result(state, middle - offset / slope, middle + offset / slope);
}

/// 95th percentile of Student's t distribution, Cornish-Fisher expansion
double _t95(double degrees) {
  const z = 1.6448536;
  final z3 = z * z * z;
  final z5 = z3 * z * z;
  return z +
      (z3 + z) / (4 * degrees) +
      (5 * z5 + 16 * z3 + 3 * z) / (96 * degrees * degrees);
}

enum Spread {
  /// Being late by some minutes is as likely as being early by as many minutes
  symmetric,

  /// Being late by some factor is as likely as being early by the same factor
  skewed,

  /// Step durations are gamma distributed
  gamma,
}

/// Lanczos approximation
double _logGammaFunction(double x) {
  const coefficients = [
    76.18009172947146,
    -86.50532032941677,
    24.01409824083091,
    -1.231739572450155,
    0.1208650973866179e-2,
    -0.5395239384953e-5,
  ];
  final t = x + 5.5;
  var series = 1.000000000190015;
  for (var i = 0; i < coefficients.length; i++) {
    series += coefficients[i] / (x + i + 1);
  }
  return (x + 0.5) * log(t) - t + log(2.5066282746310005 * series / x);
}

double _logBeta(double a, double b) =>
    _logGammaFunction(a) + _logGammaFunction(b) - _logGammaFunction(a + b);

/// Cumulative beta distribution, using a continued fraction (Lentz's method)
double betaCdf(double x, double a, double b, [double? logBeta]) {
  if (x <= 0) return 0;
  if (x >= 1) return 1;
  logBeta ??= _logBeta(a, b);
  if (x > (a + 1) / (a + b + 2)) return 1 - betaCdf(1 - x, b, a, logBeta);

  double nonZero(double value) => value.abs() < 1e-300 ? 1e-300 : value;
  var c = 1.0;
  var d = 1 / nonZero(1 - (a + b) * x / (a + 1));
  var fraction = d;
  for (var m = 1; m < 300; m++) {
    final even = m * (b - m) * x / ((a + 2 * m - 1) * (a + 2 * m));
    d = 1 / nonZero(1 + even * d);
    c = nonZero(1 + even / c);
    fraction *= d * c;
    final odd = -(a + m) * (a + b + m) * x / ((a + 2 * m) * (a + 2 * m + 1));
    d = 1 / nonZero(1 + odd * d);
    c = nonZero(1 + odd / c);
    final change = d * c;
    fraction *= change;
    if ((change - 1).abs() < 1e-9) break;
  }
  return exp(a * log(x) + b * log(1 - x) - logBeta) * fraction / a;
}

/// The 5th and 95th percentiles of the time left, as fractions of the estimated
/// time left.
///
/// With gamma distributed steps, both the time spent and the time left are
/// gamma distributed, and what we want to know is how they relate.
///
/// [variance] is our best guess, worth [weight] measurements.
/// [extraToGo] and [extraDone] are relative variances from not knowing how far
/// into the numbers we were.
(double, double) _gammaRange(double variance, double weight, double toGo,
    double done, double extraToGo, double extraDone) {
  // We don't know the variance, so average over some equally likely ones.
  // These are the 10th, 30th, 50th, 70th and 90th percentiles of the normal
  // distribution, converted to chi-square using Wilson-Hilferty.
  final shapes = <(double, double, double)>[];
  for (final z in [-1.2816, -0.5244, 0.0, 0.5244, 1.2816]) {
    final w = 2 / (9 * weight);
    final possible = variance / pow(max(0.1, 1 - w + z * sqrt(w)), 3);
    final toGoShape = 1 / (possible / toGo + extraToGo);
    final doneShape = 1 / (possible / done + extraDone);
    shapes.add((toGoShape, doneShape, _logBeta(toGoShape, doneShape)));
  }

  double percentile(double wanted) {
    var low = -12.0;
    var high = 12.0;
    for (var i = 0; i < 20; i++) {
      final middle = (low + high) / 2;
      final ratio = exp(middle);
      var probability = 0.0;
      for (final (toGoShape, doneShape, logBeta) in shapes) {
        final x = toGoShape * ratio / (toGoShape * ratio + doneShape);
        probability += betaCdf(x, toGoShape, doneShape, logBeta);
      }
      if (probability / shapes.length < wanted) {
        low = middle;
      } else {
        high = middle;
      }
    }
    return exp((low + high) / 2);
  }

  return (percentile(0.05), percentile(0.95));
}

/// Blends the measured variation with a guessed one.
///
/// [guess] is a guessed standard deviation / mean for the duration of one step.
/// [guessWeight] is how many measurements that guess is worth.
///
/// [maxVariation] is the highest variation to believe in, no matter what we
/// measure.
///
/// [lastOffset] is how far into the current number we think users are when they
/// enter it, and [lastOffsetVariance] is how sure we are about that. The
/// defaults are for half the users entering numbers as they change, and the
/// other half at any time.
///
/// [spread] is the distribution used for turning the variation into a range.
EstimateRenderer? Function(EtaState) blended(
    {double guess = 0.5,
    double guessWeight = 4,
    double maxVariation = double.infinity,
    double lastOffset = 0.25,
    double lastOffsetVariance = 5 / 48,
    Spread spread = Spread.skewed}) {
  return (state) {
    // Only the first observation of each number says when we got there
    final changes = <Observation>[];
    for (final observation in state.observations) {
      if (changes.isEmpty || changes.last.position != observation.position) {
        changes.add(observation);
      }
    }
    if (changes.length < 2) return null;

    double msAt(Observation observation) =>
        observation.timestamp.difference(state[0].timestamp).inMicroseconds /
        1000;

    // People show up at any time during the first number
    const firstOffset = 0.5;
    const firstOffsetVariance = 1 / 12;

    final last = changes.last;
    final steps = (last.position - state[0].position).abs();
    final stepsDone = steps + lastOffset - firstOffset;
    final msPerStep = max(1.0, msAt(last)) / stepsDone;

    // How uneven are the steps, relative to their average length?
    final gaps = changes.length - 1;
    var squares = 0.0;
    var squaresFromOffsets = 0.0;
    for (var i = 1; i <= gaps; i++) {
      final gapSteps =
          (changes[i].position - changes[i - 1].position).abs().toDouble();
      final expected = i == 1 ? gapSteps + lastOffset - firstOffset : gapSteps;
      final actual = (msAt(changes[i]) - msAt(changes[i - 1])) / msPerStep;
      squares += (actual - expected) * (actual - expected) / gapSteps;
      squaresFromOffsets += (lastOffsetVariance +
              (i == 1 ? firstOffsetVariance : lastOffsetVariance)) /
          gapSteps;
    }
    final measurements = gaps - 1;
    final measuredSum =
        max(0.0, squares - squaresFromOffsets * measurements / gaps);
    final weight = measurements + guessWeight;
    final variance = min(maxVariation * maxVariation,
        (measuredSum + guessWeight * guess * guess) / weight);

    // Relative variance of the time left: from the steps left, from not being
    // sure about the pace, and from not knowing how far into the first and last
    // numbers we were.
    (double, double) range(double left) {
      final relativeVariance = variance / left +
          variance / stepsDone +
          lastOffsetVariance * pow(1 / left + 1 / stepsDone, 2) +
          firstOffsetVariance / (stepsDone * stepsDone);
      final deviation = _t95(weight) * sqrt(relativeVariance);
      final middle = left * msPerStep;
      switch (spread) {
        case Spread.symmetric:
          return (middle * max(0, 1 - deviation), middle * (1 + deviation));
        case Spread.skewed:
          return (middle * exp(-deviation), middle * exp(deviation));
        case Spread.gamma:
          // The last offset affects both sides, so split what they share
          final shared = lastOffsetVariance / (left * stepsDone);
          final (low, high) = _gammaRange(
              variance,
              weight,
              left,
              stepsDone,
              lastOffsetVariance / (left * left) + shared,
              (lastOffsetVariance + firstOffsetVariance) /
                      (stepsDone * stepsDone) +
                  shared);
          return (middle * low, middle * high);
      }
    }

    final numbersLeft = (state.target - last.position).abs();
    var (low, high) = range(max(0.25, numbersLeft - lastOffset));
    low += msAt(last);
    high += msAt(last);

    // Still on the same number? Then all later numbers are still ahead of us.
    final now = msAt(state.last);
    if (state.last != last) {
      if (numbersLeft > 1) {
        final (lowFromNow, highFromNow) = range(numbersLeft - 1);
        low = max(low, now + lowFromNow);
        high = max(high, now + highFromNow);
      } else {
        low = max(low, now);
        high = max(high, now);
      }
    }
    return _result(state, low, high);
  };
}

/// Approximates (digamma(shape) - log(shape), trigamma(shape)). These are the
/// mean and variance of the logarithm of a gamma variable with mean 1.
(double, double) _logGamma(double shape) {
  var digamma = 0.0;
  var trigamma = 0.0;
  var a = shape;
  while (a < 4) {
    digamma -= 1 / a;
    trigamma += 1 / (a * a);
    a++;
  }
  digamma += log(a) - 1 / (2 * a) - 1 / (12 * a * a);
  trigamma += 1 / a + 1 / (2 * a * a) + 1 / (6 * a * a * a);
  return (digamma - log(shape), trigamma);
}

/// Cumulative normal distribution, Abramowitz and Stegun 26.2.17
double _normalCdf(double x) {
  final t = 1 / (1 + 0.2316419 * x.abs());
  final tail = exp(-x * x / 2) /
      sqrt(2 * pi) *
      t *
      (0.319381530 +
          t *
              (-0.356563782 +
                  t * (1.781477937 + t * (-1.821255978 + t * 1.330274429))));
  return x < 0 ? tail : 1 - tail;
}

/// Considers several levels of variation, combined with users entering numbers
/// either as they change or at any time. Each combination is weighted by how
/// well it explains the observations.
EstimateRenderer? Function(EtaState) weighted(List<double> variations) {
  return (state) {
    final changes = <Observation>[];
    for (final observation in state.observations) {
      if (changes.isEmpty || changes.last.position != observation.position) {
        changes.add(observation);
      }
    }
    if (changes.length < 2) return null;

    double msAt(Observation observation) =>
        observation.timestamp.difference(state[0].timestamp).inMicroseconds /
        1000;
    final last = changes.last;
    final lastMs = max(1.0, msAt(last));
    final steps = (last.position - state[0].position).abs();
    final numbersLeft = (state.target - last.position).abs();

    // Mean and variance of log(time left), for this many numbers left
    List<(double, double, double)> explanations(double left) {
      final result = <(double, double, double)>[];
      for (final variation in variations) {
        for (final (offset, offsetVariance) in [(0.0, 0.0), (0.5, 1 / 12)]) {
          final shapePerStep = 1 / (variation * variation);

          final values = <double>[];
          final variances = <double>[];
          for (var i = 1; i < changes.length; i++) {
            final numbers =
                (changes[i].position - changes[i - 1].position).abs();
            final gapSteps = numbers + (i == 1 ? offset - 0.5 : 0.0);
            final ms = max(1.0, msAt(changes[i]) - msAt(changes[i - 1]));
            final (bias, variance) = _logGamma(gapSteps * shapePerStep);
            final offsets = offsetVariance + (i == 1 ? 1 / 12 : offsetVariance);
            values.add(log(ms / gapSteps) - bias);
            variances.add(variance + offsets / (gapSteps * gapSteps));
          }
          var precision = 0.0;
          var sum = 0.0;
          var logLikelihood = 0.0;
          for (var i = 0; i < values.length; i++) {
            precision += 1 / variances[i];
            sum += values[i] / variances[i];
            logLikelihood -= log(variances[i]) / 2;
          }
          logLikelihood -= log(precision) / 2;
          for (var i = 0; i < values.length; i++) {
            logLikelihood -=
                pow(values[i] - sum / precision, 2) / variances[i] / 2;
          }

          final done = steps + offset - 0.5;
          final toGo = max(0.25, left - offset);
          final (doneBias, doneVariance) = _logGamma(done * shapePerStep);
          final (toGoBias, toGoVariance) = _logGamma(toGo * shapePerStep);
          result.add((
            logLikelihood,
            log(lastMs / done * toGo) - doneBias + toGoBias,
            doneVariance +
                toGoVariance +
                offsetVariance * pow(1 / toGo + 1 / done, 2) +
                1 / 12 / (done * done)
          ));
        }
      }
      return result;
    }

    (double, double) range(double left) {
      final candidates = explanations(left);
      final best = candidates.map((c) => c.$1).reduce(max);
      final weights = [for (final c in candidates) exp(c.$1 - best)];
      final total = weights.reduce((a, b) => a + b);

      double percentile(double wanted) {
        var low = candidates.map((c) => c.$2 - 8 * sqrt(c.$3)).reduce(min);
        var high = candidates.map((c) => c.$2 + 8 * sqrt(c.$3)).reduce(max);
        for (var i = 0; i < 40; i++) {
          final middle = (low + high) / 2;
          var probability = 0.0;
          for (var j = 0; j < candidates.length; j++) {
            final (_, mean, variance) = candidates[j];
            probability += weights[j] /
                total *
                _normalCdf((middle - mean) / sqrt(variance));
          }
          if (probability < wanted) {
            low = middle;
          } else {
            high = middle;
          }
        }
        return exp(low);
      }

      return (percentile(0.05), percentile(0.95));
    }

    var (low, high) = range(numbersLeft.toDouble());
    low += msAt(last);
    high += msAt(last);

    // Still on the same number? Then all later numbers are still ahead of us.
    final now = msAt(state.last);
    if (state.last != last) {
      if (numbersLeft > 1) {
        final (lowFromNow, highFromNow) = range(numbersLeft - 1.0);
        low = max(low, now + lowFromNow);
        high = max(high, now + highFromNow);
      } else {
        low = max(low, now);
        high = max(high, now);
      }
    }
    return _result(state, low, high);
  };
}
