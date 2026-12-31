import 'dart:math';

import 'package:meta/meta.dart';
import 'package:waitinator/eta_state.dart';
import 'estimate_renderer.dart';
import 'observation.dart';

/// Gets the last observation. If there are multiple observations at the end
/// with the same number though, pick the first of those.
///
/// This way, how far into the number we are can still be considered random. If
/// we took the latest one, we'd know we have been there for a while.
@visibleForTesting
Observation? getLastObservation(EtaState state) {
  if (state.length < 2) {
    return null;
  }

  var lastIndex = state.length - 1;
  while (true) {
    var nextToLastIndex = lastIndex - 1;
    if (nextToLastIndex < 0) {
      return null;
    }

    if (state[nextToLastIndex].position != state[lastIndex].position) {
      return state[lastIndex];
    }

    lastIndex--;
  }
}

/// Before measuring anything, we guess that the standard deviation for how long
/// one number takes is this fraction of the average.
const _guessedVariation = 0.5;

/// Don't believe in more variation than this, no matter what we measure. Without
/// this, one long wait followed by a fast stretch can put the ETA years away.
const _maxVariation = 1.0;

/// How many measurements the guess is worth
const _guessWeight = 4;

/// If we're told 53, that can mean anything from "just switched to 53" to "just
/// about to switch to 54". So on average we're half way through the number, and
/// this is the variance of a uniform distribution between 0 and 1.
const _offset = 0.5;
const _offsetVariance = 1 / 12;

/// How many pieces to draw the graph edges in
const _edgeSteps = 50;

/// 95th percentile of Student's t distribution, Cornish-Fisher expansion.
///
/// Having this both as the lower and the upper limit gives us a 90% range.
double _t95(double degreesOfFreedom) {
  const z = 1.6448536;
  final z3 = pow(z, 3);
  final z5 = pow(z, 5);
  return z +
      (z3 + z) / (4 * degreesOfFreedom) +
      (5 * z5 + 16 * z3 + 3 * z) / (96 * pow(degreesOfFreedom, 2));
}

/// The returned range should have a 90% chance of containing the time when we
/// get to the target, with equal chances of being early and late.
///
/// Use evaluation/evaluate_forecast.dart to see how well this works.
EstimateRenderer? computeEstimate(EtaState allObservations) {
  final state = getUsedObservations(allObservations);
  final first = state[0];
  final last = getLastObservation(state);
  if (last == null) {
    return null;
  }

  double msFromStart(Observation observation) =>
      observation.timestamp.difference(first.timestamp).inMicroseconds / 1000;
  Duration toDuration(double ms) => Duration(microseconds: (ms * 1000).round());

  final lastMs = max(1.0, msFromStart(last));

  // The offsets of the first and the last observation cancel out on average
  final numbersDone = (last.position - first.position).abs();
  var paceNumbers = numbersDone.toDouble();
  var msPerNumber = lastMs / paceNumbers;

  // On average we're half way through the numbers we have been told
  (DateTime, double) halfWayThrough(Observation observation) =>
      (observation.timestamp, observation.position + state.direction * _offset);
  var paceEnd = halfWayThrough(last);

  // If we have been told the same number again, then at best we're just about
  // to leave it. If even that is slower, then we know we're that slow.
  final latestObservationMs = msFromStart(state.last);
  final numbersAtBest = numbersDone + 1 - _offset;
  if (latestObservationMs / numbersAtBest > msPerNumber) {
    paceNumbers = numbersAtBest;
    msPerNumber = latestObservationMs / paceNumbers;
    paceEnd = (
      state.last.timestamp,
      (state.last.position + state.direction).toDouble()
    );
  }
  final averagePace = [halfWayThrough(first), paceEnd];

  final (variance, weight) = _estimateVariance(state, msPerNumber);

  // Relative variance of msPerNumber
  final paceVariance = variance / paceNumbers +
      2 * _offsetVariance / (paceNumbers * paceNumbers);
  final paceFactor = exp(_t95(weight) * sqrt(paceVariance));
  final fastIteration = toDuration(msPerNumber / paceFactor);
  final slowIteration = toDuration(msPerNumber * paceFactor);

  final numbersLeft = (state.target - last.position) * state.direction;

  // These are for the graph. Progress is counted from the first observation.
  final fastEdge = <(DateTime, double)>[];
  final slowEdge = <(DateTime, double)>[];
  final targetProgress = (state.target - first.position).abs().toDouble();
  void addTo(List<(DateTime, double)> edge, double ms, double progress) {
    final position =
        first.position + state.direction * min(progress, targetProgress);
    edge.add((first.timestamp.add(toDuration(ms)), position.toDouble()));
  }

  if (numbersLeft <= 0) {
    // Already there
    return EstimateRenderer(first.timestamp, last.timestamp, last.timestamp,
        state.target, fastIteration, slowIteration,
        averagePace: averagePace);
  }

  /// How long will it take to get through this many numbers?
  (double, double) msRange(double numbers) {
    // This comes from how uneven the coming numbers are, from not being sure
    // about the pace, and from not knowing the offsets of the last observation
    // (affects both the pace and what's left) and the first one (affects only
    // the pace).
    final relativeVariance = variance / numbers +
        variance / paceNumbers +
        _offsetVariance * pow(1 / numbers + 1 / paceNumbers, 2) +
        _offsetVariance / (paceNumbers * paceNumbers);

    // Dividing and multiplying by the same factor keeps the time positive, and
    // makes room for being very late.
    final factor = exp(_t95(weight) * sqrt(relativeVariance));
    final ms = numbers * msPerNumber;
    return (ms / factor, ms * factor);
  }

  /// When will we have moved this many numbers from the last observation?
  (double, double) arrivalRange(double numbers) {
    var (earliestMs, latestMs) = msRange(numbers - _offset);
    earliestMs += lastMs;
    latestMs += lastMs;

    if (latestObservationMs > lastMs) {
      // We have been told the same number again, so all numbers after that one
      // are still ahead of us. The current one could end right now, but can
      // also take a while longer.
      final fromNowLow = numbers > 1 ? msRange(numbers - 1).$1 : 0.0;
      final fromNowHigh = msRange(max(numbers - 1, _offset)).$2;
      earliestMs = max(earliestMs, latestObservationMs + fromNowLow);
      latestMs = max(latestMs, latestObservationMs + fromNowHigh);
    }
    return (earliestMs, latestMs);
  }

  final (earliestMs, latestMs) = arrivalRange(numbersLeft.toDouble());

  // Any number means from that number up to the next one. If we have been told
  // the same number again, we know we were still on it by then.
  addTo(fastEdge, latestObservationMs, numbersDone + 1);
  addTo(slowEdge, latestObservationMs, numbersDone.toDouble());

  final future = <(double, double, double)>[];
  var slowestMs = latestMs;
  for (var i = _edgeSteps; i >= 0; i--) {
    // Squared for more points close to now, that's where the edges curve
    final fraction = pow(i / _edgeSteps, 2).toDouble();
    final numbers = 1 + (numbersLeft - 1) * fraction;
    final (fastMs, slowMs) = arrivalRange(numbers);

    // For just a few numbers, the uncertainty can be larger than for more of
    // them. But we can't get to an earlier number after a later one.
    slowestMs = min(slowestMs, slowMs);
    future.add((fastMs, slowestMs, numbersDone + numbers));
  }
  for (final (fastMs, slowMs, progress) in future.reversed) {
    addTo(fastEdge, fastMs, progress);
    addTo(slowEdge, slowMs, progress);
  }

  return EstimateRenderer(
      first.timestamp,
      first.timestamp.add(toDuration(earliestMs)),
      first.timestamp.add(toDuration(latestMs)),
      state.target,
      fastIteration,
      slowIteration,
      averagePace: averagePace,
      fastEdge: fastEdge,
      slowEdge: slowEdge);
}

/// The observations to base the estimate on.
///
/// Numbers never go backwards. So if somebody enters 500 and then 31, the 500
/// must have been a mistake. And once we have reached the target we're done, so
/// anything after that doesn't count.
EtaState getUsedObservations(EtaState state) {
  int progress(Observation observation) =>
      (observation.position - state[0].position) * state.direction;

  final used = [state[0]];
  for (final observation in state.observations.skip(1)) {
    while (used.length > 1 && progress(used.last) > progress(observation)) {
      used.removeLast();
    }
    if (progress(observation) >= 0) {
      used.add(observation);
    }
  }

  final result = EtaState(state.target);
  for (final observation in used) {
    result.add(observation);
    if ((state.target - observation.position) * state.direction <= 0) {
      break;
    }
  }
  return result;
}

/// How uneven are the numbers? Returns the variance for how long one number
/// takes, relative to the average, and how many measurements that is worth.
///
/// This is a weighted average of what we have measured and a guess, so with few
/// observations we mostly go with the guess.
(double, double) _estimateVariance(EtaState state, double msPerNumber) {
  var squares = 0.0;
  var squaresFromOffsets = 0.0;
  var gaps = 0;

  var previous = state[0];
  for (final observation in state.observations) {
    if (observation.position == previous.position) {
      // Only the first observation of each number tells us about the pace
      continue;
    }

    final numbers = (observation.position - previous.position).abs();
    final ms =
        observation.timestamp.difference(previous.timestamp).inMicroseconds /
            1000;
    squares += pow(ms / msPerNumber - numbers, 2) / numbers;
    squaresFromOffsets += 2 * _offsetVariance / numbers;

    gaps++;
    previous = observation;
  }

  // One less because the same gaps also gave us the pace
  final measurements = gaps - 1;

  // Not knowing the offsets makes the numbers look more uneven than they are
  final measured = max(0.0, squares - squaresFromOffsets * measurements / gaps);

  final weight = (measurements + _guessWeight).toDouble();
  final guessed = _guessWeight * _guessedVariation * _guessedVariation;
  const maxVariance = _maxVariation * _maxVariation;
  final variance = min((measured + guessed) / weight, maxVariance);

  // Still on the same number? On average we were half way through it when we
  // first saw it. If the wait since then is unexpectedly long, that tells us the
  // numbers are uneven. A short wait tells us nothing, since it isn't over yet.
  final waitedMs =
      state.last.timestamp.difference(previous.timestamp).inMicroseconds / 1000;
  final overdue = waitedMs / msPerNumber - (1 - _offset);
  if (overdue > 0) {
    final withWait = min(
        (variance * weight + overdue * overdue - _offsetVariance) /
            (weight + 1),
        maxVariance);
    if (withWait > variance) {
      return (withWait, weight + 1);
    }
  }

  return (variance, weight);
}
