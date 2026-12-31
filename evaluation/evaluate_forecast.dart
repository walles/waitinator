// Scores forecasting algorithms on simulated queues.
//
// Run with:
//   flutter test evaluation/evaluate_forecast.dart
//
// This needs "flutter test" because EtaState imports Flutter. It is outside of
// test/ so that a plain "flutter test" doesn't run it.

// ignore_for_file: avoid_print, invalid_use_of_visible_for_testing_member

import 'dart:isolate';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:waitinator/compute_estimate.dart';
import 'package:waitinator/estimate_renderer.dart';
import 'package:waitinator/eta_state.dart';
import 'package:waitinator/observation.dart';

import 'candidates.dart';
import 'original_estimate.dart';

/// Add contenders here. All of them get the same queues.
final Map<String, EstimateRenderer? Function(EtaState)> _algorithms = {
  'original': originalEstimate,
  'app': computeEstimate,
  'README least squares': leastSquares,
  'blended, symmetric': blended(spread: Spread.symmetric),
  'blended': blended(),
  'blended, entered at any time':
      blended(lastOffset: 0.5, lastOffsetVariance: 1 / 12),
  for (final cap in [1.0, 1.5, 2.0])
    'blended, capped at $cap':
        blended(lastOffset: 0.5, lastOffsetVariance: 1 / 12, maxVariation: cap),
  'blended, guess only': blended(guessWeight: 1e6),
  'blended, hardly any guess': blended(guessWeight: 1),
  'blended, gamma': blended(spread: Spread.gamma),
  if (_tune)
    for (final guess in [0.3, 0.4, 0.5, 0.6, 0.7])
      for (final weight in [2.0, 4.0, 8.0])
        'gamma, guess $guess weight $weight':
            blended(guess: guess, guessWeight: weight, spread: Spread.gamma),
  'weighted': weighted([0.1, 0.2, 0.4, 0.8]),
  'weighted, more uneven': weighted([0.1, 0.25, 0.5, 1.0]),
};

/// Compare parameters, using other queues than when scoring. Enable with
/// --dart-define=TUNE=true
const _tune = bool.fromEnvironment('TUNE');
const _seed = _tune ? 1234 : 4711;

const _queuesPerCase = 2000;

/// Semicolon separated names of algorithms to evaluate, all if empty. Set with
/// --dart-define="ONLY=original;app"
const _only = String.fromEnvironment('ONLY');

/// How many algorithms to evaluate at once
const _parallel = 8;

/// One step (customer, pancake) takes this long on average.
const _msPerStep = 60000.0;

/// Fraction of outcomes supposed to end up outside of the range
const _alpha = 0.1;

/// Range width, plus a penalty for each unit the outcome is outside of it.
/// Lower is better.
double intervalScore(double low, double high, double actual) {
  final miss = max(0.0, max(low - actual, actual - high));
  return (high - low) + miss * 2 / _alpha;
}

class Queue {
  final int target;
  final List<Observation> observations;
  final DateTime served;
  Queue(this.target, this.observations, this.served);
}

DateTime _at(double ms) =>
    DateTime.fromMillisecondsSinceEpoch(ms.round(), isUtc: true);

double _normal(Random random) =>
    sqrt(-2 * log(1 - random.nextDouble())) * cos(2 * pi * random.nextDouble());

/// Gamma distributed with the given shape and scale 1, for shapes >= 1.
/// Method by Marsaglia and Tsang.
double _gamma(Random random, double shape) {
  final d = shape - 1 / 3;
  final c = 1 / sqrt(9 * d);
  while (true) {
    final x = _normal(random);
    final v = pow(1 + c * x, 3).toDouble();
    if (v <= 0) continue;
    if (log(1 - random.nextDouble()) < x * x / 2 + d - d * v + d * log(v)) {
      return d * v;
    }
  }
}

/// How long one step takes. [variation] is standard deviation / mean.
double _stepMs(Random random, double variation) {
  if (variation == 0) return _msPerStep;
  final shape = 1 / (variation * variation);
  return _msPerStep * _gamma(random, shape) / shape;
}

/// What is left of the step that was in progress when the user showed up. Long
/// steps are more likely to be the ones in progress.
double _firstStepMs(Random random, double variation) {
  if (variation == 0) return _msPerStep * random.nextDouble();
  final shape = 1 / (variation * variation);
  return _msPerStep * _gamma(random, shape + 1) / shape * random.nextDouble();
}

/// With slow customers, one in 30 takes ten times as long as the others
double _slowness(Random random, bool slowCustomers) =>
    slowCustomers && random.nextInt(30) == 0 ? 10 : 1;

/// Times for when the number changes in a take-a-number queue. Some customers
/// don't show up.
List<double> _ticketSteps(Random random, double variation,
    {bool slowCustomers = false}) {
  final steps = 20 + random.nextInt(81);
  var now = _firstStepMs(random, variation);
  final changes = [now];
  while (changes.length < steps) {
    final noShow = variation > 0 && random.nextInt(20) == 0;
    now += _stepMs(random, variation) *
        (noShow ? 0.05 : _slowness(random, slowCustomers));
    changes.add(now);
  }
  return changes;
}

/// Times for when the line in front of the user gets shorter. Some people give
/// up and leave.
List<double> _lineSteps(Random random, double variation,
    {bool slowCustomers = false}) {
  final people = 5 + random.nextInt(11);
  var now = _firstStepMs(random, variation);
  final changes = [now];
  while (changes.length < people) {
    if (variation > 0 && random.nextInt(20) == 0) {
      changes.add(now * random.nextDouble());
      continue;
    }
    now += _stepMs(random, variation) * _slowness(random, slowCustomers);
    changes.add(now);
  }
  changes.sort();
  return changes;
}

/// Turn times of changes into a queue with observations.
Queue _observeSteps(
    Random random, List<double> changes, bool countUp, bool onChange) {
  final steps = changes.length;
  final start = countUp ? 53 : steps;
  final target = countUp ? start + steps : 0;
  Observation observe(double ms) {
    final done = changes.where((change) => change <= ms).length;
    return Observation(_at(ms), start + (countUp ? done : -done));
  }

  // Unknown for queue numbers, so try everything from a few to many
  final wantedObservations =
      countUp ? 2 + random.nextInt(11) : _aroundSevenMore(random);
  final served = changes.last;
  final times = [0.0];
  if (onChange) {
    for (final change in changes) {
      if (random.nextDouble() < wantedObservations / steps) times.add(change);
    }
  } else {
    times.addAll(_glances(random, wantedObservations, steps, served));
  }

  return Queue(
      target,
      times
          .map(observe)
          .where((observation) => observation.position != target)
          .toList(),
      _at(served));
}

/// Johan usually makes around eight entries in total for lines and pancakes,
/// this is how many to make after the first one.
int _aroundSevenMore(Random random) => 5 + random.nextInt(5);

/// Random points in time, unrelated to when anything happens in the queue
List<double> _glances(Random random, int wanted, int steps, double end) {
  final meanInterval = steps * _msPerStep / wanted;
  final times = <double>[];
  var now = 0.0;
  while (true) {
    now -= meanInterval * log(1 - random.nextDouble());
    if (now >= end) return times;
    times.add(now);
  }
}

/// Whole deciliters read off a bowl with marks every five deciliters, emptied
/// with a scoop of around one deciliter.
Queue _batter(Random random, double variation) {
  var level = 15 + 10 * random.nextDouble();
  final expectedSteps = level.round();
  final times = <double>[0];
  final levels = <double>[level];
  while (level > 0) {
    level -= max(0.5, 1 + 0.1 * _normal(random));
    times.add(times.last + _stepMs(random, variation));
    levels.add(level);
  }

  final wanted = _aroundSevenMore(random);
  final observations = <Observation>[];
  for (final now in [
    0.0,
    ..._glances(random, wanted, expectedSteps, times.last)
  ]) {
    final trueLevel = levels[times.lastIndexWhere((time) => time <= now)];
    var reading = (trueLevel + 0.5 * _normal(random)).round();
    if (observations.isNotEmpty) {
      // The app doesn't accept going backwards
      reading = min(reading, observations.last.position);
    }
    observations.add(Observation(_at(now), max(1, reading)));
  }
  return Queue(0, observations, _at(times.last));
}

class Forecast {
  final int observationCount;

  /// 0 is at the first observation, 1 is at the target
  final double progress;

  /// How long we have been on the same number, 1 is the average time per number
  final double stuck;

  final bool early;
  final bool late;

  /// The whole range was in the past already when it was presented
  final bool expired;

  // These are all relative to the expected time left
  final double width;
  final double score;

  // These are relative to the range width
  final double jitter;
  final double? onPaceMove;

  Forecast(
      this.observationCount,
      this.progress,
      this.stuck,
      this.early,
      this.late,
      this.expired,
      this.width,
      this.score,
      this.jitter,
      this.onPaceMove);
}

double _ms(DateTime time) => time.microsecondsSinceEpoch / 1000;
double _middle(EstimateRenderer e) => (_ms(e.earliest) + _ms(e.latest)) / 2;

/// Forecast after each observation, using only what was known by then.
List<Forecast> _replay(
    Queue queue, EstimateRenderer? Function(EtaState) algorithm) {
  final forecasts = <Forecast>[];
  final state = EtaState(queue.target);
  final served = _ms(queue.served);
  for (final observation in queue.observations) {
    state.add(observation);
    final estimate = algorithm(state);
    if (estimate == null) continue;

    final low = _ms(estimate.earliest);
    final high = _ms(estimate.latest);
    final width = max(1.0, high - low);
    final now = _ms(observation.timestamp);
    final stepsLeft = (queue.target - observation.position).abs();
    final expectedLeft = stepsLeft * _msPerStep;

    final again = algorithm(state)!;
    final jitter =
        ((_ms(again.earliest) - low).abs() + (_ms(again.latest) - high).abs()) /
            2 /
            width;

    final last = getLastObservation(state)!;
    final lastMs = _ms(last.timestamp) - _ms(state[0].timestamp);
    final msPerNumber =
        max(1.0, lastMs) / (last.position - state[0].position).abs();
    final stuck = (now - _ms(last.timestamp)) / msPerNumber;

    double? onPaceMove;
    final middle = _middle(estimate);
    if (stepsLeft >= 2 && middle > now) {
      final next = EtaState.deserialize(state.serialize())!;
      next.add(Observation(_at(now + (middle - now) / stepsLeft),
          observation.position + state.direction));
      onPaceMove = (_middle(algorithm(next)!) - middle).abs() / width;
    }

    forecasts.add(Forecast(
        state.length,
        1 - stepsLeft / (queue.target - state[0].position).abs(),
        stuck,
        served < low,
        served > high,
        high < now,
        (high - low) / expectedLeft,
        intervalScore(low, high, served) / expectedLeft,
        jitter,
        onPaceMove));
  }
  return forecasts;
}

double _mean(Iterable<double> values) =>
    values.reduce((a, b) => a + b) / values.length;

double _median(Iterable<double> values) {
  final sorted = values.toList()..sort();
  return sorted[sorted.length ~/ 2];
}

String _percent(double fraction) => '${(100 * fraction).toStringAsFixed(1)}%';

const _header = '| early | inside | late | expired | median width | mean score '
    '| jitter | on-pace move |';

/// Each queue counts equally, no matter how many observations it has.
String _row(List<List<Forecast>> queues) {
  final nonEmpty = queues.where((forecasts) => forecasts.isNotEmpty).toList();
  if (nonEmpty.isEmpty) return '| - | - | - | - | - | - | - | - |';

  double perQueue(double Function(Forecast) value) =>
      _mean(nonEmpty.map((forecasts) => _mean(forecasts.map(value))));
  final all = nonEmpty.expand((forecasts) => forecasts);
  final moves = all.map((f) => f.onPaceMove).nonNulls;

  return '| ${_percent(perQueue((f) => f.early ? 1 : 0))} '
      '| ${_percent(perQueue((f) => f.early || f.late ? 0 : 1))} '
      '| ${_percent(perQueue((f) => f.late ? 1 : 0))} '
      '| ${_percent(perQueue((f) => f.expired ? 1 : 0))} '
      '| ${_percent(_median(all.map((f) => f.width)))} '
      '| ${perQueue((f) => f.score).toStringAsFixed(2)} '
      '| ${_percent(perQueue((f) => f.jitter))} '
      '| ${moves.isEmpty ? '-' : _percent(_mean(moves))} |';
}

const _queueVariations = {'none': 0.0, 'low': 0.25, 'medium': 0.5, 'high': 1.0};
const _batterVariations = {
  'none': 0.0,
  'low': 0.05,
  'medium': 0.15,
  'high': 0.3
};

typedef _Scenario = ({
  Map<String, double> variations,
  Queue Function(Random, double) simulate
});

final Map<String, _Scenario> _scenarios = {
  for (final onChange in [true, false]) ...{
    'Queue number, ${onChange ? 'on change' : 'glancing'}': (
      variations: _queueVariations,
      simulate: (random, variation) =>
          _observeSteps(random, _ticketSteps(random, variation), true, onChange)
    ),
    'People in line, ${onChange ? 'on change' : 'glancing'}': (
      variations: _queueVariations,
      simulate: (random, variation) =>
          _observeSteps(random, _lineSteps(random, variation), false, onChange)
    ),
  },
  'Queue number, slow customers': (
    variations: _queueVariations,
    simulate: (random, variation) => _observeSteps(random,
        _ticketSteps(random, variation, slowCustomers: true), true, false)
  ),
  'People in line, slow customers': (
    variations: _queueVariations,
    simulate: (random, variation) => _observeSteps(random,
        _lineSteps(random, variation, slowCustomers: true), false, false)
  ),
  'Batter, glancing': (variations: _batterVariations, simulate: _batter),
};

/// Per case: early, inside, late, score, score with 5+ observations
typedef _Summary = List<(double, double, double, double, double)>;

(String, _Summary) _evaluate(
    String name, EstimateRenderer? Function(EtaState) algorithm) {
  final output = StringBuffer();
  output.writeln('\n# Algorithm: $name\n');
  output.writeln('| scenario | variation $_header');
  output.writeln('|---|---${'|---' * 8}|');

  final _Summary summary = [];
  final mediumByScenario = <String, List<List<Forecast>>>{};
  _scenarios.forEach((scenarioName, scenario) {
    scenario.variations.forEach((variationName, variation) {
      final random = Random(_seed);
      final results = [
        for (var i = 0; i < _queuesPerCase; i++)
          _replay(scenario.simulate(random, variation), algorithm)
      ];
      output.writeln('| $scenarioName | $variationName ${_row(results)}');
      double mean(double Function(Forecast) value) => _mean(results
          .where((forecasts) => forecasts.isNotEmpty)
          .map((forecasts) => _mean(forecasts.map(value))));
      summary.add((
        mean((f) => f.early ? 1 : 0),
        mean((f) => f.early || f.late ? 0 : 1),
        mean((f) => f.late ? 1 : 0),
        mean((f) => f.score),
        _mean(results
            .map((forecasts) => forecasts
                .where((f) => f.observationCount >= 5)
                .map((f) => f.score))
            .where((scores) => scores.isNotEmpty)
            .map(_mean))
      ));
      if (variationName == 'medium') mediumByScenario[scenarioName] = results;
    });
  });

  final slices = <String, bool Function(Forecast)>{
    '2 observations': (f) => f.observationCount == 2,
    '3-4 observations': (f) =>
        f.observationCount >= 3 && f.observationCount <= 4,
    '5-8 observations': (f) =>
        f.observationCount >= 5 && f.observationCount <= 8,
    '9+ observations': (f) => f.observationCount >= 9,
    'progress 0-25%': (f) => f.progress < 0.25,
    'progress 25-50%': (f) => f.progress >= 0.25 && f.progress < 0.5,
    'progress 50-75%': (f) => f.progress >= 0.5 && f.progress < 0.75,
    'progress 75-100%': (f) => f.progress >= 0.75,
    'stuck for 1-4 numbers': (f) => f.stuck > 1 && f.stuck <= 4,
    'stuck for 4+ numbers': (f) => f.stuck > 4,
  };
  output.writeln('\n## Breakdown at medium variation\n');
  output.writeln('| scenario | slice $_header');
  output.writeln('|---|---${'|---' * 8}|');
  mediumByScenario.forEach((scenarioName, results) {
    slices.forEach((sliceName, include) {
      final selected = [
        for (final forecasts in results) forecasts.where(include).toList()
      ];
      output.writeln('| $scenarioName | $sliceName ${_row(selected)}');
    });
  });
  return (output.toString(), summary);
}

Future<(String, _Summary)> _evaluateInIsolate(String name) =>
    Isolate.run(() => _evaluate(name, _algorithms[name]!));

void main() {
  test('Interval score', () {
    expect(intervalScore(55, 65, 60), closeTo(10, 1e-9));
    expect(intervalScore(58, 59, 60), closeTo(21, 1e-9));
    expect(intervalScore(61, 62, 60), closeTo(21, 1e-9));
  });

  test('Beta distribution', () {
    expect(betaCdf(0.5, 2, 3), closeTo(0.6875, 1e-7));
    expect(betaCdf(0.3, 0.5, 0.5), closeTo(2 / pi * asin(sqrt(0.3)), 1e-7));
    expect(betaCdf(0.9, 1, 4), closeTo(1 - pow(0.1, 4), 1e-7));
    expect(betaCdf(0.5, 200, 200), closeTo(0.5, 1e-7));
  });

  test('Simulated steps have the requested mean and variation', () {
    final random = Random(1);
    for (final variation in [0.25, 0.5, 1.0]) {
      final steps = [
        for (var i = 0; i < 100000; i++) _stepMs(random, variation) / _msPerStep
      ];
      final mean = _mean(steps);
      final deviation = sqrt(_mean(steps.map((s) => pow(s - mean, 2) * 1.0)));
      expect(mean, closeTo(1, 0.02));
      expect(deviation, closeTo(variation, 0.02));
    }
  });

  test('Evaluate algorithms', () async {
    final names = _algorithms.keys
        .where((name) => _only.isEmpty || _only.split(';').contains(name))
        .toList();
    final summaries = <String, _Summary>{};
    for (var i = 0; i < names.length; i += _parallel) {
      final batch = names.skip(i).take(_parallel).toList();
      final results = await Future.wait(batch.map(_evaluateInIsolate));
      for (var j = 0; j < batch.length; j++) {
        print(results[j].$1);
        summaries[batch[j]] = results[j].$2;
      }
    }
    final baseline = summaries.values.first;

    print('\n# Summary, all cases counting equally\n');
    print('| algorithm | early | inside | late | inside, worst case '
        '| inside, best case | score vs ${summaries.keys.first} '
        '| same, 5+ observations |');
    print('|---|---|---|---|---|---|---|---|');
    summaries.forEach((name, cases) {
      // Geometric mean, so that no case dominates
      String relative(double Function(int) ratio) =>
          exp(_mean([for (var i = 0; i < cases.length; i++) log(ratio(i))]))
              .toStringAsFixed(3);
      print('| $name | ${_percent(_mean(cases.map((c) => c.$1)))} '
          '| ${_percent(_mean(cases.map((c) => c.$2)))} '
          '| ${_percent(_mean(cases.map((c) => c.$3)))} '
          '| ${_percent(cases.map((c) => c.$2).reduce(min))} '
          '| ${_percent(cases.map((c) => c.$2).reduce(max))} '
          '| ${relative((i) => cases[i].$4 / baseline[i].$4)} '
          '| ${relative((i) => cases[i].$5 / baseline[i].$5)} |');
    });
  }, timeout: Timeout.none);
}
