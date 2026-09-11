import 'dart:async';

import 'package:immich_mobile/domain/models/store.model.dart';
import 'package:immich_mobile/entities/store.entity.dart';
import 'package:logging/logging.dart';

/// Where [RemoteSyncFailureTracker] persists its consecutive-failure count. An
/// abstraction rather than a direct `Store` dependency so the tracker's tests
/// can run without a `StoreService` (see [InMemoryRemoteSyncFailureStore]).
abstract interface class RemoteSyncFailureStore {
  int get consecutiveFailures;
  Future<void> setConsecutiveFailures(int value);
}

class InMemoryRemoteSyncFailureStore implements RemoteSyncFailureStore {
  @override
  int consecutiveFailures = 0;

  @override
  Future<void> setConsecutiveFailures(int value) async => consecutiveFailures = value;
}

class StoreRemoteSyncFailureStore implements RemoteSyncFailureStore {
  const StoreRemoteSyncFailureStore();

  @override
  int get consecutiveFailures => Store.tryGet(StoreKey.dbPullConsecutiveFailures) ?? 0;

  @override
  Future<void> setConsecutiveFailures(int value) => Store.put(StoreKey.dbPullConsecutiveFailures, value);
}

/// Decides whether the remote pull is failing *consistently*. One transient
/// timeout or a brief network block should not light the backup badge; a
/// streak of [threshold] failed pulls in a row should.
///
/// The decision is synchronous, because the sync callbacks that feed it are
/// `void` and the UI state must be updated before the caller's `syncRemote()`
/// future completes. The streak is seeded from [RemoteSyncFailureStore] on
/// construction and written through on every change, so it survives app
/// restarts when backed by [StoreRemoteSyncFailureStore].
class RemoteSyncFailureTracker {
  static const int threshold = 3;

  final RemoteSyncFailureStore _store;
  final _log = Logger('RemoteSyncFailureTracker');
  int _consecutiveFailures;

  RemoteSyncFailureTracker(this._store) : _consecutiveFailures = _store.consecutiveFailures;

  int get consecutiveFailures => _consecutiveFailures;

  bool get isFailing => _consecutiveFailures >= threshold;

  /// Records one pull result and returns whether the pull should now be
  /// reported as failing. Success resets the streak; a failure extends it.
  bool record(bool success) {
    final count = success ? 0 : _consecutiveFailures + 1;
    _consecutiveFailures = count;
    unawaited(_store.setConsecutiveFailures(count));
    if (!success && count == threshold) {
      _log.warning('Remote pull has failed $count times in a row; reporting sync as failing');
    }
    return isFailing;
  }
}
