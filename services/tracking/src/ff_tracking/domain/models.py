"""Domain value objects and the Shipment aggregate (pure data, no I/O).

These Pydantic models are JSON-shaped on purpose: the API layer reuses the value
objects directly so the wire format and the domain cannot drift apart.
"""

from __future__ import annotations

from datetime import UTC, datetime, timedelta
from typing import Annotated

from pydantic import AfterValidator, BaseModel, ConfigDict, Field

from ff_tracking.domain.enums import ReferenceType, ShipmentStatus, TransportMode
from ff_tracking.domain.eta import assess_eta


def ensure_utc(value: datetime) -> datetime:
    """Return an aware UTC datetime; naive values are interpreted as UTC."""
    if value.tzinfo is None:
        return value.replace(tzinfo=UTC)
    return value.astimezone(UTC)


UtcDatetime = Annotated[datetime, AfterValidator(ensure_utc)]


class _Value(BaseModel):
    model_config = ConfigDict(frozen=True, extra="forbid")


class GeoPoint(_Value):
    lat: float = Field(ge=-90, le=90)
    lon: float = Field(ge=-180, le=180)


class Location(_Value):
    """Same shape as common.schema.json#/$defs/Location."""

    country_code: str = Field(pattern=r"^[A-Z]{2}$")
    city: str | None = None
    point: GeoPoint | None = None


class EventLocation(_Value):
    """Where an event happened: a hub (port/airport), a city, or a sea area."""

    name: str
    name_ar: str | None = None
    country_code: str | None = Field(default=None, pattern=r"^[A-Z]{2}$")
    hub_id: str | None = Field(default=None, description="UN/LOCODE (sea port) or IATA (airport)")
    point: GeoPoint | None = None


class VesselRef(_Value):
    name: str
    imo: str | None = Field(default=None, pattern=r"^[0-9]{7}$")
    voyage: str | None = None


class FlightRef(_Value):
    number: str
    carrier_code: str | None = Field(default=None, description="IATA airline designator")


class CarrierRef(_Value):
    code: str | None = Field(default=None, description="Stable carrier id; null for a user-typed unknown carrier")
    name: str
    name_ar: str | None = None
    scac: str | None = None
    iata_code: str | None = None
    awb_prefix: str | None = None


class TrackingEvent(_Value):
    id: str
    status: ShipmentStatus
    description: str
    description_ar: str
    location: EventLocation | None = None
    timestamp: UtcDatetime
    vessel: VesselRef | None = None
    flight: FlightRef | None = None
    source: str = Field(description="Provider adapter id that reported the event")


class TrackingSnapshot(_Value):
    """Everything a provider knows about a reference at ``fetched_at``."""

    provider: str
    fetched_at: UtcDatetime
    events: tuple[TrackingEvent, ...] = ()
    eta: UtcDatetime | None = None
    origin: Location | None = None
    origin_hub_id: str | None = None
    destination: Location | None = None
    destination_hub_id: str | None = None
    vessel: VesselRef | None = None
    flight: FlightRef | None = None
    carrier: CarrierRef | None = None
    # Set when this snapshot is a degraded stand-in (e.g. mock after a real-provider failure).
    warning: str | None = None
    milestones: dict[str, UtcDatetime] = Field(default_factory=dict)

    @property
    def status(self) -> ShipmentStatus | None:
        return self.events[-1].status if self.events else None


def merge_events(old: list[TrackingEvent], new: list[TrackingEvent]) -> list[TrackingEvent]:
    """Union of two polls of the same provider: same id or same status + place within 2 minutes collapse (the
    newer copy wins), ordered by time then id."""
    merged: list[TrackingEvent] = []
    for e in [*old, *new]:  # new last, so it replaces an older copy
        merged = [m for m in merged if m.id != e.id and not (
            m.status == e.status and _place(m) == _place(e) and abs(m.timestamp - e.timestamp) <= timedelta(seconds=120))]
        merged.append(e)
    return sorted(merged, key=lambda e: (e.timestamp, e.id))


def _place(e: TrackingEvent) -> str:
    return (e.location.hub_id or e.location.name) if e.location else ""


class Shipment(BaseModel):
    """The tracked-shipment aggregate owned by one user."""

    model_config = ConfigDict(extra="forbid", validate_assignment=True)

    id: str
    owner_id: str
    reference: str
    reference_type: ReferenceType
    carrier: CarrierRef | None = None
    label: str | None = None
    # Optional link back to the rfq deal this shipment was created from (opaque to this service).
    deal_id: str | None = Field(default=None, pattern=r"^[A-Za-z0-9_.:@+\-]{1,64}$")
    status: ShipmentStatus = ShipmentStatus.BOOKED
    eta: UtcDatetime | None = None
    origin: Location | None = None
    origin_hub_id: str | None = None
    destination: Location | None = None
    destination_hub_id: str | None = None
    vessel: VesselRef | None = None
    flight: FlightRef | None = None
    events: list[TrackingEvent] = Field(default_factory=list)
    provider: str | None = None
    warning: str | None = Field(default=None, description="Degraded-data notice, e.g. provider_unavailable:kill_switch")
    milestones: dict[str, UtcDatetime] = Field(default_factory=dict)
    initial_eta: UtcDatetime | None = None
    delayed: bool = False
    delay_hours: int | None = None
    last_refreshed_at: UtcDatetime | None = None
    last_refresh_attempt_at: UtcDatetime | None = None
    created_at: UtcDatetime
    updated_at: UtcDatetime

    @property
    def mode(self) -> TransportMode:
        return self.reference_type.mode

    @property
    def last_event(self) -> TrackingEvent | None:
        return self.events[-1] if self.events else None

    def apply_snapshot(self, snapshot: TrackingSnapshot, now: datetime) -> None:
        """Merge provider data into the aggregate (provider is the source of truth for events)."""
        if snapshot.warning and self.provider not in (None, snapshot.provider) and self.events:
            # A degraded stand-in must never overwrite real data we already hold.
            self.warning = snapshot.warning
            self.last_refreshed_at = now
            self.updated_at = now
            return
        events = sorted(snapshot.events, key=lambda e: e.timestamp)
        if events and self.events and self.provider == snapshot.provider:
            events = merge_events(self.events, events)  # a shorter / windowed answer never drops history
        if events and self.status == ShipmentStatus.DELIVERED and events[-1].status != ShipmentStatus.DELIVERED:
            events = []  # a stale/partial provider answer must not reopen a delivered shipment
        if events:
            self.events = events
            self.status = events[-1].status
        self.eta = snapshot.eta if snapshot.eta is not None else self.eta
        self.origin = snapshot.origin or self.origin
        self.origin_hub_id = snapshot.origin_hub_id or self.origin_hub_id
        self.destination = snapshot.destination or self.destination
        self.destination_hub_id = snapshot.destination_hub_id or self.destination_hub_id
        self.vessel = snapshot.vessel or self.vessel
        self.flight = snapshot.flight or self.flight
        if self.carrier is None and snapshot.carrier is not None:
            self.carrier = snapshot.carrier
        if snapshot.milestones:
            self.milestones = dict(snapshot.milestones)
        landed_at = self.milestones.get("arrived") if self.destination_hub_id else None
        self.eta, self.initial_eta, self.delayed, self.delay_hours = assess_eta(
            self.eta, self.initial_eta, self.status, now, landed_at)
        self.warning = snapshot.warning
        self.provider = snapshot.provider
        self.last_refreshed_at = now
        self.updated_at = now
