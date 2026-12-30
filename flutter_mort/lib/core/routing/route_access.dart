import '../../data/models/profile.dart';

enum RouteAccessDecision {
  allow,
  authenticationRequired,
  onboardingRequired,
  accountRestricted,
  wrongRole,
}

RouteAccessDecision evaluateRouteAccess({
  required bool hasSession,
  required Profile? profile,
  UserRole? requiredRole,
  bool allowIncompleteOnboarding = false,
}) {
  if (!hasSession) return RouteAccessDecision.authenticationRequired;
  if (profile != null && !profile.isActive) {
    return RouteAccessDecision.accountRestricted;
  }
  if (profile == null || !profile.onboardingCompleted) {
    return allowIncompleteOnboarding
        ? RouteAccessDecision.allow
        : RouteAccessDecision.onboardingRequired;
  }
  if (requiredRole != null && profile.role != requiredRole) {
    return RouteAccessDecision.wrongRole;
  }
  return RouteAccessDecision.allow;
}

/// Role prefix for a path, or null when the route is shared or public.
/// Widget-level guarded routes remain the runtime gate while the profile loads.
UserRole? requiredRoleForPath(String path) {
  if (path == '/teen' || path.startsWith('/teen/')) return UserRole.teen;
  if (path == '/adult' || path.startsWith('/adult/')) return UserRole.adult;
  if (path == '/guardian' || path.startsWith('/guardian/')) {
    return UserRole.guardian;
  }
  if (path == '/admin' || path.startsWith('/admin/')) return UserRole.admin;
  if (path == '/financial' || path.startsWith('/financial/')) {
    return UserRole.teen;
  }
  return null;
}
