/// The auth server definitively refused the session (invalid or expired
/// refresh token) — as opposed to a network failure, which is transient.
class AuthRejectedException implements Exception {
  AuthRejectedException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// A failed auth request, with a [message] fit to show the user.
class AuthException implements Exception {
  AuthException(this.message, {this.statusCode});

  final String message;

  /// Null when the server couldn't be reached at all.
  final int? statusCode;

  @override
  String toString() => message;
}
