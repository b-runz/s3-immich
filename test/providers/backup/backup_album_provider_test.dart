import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/domain/models/album/local_album.model.dart';
import 'package:immich_mobile/providers/backup/backup_album.provider.dart';
import 'package:mocktail/mocktail.dart';

import '../../domain/service.mock.dart';

void main() {
  late MockLocalAlbumService mockLocalAlbumService;
  late MockLocalSyncService mockLocalSyncService;
  late BackupAlbumNotifier sut;

  final testAlbum = LocalAlbum(
    id: 'album-1',
    name: 'Test Album',
    updatedAt: DateTime(2023),
    backupSelection: BackupSelection.none,
  );

  setUpAll(() {
    registerFallbackValue(LocalAlbum(id: 'fallback', name: 'fallback', updatedAt: DateTime.timestamp()));
  });

  setUp(() {
    mockLocalAlbumService = MockLocalAlbumService();
    mockLocalSyncService = MockLocalSyncService();

    // Returning [testAlbum] (rather than []) lets the state-mutation assertion below be
    // meaningful: BackupAlbumNotifier.selectAlbum() only updates albums already present in
    // state, it doesn't insert new ones. Calling getAll() again (awaited) in the test body
    // avoids racing the constructor's un-awaited getAll() call for this same stub.
    when(() => mockLocalAlbumService.getAll(sortBy: any(named: 'sortBy'))).thenAnswer((_) async => [testAlbum]);
    when(() => mockLocalAlbumService.update(any())).thenAnswer((_) async {});
    when(() => mockLocalSyncService.addAlbum(any())).thenAnswer((_) async {});

    sut = BackupAlbumNotifier(mockLocalAlbumService, mockLocalSyncService);
  });

  test('selectAlbum triggers an on-demand asset sync for that album', () async {
    await sut.getAll();
    await sut.selectAlbum(testAlbum);

    verify(
      () => mockLocalSyncService.addAlbum(
        any(that: predicate((LocalAlbum a) => a.id == testAlbum.id && a.backupSelection == BackupSelection.selected)),
      ),
    ).called(1);

    expect(sut.state.any((a) => a.id == testAlbum.id && a.backupSelection == BackupSelection.selected), isTrue);
  });

  test('selectAlbum persists the selection durably even if addAlbum throws', () async {
    when(() => mockLocalSyncService.addAlbum(any())).thenThrow(Exception('native fetch failed'));

    await sut.getAll();
    await sut.selectAlbum(testAlbum);

    verify(
      () => mockLocalAlbumService.update(
        any(that: predicate((LocalAlbum a) => a.id == testAlbum.id && a.backupSelection == BackupSelection.selected)),
      ),
    ).called(1);

    verify(
      () => mockLocalSyncService.addAlbum(
        any(that: predicate((LocalAlbum a) => a.id == testAlbum.id && a.backupSelection == BackupSelection.selected)),
      ),
    ).called(1);
  });
}
