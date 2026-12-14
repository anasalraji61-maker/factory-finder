/// Feature models for shipment tracking (hand-written JSON).

enum ReferenceType { container, bl, awb, vesselImo }

extension ReferenceTypeX on ReferenceType {
  String get wire {
    switch (this) {
      case ReferenceType.container:
        return 'container';
      case ReferenceType.bl:
        return 'bl';
      case ReferenceType.awb:
        return 'awb';
      case ReferenceType.vesselImo:
        return 'vessel_imo';
    }
  }

  static ReferenceType parse(String? v) {
    switch (v) {
      case 'bl':
        return ReferenceType.bl;
      case 'awb':
        return ReferenceType.awb;
      case 'vessel_imo':
        return ReferenceType.vesselImo;
      default:
        return ReferenceType.container;
    }
  }
}

enum ShipmentStatus {
  booked,
  gateIn,
  loaded,
  departed,
  inTransit,
  transshipment,
  arrived,
  discharged,
  customsHold,
  released,
  outForDelivery,
  delivered,
  exception,
  unknown,
}

extension ShipmentStatusX on ShipmentStatus {
  String get wire {
    switch (this) {
      case ShipmentStatus.gateIn:
        return 'gate_in';
      case ShipmentStatus.inTransit:
        return 'in_transit';
      case ShipmentStatus.customsHold:
        return 'customs_hold';
      case ShipmentStatus.outForDelivery:
        return 'out_for_delivery';
      default:
        return name;
    }
  }

  static ShipmentStatus parse(String? v) {
    final key = v?.trim().toLowerCase();
    if (key == null || key.isEmpty) return ShipmentStatus.unknown;
    // Exception events (DELAYED / DAMAGED ...) may arrive under their own name.
    if (key == 'delayed' || key == 'damaged') return ShipmentStatus.exception;
    for (final s in ShipmentStatus.values) {
      if (s.wire == key) return s;
    }
    return ShipmentStatus.unknown;
  }

  /// Rough journey progress (0..1) used when the server omits `progress`.
  double get defaultProgress {
    switch (this) {
      case ShipmentStatus.booked:
        return 0.05;
      case ShipmentStatus.gateIn:
        return 0.12;
      case ShipmentStatus.loaded:
        return 0.2;
      case ShipmentStatus.departed:
        return 0.35;
      case ShipmentStatus.inTransit:
      case ShipmentStatus.transshipment:
      case ShipmentStatus.exception:
        return 0.5;
      case ShipmentStatus.arrived:
        return 0.7;
      case ShipmentStatus.discharged:
        return 0.78;
      case ShipmentStatus.customsHold:
        return 0.82;
      case ShipmentStatus.released:
        return 0.88;
      case ShipmentStatus.outForDelivery:
        return 0.95;
      case ShipmentStatus.delivered:
        return 1.0;
      case ShipmentStatus.unknown:
        return 0.0;
    }
  }
}

DateTime? _dt(Object? v) {
  if (v is String) return DateTime.tryParse(v)?.toLocal();
  return null;
}

/// Free-text place from either a plain string (mock) or a contract object:
/// `{name, name_ar, country_code}` (event location) or
/// `{country_code, city}` (shipment origin / destination).
String _place(Object? v, {bool preferArabic = false}) {
  if (v is Map) {
    final ar = v['name_ar']?.toString() ?? '';
    final name = (v['name'] ?? v['city'] ?? '').toString();
    final cc = v['country_code']?.toString() ?? '';
    final label = (preferArabic && ar.isNotEmpty) ? ar : name;
    if (label.isEmpty) return cc;
    return (cc.isEmpty || v['name'] != null) ? label : '$label, $cc';
  }
  return (v ?? '').toString();
}

/// Milestone keys in journey order (tracking contract).
const List<String> kMilestoneOrder = <String>[
  'gate_in',
  'loaded',
  'departed',
  'transshipment',
  'arrived',
  'discharged',
  'gate_out',
  'delivered',
];

Map<String, DateTime> _milestones(Object? v) {
  final out = <String, DateTime>{};
  if (v is Map) {
    v.forEach((k, t) {
      final d = _dt(t);
      if (d != null) out[k.toString()] = d;
    });
  }
  return out;
}

String _transport(Object? vessel, Object? flight) {
  final parts = <String>[];
  if (vessel is Map) {
    final name = (vessel['name'] ?? '').toString();
    final voyage = (vessel['voyage'] ?? '').toString();
    if (name.isNotEmpty) parts.add(name);
    if (voyage.isNotEmpty) parts.add(voyage);
  }
  if (flight is Map) {
    final number = (flight['number'] ?? '').toString();
    if (number.isNotEmpty) parts.add(number);
  }
  return parts.join(' · ');
}

class TrackingEvent {
  const TrackingEvent({
    required this.status,
    required this.description,
    this.location = '',
    required this.time,
    this.transport = '',
  });

  final ShipmentStatus status;
  final String description;
  final String location;
  final DateTime time;

  /// Vessel / voyage or flight of this leg (multi-leg journeys), or ''.
  final String transport;

  bool get isException => status == ShipmentStatus.exception;

  /// False when the server sent no usable timestamp (epoch fallback).
  bool get hasTime => time.millisecondsSinceEpoch > 0;

  factory TrackingEvent.fromJson(Map<String, dynamic> j) => TrackingEvent(
        status: ShipmentStatusX.parse(j['status']?.toString()),
        description: ((j['description_ar'] ?? j['description']) ?? '').toString(),
        location: _place(j['location'], preferArabic: true),
        time: _dt(j['time'] ?? j['timestamp'] ?? j['occurred_at']) ??
            DateTime.fromMillisecondsSinceEpoch(0),
        transport: _transport(j['vessel'], j['flight']),
      );

  Map<String, dynamic> toJson() => {
        'status': status.wire,
        'description': description,
        'location': location,
        'time': time.toUtc().toIso8601String(),
        if (transport.isNotEmpty) 'transport': transport,
      };
}

class Shipment {
  const Shipment({
    required this.id,
    required this.reference,
    required this.referenceType,
    this.carrier,
    this.status = ShipmentStatus.unknown,
    this.origin = '',
    this.destination = '',
    this.vesselName,
    this.eta,
    this.progress,
    this.events = const [],
    this.updatedAt,
    this.milestones = const <String, DateTime>{},
    this.initialEta,
    this.delayed = false,
    this.delayHours,
    this.warning,
    this.dealId,
  });

  final String id;
  final String reference;
  final ReferenceType referenceType;
  final String? carrier;
  final ShipmentStatus status;
  final String origin;
  final String destination;
  final String? vesselName;
  final DateTime? eta;
  final double? progress;
  final List<TrackingEvent> events;
  final DateTime? updatedAt;

  /// First time of each milestone (gate_in, loaded, departed, ...), when known.
  final Map<String, DateTime> milestones;

  /// First ETA ever seen.
  final DateTime? initialEta;

  /// ETA slipped by more than 12 h past [initialEta].
  final bool delayed;
  final int? delayHours;

  /// Degraded-data notice, e.g. `provider_unavailable:rate_limited`.
  final String? warning;

  /// Optional rfq deal this shipment was created from (contract `deal_id`).
  final String? dealId;

  double get progressValue {
    var p = progress;
    if (p == null && status == ShipmentStatus.exception) {
      // An exception keeps the progress reached by the last normal event.
      for (final e in events) {
        if (!e.isException && e.status != ShipmentStatus.unknown) {
          p = e.status.defaultProgress;
          break;
        }
      }
    }
    final v = (p ?? status.defaultProgress).toDouble();
    return v.isNaN ? 0.0 : v.clamp(0.0, 1.0).toDouble();
  }

  factory Shipment.fromJson(Map<String, dynamic> j) {
    final rawEvents = j['events'];
    final parsed = <TrackingEvent>[
      if (rawEvents is List)
        for (final e in rawEvents)
          if (e is Map) TrackingEvent.fromJson(Map<String, dynamic>.from(e)),
    ];
    // Newest first. Dart's sort is not stable: tie-break on the original
    // position (later = newer) so equal timestamps keep a deterministic order.
    final order = <TrackingEvent, int>{
      for (var i = 0; i < parsed.length; i++) parsed[i]: i,
    };
    final events = [...parsed]..sort((a, b) {
        final c = b.time.compareTo(a.time);
        return c != 0 ? c : order[b]!.compareTo(order[a]!);
      });
    final status = j['status'] != null
        ? ShipmentStatusX.parse(j['status'].toString())
        : (events.isNotEmpty ? events.first.status : ShipmentStatus.unknown);
    return Shipment(
      id: (j['id'] ?? '').toString(),
      reference: (j['reference'] ?? '').toString(),
      referenceType: ReferenceTypeX.parse(j['reference_type']?.toString()),
      carrier: j['carrier'] is Map
          ? (j['carrier'] as Map)['name']?.toString()
          : j['carrier']?.toString(),
      status: status,
      origin: _place(j['origin']),
      destination: _place(j['destination']),
      vesselName: (j['vessel_name'] ??
              (j['vessel'] is Map ? (j['vessel'] as Map)['name'] : null))
          ?.toString(),
      eta: _dt(j['eta']),
      progress: (j['progress'] as num?)?.toDouble() ??
          (j['progress_percent'] is num
              ? (j['progress_percent'] as num).toDouble() / 100
              : null),
      events: events,
      updatedAt: _dt(j['updated_at']),
      milestones: _milestones(j['milestones']),
      initialEta: _dt(j['initial_eta']),
      delayed: j['delayed'] == true,
      delayHours: j['delay_hours'] is num ? (j['delay_hours'] as num).toInt() : null,
      warning: j['warning'] is String && (j['warning'] as String).isNotEmpty
          ? j['warning'] as String
          : null,
      dealId: j['deal_id'] is String && (j['deal_id'] as String).isNotEmpty
          ? j['deal_id'] as String
          : null,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'reference': reference,
        'reference_type': referenceType.wire,
        if (carrier != null) 'carrier': carrier,
        'status': status.wire,
        'origin': origin,
        'destination': destination,
        if (vesselName != null) 'vessel_name': vesselName,
        if (eta != null) 'eta': eta!.toUtc().toIso8601String(),
        'progress': progressValue,
        'events': [for (final e in events) e.toJson()],
        if (updatedAt != null) 'updated_at': updatedAt!.toUtc().toIso8601String(),
        if (milestones.isNotEmpty)
          'milestones': {
            for (final e in milestones.entries) e.key: e.value.toUtc().toIso8601String(),
          },
        if (initialEta != null) 'initial_eta': initialEta!.toUtc().toIso8601String(),
        'delayed': delayed,
        if (delayHours != null) 'delay_hours': delayHours,
        if (warning != null) 'warning': warning,
        if (dealId != null) 'deal_id': dealId,
      };
}

/// Indicative carrier guess returned by `GET /v1/validate/...`
/// (`carrier_suggestion`). Never authoritative.
class CarrierSuggestion {
  const CarrierSuggestion({
    required this.code,
    required this.name,
    this.nameAr,
    this.confidence = 'low',
  });

  final String code;
  final String name;
  final String? nameAr;
  final String confidence;

  /// Display name; Arabic when [arabic] and available.
  String label({bool arabic = false}) {
    final ar = nameAr;
    return arabic && ar != null && ar.isNotEmpty ? ar : name;
  }

  /// Parses tolerantly; returns null when no usable name/code is present.
  static CarrierSuggestion? tryParse(dynamic raw) {
    if (raw is! Map) return null;
    final code = (raw['code'] ?? '').toString();
    final name = (raw['name'] ?? '').toString();
    if (code.isEmpty && name.isEmpty) return null;
    final ar = raw['name_ar']?.toString();
    return CarrierSuggestion(
      code: code,
      name: name.isEmpty ? code : name,
      nameAr: (ar == null || ar.isEmpty) ? null : ar,
      confidence: (raw['confidence'] ?? 'low').toString(),
    );
  }
}

/// Result of the server-side (or mock) reference check.
class ReferenceCheck {
  const ReferenceCheck({
    required this.valid,
    required this.normalized,
    this.reason,
    this.suggestions = const [],
    this.carrierSuggestion,
  });

  final bool valid;
  final String normalized;
  final String? reason;
  final List<String> suggestions;
  final CarrierSuggestion? carrierSuggestion;

  factory ReferenceCheck.fromJson(Map<String, dynamic> j) {
    final rawSugg = j['suggestions'];
    return ReferenceCheck(
      valid: j['valid'] == true,
      normalized: (j['normalized'] ?? '').toString(),
      reason: j['reason']?.toString(),
      suggestions: [
        if (rawSugg is List)
          for (final s in rawSugg)
            if (s != null && s.toString().isNotEmpty) s.toString(),
      ].take(3).toList(),
      carrierSuggestion: CarrierSuggestion.tryParse(j['carrier_suggestion']),
    );
  }
}

/// Confidence of a [ReferenceCandidate] (GET /v1/references/detect).
enum DetectConfidence { high, medium, low }

/// One guess of what kind of reference the user is typing.
class ReferenceCandidate {
  const ReferenceCandidate({
    required this.type,
    required this.confidence,
    this.normalized = '',
    this.note = '',
  });

  final ReferenceType type;
  final DetectConfidence confidence;
  final String normalized;
  final String note;

  /// Parses one candidate; null when the type is missing or unknown.
  static ReferenceCandidate? tryParse(Object? json) {
    if (json is! Map) return null;
    final t = json['type']?.toString();
    if (t != 'container' && t != 'bl' && t != 'awb' && t != 'vessel_imo') return null;
    final DetectConfidence c;
    switch (json['confidence']?.toString()) {
      case 'high':
        c = DetectConfidence.high;
      case 'medium':
        c = DetectConfidence.medium;
      default:
        c = DetectConfidence.low;
    }
    return ReferenceCandidate(
      type: ReferenceTypeX.parse(t),
      confidence: c,
      normalized: (json['normalized'] ?? '').toString(),
      note: (json['note'] ?? '').toString(),
    );
  }

  /// Parses `{candidates: [...]}`; anything malformed yields an empty list.
  static List<ReferenceCandidate> parseAll(Object? json) {
    final raw = json is Map ? json['candidates'] : null;
    if (raw is! List) return const [];
    return [
      for (final e in raw)
        if (tryParse(e) != null) tryParse(e)!,
    ];
  }
}
