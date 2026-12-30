import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:latlong2/latlong.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/theme.dart';
import '../../../core/battery_icon.dart';
import '../../../core/formatters.dart';
import '../../../core/navigation.dart';
import '../../../data/models/location_model.dart';
import '../../../data/models/location_session.dart';
import '../../../data/models/user_model.dart';
import '../../../data/network/history_service.dart';
import '../../../data/network/location_refresh_service.dart';
import '../../../data/network/api_client.dart';
import '../../auth/auth_provider.dart';
import '../../checkpoints/checkpoints_screen.dart';
import '../sharing_provider.dart';
import '../tracking_controller.dart';
import 'location_history_screen.dart';
import 'tracking_issues_banner.dart';
import 'tracking_location_street_label.dart';
import 'user_avatar.dart';
import '../../../core/tokens.dart';
import '../../../core/palette.dart';

/// The people sheet over the map: a list of everyone sharing, and a detail
/// pane for whoever is selected. Collapsed it still shows its header, so it
/// is obvious there's something to pull up.
class TrackingUsersDrawer extends StatefulWidget {
  const TrackingUsersDrawer({
    super.key,
    required this.selfProfile,
    required this.peers,
    required this.selfTrackingPaused,
    required this.selfMissingPermissions,
    required this.selfBatterySavingEnabled,
    required this.selectedUserId,
    this.selectionTick = 0,
    required this.onUserSelected,
    required this.onSelectionCleared,
    this.groupMemberIds,
    this.groupSelectionTick = 0,
    this.onGroupCleared,
    this.onGroupZoom,
    this.onExtentChanged,
  });

  final UserProfile selfProfile;
  final List<UserProfile> peers;
  final bool selfTrackingPaused;
  final bool selfMissingPermissions;
  final bool selfBatterySavingEnabled;
  final String? selectedUserId;

  /// Bumped on every selection, including re-selecting the same person.
  final int selectionTick;
  final ValueChanged<UserProfile> onUserSelected;

  /// The sheet went back to the list (header back button or Android back), so
  /// the selection that highlights the marker has to be dropped too.
  final VoidCallback onSelectionCleared;

  /// Ids of the people folded into the cluster bubble the viewer tapped.
  /// While this is set the list shows them instead of everyone; null is the
  /// ordinary "People" view.
  final List<String>? groupMemberIds;

  /// Bumped on every group tap, including re-tapping the same bubble, so a
  /// folded sheet reopens for the list.
  final int groupSelectionTick;

  /// The group header's "All people" button leaves group mode.
  final VoidCallback? onGroupCleared;

  /// Keeps the old zoom-to-separate gesture one tap away from the group list.
  final VoidCallback? onGroupZoom;

  /// The fraction of the map's height the sheet currently covers, so the map
  /// can keep a focused marker in the part that's still visible.
  final ValueChanged<double>? onExtentChanged;

  /// Height fraction of the fully open sheet.
  static const double expandedSize = 0.6;

  @override
  State<TrackingUsersDrawer> createState() => TrackingUsersDrawerState();
}

class TrackingUsersDrawerState extends State<TrackingUsersDrawer>
    with SingleTickerProviderStateMixin {
  static const double _expandedSize = TrackingUsersDrawer.expandedSize;

  /// Drag handle plus the "People" header: what stays visible collapsed.
  static const double _headerHeight = 68;

  final DraggableScrollableController _sheetController =
      DraggableScrollableController();

  /// The sheet's current size, for the fade: a notifier so a drag frame only
  /// rebuilds the Opacity around the content, not the whole sheet.
  final ValueNotifier<double> _sheetSize = ValueNotifier(0.1);

  late final AnimationController _sheetAnimation;
  double _animateFrom = 0;
  double _animateTarget = 0;

  // Recomputed from the available height on every layout.
  double _collapsedSize = 0.1;

  @override
  void initState() {
    super.initState();
    // Create the controller eagerly: building it lazily from dispose() would
    // look up TickerMode on a deactivated element and assert.
    _sheetAnimation = AnimationController(
      vsync: this,
      duration: AppMotion.medium,
    )..addListener(_stepSheetAnimation);
    _sheetController.addListener(_handleSheetChanged);
    // The controller does not notify for its initial size, so the map would
    // keep an inset of 0 (and paint its logo under the sheet) until the first
    // drag. Report the real extent once the sheet is laid out.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_sheetController.isAttached) return;
      widget.onExtentChanged?.call(_sheetController.size);
    });
  }

  @override
  void didUpdateWidget(covariant TrackingUsersDrawer oldWidget) {
    super.didUpdateWidget(oldWidget);
    // A selection made outside the drawer (tapping a marker or a cluster face
    // on the map) should open the same detail pane a drawer row tap would,
    // instead of leaving the drawer showing just the list.
    final groupOpened =
        widget.groupMemberIds != null &&
        (widget.groupMemberIds != oldWidget.groupMemberIds ||
            widget.groupSelectionTick != oldWidget.groupSelectionTick);
    if (groupOpened ||
        (widget.selectedUserId != null &&
            (widget.selectedUserId != oldWidget.selectedUserId ||
                widget.selectionTick != oldWidget.selectionTick))) {
      // During didUpdateWidget the sheet may not have a layout yet, and
      // expanding then is a silent no-op; wait for the frame.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _expand();
      });
    }
  }

  @override
  void dispose() {
    _sheetAnimation.dispose();
    _sheetSize.dispose();
    _sheetController.removeListener(_handleSheetChanged);
    _sheetController.dispose();
    super.dispose();
  }

  void _handleSheetChanged() {
    final size = _sheetController.size;
    widget.onExtentChanged?.call(size);
    final wasCollapsed = _isCollapsed;
    _sheetSize.value = size;
    // Only the collapsed/expanded boundary changes what the header says and
    // whether the content takes taps; the fade follows the notifier.
    if (_isCollapsed != wasCollapsed && mounted) setState(() {});
  }

  bool get _isCollapsed => _sheetSize.value <= _collapsedSize + 0.01;

  /// Collapse back to the peek header, for the Android back gesture: a back
  /// press that leaves the detail means the sheet should stop covering the
  /// map too, not only drop the selection.
  void collapse() {
    if (_sheetController.isAttached && _sheetController.size > _collapsedSize) {
      _animateTo(_collapsedSize);
    }
  }

  void _expand() {
    if (_sheetController.isAttached && _sheetController.size < _expandedSize) {
      _animateTo(_expandedSize);
    }
  }

  /// Drives the sheet ourselves instead of `DraggableScrollableController
  /// .animateTo`: that future can stay pending when the sheet rebuilds under
  /// it (which is exactly what a selection does), and the sheet silently never
  /// opened. A vsync'd controller steps `jumpTo` on display frames.
  void _animateTo(double size) {
    if (!_sheetController.isAttached) return;
    final from = _sheetController.size;
    if (from == size) return;
    _animateFrom = from;
    _animateTarget = size;
    _sheetAnimation.forward(from: 0);
  }

  void _stepSheetAnimation() {
    if (!_sheetController.isAttached) {
      _sheetAnimation.stop();
      return;
    }
    final t = Curves.easeOutCubic.transform(_sheetAnimation.value);
    _sheetController.jumpTo(_animateFrom + (_animateTarget - _animateFrom) * t);
  }

  void _toggle() => _animateTo(_isCollapsed ? _expandedSize : _collapsedSize);

  void _dragSheet(double delta, double screenHeight) {
    if (screenHeight <= 0) {
      return;
    }

    final nextSize = (_sheetController.size - (delta / screenHeight)).clamp(
      _collapsedSize,
      _expandedSize,
    );
    _sheetController.jumpTo(nextSize);
  }

  Future<void> _settleSheet(DragEndDetails details) async {
    final velocity = details.primaryVelocity ?? 0;
    final size = _sheetController.size;

    // 15% of total range defines the snap zone at each end.
    final snapZone = (_expandedSize - _collapsedSize) * 0.15;
    final bottomThreshold = _collapsedSize + snapZone;
    final topThreshold = _expandedSize - snapZone;

    double? target;
    if (velocity > 650) {
      target = _collapsedSize;
    } else if (velocity < -650) {
      target = _expandedSize;
    } else if (size <= bottomThreshold) {
      target = _collapsedSize;
    } else if (size >= topThreshold) {
      target = _expandedSize;
    }
    // Middle zone: no snap — sheet rests at the released position.

    if (target != null) {
      _animateTo(target);
    }
  }

  void _openDetail(UserProfile profile) {
    widget.onUserSelected(profile);
    _expand();
  }

  void _closeDetail() {
    // Clearing the parent's selection is what removes the ring around the
    // person on the map; doing it only here locally left them selected forever.
    widget.onSelectionCleared();
  }

  void _openCheckpoints() {
    final last = widget.selfProfile.lastLocation;
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => CheckpointsScreen(
          initialCenter: last == null
              ? null
              : LatLng(last.latitude, last.longitude),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final allUsers = [
      _DrawerUser(
        profile: widget.selfProfile,
        isSelf: true,
        trackingPaused: widget.selfTrackingPaused,
        missingPermissions: widget.selfMissingPermissions,
        batterySavingEnabled: widget.selfBatterySavingEnabled,
      ),
      ...widget.peers
          .where((peer) => peer.lastLocation != null || !peer.sharesWithMe)
          .map(
            (peer) => _DrawerUser(
              profile: peer,
              trackingPaused: peer.locationTrackingPaused,
              missingPermissions: peer.missingPermissions,
              batterySavingEnabled: peer.batterySavingEnabled,
            ),
          ),
    ];
    final groupIds = widget.groupMemberIds;
    final users = groupIds == null
        ? allUsers
        : allUsers.where((user) => groupIds.contains(user.profile.id)).toList();

    _DrawerUser? detailUser;
    if (widget.selectedUserId != null) {
      for (final user in allUsers) {
        if (user.profile.id == widget.selectedUserId) {
          detailUser = user;
          break;
        }
      }
    }

    final theme = Theme.of(context);
    final bottomInset = MediaQuery.viewPaddingOf(context).bottom;

    return LayoutBuilder(
      builder: (context, constraints) {
        final previousCollapsed = _collapsedSize;
        _collapsedSize = (_headerHeight / constraints.maxHeight).clamp(
          0.05,
          0.3,
        );
        if (!_sheetController.isAttached) _sheetSize.value = _collapsedSize;
        // The first layout can run with a stand-in height, and the sheet then
        // settles to its real peek without a controller notification: say
        // where it ended up, so anything riding on it lands on the sheet.
        if (_collapsedSize != previousCollapsed) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && _sheetController.isAttached) {
              _handleSheetChanged();
            }
          });
        }

        return Align(
          alignment: Alignment.bottomCenter,
          child: DraggableScrollableSheet(
            controller: _sheetController,
            initialChildSize: _collapsedSize,
            minChildSize: _collapsedSize,
            maxChildSize: _expandedSize,
            expand: false,
            builder: (context, scrollController) {
              return Material(
                color: theme.colorScheme.surfaceContainerLow,
                elevation: 2,
                shadowColor: AppPalette.black,
                shape: const RoundedRectangleBorder(
                  borderRadius: AppShape.sheetTop,
                ),
                clipBehavior: Clip.antiAlias,
                child: Column(
                  children: [
                    // The header's own taps (back, checkpoints) are separate
                    // buttons; this node is the drag handle's equivalent for
                    // assistive tech: a button that opens or folds the sheet.
                    Semantics(
                      container: true,
                      button: true,
                      label: _isCollapsed
                          ? 'Expand people list'
                          : 'Collapse people list',
                      onTap: _toggle,
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: _toggle,
                        onVerticalDragUpdate: (details) {
                          _dragSheet(
                            details.primaryDelta ?? 0,
                            constraints.maxHeight,
                          );
                        },
                        onVerticalDragEnd: _settleSheet,
                        child: _SheetHeader(
                          height: _headerHeight,
                          users: users,
                          showingDetail: detailUser != null && !_isCollapsed,
                          groupSize: groupIds != null ? users.length : null,
                          onBack: _closeDetail,
                          onCheckpoints: _openCheckpoints,
                          onLeaveGroup:
                              widget.onGroupCleared ??
                              widget.onSelectionCleared,
                          onZoomGroup: widget.onGroupZoom,
                        ),
                      ),
                    ),
                    if (groupIds != null && detailUser == null && !_isCollapsed)
                      const Divider(height: 1),
                    Expanded(
                      // Only this wrapper follows the drag; the list itself is
                      // the builder's child and is not rebuilt per frame.
                      child: ValueListenableBuilder<double>(
                        valueListenable: _sheetSize,
                        builder: (context, sheetSize, child) {
                          final contentOpacity =
                              ((sheetSize - _collapsedSize) /
                                      ((_expandedSize - _collapsedSize) * 0.15))
                                  .clamp(0.0, 1.0);
                          return IgnorePointer(
                            ignoring: sheetSize <= _collapsedSize + 0.01,
                            child: Opacity(
                              opacity: contentOpacity,
                              child: child,
                            ),
                          );
                        },
                        child: detailUser != null
                            ? _UserDetailPane(
                                key: ValueKey(detailUser.profile.id),
                                user: detailUser,
                                viewerLocation: widget.selfProfile.lastLocation,
                                scrollController: scrollController,
                                bottomInset: bottomInset,
                              )
                            : ListView.separated(
                                key: ValueKey(groupIds?.join('\n')),
                                controller: scrollController,
                                padding: EdgeInsets.fromLTRB(
                                  12,
                                  groupIds != null ? 8 : 0,
                                  12,
                                  16 + bottomInset,
                                ),
                                itemCount: users.length,
                                separatorBuilder: (_, _) =>
                                    const SizedBox(height: 4),
                                itemBuilder: (context, index) => _UserRow(
                                  user: users[index],
                                  showSpeed: groupIds != null,
                                  isSelected:
                                      widget.selectedUserId ==
                                      users[index].profile.id,
                                  onSelect: () =>
                                      _openDetail(users[index].profile),
                                ),
                              ),
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
        );
      },
    );
  }
}

class _SheetHeader extends StatelessWidget {
  const _SheetHeader({
    required this.height,
    required this.users,
    required this.showingDetail,
    required this.groupSize,
    required this.onBack,
    required this.onCheckpoints,
    required this.onLeaveGroup,
    this.onZoomGroup,
  });

  final double height;
  final List<_DrawerUser> users;
  final bool showingDetail;

  /// Set while the sheet lists the members of one tapped cluster bubble.
  final int? groupSize;
  final VoidCallback onBack;
  final VoidCallback onCheckpoints;
  final VoidCallback onLeaveGroup;
  final VoidCallback? onZoomGroup;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final inGroup = groupSize != null;
    return SizedBox(
      height: height,
      child: Column(
        children: [
          const SizedBox(height: 10),
          Container(
            width: 36,
            height: 4,
            decoration: BoxDecoration(
              color: theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.4),
              borderRadius: AppShape.full,
            ),
          ),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 0),
              child: Row(
                children: [
                  if (showingDetail) ...[
                    // Back goes to the group list when one is open, otherwise
                    // to everyone. The whole row is tappable: the label used
                    // to sit outside the arrow's IconButton, so tapping it
                    // fell through and collapsed the sheet instead.
                    _HeaderBackButton(
                      label: inGroup ? 'Group' : 'All people',
                      onTap: onBack,
                    ),
                  ] else if (inGroup) ...[
                    IconButton(
                      tooltip: 'All people',
                      icon: const Icon(Icons.arrow_back_rounded),
                      onPressed: onLeaveGroup,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Row(
                        children: [
                          Flexible(
                            child: Text(
                              'Group',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.titleMedium?.copyWith(
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          _countChip(theme, '$groupSize'),
                        ],
                      ),
                    ),
                  ] else ...[
                    Text(
                      'People',
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(width: 8),
                    _countChip(theme, '${users.length}'),
                  ],
                  if (showingDetail)
                    const Spacer()
                  else if (inGroup) ...[
                    if (onZoomGroup != null)
                      IconButton(
                        tooltip: 'Zoom to people',
                        icon: const Icon(Icons.zoom_in_map_rounded),
                        onPressed: onZoomGroup,
                      ),
                  ] else
                    // Expanded rather than a Spacer plus a fixed-width button:
                    // the label ellipsizes into whatever the "People" count
                    // leaves, so a large text scale cannot overflow the header.
                    Expanded(
                      child: Align(
                        alignment: Alignment.centerRight,
                        child: _CheckpointsButton(onTap: onCheckpoints),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _countChip(ThemeData theme, String count) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
    decoration: BoxDecoration(
      color: theme.colorScheme.secondaryContainer,
      borderRadius: AppShape.full,
    ),
    child: Text(
      count,
      style: theme.textTheme.labelMedium?.copyWith(
        color: theme.colorScheme.onSecondaryContainer,
        fontWeight: FontWeight.w700,
      ),
    ),
  );
}

/// The header's back row, shared by the detail and group-list views.
class _HeaderBackButton extends StatelessWidget {
  const _HeaderBackButton({required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Tooltip(
      message: label,
      child: Material(
        color: AppPalette.transparent,
        child: InkWell(
          onTap: onTap,
          borderRadius: AppShape.full,
          child: Semantics(
            button: true,
            label: label,
            child: ConstrainedBox(
              constraints: const BoxConstraints(
                minHeight: kMinInteractiveDimension,
              ),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(2, 8, 14, 8),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.arrow_back_rounded,
                      color: theme.colorScheme.onSurface,
                    ),
                    const SizedBox(width: 6),
                    Text(label, style: theme.textTheme.titleMedium),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The header's compact action: the group's named places, which the map shows
/// instead of the street. Secondary on purpose — listing people is what this
/// sheet is for. Its label gives way to an ellipsis on narrow screens or under
/// large text, so the header row never overflows.
class _CheckpointsButton extends StatelessWidget {
  const _CheckpointsButton({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Semantics(
      button: true,
      label: 'Checkpoints',
      excludeSemantics: true,
      onTap: onTap,
      child: Material(
        color: scheme.secondaryContainer,
        borderRadius: AppShape.full,
        child: InkWell(
          borderRadius: AppShape.full,
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(
              minHeight: kMinInteractiveDimension,
            ),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(10, 8, 12, 8),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.place_outlined,
                    size: 16,
                    color: scheme.onSecondaryContainer,
                  ),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      'Checkpoints',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelMedium?.copyWith(
                        color: scheme.onSecondaryContainer,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _DrawerUser {
  const _DrawerUser({
    required this.profile,
    this.isSelf = false,
    required this.trackingPaused,
    required this.missingPermissions,
    required this.batterySavingEnabled,
  });

  final UserProfile profile;
  final bool isSelf;
  final bool trackingPaused;
  final bool missingPermissions;
  final bool batterySavingEnabled;

  String get displayName => isSelf ? '${profile.name} (you)' : profile.name;

  bool get isStale => !isSelf && profile.isStale;

  List<_UserStatus> get statuses {
    final result = <_UserStatus>[];
    if (!profile.sharesWithMe) {
      result.add(
        _UserStatus(
          'Not sharing with you',
          Icons.visibility_off_outlined,
          AppPalette.hidden,
        ),
      );
    }
    if (trackingPaused) {
      result.add(
        _UserStatus('Sharing paused', Icons.pause_circle, AppPalette.paused),
      );
    }
    if (missingPermissions) {
      result.add(
        _UserStatus('Missing permissions', Icons.block, AppPalette.missing),
      );
    }
    if (batterySavingEnabled) {
      result.add(_UserStatus('Battery saver', Icons.battery_saver));
    }
    return result;
  }

  /// When this user's position itself was recorded, as "Updated 5 min ago".
  /// `lastSeenAt` moves on every contact, including parked heartbeats that
  /// re-send an old parking spot, so it would claim a fresher position than we
  /// have. Null when there is no position to date.
  String? updatedAgo(DateTime now) {
    final location = profile.lastLocation;
    if (!profile.sharesWithMe || location == null) return null;
    return 'Updated ${formatUpdatedAgo(now.difference(location.timestamp))}';
  }

  /// Where this user is in time: how long they've been here, that they're
  /// on the move, or — if their phone went quiet — when we last heard.
  _Presence presence(DateTime now) {
    if (!profile.sharesWithMe) {
      return const _Presence(
        Icons.visibility_off_outlined,
        'Location',
        'Hidden',
        'Location hidden',
      );
    }
    final location = profile.lastLocation;
    if (location == null) {
      return const _Presence(
        Icons.location_off_outlined,
        'Location',
        'None yet',
        'No location yet',
      );
    }
    if (isStale) {
      final seen = profile.lastSeenAt;
      final ago = seen == null
          ? 'a while ago'
          : '${formatElapsed(now.difference(seen))} ago';
      return _Presence(
        Icons.history_rounded,
        'Last seen',
        seen == null ? '—' : ago,
        'Last seen $ago',
      );
    }
    if (profile.isTravelling) {
      return const _Presence(
        Icons.near_me_rounded,
        'Status',
        'Moving',
        'Moving',
      );
    }
    final here = formatElapsed(
      now.difference(profile.hereSince ?? location.timestamp),
    );
    return _Presence(Icons.timer_outlined, 'Here for', here, 'Here for $here');
  }
}

class _Presence {
  const _Presence(this.icon, this.label, this.value, this.sentence);

  final IconData icon;

  /// Stat-card label and value: "Here for" / "2h 45m".
  final String label;
  final String value;

  /// The same as one line for the people list: "Here for 2h 45m".
  final String sentence;
}

class _UserStatus {
  const _UserStatus(this.label, this.icon, [this.color]);

  final String label;
  final IconData icon;

  /// A fixed colour for a state with a meaning of its own (paused, missing
  /// permissions); null takes the theme's primary.
  final Color? color;
}

/// Rebuilds every second, for live "Here for" counters.
class _Ticking extends StatefulWidget {
  const _Ticking({required this.builder});

  final WidgetBuilder builder;

  @override
  State<_Ticking> createState() => _TickingState();
}

class _TickingState extends State<_Ticking> {
  // One 1 Hz ticker for every live counter on screen, instead of one timer per
  // row and detail pane.
  static final ValueNotifier<int> _tick = ValueNotifier(0);
  static Timer? _timer;
  static int _listeners = 0;

  @override
  void initState() {
    super.initState();
    _listeners++;
    _timer ??= Timer.periodic(const Duration(seconds: 1), (_) {
      _tick.value++;
    });
  }

  @override
  void dispose() {
    _listeners--;
    if (_listeners <= 0) {
      _timer?.cancel();
      _timer = null;
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<int>(
    valueListenable: _tick,
    builder: (context, _, _) => widget.builder(context),
  );
}

class _UserRow extends StatelessWidget {
  const _UserRow({
    required this.user,
    required this.isSelected,
    required this.onSelect,
    required this.showSpeed,
  });

  final _DrawerUser user;
  final bool isSelected;
  final VoidCallback onSelect;
  final bool showSpeed;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final statuses = user.statuses;
    final location = user.profile.lastLocation;
    final muted = theme.textTheme.bodySmall?.copyWith(
      color: scheme.onSurfaceVariant,
    );

    return Material(
      color: isSelected
          ? scheme.primary.withValues(alpha: 0.12)
          : AppPalette.transparent,
      borderRadius: AppShape.lg,
      child: InkWell(
        borderRadius: AppShape.lg,
        onTap: location != null || !user.profile.sharesWithMe ? onSelect : null,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(8, 10, 8, 10),
          child: Row(
            children: [
              _PresenceAvatar(user: user, size: 46),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      user.displayName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
                    if (location != null)
                      LocationStreetLabel(
                        location: location,
                        style: muted,
                        maxLines: 1,
                        placeholder: 'Looking up street…',
                      ),
                    _Ticking(
                      builder: (context) {
                        final presence = user.presence(DateTime.now());
                        final speed =
                            showSpeed &&
                                location != null &&
                                user.profile.sharesWithMe &&
                                user.profile.isTravelling &&
                                !user.isStale
                            ? ' · ${msToKmh(location.speed).round()} km/h'
                            : '';
                        return Text(
                          '${presence.sentence}$speed',
                          style: muted?.copyWith(
                            color: user.profile.isTravelling && !user.isStale
                                ? scheme.primary
                                : null,
                            fontWeight: user.profile.isTravelling
                                ? FontWeight.w600
                                : null,
                          ),
                        );
                      },
                    ),
                    if (statuses.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          for (final status in statuses)
                            _StatusChip(status: status),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 8),
              _BatteryPill(
                level: user.profile.batteryLevel,
                charging: user.profile.isCharging ?? false,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Avatar with a small dot: green while sharing, grey when the phone has
/// gone quiet, amber when sharing is paused.
class _PresenceAvatar extends StatelessWidget {
  const _PresenceAvatar({required this.user, required this.size});

  final _DrawerUser user;
  final double size;

  @override
  Widget build(BuildContext context) {
    final dotColor = user.trackingPaused
        ? AppPalette.paused
        : user.isStale
        ? AppPalette.stale
        : AppPalette.online;
    final dot = size * 0.28;
    return SizedBox(
      width: size,
      height: size,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          UserAvatar(
            userId: user.profile.id,
            name: user.profile.name,
            size: size,
            dimmed: user.isStale,
          ),
          Positioned(
            right: -1,
            bottom: -1,
            child: Container(
              width: dot,
              height: dot,
              decoration: BoxDecoration(
                color: dotColor,
                shape: BoxShape.circle,
                border: Border.all(
                  color: Theme.of(context).colorScheme.surfaceContainerLow,
                  width: 2.5,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _BatteryPill extends StatelessWidget {
  const _BatteryPill({required this.level, required this.charging});

  final int? level;
  final bool charging;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final level = this.level;
    if (level == null) return const SizedBox.shrink();
    final low = level <= 20 && !charging;
    final color = charging
        ? AppPalette.online
        : low
        ? theme.colorScheme.error
        : theme.colorScheme.onSurfaceVariant;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(batteryIcon(level, charging), size: 16, color: color),
        const SizedBox(width: 2),
        Text(
          '$level%',
          style: theme.textTheme.labelMedium?.copyWith(
            color: color,
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    );
  }
}

class _StatusChip extends StatelessWidget {
  const _StatusChip({required this.status});

  final _UserStatus status;

  @override
  Widget build(BuildContext context) {
    final color = status.color ?? Theme.of(context).colorScheme.primary;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: AppShape.full,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(status.icon, size: 13, color: color),
          const SizedBox(width: 4),
          Flexible(
            child: Text(
              status.label,
              style: Theme.of(context).textTheme.labelSmall?.copyWith(
                color: Theme.of(context).colorScheme.onSurface,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Inline detail view shown in place of the user list once a row is tapped.
/// Speed/battery/"here for" come from live data; trip stats are derived from
/// today's location-history sessions. Location history opens the calendar.
class _UserDetailPane extends StatefulWidget {
  const _UserDetailPane({
    super.key,
    required this.user,
    required this.viewerLocation,
    required this.scrollController,
    required this.bottomInset,
  });

  final _DrawerUser user;

  /// Where the viewer's own phone last reported, for the distance to `user`.
  final LocationPoint? viewerLocation;
  final ScrollController scrollController;
  final double bottomInset;

  @override
  State<_UserDetailPane> createState() => _UserDetailPaneState();
}

class _UserDetailPaneState extends State<_UserDetailPane>
    with SingleTickerProviderStateMixin {
  late final Future<List<LocationSession>> _todaySessions;
  late final AnimationController _spin;
  bool _refreshing = false;

  @override
  void initState() {
    super.initState();
    // Created here, not lazily: a detail pane for someone who does not share
    // with you never references it in build(), and disposing an uncreated
    // `late final` controller used to build it too late (in dispose()).
    _spin = AnimationController(vsync: this, duration: AppMotion.spin);
    _todaySessions = _loadTodaySessions();
  }

  @override
  void dispose() {
    _spin.dispose();
    super.dispose();
  }

  /// Wakes their phone for a fresh position (it may have been put to sleep by
  /// battery management). The icon spins until the phone answers; the new
  /// position itself arrives over the realtime stream.
  Future<void> _forceRefresh() async {
    if (_refreshing) return;
    final accessToken = context.read<AuthProvider>().accessToken;
    if (accessToken == null) return;
    final service = LocationRefreshService(
      baseUrl: context.read<TrackingController>().baseUrl,
    );
    final messenger = ScaffoldMessenger.maybeOf(context);
    setState(() => _refreshing = true);
    _spin.repeat();
    try {
      await service.refresh(
        accessToken,
        widget.user.profile.id,
        name: widget.user.profile.name,
      );
    } on LocationRefreshException catch (e) {
      messenger
        ?..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(e.message)));
    } finally {
      service.close();
      _spin.stop();
      if (mounted) setState(() => _refreshing = false);
    }
  }

  Future<List<LocationSession>> _loadTodaySessions() {
    final accessToken = context.read<AuthProvider>().accessToken;
    if (accessToken == null || !widget.user.profile.sharesWithMe) {
      return Future.value(const []);
    }

    final baseUrl = context.read<TrackingController>().baseUrl;
    final now = DateTime.now();
    final from = DateTime(now.year, now.month, now.day);
    final to = from.add(const Duration(days: 1));
    final service = HistoryService(baseUrl: baseUrl);
    return service
        .fetchHistory(
          accessToken,
          userId: widget.user.profile.id,
          from: from,
          to: to,
          includePoints: false,
        )
        .whenComplete(service.close);
  }

  Future<void> _navigate(LocationPoint to) async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    final uri = directionsUri(
      to.latitude,
      to.longitude,
      apple: defaultTargetPlatform == TargetPlatform.iOS,
    );
    var opened = false;
    try {
      opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
    } on Object {
      // Falls through to the message below.
    }
    if (!opened) {
      messenger?.showSnackBar(
        const SnackBar(content: Text('Could not open the maps app.')),
      );
    }
  }

  void _openHistory() {
    final baseUrl = context.read<TrackingController>().baseUrl;
    final accessToken = context.read<AuthProvider>().accessToken;
    if (accessToken == null) return;
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => LocationHistoryScreen(
          user: widget.user.profile,
          baseUrl: baseUrl,
          accessToken: accessToken,
          canDelete: widget.user.isSelf,
        ),
      ),
    );
  }

  Future<void> _setSharing(SharingProvider sharing, bool enabled) async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    try {
      await sharing.setSharing(widget.user.profile.id, enabled);
    } on ApiException catch (e) {
      messenger?.showSnackBar(SnackBar(content: Text(e.message)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final user = widget.user;
    final profile = user.profile;
    final loc = profile.lastLocation;
    final sharing = user.isSelf ? null : context.watch<SharingProvider?>();

    return ListView(
      controller: widget.scrollController,
      padding: EdgeInsets.fromLTRB(20, 4, 20, 20 + widget.bottomInset),
      children: [
        if (profile.sharesWithMe)
          TrackingIssuesBanner(
            issues: profile.trackingIssues,
            name: profile.name,
            isSelf: user.isSelf,
          ),
        Row(
          children: [
            _PresenceAvatar(user: user, size: 52),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    user.displayName,
                    style: theme.textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 2),
                  if (loc != null)
                    LocationStreetLabel(
                      location: loc,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                      maxLines: 1,
                      placeholder: 'Looking up street…',
                    ),
                  _Ticking(
                    builder: (context) {
                      final updated = user.updatedAgo(DateTime.now());
                      if (updated == null) return const SizedBox.shrink();
                      return Text(
                        updated,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      );
                    },
                  ),
                ],
              ),
            ),
            if (profile.sharesWithMe)
              IconButton(
                tooltip: 'Force location update',
                onPressed: _refreshing ? null : _forceRefresh,
                icon: RotationTransition(
                  turns: _spin,
                  child: const Icon(Icons.refresh_rounded),
                ),
              ),
          ],
        ),
        if (!user.isSelf && profile.sharesWithMe && loc != null) ...[
          const SizedBox(height: 12),
          Align(
            alignment: Alignment.centerLeft,
            child: FilledButton.icon(
              onPressed: () => _navigate(loc),
              // The theme's buttons are full-width rounded rectangles; this one is a compact pill.
              style: FilledButton.styleFrom(
                minimumSize: const Size(0, 44),
                shape: const StadiumBorder(),
                padding: const EdgeInsets.symmetric(horizontal: 16),
              ),
              icon: const Icon(Icons.directions_rounded),
              label: Text(
                widget.viewerLocation == null
                    ? 'Navigate'
                    : formatDistance(
                        metersBetween(
                          LatLng(
                            widget.viewerLocation!.latitude,
                            widget.viewerLocation!.longitude,
                          ),
                          LatLng(loc.latitude, loc.longitude),
                        ),
                      ),
              ),
            ),
          ),
        ],
        if (user.statuses.isNotEmpty) ...[
          const SizedBox(height: 12),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final status in user.statuses) _StatusChip(status: status),
            ],
          ),
        ],
        if (profile.appVersion != null) ...[
          const SizedBox(height: 12),
          Row(
            children: [
              const Icon(Icons.smartphone_rounded, size: 20),
              const SizedBox(width: 12),
              Text(
                'App version ${profile.appVersion}',
                style: theme.textTheme.bodyMedium,
              ),
            ],
          ),
        ],
        if (sharing != null) ...[
          const SizedBox(height: 12),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            secondary: const Icon(Icons.share_location_rounded),
            title: Text('Share my location with ${profile.name}'),
            subtitle: Text(
              sharing.isSharingWith(profile.id)
                  ? '${profile.name} can see you on the map'
                  : "${profile.name} can't see you on the map",
            ),
            value: sharing.isSharingWith(profile.id),
            onChanged: (enabled) => _setSharing(sharing, enabled),
          ),
        ],
        const SizedBox(height: 18),
        if (!profile.sharesWithMe)
          Text(
            "${profile.name} isn't sharing their location with you.",
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          )
        else if (loc != null)
          Row(
            children: [
              Expanded(
                child: _StatCard(
                  icon: Icons.speed_rounded,
                  label: 'Speed',
                  value: '${msToKmh(loc.speed).round()} km/h',
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _StatCard(
                  icon: profile.isCharging == true
                      ? Icons.battery_charging_full_rounded
                      : Icons.battery_std_rounded,
                  label: profile.isCharging == true ? 'Charging' : 'Battery',
                  value: profile.batteryLevel == null
                      ? '—'
                      : '${profile.batteryLevel}%',
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _Ticking(
                  builder: (context) {
                    final presence = user.presence(DateTime.now());
                    return _StatCard(
                      icon: presence.icon,
                      label: presence.label,
                      value: presence.value,
                    );
                  },
                ),
              ),
            ],
          )
        else
          Text('No recent location', style: theme.textTheme.bodyMedium),
        if (profile.sharesWithMe) ...[
          const SizedBox(height: 22),
          const _SectionHeader(title: 'Today'),
          const SizedBox(height: 10),
          FutureBuilder<List<LocationSession>>(
            future: _todaySessions,
            builder: (context, snapshot) {
              final loading = snapshot.connectionState != ConnectionState.done;
              final summary = _TripStatsSummary.fromSessions(
                snapshot.data ?? const [],
              );
              return Row(
                children: [
                  Expanded(
                    child: _StatCard(
                      icon: Icons.route_outlined,
                      label: summary.driveCount == 1 ? 'Trip' : 'Trips',
                      value: loading ? '…' : '${summary.driveCount}',
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: _StatCard(
                      icon: Icons.trending_up_rounded,
                      label: 'Top speed',
                      value: loading
                          ? '…'
                          : '${summary.topSpeedKmh.round()} km/h',
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: _StatCard(
                      icon: Icons.speed_outlined,
                      label: 'Avg speed',
                      value: loading
                          ? '…'
                          : '${summary.avgSpeedKmh.round()} km/h',
                    ),
                  ),
                ],
              );
            },
          ),
          const SizedBox(height: 22),
          FilledButton.tonalIcon(
            style: tonalActionStyle(Theme.of(context).colorScheme),
            onPressed: _openHistory,
            icon: const Icon(Icons.calendar_month_rounded),
            label: const Text('Location history'),
          ),
        ],
      ],
    );
  }
}

class _StatCard extends StatelessWidget {
  const _StatCard({
    required this.icon,
    required this.label,
    required this.value,
  });

  final IconData icon;
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 12, 8, 12),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHigh,
        borderRadius: AppShape.lg,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 18, color: theme.colorScheme.primary),
          const SizedBox(height: 10),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              value,
              maxLines: 1,
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          const SizedBox(height: 2),
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.labelSmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader({required this.title});

  final String title;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Text(
      title,
      style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700),
    );
  }
}

/// Aggregate "trip" stats derived from a set of location-history sessions
/// (one call to `/api/v1/history` for the day already returns these).
class _TripStatsSummary {
  const _TripStatsSummary({
    required this.driveCount,
    required this.topSpeedKmh,
    required this.avgSpeedKmh,
  });

  final int driveCount;
  final double topSpeedKmh;
  final double avgSpeedKmh;

  static _TripStatsSummary fromSessions(List<LocationSession> sessions) {
    if (sessions.isEmpty) {
      return const _TripStatsSummary(
        driveCount: 0,
        topSpeedKmh: 0,
        avgSpeedKmh: 0,
      );
    }

    var topSpeedKmh = 0.0;
    var weightedAvgSpeedKmh = 0.0;
    var totalDurationSeconds = 0.0;
    for (final session in sessions) {
      topSpeedKmh = math.max(topSpeedKmh, session.topSpeedKmh);
      weightedAvgSpeedKmh += session.avgSpeedKmh * session.durationSeconds;
      totalDurationSeconds += session.durationSeconds;
    }

    // Duration-weighted average of each session's own average speed (a mean
    // of its recorded point speeds), so long drives aren't diluted by short
    // ones. Unlike distance/time, this can never exceed topSpeedKmh, since
    // it's a weighted average of values that are each already <= it.
    final avgSpeedKmh = totalDurationSeconds > 0
        ? weightedAvgSpeedKmh / totalDurationSeconds
        : 0.0;

    return _TripStatsSummary(
      driveCount: sessions.length,
      topSpeedKmh: topSpeedKmh,
      avgSpeedKmh: avgSpeedKmh,
    );
  }
}
