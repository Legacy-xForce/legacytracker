import 'dart:async';

import '../../data/network/auth_errors.dart';
import '../../data/network/oidc_service.dart';
import '../../data/storage/token_storage.dart';

/// An access token for one app.
class AccessGrant {
  AccessGrant(this.token, this.expiresAt);

  final String token;
  final DateTime expiresAt;

  /// Renewed a minute early so no request goes out with a token about to lapse.
  bool get isFresh =>
      expiresAt.isAfter(DateTime.now().add(const Duration(minutes: 1)));
}

/// The session's tokens: one OP grant (its refresh token in secure storage)
/// that yields a tracker token and, for accounts with the calendar, a calendar
/// token.
///
/// The OP rotates the refresh token on every use and revokes the whole grant
/// when an old one is presented again, so every refresh runs through one
/// queue, and the new refresh token is adopted before its access token is used.
class TokenManager {
  TokenManager({required this.oidc, required this.storage});

  final OidcService oidc;
  final TokenStorage storage;

  StoredGrant? _grant;
  AccessGrant? _tracker;
  AccessGrant? _calendar;
  bool _calendarRefused = false;
  Future<void> _queue = Future.value();

  bool get hasSession => _grant != null;

  String? get accessToken => _tracker?.token;
  bool get trackerTokenFresh => _tracker?.isFresh ?? false;
  DateTime? get trackerExpiresAt => _tracker?.expiresAt;
  DateTime? get calendarExpiresAt => _calendar?.expiresAt;
  String? get idToken => _grant?.idToken;

  String? get userId => _grant?.userId ?? _claim(_tracker?.token, 'sub');
  String? get username => _grant?.username;

  /// Whether the account has the calendar, by the tracker token's `scopes`
  /// claim, which the OP fills in fresh at every issuance. Read *before*
  /// asking for a calendar token: a refused refresh spends the refresh token.
  bool get mayUseCalendar {
    final scopes = jwtClaims(_tracker?.token)?['scopes'];
    final entitled = scopes is Map && scopes['calendar'] == true;
    return entitled && (_grant?.calendar ?? false) && !_calendarRefused;
  }

  /// A token Legacy Calendar accepts, once one was issued.
  String? get calendarAccessToken => mayUseCalendar ? _calendar?.token : null;

  /// Reads the stored session, if any. Tokens come with the first refresh.
  Future<void> load() async {
    _grant = await storage.loadGrant();
  }

  /// Adopts a completed sign-in.
  Future<void> adoptSignIn(OidcTokens tokens, {required bool calendar}) {
    return _serial(() async {
      final userId = _claim(tokens.accessToken, 'sub');
      if (userId == null) {
        throw AuthException('Unexpected answer from the sign-in server.');
      }
      final grant = StoredGrant(
        refreshToken: tokens.refreshToken,
        idToken: tokens.idToken,
        calendar: calendar,
        userId: userId,
        username:
            _claim(tokens.accessToken, 'username') ??
            _claim(tokens.accessToken, 'preferred_username') ??
            userId,
      );
      await storage.saveGrant(grant);
      _grant = grant;
      _tracker = AccessGrant(tokens.accessToken, tokens.expiresAt);
      _calendar = null;
      _calendarRefused = false;
    });
  }

  /// Renews the tracker token unless it is still fresh (or [force]). Throws
  /// [AuthRejectedException] when the session is over, [AuthException] or
  /// others when the server can't be reached (keep the session then).
  Future<void> refreshTracker({bool force = false}) {
    return _serial(() async {
      if (!force && trackerTokenFresh) return;
      final grant = _grant;
      if (grant == null) {
        throw AuthRejectedException('Signed out');
      }
      final tokens = await oidc.refresh(grant.refreshToken, trackerResource);
      await _store(grant.withRefreshToken(tokens.refreshToken));
      _tracker = AccessGrant(tokens.accessToken, tokens.expiresAt);
    });
  }

  /// Gets a calendar token when the account has the calendar and the current
  /// one is missing or stale. A refusal hides the calendar for this session;
  /// network failures throw.
  Future<void> refreshCalendar() {
    return _serial(() async {
      final grant = _grant;
      if (grant == null || !mayUseCalendar) return;
      if (_calendar?.isFresh ?? false) return;
      try {
        final tokens = await oidc.refresh(grant.refreshToken, calendarResource);
        await _store(grant.withRefreshToken(tokens.refreshToken));
        _calendar = AccessGrant(tokens.accessToken, tokens.expiresAt);
      } on AuthRejectedException {
        _calendar = null;
        _calendarRefused = true;
      }
    });
  }

  Future<void> clear() async {
    // Waits for a refresh in flight, so it can't store a token after this.
    await _serial(() async {
      _grant = null;
      _tracker = null;
      _calendar = null;
      _calendarRefused = false;
      await storage.clear();
    });
  }

  Future<void> _store(StoredGrant grant) async {
    // The OP already spent the token this grant replaces, so keep the new one
    // even if it can't be persisted right now (the keychain is unavailable
    // while the phone is locked): retrying with the old one would look like
    // reuse and revoke the whole grant. The next refresh stores it again.
    _grant = grant;
    try {
      await storage.saveGrant(grant);
    } catch (_) {
      // In memory only until a later save succeeds.
    }
  }

  Future<T> _serial<T>(Future<T> Function() task) {
    final result = _queue.then((_) => task());
    _queue = result.then((_) {}, onError: (_) {});
    return result;
  }

  static String? _claim(String? jwt, String claim) {
    final value = jwtClaims(jwt)?[claim];
    return value is String && value.isNotEmpty ? value : null;
  }
}
