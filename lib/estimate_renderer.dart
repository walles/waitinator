import 'package:intl/intl.dart';

class EstimateRenderer {
  final DateTime startedQueueing;
  final DateTime earliest;
  final DateTime latest;
  final DateTime? _now;
  final int _target;
  final Duration _fastIteration;
  final Duration _slowIteration;

  /// The average pace so far, as the (time, position) end points of a line from
  /// the first observation to the last one.
  final List<(DateTime, double)> averagePace;

  /// The highest progress we believe in at different points in time, as
  /// (time, position). Starts at the last observation and ends by reaching the
  /// target at [earliest]. Empty if we have already arrived.
  final List<(DateTime, double)> fastEdge;

  /// Like [fastEdge], but for the lowest progress. Ends by reaching the target
  /// at [latest].
  final List<(DateTime, double)> slowEdge;

  static final hhmm = DateFormat.Hm();

  /// The [startedQueueing] parameter is when the user first entered the queue.
  ///
  /// The [now] parameter overrides using DateTime.now() in toString(), and is
  /// used in testing.
  ///
  /// [earliest] and [latest] are the estimated time range when the user will
  /// reach the target.
  ///
  /// [_iterLow] and [_iterHigh] are the lowest and highest estimates for the
  /// per-iteration duration
  EstimateRenderer(this.startedQueueing, this.earliest, this.latest,
      this._target, this._fastIteration, this._slowIteration,
      {DateTime? now,
      this.averagePace = const [],
      this.fastEdge = const [],
      this.slowEdge = const []})
      : _now = now;

  /// Returns a multiline description on when this will happen
  @override
  String toString() {
    final now = _now ?? DateTime.now();

    if (earliest.isBefore(now) && now.isBefore(latest)) {
      return _toInBetweenString(now);
    }

    if (!now.isBefore(latest)) {
      return _toAfterString(now);
    }

    final remainingLow = earliest.difference(now);
    final remainingHigh = latest.difference(now);
    final totalLow = earliest.difference(startedQueueing);
    final totalHigh = latest.difference(startedQueueing);

    final renderedLow =
        "${renderDuration(remainingLow)}, at ${hhmm.format(earliest)}";
    final renderedHigh =
        "${renderDuration(remainingHigh)}, at ${hhmm.format(latest)}";
    var renderedArrival = "between $renderedLow\nand $renderedHigh";
    if (renderedLow == renderedHigh) {
      renderedArrival = renderedLow;
    }

    return "You will get to $_target in\n"
        "$renderedArrival\n"
        "for a total queue time of ${renderDurationRange(totalLow, totalHigh)}.\n"
        "Iteration time is ${renderDurationRange(_fastIteration, _slowIteration)}.";
  }

  /// We are in between the earliest and latest estimates, only present the
  /// latest one.
  String _toInBetweenString(DateTime now) {
    final remaining = latest.difference(now);
    final total = latest.difference(startedQueueing);
    return "You will get to $_target in\n"
        "${renderDuration(remaining)}, at ${hhmm.format(latest)}\n"
        "for a total queue time of ${renderDuration(total)}.\n"
        "Iteration time is ${renderDurationRange(_fastIteration, _slowIteration)}.";
  }

  /// We are past the latest estimate, present how far back that was.
  String _toAfterString(DateTime now) {
    final ago = now.difference(latest);
    final total = latest.difference(startedQueueing);
    return "You should have arrived at $_target\n"
        "${renderDuration(ago)} ago, at ${hhmm.format(latest)}\n"
        "for a total queue time of ${renderDuration(total)}.\n"
        "Iteration time was ${renderDurationRange(_fastIteration, _slowIteration)}.";
  }

  /// Either "1min-3min" or just "3min" if both render the same
  static String renderDurationRange(Duration low, Duration high) {
    if (low.inMinutes < 3 && high.inMinutes == 3) {
      // Special case: "2m59s-3m00s" rather than "2m59s-3min"
      final lowSecondsLeft = low.inSeconds - low.inMinutes * 60;
      final paddedLowSecondsLeft = lowSecondsLeft.toString().padLeft(2, '0');
      final highSecondsLeft = high.inSeconds - high.inMinutes * 60;
      final paddedHighSecondsLeft = highSecondsLeft.toString().padLeft(2, '0');

      return "${low.inMinutes}m${paddedLowSecondsLeft}s-"
          "${high.inMinutes}m${paddedHighSecondsLeft}s";
    }

    final renderedLow = renderDuration(low);
    final renderedHigh = renderDuration(high);
    if (renderedLow == renderedHigh) {
      return renderedLow;
    }
    return "$renderedLow-$renderedHigh";
  }

  // "3h2min", "14min" or "33s" depending on how long the duration is
  static String renderDuration(Duration duration) {
    var minutesLeft = duration.inMinutes;
    if (minutesLeft >= 60) {
      final int hoursLeft = minutesLeft ~/ 60;
      final int actualMinutesLeft = minutesLeft - hoursLeft * 60;
      final String paddedMinutes = actualMinutesLeft.toString().padLeft(2, '0');
      return "${hoursLeft}h${paddedMinutes}m";
    }

    if (minutesLeft >= 3) {
      return "${minutesLeft}min";
    }

    var secondsLeft = duration.inSeconds;
    if (secondsLeft >= 60) {
      final int actualSecondsLeft = secondsLeft - minutesLeft * 60;
      final String paddedSeconds = actualSecondsLeft.toString().padLeft(2, '0');
      return "${minutesLeft}m${paddedSeconds}s";
    }

    return "${duration.inSeconds}s";
  }
}
