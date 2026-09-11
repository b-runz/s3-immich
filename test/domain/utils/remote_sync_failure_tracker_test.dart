import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/domain/utils/remote_sync_failure_tracker.dart';

void main() {
  late InMemoryRemoteSyncFailureStore store;
  late RemoteSyncFailureTracker tracker;

  setUp(() {
    store = InMemoryRemoteSyncFailureStore();
    tracker = RemoteSyncFailureTracker(store);
  });

  test('a single failed pull does not light the badge', () async {
    expect(tracker.record(false), isFalse);
    expect(tracker.isFailing, isFalse);
  });

  test('the third consecutive failed pull lights the badge', () async {
    expect(tracker.record(false), isFalse);
    expect(tracker.record(false), isFalse);
    expect(tracker.record(false), isTrue);
    expect(tracker.isFailing, isTrue);
  });

  test('failures past the threshold keep the badge lit', () async {
    for (var i = 0; i < 3; i++) {
      tracker.record(false);
    }
    expect(tracker.record(false), isTrue);
  });

  test('a successful pull resets the count and clears the badge', () async {
    tracker.record(false);
    tracker.record(false);
    expect(tracker.record(true), isFalse);
    expect(tracker.isFailing, isFalse);
    expect(store.consecutiveFailures, 0);
    // The streak starts over: two more failures are still under the threshold.
    expect(tracker.record(false), isFalse);
    expect(tracker.record(false), isFalse);
  });

  test('a lit badge is cleared by the next successful pull', () async {
    for (var i = 0; i < 3; i++) {
      tracker.record(false);
    }
    expect(tracker.record(true), isFalse);
    expect(tracker.isFailing, isFalse);
  });

  test('the count is read back from the store, so a streak survives a restart', () async {
    await store.setConsecutiveFailures(2);
    final restarted = RemoteSyncFailureTracker(store);
    expect(restarted.isFailing, isFalse);
    expect(restarted.record(false), isTrue);
    expect(store.consecutiveFailures, 3);
  });
}
