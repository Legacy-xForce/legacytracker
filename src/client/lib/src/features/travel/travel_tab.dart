import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/formatters.dart';
import '../../core/segmented_control.dart';
import '../../core/widgets.dart';
import '../../core/periods.dart';
import '../../data/models/leaderboard_entry.dart';
import '../../data/models/user_model.dart';
import '../../data/network/leaderboard_service.dart';
import '../../data/network/mapbox_token_service.dart';
import '../../data/network/ride_service.dart';
import '../checkpoints/checkpoints_provider.dart';
import '../tracking/tracking_controller.dart';
import '../tracking/widgets/location_history_screen.dart';
import '../tracking/widgets/user_avatar.dart';
import 'ride_planner_controller.dart';
import 'ride_planner_screen.dart';
import 'travel_skeleton.dart';
import '../../core/tokens.dart';
import '../../core/palette.dart';

/// The travel leaderboard: who went furthest this week, this month or over
/// a picked range, with each person's moving time and speeds.
class TravelTab extends StatefulWidget {
  const TravelTab({
    super.key,
    required this.isActive,
    required this.selfId,
    required this.baseUrl,
    required this.getAccessToken,
    @visibleForTesting this.service,
    @visibleForTesting this.withMap = true,
  });

  /// The tab sits in an IndexedStack: it loads when first shown and
  /// refreshes each time it's shown again.
  final bool isActive;
  final String selfId;
  final String baseUrl;
  final String? Function() getAccessToken;
  final LeaderboardService? service;

  /// Tests turn the planner's map off: it is a native platform view.
  final bool withMap;

  @override
  State<TravelTab> createState() => _TravelTabState();
}

class _TravelTabState extends State<TravelTab> {
  // Gold, silver, bronze for the podium.
  static const _medals = AppPalette.medals;

  late final LeaderboardService _service;
  Period _period = Period.containing(PeriodKind.week, DateTime.now());
  List<LeaderboardEntry>? _entries;
  bool _failed = false;
  // Answers to superseded requests (a quick tap through weeks) must not land.
  int _request = 0;

  @override
  void initState() {
    super.initState();
    _service = widget.service ?? LeaderboardService(baseUrl: widget.baseUrl);
    if (widget.isActive) _load();
  }

  @override
  void didUpdateWidget(covariant TravelTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isActive && !oldWidget.isActive) _load();
  }

  @override
  void dispose() {
    // Only close the client this tab created; a passed-in one is the
    // caller's to dispose.
    if (widget.service == null) _service.close();
    super.dispose();
  }

  Future<void> _load([Period? next]) async {
    final token = widget.getAccessToken();
    final mine = ++_request;
    setState(() {
      _period = next ?? _period;
      _entries = null;
      _failed = false;
    });
    if (token == null) {
      setState(() {
        _failed = true;
      });
      return;
    }
    try {
      final entries = await _service.fetch(
        token,
        from: _period.from,
        to: _period.to,
      );
      if (!mounted || mine != _request) return;
      setState(() {
        _entries = entries;
      });
    } catch (_) {
      if (!mounted || mine != _request) return;
      setState(() {
        _failed = true;
      });
    }
  }

  Future<void> _pickRange() async {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final picked = await showDateRangePicker(
      context: context,
      firstDate: DateTime(today.year - 5),
      lastDate: today,
      initialDateRange: _period.kind == PeriodKind.custom
          ? DateTimeRange(
              start: _period.from,
              end: _period.lastDay.isAfter(today) ? today : _period.lastDay,
            )
          : null,
      helpText: 'Pick the days to rank',
      saveText: 'Show',
    );
    if (picked == null || !mounted) return;
    final period = Period.custom(picked.start, picked.end);
    if (period.days > Period.maxDays) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Pick at most ${Period.maxDays} days.')),
      );
      return;
    }
    _load(period);
  }

  void _setKind(PeriodKind kind) {
    if (kind == _period.kind) return;
    if (kind == PeriodKind.custom) {
      _pickRange();
      return;
    }
    _load(Period.containing(kind, DateTime.now()));
  }

  void _openRidePlanner() {
    // The roster and the checkpoints come from the app's providers; without
    // them (a bare test tree) the planner has no one to plan with.
    final tracking = context.read<TrackingController?>();
    final checkpoints = context.read<CheckpointsProvider?>();
    final service = RideService(baseUrl: widget.baseUrl);
    final tokens = widget.withMap
        ? MapboxTokenService(
            baseUrl: widget.baseUrl,
            getAccessToken: widget.getAccessToken,
          )
        : null;
    final controller = RidePlannerController(
      service: service,
      getAccessToken: widget.getAccessToken,
      self:
          tracking?.selfProfile ?? UserProfile(id: widget.selfId, name: 'You'),
      peers: tracking?.peers ?? const [],
      checkpoints: checkpoints?.checkpoints ?? const [],
      selfHomeCheckpointId: checkpoints?.homeCheckpointId,
    );
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => RidePlannerScreen(
          controller: controller,
          tracking: tracking,
          tokenService: tokens,
          onClosed: () {
            service.close();
            tokens?.dispose();
          },
        ),
      ),
    );
  }

  /// A ranked person's own trips: the same history screen the map drawer opens.
  void _openHistory(LeaderboardEntry entry) {
    final accessToken = widget.getAccessToken();
    if (accessToken == null) return;
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => LocationHistoryScreen(
          user: UserProfile(id: entry.userId, name: entry.name),
          baseUrl: widget.baseUrl,
          accessToken: accessToken,
          canDelete: entry.userId == widget.selfId,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final entries = _entries;
    final trips = entries?.fold<int>(0, (sum, e) => sum + e.tripCount) ?? 0;
    final distance =
        entries?.fold<double>(0, (sum, e) => sum + e.distanceMeters) ?? 0;
    final leader = entries == null || entries.isEmpty
        ? 0.0
        : entries.first.distanceMeters;

    return SafeArea(
      bottom: false,
      child: RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 32),
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    'Travel',
                    style: theme.textTheme.headlineSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                FilledButton.icon(
                  onPressed: _openRidePlanner,
                  // Compact pill so it sits beside the page title.
                  style: FilledButton.styleFrom(
                    minimumSize: const Size(0, 44),
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    shape: const StadiumBorder(),
                  ),
                  icon: const Icon(
                    Icons.directions_car_filled_rounded,
                    size: 18,
                  ),
                  label: const Text('Plan Group Ride'),
                ),
              ],
            ),
            const SizedBox(height: 16),
            AppSegmentedControl<PeriodKind>(
              options: const [
                SegmentOption(value: PeriodKind.week, label: 'Week'),
                SegmentOption(value: PeriodKind.month, label: 'Month'),
                SegmentOption(
                  value: PeriodKind.custom,
                  label: 'Custom',
                  icon: Icons.date_range_rounded,
                ),
              ],
              selected: _period.kind,
              onSelected: _setKind,
            ),
            const SizedBox(height: 12),
            _PeriodCard(
              period: _period,
              onShift: (delta) => _load(_period.shift(delta)),
              onEdit: _period.kind == PeriodKind.custom ? _pickRange : null,
            ),
            const SizedBox(height: 20),
            if (_failed)
              MessageState(
                icon: Icons.cloud_off_rounded,
                text: 'Couldn\'t load the leaderboard.',
                action: TextButton(
                  onPressed: _load,
                  child: const Text('Retry'),
                ),
              )
            else if (entries == null)
              const _LeaderboardSkeleton()
            else if (trips == 0)
              const MessageState(
                icon: Icons.directions_car_rounded,
                text: 'Nobody travelled in this period.',
              )
            else
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(4, 0, 4, 12),
                    child: Text(
                      '${formatDistance(distance)} together · '
                      '$trips ${trips == 1 ? 'trip' : 'trips'}',
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                  for (final entry in entries) ...[
                    _EntryCard(
                      // Each card follows its person when the order changes.
                      key: ValueKey(entry.userId),
                      entry: entry,
                      isSelf: entry.userId == widget.selfId,
                      share: leader > 0 ? entry.distanceMeters / leader : 0,
                      medal: entry.rank <= 3 && entry.tripCount > 0
                          ? _medals[entry.rank - 1]
                          : null,
                      onTap: () => _openHistory(entry),
                    ),
                    const SizedBox(height: 10),
                  ],
                ],
              ),
          ],
        ),
      ),
    );
  }
}

class _PeriodCard extends StatelessWidget {
  const _PeriodCard({
    required this.period,
    required this.onShift,
    required this.onEdit,
  });

  final Period period;
  final ValueChanged<int> onShift;

  /// Custom ranges reopen the picker from their label.
  final VoidCallback? onEdit;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final noun = period.kind == PeriodKind.custom ? 'range' : period.kind.name;
    final label = Text(
      formatPeriod(period),
      textAlign: TextAlign.center,
      style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
    );
    return Card(
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          const SizedBox(height: 3),
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 4, 8, 6),
            child: Row(
              children: [
                IconButton(
                  tooltip: 'Previous $noun',
                  onPressed: () => onShift(-1),
                  icon: const Icon(Icons.chevron_left_rounded),
                ),
                Expanded(
                  child: onEdit == null
                      ? label
                      : TextButton.icon(
                          onPressed: onEdit,
                          icon: const Icon(
                            Icons.edit_calendar_rounded,
                            size: 18,
                          ),
                          label: label,
                          style: TextButton.styleFrom(
                            foregroundColor: theme.colorScheme.onSurface,
                          ),
                        ),
                ),
                IconButton(
                  tooltip: 'Next $noun',
                  onPressed: period.isCurrentOrLater()
                      ? null
                      : () => onShift(1),
                  icon: const Icon(Icons.chevron_right_rounded),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _LeaderboardSkeleton extends StatelessWidget {
  const _LeaderboardSkeleton();

  @override
  Widget build(BuildContext context) => Semantics(
    label: 'Loading travel',
    liveRegion: true,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Padding(
          padding: EdgeInsets.fromLTRB(4, 3, 4, 15),
          child: TravelSkeletonBlock(width: 156, height: 14),
        ),
        for (var i = 0; i < 3; i++) ...[
          const Card(
            shape: RoundedRectangleBorder(borderRadius: AppShape.lg),
            child: Padding(
              padding: EdgeInsets.fromLTRB(12, 12, 12, 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      TravelSkeletonBlock(width: 28, height: 28),
                      SizedBox(width: 12),
                      TravelSkeletonBlock(width: 40, height: 40),
                      SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            TravelSkeletonBlock(width: 96, height: 14),
                            SizedBox(height: 6),
                            TravelSkeletonBlock(width: 72, height: 10),
                          ],
                        ),
                      ),
                      SizedBox(width: 8),
                      TravelSkeletonBlock(width: 54, height: 20),
                    ],
                  ),
                  SizedBox(height: 12),
                  TravelSkeletonBlock(width: double.infinity, height: 6),
                  SizedBox(height: 10),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      TravelSkeletonBlock(width: 84, height: 26),
                      TravelSkeletonBlock(width: 84, height: 26),
                    ],
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 10),
        ],
      ],
    ),
  );
}

class _EntryCard extends StatelessWidget {
  const _EntryCard({
    super.key,
    required this.entry,
    required this.isSelf,
    required this.share,
    required this.medal,
    required this.onTap,
  });

  final LeaderboardEntry entry;
  final bool isSelf;

  /// The entry's distance as a fraction of the leader's.
  final double share;
  final Color? medal;

  /// Opens this person's trips.
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Card(
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: AppShape.lg,
        side: isSelf
            ? BorderSide(
                color: scheme.primary.withValues(alpha: 0.7),
                width: 1.5,
              )
            : BorderSide.none,
      ),
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 28,
                    height: 28,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: medal,
                    ),
                    child: Text(
                      '${entry.rank}',
                      semanticsLabel: 'Rank ${entry.rank}',
                      style: theme.textTheme.labelLarge?.copyWith(
                        fontWeight: FontWeight.w700,
                        color: medal != null
                            ? AppPalette.onMedal
                            : scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  UserAvatar(userId: entry.userId, name: entry.name, size: 40),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          isSelf ? '${entry.name} (you)' : entry.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        Text(
                          entry.tripCount > 0
                              ? '${entry.tripCount} '
                                    '${entry.tripCount == 1 ? 'trip' : 'trips'} · '
                                    '${formatTripDuration(entry.duration)}'
                              : 'No trips',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    formatDistance(entry.distanceMeters),
                    style: theme.textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.w700,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              ClipRRect(
                borderRadius: AppShape.full,
                child: LinearProgressIndicator(
                  value: share.clamp(0, 1),
                  minHeight: 6,
                  backgroundColor: scheme.surfaceContainerHighest,
                ),
              ),
              if (entry.tripCount > 0) ...[
                const SizedBox(height: 10),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    StatChip(
                      icon: Icons.speed_outlined,
                      label: '${entry.avgSpeedKmh.round()} km/h avg',
                    ),
                    StatChip(
                      icon: Icons.speed_rounded,
                      label: '${entry.topSpeedKmh.round()} km/h top',
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
