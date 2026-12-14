// Pure mapping from a push (FCM) payload to an EXISTING in-app route.
//
// Push payloads are attacker-influenced data: a notification's `data` map comes
// from the server, so it must never shape an arbitrary path. Every route here
// is rebuilt from an allowlisted prefix plus an opaque id validated with
// `isSafeRouteId` (one path segment: no `/`, `?`, `#`, whitespace or `..`), the
// same guard the alerts inbox uses for deep links
// (lib/features/watchlist/data/watch_models.dart).
import 'package:factory_finder/features/watchlist/data/watch_models.dart';

/// Inbox route. Alert pushes ("type": "alerts", sent by the notifications
/// service) land here.
const String kPushAlertsRoute = '/alerts';

const String _chatPrefix = '/chat/';
const String _trackingPrefix = '/logistics/tracking/';

/// `/chat/<id>` for a safe conversation id, else null.
String? pushChatRoute(String? conversationId) => isSafeRouteId(conversationId)
    ? '$_chatPrefix${Uri.encodeComponent(conversationId!)}'
    : null;

/// `/logistics/tracking/<id>` for a safe shipment id, else null.
String? pushTrackingRoute(String? shipmentId) => isSafeRouteId(shipmentId)
    ? '$_trackingPrefix${Uri.encodeComponent(shipmentId!)}'
    : null;

/// An explicit backend-provided route, accepted only when it is one of the
/// routes the app actually registers (`/alerts`, `/chat/:id`,
/// `/logistics/tracking/:id`). Anything else (external URLs, unknown paths,
/// extra segments, query strings) yields null.
String? safePushRoute(String? raw) {
  if (raw == null) return null;
  final route = raw.trim();
  if (route == kPushAlertsRoute) return kPushAlertsRoute;
  if (route.startsWith(_chatPrefix)) {
    final id = route.substring(_chatPrefix.length);
    if (isSafeRouteId(id)) return route;
    return null;
  }
  if (route.startsWith(_trackingPrefix)) {
    final id = route.substring(_trackingPrefix.length);
    if (isSafeRouteId(id)) return route;
    return null;
  }
  return null;
}

String? _text(Object? value) {
  if (value is String) {
    final t = value.trim();
    return t.isEmpty ? null : t;
  }
  if (value is num) return value.toString();
  return null;
}

/// The first non-empty value among [keys], as text.
String? _first(Map<String, dynamic> data, List<String> keys) {
  for (final k in keys) {
    final v = _text(data[k]);
    if (v != null) return v;
  }
  return null;
}

/// Route for a tapped / opened push, from its `data` map.
///
/// Priority:
///  1. an explicit `route` / `deep_link` the server put in the payload, but
///     only when it is an existing allowlisted route;
///  2. a conversation id (`conversation_id` / `chat_id`) → `/chat/:id`;
///  3. a shipment id (`shipment_id`, incl. nested `payload.shipment`) →
///     `/logistics/tracking/:id`;
///  4. any alert-ish push (`type` starting with "alert", or an `alert_id`) →
///     `/alerts` (also the default for unknown pushes so a tap is never lost).
///
/// Returns null only when the payload is empty/malformed and there is nothing
/// safe to open (e.g. a conversation id that fails the safe-id guard).
String? pushTapRoute(Map<String, dynamic>? data) {
  if (data == null || data.isEmpty) return null;

  final explicit = safePushRoute(
    _first(data, const ['route', 'deep_link', 'deeplink', 'link']),
  );
  if (explicit != null) return explicit;

  final type = (_text(data['type']) ?? '').toLowerCase();

  // Chat (messages feature overlay route `/chat/:id`).
  final conversationId =
      _first(data, const ['conversation_id', 'chat_id', 'thread_id']);
  if (conversationId != null) {
    final route = pushChatRoute(conversationId);
    if (route != null) return route;
    return null; // A present-but-unsafe id must not fall back to a wrong screen.
  }
  if (type.contains('chat') || type.contains('message')) {
    return pushChatRoute(_first(data, const ['id']));
  }

  // Shipment tracking (logistics branch route `/logistics/tracking/:id`).
  final shipmentId = _first(data, const ['shipment_id']) ??
      _nestedShipmentId(data['shipment']) ??
      _nestedShipmentId(data['payload']);
  if (shipmentId != null) {
    final route = pushTrackingRoute(shipmentId);
    if (route != null) return route;
    return null;
  }
  if (type.contains('shipment') || type.contains('tracking')) {
    return pushTrackingRoute(_first(data, const ['id', 'reference']));
  }

  // Alerts inbox: the current notifications service sends
  // {"type": "alerts", "count": "1", "alert_id": "..."}.
  if (data.containsKey('alert_id') ||
      type.contains('alert') ||
      type == 'price_drop') {
    return kPushAlertsRoute;
  }
  return null;
}

String? _nestedShipmentId(Object? raw) {
  if (raw is Map) {
    final nested = raw['shipment_id'];
    if (nested is String || nested is num) return nested.toString();
  }
  return null;
}
