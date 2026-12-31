import 'dart:math';

import 'package:test/test.dart';
import 'package:waitinator/compute_estimate.dart';
import 'package:waitinator/eta_state.dart';
import 'package:waitinator/observation.dart';

void main() {
  test('_getLastObservation() happy case', () {
    final state = EtaState(55);
    state.add(Observation(DateTime.now(), 1));
    state.add(Observation(DateTime.now(), 2));

    expect(getLastObservation(state)!.position, equals(2));
  });

  test('_getLastObservation() on an empty list returns null', () {
    expect(getLastObservation(EtaState(55)), isNull);
  });

  test('_getLastObservation() on single entry list returns null', () {
    final state = EtaState(55);
    state.add(Observation(DateTime.now(), 1));

    expect(getLastObservation(state), isNull);
  });

  test(
      '_getLastObservation() with multiple same-numbered final entries returns the earliest one of those',
      () {
    var correctMarker = DateTime.fromMillisecondsSinceEpoch(1234);
    final state = EtaState(55);
    state.add(Observation(DateTime.now(), 1));
    state.add(Observation(correctMarker, 2));
    state.add(Observation(DateTime.now(), 2));

    expect(getLastObservation(state)!.timestamp, equals(correctMarker));
  });

  test(
      '_getLastObservation() with all entries containing the same number returns null',
      () {
    final state = EtaState(55);
    state.add(Observation(DateTime.now(), 1));
    state.add(Observation(DateTime.now(), 1));

    expect(getLastObservation(state), isNull);
  });

  test('Reasonable estimate for predictable samples series', () {
    final t0 = DateTime.fromMillisecondsSinceEpoch(0);
    final state = EtaState(4);
    state.add(Observation(t0.add(const Duration(minutes: 1)), 1));
    state.add(Observation(t0.add(const Duration(minutes: 2)), 2));

    final expectedEta = t0.add(const Duration(minutes: 4));
    final actualEta = computeEstimate(state);

    expect(actualEta!.earliest.isBefore(expectedEta), isTrue,
        reason:
            "Earliest ETA ${actualEta.earliest} should have been before $expectedEta");
    expect(actualEta.latest.isAfter(expectedEta), isTrue,
        reason:
            "Latest ETA ${actualEta.latest} should have been after $expectedEta");
  });

  /// Observations are (minute, position)
  EtaState createState(int target, List<(num, int)> observations) {
    final state = EtaState(target);
    for (final (minute, position) in observations) {
      state.add(Observation(
          DateTime.fromMillisecondsSinceEpoch((minute * 60000).round()),
          position));
    }
    return state;
  }

  Duration width(EtaState state) {
    final estimate = computeEstimate(state)!;
    return estimate.latest.difference(estimate.earliest);
  }

  test('Same observations give the same estimate', () {
    final state = createState(20, [(0, 1), (3, 4), (7, 6)]);
    final a = computeEstimate(state)!;
    final b = computeEstimate(state)!;
    expect(a.earliest, equals(b.earliest));
    expect(a.latest, equals(b.latest));
  });

  test('Counting up and counting down give the same estimate', () {
    final up = computeEstimate(createState(20, [(0, 1), (3, 4), (7, 6)]))!;
    final down = computeEstimate(createState(0, [(0, 19), (3, 16), (7, 14)]))!;
    expect(up.earliest, equals(down.earliest));
    expect(up.latest, equals(down.latest));
  });

  test('An uneven pace gives a wider range than an even one', () {
    final even =
        createState(40, [(0, 0), (5, 5), (10, 10), (15, 15), (20, 20)]);
    final uneven =
        createState(40, [(0, 0), (1, 5), (10, 10), (11, 15), (20, 20)]);
    expect(width(uneven), greaterThan(width(even)));
  });

  test('More observations of an even pace give a narrower range', () {
    final few = createState(40, [(0, 0), (20, 20)]);
    final many =
        createState(40, [(0, 0), (4, 4), (8, 8), (12, 12), (16, 16), (20, 20)]);
    expect(width(many), lessThan(width(few)));
  });

  test('Being stuck on the same number moves the estimate forward', () {
    final before = computeEstimate(createState(5, [(0, 1), (1, 2), (2, 3)]))!;
    final after =
        computeEstimate(createState(5, [(0, 1), (1, 2), (2, 3), (60, 3)]))!;
    final now = DateTime.fromMillisecondsSinceEpoch(60 * 60000);
    expect(after.earliest.isAfter(before.earliest), isTrue);
    expect(after.earliest.isAfter(now), isTrue);
    expect(after.latest.isAfter(after.earliest), isTrue);
  });

  test('Being stuck for long makes the range wider', () {
    final observations = [(0, 30), (6, 26), (13, 20), (16, 17)];
    final notStuck = width(createState(0, observations));
    final short = width(createState(0, [...observations, (17, 17)]));
    final long = width(createState(0, [...observations, (28, 17)]));
    expect(short, lessThan(notStuck * 1.1));
    expect(long, greaterThan(notStuck * 1.5));
  });

  test('Waiting longer never makes the ETA earlier', () {
    for (final (target, observations) in [
      (10, [(0, 1), (10, 2)]),
      (3, [(0, 1), (10, 2)]),
      (20, [(0, 1), (10, 3)]),
      (0, [(0, 30), (6, 26), (13, 20), (16, 17)]),
    ]) {
      final (lastMinute, position) = observations.last;
      var previous = computeEstimate(createState(target, observations))!;
      for (var wait = 0.05; wait < 40; wait += 0.05) {
        final estimate = computeEstimate(createState(
            target, [...observations, (lastMinute + wait, position)]))!;
        expect(estimate.latest.isBefore(previous.latest), isFalse,
            reason: 'Target $target, waited $wait minutes');
        previous = estimate;
      }
    }
  });

  test('Getting further never takes less time', () {
    final observations = [(0, 30), (6, 26), (13, 20), (16, 17)];
    for (final repeated in <(num, int)>[(16, 17), (17, 17), (28, 17)]) {
      var previous =
          computeEstimate(createState(16, [...observations, repeated]))!;
      for (var target = 15; target >= 0; target--) {
        final estimate =
            computeEstimate(createState(target, [...observations, repeated]))!;
        expect(estimate.earliest.isBefore(previous.earliest), isFalse);
        expect(estimate.latest.isAfter(previous.latest), isTrue);
        previous = estimate;
      }
    }
  });

  test('Being stuck on the last number before the target', () {
    final estimate =
        computeEstimate(createState(4, [(0, 1), (1, 2), (2, 3), (60, 3)]))!;
    final now = DateTime.fromMillisecondsSinceEpoch(60 * 60000);
    expect(estimate.earliest.isBefore(now), isFalse);
    expect(estimate.latest.isAfter(now), isTrue);
  });

  test('Entries after reaching the target are ignored', () {
    final state = createState(3, [(0, 1), (5, 3), (9, 3), (12, 4)]);
    final estimate = computeEstimate(state)!;
    expect(estimate.earliest, equals(state[1].timestamp));
    expect(estimate.latest, equals(state[1].timestamp));
    expect(getUsedObservations(state).length, equals(2));
  });

  test('Mistyped too high numbers are ignored once corrected', () {
    final correct = computeEstimate(createState(50, [(0, 10), (9, 31)]))!;
    for (final mistyped in [49, 50, 500]) {
      final corrected =
          computeEstimate(createState(50, [(0, 10), (5, mistyped), (9, 31)]))!;
      expect(corrected.earliest, equals(correct.earliest));
      expect(corrected.latest, equals(correct.latest));
    }
  });

  test('Going back to the first number gives no estimate', () {
    for (final position in [10, 5]) {
      expect(
          computeEstimate(
              createState(50, [(0, 10), (3, 30), (5, 500), (9, position)])),
          isNull);
    }
  });

  test('Graph edges go from the last observation to the ETAs', () {
    for (final state in [
      createState(123, [(0, 53), (6, 60), (15, 66)]),
      createState(0, [(0, 10), (3, 8)]),
      createState(0, [(0, 10), (3, 8), (15, 8)]),
      createState(0, [(0, 10), (3, 1), (15, 1)]),
      createState(99999, [(0, 1), (600, 2), (601, 900)]),
    ]) {
      final estimate = computeEstimate(state)!;
      final last = state[state.length - 1];
      expect(estimate.fastEdge.first,
          equals((last.timestamp, last.position + state.direction)));
      expect(estimate.slowEdge.first, equals((last.timestamp, last.position)));
      expect(estimate.fastEdge.last, equals((estimate.earliest, state.target)));
      expect(estimate.slowEdge.last, equals((estimate.latest, state.target)));

      for (final edge in [estimate.fastEdge, estimate.slowEdge]) {
        for (var i = 1; i < edge.length; i++) {
          expect(edge[i].$1.isBefore(edge[i - 1].$1), isFalse);
        }
      }
    }
  });

  /// Where the average pace line is at some point in time
  double paceAt(EtaState state, num minute) {
    final [(t0, p0), (t1, p1)] = computeEstimate(state)!.averagePace;
    final ms = minute * 60000 - t0.millisecondsSinceEpoch;
    return p0 + (p1 - p0) * ms / t1.difference(t0).inMilliseconds;
  }

  test('A long wait slows the pace down, a short one does not', () {
    final observations = [(0, 30), (6, 26), (13, 20), (16, 17)];

    // Half way through 17 when we first saw it
    final short = createState(0, [...observations, (16.5, 17)]);
    expect(paceAt(short, 16), closeTo(16.5, 0.001));

    // Just about to leave 17 when we last saw it
    final long = createState(0, [...observations, (28, 17)]);
    expect(paceAt(long, 28), closeTo(16, 0.001));
  });

  test('The end of a long wait hardly changes the estimate', () {
    final observations = [(0, 30), (6, 26), (13, 20), (16, 17), (28, 17)];
    final waiting = computeEstimate(createState(0, observations))!;
    final after = computeEstimate(createState(0, [...observations, (29, 16)]))!;
    for (final difference in [
      after.earliest.difference(waiting.earliest),
      after.latest.difference(waiting.latest)
    ]) {
      expect(difference.abs(), lessThan(const Duration(minutes: 5)));
    }
  });

  test('Average pace goes from the first observation to the target', () {
    final up = createState(123, [(0, 53), (6, 60), (15, 66)]);
    expect(computeEstimate(up)!.averagePace.first,
        equals((up[0].timestamp, 53.5)));
    expect(paceAt(up, 15), closeTo(66.5, 0.001));
    expect(computeEstimate(up)!.averagePace.last.$2, equals(123));

    final down = createState(0, [(0, 10), (3, 8)]);
    expect(computeEstimate(down)!.averagePace.first,
        equals((down[0].timestamp, 9.5)));
    expect(paceAt(down, 3), closeTo(7.5, 0.001));
    expect(computeEstimate(down)!.averagePace.last.$2, equals(0));
  });

  test('Average pace gets to the target inside of the ETA range', () {
    final random = Random(1);
    for (var i = 0; i < 1000; i++) {
      final observations = [(0, 0)];
      while (observations.length < 6) {
        final (minute, position) = observations.last;
        observations.add((
          minute + 1 + random.nextInt(10),
          position + max(0, random.nextInt(16) - 6)
        ));
      }
      if (observations.last.$2 == 0) continue;

      final estimate = computeEstimate(createState(60, observations))!;
      final arrival = estimate.averagePace.last.$1;
      expect(arrival.isBefore(estimate.earliest), isFalse);
      expect(arrival.isAfter(estimate.latest), isFalse);
    }
  });

  test('There is nothing to extrapolate after arriving', () {
    final state = createState(0, [(0, 5), (3, 3), (6, 0)]);
    final estimate = computeEstimate(state)!;
    expect(estimate.fastEdge, isEmpty);
    expect(estimate.slowEdge, isEmpty);
    expect(paceAt(state, 6), closeTo(-0.5, 0.001));
    expect(estimate.averagePace.last.$2, equals(0));
  });

  test('Starting at the target gives no estimate', () {
    expect(computeEstimate(createState(3, [(0, 3), (5, 2)])), isNull);
  });

  test('An extremely uneven pace gives a sane range', () {
    for (final state in [
      createState(31, [(0, 1), (20, 2), (21, 30)]),
      createState(60, [(0, 1), (30, 2), (32, 50)]),
      createState(1000, [(0, 1), (600, 2), (600.01, 999)]),
    ]) {
      final estimate = computeEstimate(state)!;
      final soFar = state.last.timestamp.difference(state[0].timestamp);
      expect(estimate.latest.difference(state.last.timestamp),
          lessThan(soFar * 20));
    }
  });

  test('Reaching or passing the target means we are there', () {
    for (final position in [4, 5]) {
      final state = createState(4, [(0, 1), (2, 3), (3, position)]);
      final estimate = computeEstimate(state)!;
      expect(estimate.earliest, equals(state.last.timestamp));
      expect(estimate.latest, equals(state.last.timestamp));
    }
  });
}
