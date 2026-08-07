import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:mocktail/mocktail.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/search_result.model.dart';
import 'package:immich_mobile/domain/services/search.service.dart';
import 'package:immich_mobile/models/search/search_filter.model.dart';
import 'package:immich_mobile/presentation/pages/search/paginated_search.provider.dart';
import 'package:immich_mobile/providers/infrastructure/search.provider.dart';

class MockSearchService extends Mock implements SearchService {}

// SearchFilter.operator== takes a `covariant` parameter, which mocktail's
// `any()` matcher can't satisfy against a real instance — register a Fake
// instead (see https://github.com/felangel/mocktail/issues covariant ==
// incompatibility).
class _SearchFilterFake extends Fake implements SearchFilter {}

SearchFilter _filter() => SearchFilter(
  people: {},
  location: SearchLocationFilter(),
  camera: SearchCameraFilter(),
  date: SearchDateFilter(),
  display: SearchDisplayFilters(isNotInAlbum: false, isArchive: false, isFavorite: false),
  rating: SearchRatingFilter(),
  mediaType: AssetType.other,
  tagIds: [],
);

void main() {
  late MockSearchService searchService;
  late ProviderContainer container;

  setUpAll(() {
    registerFallbackValue(_SearchFilterFake());
  });

  setUp(() {
    searchService = MockSearchService();
    container = ProviderContainer(overrides: [searchServiceProvider.overrideWithValue(searchService)]);
  });

  tearDown(() => container.dispose());

  test('a search that never completes eventually resets isLoading and unblocks future searches', () {
    var callCount = 0;
    final stuckCompleter = Completer<SearchResult?>();
    when(() => searchService.search(any(), any())).thenAnswer((_) {
      callCount++;
      // First call hangs forever; later calls resolve normally.
      return callCount == 1
          ? stuckCompleter.future
          : Future.value(const SearchResult(assets: [], nextPage: null));
    });

    fakeAsync((async) {
      final notifier = container.read(paginatedSearchProvider.notifier);
      unawaited(notifier.search(_filter()));

      async.elapse(const Duration(milliseconds: 100));
      expect(container.read(paginatedSearchProvider).isLoading, isTrue);

      async.elapse(const Duration(seconds: 30));
      expect(container.read(paginatedSearchProvider).isLoading, isFalse);

      unawaited(notifier.search(_filter()));
      async.elapse(const Duration(milliseconds: 100));

      expect(callCount, 2);
    });
  });
}
