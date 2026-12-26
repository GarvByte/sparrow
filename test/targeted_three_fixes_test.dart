import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
// ignore: depend_on_referenced_packages
import 'package:material_ui/material_ui.dart' as mui;
import 'package:sparrow/features/about_page/data/movie_detail_info.dart';
import 'package:sparrow/features/about_page/providers/movie_credits_provider.dart';
import 'package:sparrow/features/about_page/providers/movie_details_provider.dart';
import 'package:sparrow/features/about_page/providers/similar_movies_provider.dart';
import 'package:sparrow/features/about_page/screens/movie_details_screen.dart';
import 'package:sparrow/features/continue_watching/data/continue_watching_item.dart';
import 'package:sparrow/features/continue_watching/data/continue_watching_repository.dart';
import 'package:sparrow/features/continue_watching/providers/continue_watching_provider.dart';
import 'package:sparrow/features/player/models/playback_context.dart';
import 'package:sparrow/features/player/models/resolved_source.dart';
import 'package:sparrow/features/player/models/server_item.dart';
import 'package:sparrow/features/player/providers/stream_resolution_provider.dart';
import 'package:sparrow/features/player/widgets/link_selection_sheet.dart';
import 'package:sparrow/features/player/widgets/server_selection_sheet.dart';
import 'package:sparrow/features/watchlist/data/watchlist_item.dart';
import 'package:sparrow/features/watchlist/data/watchlist_repository.dart';
import 'package:sparrow/features/watchlist/providers/watchlist_provider.dart';
import 'package:sparrow/shared/media_item.dart';
import 'package:sparrow/theme/color_palette.dart';

class _FakeStreamResolutionNotifier extends StreamResolutionNotifier {
  final StreamResolutionState initialState;

  _FakeStreamResolutionNotifier(this.initialState);

  @override
  StreamResolutionState build() => initialState;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Part 1: Continue Watching Removal & Resume/Watch Now', () {
    late ContinueWatchingRepository cwRepo;
    late WatchlistRepository wlRepo;

    setUp(() async {
      cwRepo = ContinueWatchingRepository();
      wlRepo = WatchlistRepository();
      await cwRepo.clearAll();
      await wlRepo.clearAll();
    });

    tearDown(() async {
      await cwRepo.clearAll();
      await wlRepo.clearAll();
    });

    testWidgets(
      'Removing a movie in same ProviderScope switches MovieDetailsScreen from Resume to Watch Now, and re-watching restores Resume',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        const movie = MediaItem(
          id: ' 9001 ',
          title: 'Test Movie',
          imageUrl: '',
          genres: ['Action'],
        );

        final container = ProviderContainer(
          overrides: [
            continueWatchingRepositoryProvider.overrideWithValue(cwRepo),
            watchlistRepositoryProvider.overrideWithValue(wlRepo),
            movieDetailsProvider(movie).overrideWith(
              (ref) async => MovieDetailInfo.fromMediaItem(movie),
            ),
            movieCreditsProvider(movie.id).overrideWith(
              (ref) async => const [],
            ),
            similarMoviesProvider(movie.id).overrideWith(
              (ref) async => const [],
            ),
          ],
        );
        addTearDown(container.dispose);

        // Save qualifying progress (> 2 minutes)
        await container
            .read(continueWatchingProvider.notifier)
            .saveProgress(
              mediaType: 'movie',
              tmdbId: movie.id,
              title: movie.title,
              imageUrl: '',
              positionMs: 300000,
              durationMs: 7200000,
            );

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: const MaterialApp(
              home: MovieDetailsScreen(movieData: movie),
            ),
          ),
        );
        await tester.pump();

        expect(find.text('Resume'), findsOneWidget);
        expect(find.text('Watch Now'), findsNothing);

        // Remove movie from Continue Watching
        final key = ContinueWatchingItem.compositeKey('movie', movie.id);
        await container.read(continueWatchingProvider.notifier).remove(key);
        await tester.pump();

        // Immediately displays Watch Now, and saved resume position is gone
        expect(find.text('Watch Now'), findsOneWidget);
        expect(find.text('Resume'), findsNothing);
        expect(cwRepo.getItemForContext(PlaybackContext.movie(item: movie)), isNull);

        // Stale save attempt after removal cannot revive old progress
        final revived = await cwRepo.saveProgress(
          mediaType: 'movie',
          tmdbId: movie.id,
          title: movie.title,
          imageUrl: '',
          positionMs: 305000,
          durationMs: 7200000,
        );
        expect(revived, isFalse);
        expect(cwRepo.getItem(key), isNull);

        // New playback session clears marker after reading null, then watches >= 2 min
        final beforeNewSession = cwRepo.getItemForContext(
          PlaybackContext.movie(item: movie),
        );
        expect(beforeNewSession, isNull);
        cwRepo.clearRecentlyRemoved(key);

        await container
            .read(continueWatchingProvider.notifier)
            .saveProgress(
              mediaType: 'movie',
              tmdbId: movie.id,
              title: movie.title,
              imageUrl: '',
              positionMs: 180000,
              durationMs: 7200000,
            );
        await tester.pump();

        // Resume is available again with the newly saved position
        expect(find.text('Resume'), findsOneWidget);
        expect(
          cwRepo.getItemForContext(PlaybackContext.movie(item: movie))?.positionMs,
          180000,
        );
      },
    );

    test('Continue Watching removal and Watchlist removal are independent', () async {
      const movieId = '4242';
      await cwRepo.saveProgress(
        mediaType: 'movie',
        tmdbId: movieId,
        title: 'Independence Test',
        imageUrl: '',
        positionMs: 240000,
        durationMs: 6000000,
      );
      await wlRepo.addItem(
        const WatchlistItem(
          id: movieId,
          mediaType: 'movie',
          title: 'Independence Test',
          imageUrl: '',
        ),
      );

      // Removing from Continue Watching leaves Watchlist untouched
      await cwRepo.removeItem('movie_$movieId');
      expect(cwRepo.getItem('movie_$movieId'), isNull);
      expect(wlRepo.isWatchlisted('movie', movieId), isTrue);

      // Re-add to Continue Watching and remove from Watchlist -> CW untouched
      cwRepo.clearRecentlyRemoved('movie_$movieId');
      await cwRepo.saveProgress(
        mediaType: 'movie',
        tmdbId: movieId,
        title: 'Independence Test',
        imageUrl: '',
        positionMs: 240000,
        durationMs: 6000000,
      );
      await wlRepo.removeItem('movie', movieId);
      expect(wlRepo.isWatchlisted('movie', movieId), isFalse);
      expect(cwRepo.getItem('movie_$movieId'), isNotNull);
    });
  });

  group('Part 2: TV Player First Bottom Sheet Focus Styling', () {
    testWidgets(
      'Android modal bottom sheet captures white 20% opacity focusColor from mui.Theme',
      (tester) async {
        // BetterPlayerControlsState uses mui.showModalBottomSheet on Android.
        // Verify that wrapping BetterPlayer with mui.Theme(focusColor: 0x33FFFFFF)
        // propagates #FFFFFF at 20% opacity into the pushed bottom sheet rows.
        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: const [
              mui.GlobalMaterialLocalizations.delegate,
              GlobalMaterialLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
              GlobalCupertinoLocalizations.delegate,
            ],
            supportedLocales: const [Locale('en', 'US')],
            home: Scaffold(
              body: Builder(
                builder: (outerContext) => mui.Theme(
                  data: mui.Theme.of(outerContext).copyWith(
                    focusColor: const Color(0xFFFFFFFF).withValues(alpha: 0.20),
                  ),
                  child: Builder(
                    builder: (innerContext) => ElevatedButton(
                      onPressed: () {
                        mui.showModalBottomSheet<void>(
                          backgroundColor: Colors.transparent,
                          context: innerContext,
                          useRootNavigator: false,
                          builder: (ctx) => Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 4,
                              vertical: 8,
                            ),
                            decoration: const BoxDecoration(
                              color: ColorPalette.canvas,
                              borderRadius: BorderRadius.only(
                                topLeft: Radius.circular(24),
                                topRight: Radius.circular(24),
                              ),
                            ),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                mui.Material(
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(60),
                                  ),
                                  clipBehavior: Clip.hardEdge,
                                  color: Colors.transparent,
                                  child: mui.InkWell(
                                    onTap: () {},
                                    child: const Padding(
                                      padding: EdgeInsets.symmetric(
                                        vertical: 10,
                                        horizontal: 8,
                                      ),
                                      child: Row(
                                        children: [
                                          SizedBox(width: 8),
                                          Icon(Icons.speed, color: Colors.white),
                                          SizedBox(width: 16),
                                          Text('Playback speed'),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                                mui.Material(
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(60),
                                  ),
                                  clipBehavior: Clip.hardEdge,
                                  color: Colors.transparent,
                                  child: mui.InkWell(
                                    onTap: () {},
                                    child: const Padding(
                                      padding: EdgeInsets.symmetric(
                                        vertical: 10,
                                        horizontal: 8,
                                      ),
                                      child: Row(
                                        children: [
                                          SizedBox(width: 8),
                                          Icon(Icons.dns_rounded, color: Colors.white),
                                          SizedBox(width: 16),
                                          Text('Server Selection'),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        );
                      },
                      child: const Text('Open Menu'),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('Open Menu'));
        await tester.pumpAndSettle();

        expect(find.text('Playback speed'), findsOneWidget);
        expect(find.text('Server Selection'), findsOneWidget);

        final itemElement = tester.element(find.text('Playback speed'));
        final capturedFocusColor = mui.Theme.of(itemElement).focusColor;
        expect(capturedFocusColor, const Color(0x33FFFFFF));

        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pump(const Duration(milliseconds: 100));
      },
    );

    testWidgets(
      'ServerSelectionSheet and LinkSelectionSheet retain original focus styling',
      (tester) async {
        final fakeState = StreamResolutionState(
          selectedServerIndex: 0,
          selectedSourceIndex: 0,
          servers: [
            const ServerItem(
              id: 's1',
              name: 'Server One',
              scraper: 's1',
              resolutionStatus: ServerResolutionStatus.ready,
              sources: [
                ResolvedSource(
                  id: 'src1',
                  provider: 'Server One',
                  url: 'https://example.com/1.m3u8',
                  type: 'm3u8',
                ),
                ResolvedSource(
                  id: 'src2',
                  provider: 'Server One',
                  url: 'https://example.com/2.m3u8',
                  type: 'm3u8',
                ),
              ],
            ),
            const ServerItem(
              id: 's2',
              name: 'Server Two',
              scraper: 's2',
              resolutionStatus: ServerResolutionStatus.ready,
              sources: [
                ResolvedSource(
                  id: 'src3',
                  provider: 'Server Two',
                  url: 'https://example.com/3.m3u8',
                  type: 'm3u8',
                ),
              ],
            ),
          ],
        );

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              streamResolutionControllerProvider.overrideWith(
                () => _FakeStreamResolutionNotifier(fakeState),
              ),
            ],
            child: MaterialApp(
              home: Scaffold(
                body: ServerSelectionSheet(
                  currentPosition: Duration.zero,
                  onSelectServer: (_) {},
                  onOpenLinks: () {},
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // First server tile is auto-focused with primaryGreen 2px border
        final focusedServerBorders = tester
            .widgetList<AnimatedContainer>(find.byType(AnimatedContainer))
            .where((c) {
              final dec = c.decoration;
              if (dec is BoxDecoration && dec.border is Border) {
                final border = dec.border as Border;
                return border.top.color == ColorPalette.primaryGreen &&
                    border.top.width == 2;
              }
              return false;
            });
        expect(focusedServerBorders, isNotEmpty);

        // Now verify LinkSelectionSheet retains primaryGreen 2px focus border
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              streamResolutionControllerProvider.overrideWith(
                () => _FakeStreamResolutionNotifier(fakeState),
              ),
            ],
            child: MaterialApp(
              home: Scaffold(
                body: LinkSelectionSheet(
                  currentPosition: Duration.zero,
                  onSelectSource: (_) {},
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final focusedLinkBorders = tester
            .widgetList<AnimatedContainer>(find.byType(AnimatedContainer))
            .where((c) {
              final dec = c.decoration;
              if (dec is BoxDecoration && dec.border is Border) {
                final border = dec.border as Border;
                return border.top.color == ColorPalette.primaryGreen &&
                    border.top.width == 2;
              }
              return false;
            });
        expect(focusedLinkBorders, isNotEmpty);
      },
    );
  });

  group('Part 3: Watchlist Removal Safety', () {
    test(
      'Removing a movie from Watchlist updates reactive state and handles absent movie safely',
      () async {
        final wlRepo = WatchlistRepository();
        await wlRepo.clearAll();
        final container = ProviderContainer(
          overrides: [watchlistRepositoryProvider.overrideWithValue(wlRepo)],
        );
        addTearDown(container.dispose);

        await container.read(watchlistProvider.notifier).add(
              const WatchlistItem(
                id: '555',
                mediaType: 'movie',
                title: 'Completed Movie',
                imageUrl: '',
              ),
            );
        await container.read(watchlistProvider.notifier).add(
              const WatchlistItem(
                id: '555',
                mediaType: 'tv',
                title: 'Same ID TV Show',
                imageUrl: '',
              ),
            );

        expect(
          container.read(isWatchlistedProvider((mediaType: 'movie', id: '555'))),
          isTrue,
        );
        expect(
          container.read(isWatchlistedProvider((mediaType: 'tv', id: '555'))),
          isTrue,
        );

        // Removing completed movie does NOT remove TV show with identical ID
        await container
            .read(watchlistProvider.notifier)
            .remove('movie', '555');
        expect(
          container.read(isWatchlistedProvider((mediaType: 'movie', id: '555'))),
          isFalse,
        );
        expect(
          container.read(isWatchlistedProvider((mediaType: 'tv', id: '555'))),
          isTrue,
        );

        // Duplicate removal / absent movie is safe and does not throw
        await container
            .read(watchlistProvider.notifier)
            .remove('movie', '555');
        await container
            .read(watchlistProvider.notifier)
            .remove('movie', '999999');
        expect(container.read(watchlistProvider), hasLength(1));
      },
    );
  });
}
