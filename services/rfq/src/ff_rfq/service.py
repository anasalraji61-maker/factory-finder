"""Application service: requests, offers, deals. Every public method runs in one transaction."""

from __future__ import annotations

import base64
import json
import re
import uuid
from collections.abc import Callable
from datetime import UTC, datetime, timedelta
from decimal import Decimal, localcontext
from typing import Any

from sqlalchemy import and_, event, exists, func, not_, or_, select, update
from sqlalchemy.exc import IntegrityError
from sqlalchemy.ext.asyncio import AsyncEngine, AsyncSession, async_sessionmaker

from ff_rfq.clients.sourcing import SourcingClient
from ff_rfq.config import Settings
from ff_rfq.db import Base, DealRow, OfferRow, RequestInviteRow, RequestRow
from ff_rfq.domain.commission import DEFAULT_USD_RATES, compute_commission, quantize_money
from ff_rfq.domain.enums import DealStatus, ListingKind, OfferStatus, RequestStatus
from ff_rfq.domain.errors import Conflict, Forbidden, InvalidTransition, NotFound, ValidationFailed
from ff_rfq.domain.state import offer_transition, request_transition
from ff_rfq.schemas import CounterOfferCreate, OfferCreate, RequestCreate

SWEEP_MAX_AGE = timedelta(seconds=30)
MAX_ACTIVE_OFFERS_PER_SUPPLIER = 5  # per request
MAX_OFFERS_PER_REQUEST = 500
LIVE = (RequestStatus.OPEN.value, RequestStatus.NEGOTIATING.value)


def _id(prefix: str) -> str:
    return f"{prefix}_{uuid.uuid4().hex}"


def _money(amount: str | None, currency: str | None) -> dict[str, str] | None:
    return {"amount": amount, "currency": currency} if amount is not None else None


def _dec(value: Decimal) -> str:
    return format(value.normalize() if value == value.to_integral() else value, "f")


def _iso(dt: datetime | None) -> str | None:
    return dt.astimezone(UTC).strftime("%Y-%m-%dT%H:%M:%SZ") if dt else None


def request_dict(r: RequestRow, offers_count: int = 0, invited: list[str] | None = None) -> dict[str, Any]:
    d = {
        "id": r.id, "owner_id": r.owner_id, "kind": r.kind, "title": r.title, "description": r.description,
        "quantity": r.quantity, "unit": r.unit, "condition": r.condition,
        "target_price": _money(r.target_amount, r.target_currency), "destination": r.destination,
        "deadline": _iso(r.deadline), "attachments": r.attachments or [], "visibility": r.visibility,
        "status": r.status, "offers_count": offers_count, "created_at": _iso(r.created_at),
        "updated_at": _iso(r.updated_at),
    }
    if invited is not None:  # buyer's own view only; never shown to suppliers
        d["invited_supplier_ids"] = invited
    return d


def offer_dict(o: OfferRow, target_currency: str | None = None) -> dict[str, Any]:
    # `comparable`: price is in the request's target currency (no implicit conversion is ever done);
    # null when the request has no target price.
    return {
        "comparable": None if target_currency is None else o.price_currency == target_currency,
        "id": o.id, "request_id": o.request_id, "supplier_user_id": o.supplier_user_id,
        "supplier_ref": o.supplier_ref, "supplier_name": o.supplier_name,
        "supplier_verified": o.supplier_ref is not None,
        "price": _money(o.price_amount, o.price_currency), "moq": o.moq, "lead_time_days": o.lead_time_days,
        "incoterm": o.incoterm, "valid_until": _iso(o.valid_until), "notes": o.notes, "status": o.status,
        "parent_offer_id": o.parent_offer_id,
        "created_at": _iso(o.created_at), "updated_at": _iso(o.updated_at),
    }


def _net(subtotal: str, commission: str) -> str:
    with localcontext() as ctx:
        ctx.prec = 80  # subtotals can exceed the default 28-digit context
        return format(Decimal(subtotal) - Decimal(commission), "f")


def deal_dict(d: DealRow) -> dict[str, Any]:
    return {
        "id": d.id, "request_id": d.request_id, "offer_id": d.offer_id, "buyer_id": d.buyer_id,
        "supplier_user_id": d.supplier_user_id, "kind": d.kind, "quantity": d.quantity,
        "unit_price": _money(d.unit_price, d.currency), "subtotal": _money(d.subtotal, d.currency),
        "commission": {
            "rate": d.commission_rate, "amount": _money(d.commission_amount, d.currency),
            "min_fee_applied": d.min_fee_applied, "is_estimate": False,
        },
        "supplier_net": _money(_net(d.subtotal, d.commission_amount), d.currency),
        "status": d.status,
        "payment": {k: ((d.payment_state or {}).get(k) or {}).get("status") for k in ("commission", "deal_payment")},
        "delivered_at": _iso(d.delivered_at), "completed_at": _iso(d.completed_at),
        "created_at": _iso(d.created_at), "updated_at": _iso(d.updated_at),
    }


_CURSOR_ID_RE = re.compile(r"[A-Za-z0-9_\-]{1,64}")


def encode_cursor(created_at: datetime, row_id: str) -> str:
    raw = json.dumps([created_at.astimezone(UTC).isoformat(), row_id], separators=(",", ":"))
    return base64.urlsafe_b64encode(raw.encode()).decode().rstrip("=")


def decode_cursor(cursor: str) -> tuple[datetime, str]:
    """Opaque keyset cursor -> (created_at, id). Any malformation raises 422 (no signature: it carries no authority)."""
    bad = ValidationFailed("Invalid cursor", code="invalid_cursor")
    try:
        if len(cursor) > 256 or not re.fullmatch(r"[A-Za-z0-9_\-]+", cursor):
            raise bad
        val = json.loads(base64.urlsafe_b64decode(cursor + "=" * (-len(cursor) % 4)))
        if not (isinstance(val, list) and len(val) == 2 and all(isinstance(x, str) for x in val)):
            raise bad
        ts = datetime.fromisoformat(val[0])
        if ts.tzinfo is None or not _CURSOR_ID_RE.fullmatch(val[1]):
            raise bad
        return ts.astimezone(UTC), val[1]
    except ValidationFailed:
        raise
    except (ValueError, TypeError, UnicodeDecodeError):
        raise bad from None


def page(items: list, total: int, p: int, size: int) -> dict[str, Any]:
    return {"items": items, "total": total, "page": p, "page_size": size}


class RfqService:
    def __init__(self, engine: AsyncEngine, settings: Settings, sourcing: SourcingClient,
                 clock: Callable[[], datetime]) -> None:
        self.engine, self.settings, self.sourcing, self.clock = engine, settings, sourcing, clock
        self._sessions = async_sessionmaker(engine, expire_on_commit=False)
        # Sweep throttle: skip the sweep SELECTs while nothing can be due. `_next_due` is the earliest
        # deadline/valid_until seen at the last sweep; `_dirty` is set by writes that add new deadlines.
        self._next_due: datetime | None = None
        self._swept_at: datetime | None = None
        self._dirty = True
        self.rates = {
            ListingKind.PRODUCT: settings.commission_product,
            ListingKind.RAW_MATERIAL: settings.commission_raw_material,
            ListingKind.PRODUCTION_LINE: settings.commission_production_line,
        }

    async def create_tables(self) -> None:
        async with self.engine.begin() as conn:
            await conn.run_sync(Base.metadata.create_all)

    # ---- helpers -------------------------------------------------------------------------
    async def _sweep(self, s: AsyncSession, now: datetime) -> None:
        """Lazily expire requests past their deadline (and their active offers) and stale offers.

        Throttled: reads only touch the DB when something is due (or may be, after a local write or
        SWEEP_MAX_AGE without a sweep, which covers rows written by other processes)."""
        if (not self._dirty and self._swept_at is not None and now - self._swept_at < SWEEP_MAX_AGE
                and (self._next_due is None or now < self._next_due)):
            return
        # Set-based (the state machine allows "expire" from every LIVE status and from ACTIVE offers, and
        # "release" only from NEGOTIATING): a backlog of N lapsed rows costs a constant number of statements.
        await s.execute(update(RequestRow).where(
            RequestRow.status.in_(LIVE), RequestRow.deadline.is_not(None), RequestRow.deadline < now,
        ).values(status=RequestStatus.EXPIRED.value, updated_at=now).execution_options(synchronize_session=False))
        stale_cond = and_(
            OfferRow.status == OfferStatus.ACTIVE.value,
            or_(OfferRow.valid_until.is_not(None) & (OfferRow.valid_until < now),
                OfferRow.request_id.in_(select(RequestRow.id).where(RequestRow.status == RequestStatus.EXPIRED.value))))
        touched = set((await s.execute(select(OfferRow.request_id).where(stale_cond).distinct())).scalars())
        if touched:
            await s.execute(update(OfferRow).where(stale_cond).values(
                status=OfferStatus.EXPIRED.value, updated_at=now).execution_options(synchronize_session=False))
            # last active offer lapsed: the request is open for offers again
            ids = list(touched)
            for i in range(0, len(ids), 500):
                chunk = ids[i:i + 500]
                still_active = set((await s.execute(select(OfferRow.request_id).where(
                    OfferRow.request_id.in_(chunk), OfferRow.status == OfferStatus.ACTIVE.value).distinct())).scalars())
                free = [rid for rid in chunk if rid not in still_active]
                if free:
                    await s.execute(update(RequestRow).where(
                        RequestRow.id.in_(free), RequestRow.status == RequestStatus.NEGOTIATING.value,
                    ).values(status=RequestStatus.OPEN.value, updated_at=now).execution_options(synchronize_session=False))
        due = [d for d in (
            (await s.execute(select(func.min(RequestRow.deadline)).where(
                RequestRow.status.in_(LIVE), RequestRow.deadline.is_not(None)))).scalar_one(),
            (await s.execute(select(func.min(OfferRow.valid_until)).where(
                OfferRow.status == OfferStatus.ACTIVE.value, OfferRow.valid_until.is_not(None)))).scalar_one(),
        ) if d is not None]
        next_due = min(d if d.tzinfo else d.replace(tzinfo=UTC) for d in due) if due else None

        def _committed(_session: Any) -> None:
            # Only a committed sweep counts: a request that then fails (409/403/404) rolls the sweep back,
            # and the next call must sweep again instead of serving stale "open/negotiating" rows.
            self._next_due, self._swept_at, self._dirty = next_due, now, False

        event.listen(s.sync_session, "after_commit", _committed, once=True)

    async def _request(self, s: AsyncSession, request_id: str, lock: bool = False) -> RequestRow:
        """``lock`` = SELECT ... FOR UPDATE (serialises writers on PostgreSQL; a no-op on SQLite)."""
        if lock:
            if s.bind is not None and s.bind.dialect.name == "sqlite":
                # SQLite ignores FOR UPDATE and opens its transaction lazily: take the write lock with a no-op
                # UPDATE so the reads that follow (offer caps, status checks) are serialised across connections.
                await s.execute(update(RequestRow).where(RequestRow.id == request_id).values(id=RequestRow.id))
            r = (await s.execute(select(RequestRow).where(RequestRow.id == request_id).with_for_update())).scalar_one_or_none()
        else:
            r = await s.get(RequestRow, request_id)
        if r is None:
            raise NotFound("Request not found")
        return r

    async def _offer(self, s: AsyncSession, offer_id: str) -> OfferRow:
        o = await s.get(OfferRow, offer_id)
        if o is None:
            raise NotFound("Offer not found")
        return o

    async def _count(self, s: AsyncSession, request_id: str) -> int:
        return (await s.execute(select(func.count()).select_from(OfferRow).where(
            OfferRow.request_id == request_id))).scalar_one()

    async def _counts(self, s: AsyncSession, ids: list[str]) -> dict[str, int]:
        """Offer counts for many requests in one GROUP BY."""
        if not ids:
            return {}
        res = await s.execute(select(OfferRow.request_id, func.count()).where(
            OfferRow.request_id.in_(ids)).group_by(OfferRow.request_id))
        return {rid: n for rid, n in res.all()}

    async def _active_count(self, s: AsyncSession, request_id: str) -> int:
        return (await s.execute(select(func.count()).select_from(OfferRow).where(
            OfferRow.request_id == request_id, OfferRow.status == OfferStatus.ACTIVE.value))).scalar_one()

    def _check_currency(self, currency: str) -> None:
        if currency not in DEFAULT_USD_RATES:
            from ff_rfq.domain.errors import UnsupportedCurrency
            raise UnsupportedCurrency(f"Currency {currency} is not supported", details={"currency": currency})

    # ---- requests ------------------------------------------------------------------------
    async def create_request(self, user: str, body: RequestCreate) -> dict[str, Any]:
        now = self.clock()
        if body.deadline and body.deadline.astimezone(UTC) <= now:
            raise ValidationFailed("deadline must be in the future", code="invalid_deadline")
        if body.target_price:
            self._check_currency(body.target_price.currency)
        tp = body.target_price
        row = RequestRow(
            id=_id("req"), owner_id=user, kind=body.kind.value, title=body.title, description=body.description,
            quantity=_dec(body.quantity), unit=body.unit, condition=body.condition.value,
            target_amount=format(tp.amount, "f") if tp else None, target_currency=tp.currency if tp else None,
            destination=body.destination.model_dump() if body.destination else None,
            deadline=body.deadline, attachments=body.attachments, visibility=body.visibility.value,
            status=RequestStatus.OPEN.value, created_at=now, updated_at=now,
        )
        async with self._sessions() as s, s.begin():
            s.add(row)
            await s.flush()
            for sid in body.invited_supplier_ids:
                s.add(RequestInviteRow(request_id=row.id, supplier_id=sid))
        if row.deadline is not None:
            self._dirty = True
        return request_dict(row, invited=list(body.invited_supplier_ids))

    async def _invited(self, s: AsyncSession, request_id: str) -> list[str]:
        return list((await s.execute(select(RequestInviteRow.supplier_id).where(
            RequestInviteRow.request_id == request_id).order_by(RequestInviteRow.supplier_id))).scalars())

    async def _invite_only(self, s: AsyncSession, r: RequestRow, user: str, supplier_id: str | None) -> bool:
        """True when ``r`` is invite-only and the caller is neither its buyer nor an invited verified supplier."""
        if r.owner_id == user:
            return False
        invites = await self._invited(s, r.id)
        return bool(invites) and (supplier_id is None or supplier_id not in invites)

    async def list_requests(self, user: str, *, scope: str, status: str | None, kind: str | None,
                            p: int, size: int, supplier_id: str | None = None,
                            cursor: str | None = None) -> dict[str, Any]:
        after = decode_cursor(cursor) if cursor else None
        has_invites = exists().where(RequestInviteRow.request_id == RequestRow.id)
        invited_me = exists().where(RequestInviteRow.request_id == RequestRow.id,
                                    RequestInviteRow.supplier_id == (supplier_id or ""))
        visible = or_(and_(RequestRow.visibility == "public", not_(has_invites)), invited_me) if supplier_id else \
            and_(RequestRow.visibility == "public", not_(has_invites))
        cond = [RequestRow.owner_id == user] if scope == "mine" else [
            RequestRow.owner_id != user, visible, RequestRow.status.in_(LIVE)]
        if status and scope == "mine":
            cond.append(RequestRow.status == status)
        if kind:
            cond.append(RequestRow.kind == kind)
        async with self._sessions() as s, s.begin():
            await self._sweep(s, self.clock())
            total = (await s.execute(select(func.count()).select_from(RequestRow).where(*cond))).scalar_one()
            q = select(RequestRow).where(*cond)
            if after:  # keyset: strictly after (created_at desc, id asc); page/offset ignored
                q = q.where(or_(RequestRow.created_at < after[0],
                                and_(RequestRow.created_at == after[0], RequestRow.id > after[1])))
            q = q.order_by(RequestRow.created_at.desc(), RequestRow.id)
            q = q.limit(size + 1) if after else q.offset((p - 1) * size).limit(size + 1)
            rows = list((await s.execute(q)).scalars().all())
            more = len(rows) > size
            rows = rows[:size]
            counts = await self._counts(s, [r.id for r in rows])
            own = [r.id for r in rows if r.owner_id == user]
            invited: dict[str, list[str]] = {rid: [] for rid in own}
            if own:  # one query for every owned row (was one per row)
                for rid, sid in (await s.execute(select(RequestInviteRow.request_id, RequestInviteRow.supplier_id).where(
                        RequestInviteRow.request_id.in_(own)).order_by(RequestInviteRow.supplier_id))).all():
                    invited[rid].append(sid)
            items = [request_dict(r, counts.get(r.id, 0), invited[r.id] if r.owner_id == user else None) for r in rows]
        out = page(items, total, 1 if after else p, size)
        out["next_cursor"] = encode_cursor(rows[-1].created_at, rows[-1].id) if more and rows else None
        return out

    async def get_request(self, user: str, request_id: str, supplier_id: str | None = None) -> dict[str, Any]:
        async with self._sessions() as s, s.begin():
            await self._sweep(s, self.clock())
            r = await self._request(s, request_id)
            if await self._invite_only(s, r, user, supplier_id):
                raise NotFound("Request not found")
            invites = await self._invited(s, r.id)
            if r.owner_id != user and r.visibility != "public" and not invites:  # private = owner + suppliers who offered
                mine = (await s.execute(select(func.count()).select_from(OfferRow).where(
                    OfferRow.request_id == r.id, OfferRow.supplier_user_id == user))).scalar_one()
                if not mine:
                    raise NotFound("Request not found")
            return request_dict(r, await self._count(s, r.id), invites if r.owner_id == user else None)

    async def close_request(self, user: str, request_id: str) -> dict[str, Any]:
        now = self.clock()
        async with self._sessions() as s, s.begin():
            await self._sweep(s, now)
            r = await self._request(s, request_id, lock=True)
            if r.owner_id != user:
                raise Forbidden("Only the buyer can close this request")
            r.status = request_transition(RequestStatus(r.status), "close", r.id).value
            r.updated_at = now
            offers = (await s.execute(select(OfferRow).where(
                OfferRow.request_id == r.id, OfferRow.status == OfferStatus.ACTIVE.value))).scalars()
            for o in offers:
                o.status = offer_transition(OfferStatus(o.status), "reject", o.id).value
                o.updated_at = now
            return request_dict(r, await self._count(s, r.id))

    async def suggestions(self, user: str, request_id: str, limit: int) -> dict[str, Any]:
        async with self._sessions() as s, s.begin():
            r = await self._request(s, request_id)
            if r.owner_id != user:
                raise Forbidden("Only the buyer can see suggestions")
            kind, title, cond = r.kind, r.title, r.condition
        items = await self.sourcing.search(title, kind, cond, limit)
        return {"request_id": request_id, "items": items[:limit]}

    # ---- offers --------------------------------------------------------------------------
    async def create_offer(self, user: str, request_id: str, body: OfferCreate, supplier_id: str | None = None) -> dict[str, Any]:
        """Offer owner is the caller (X-User-Id). supplier_ref is the gateway-verified X-Supplier-Id or None;
        a client-supplied body.supplier_ref is ignored. supplier_name is only a display label."""
        now = self.clock()
        self._check_currency(body.price.currency)
        if body.valid_until and body.valid_until.astimezone(UTC) <= now:
            raise ValidationFailed("valid_until must be in the future", code="invalid_valid_until")
        async with self._sessions() as s, s.begin():
            await self._sweep(s, now)
            r = await self._request(s, request_id, lock=True)
            if await self._invite_only(s, r, user, supplier_id):
                raise NotFound("Request not found")  # not invited: indistinguishable from a missing request
            if r.owner_id == user:
                raise Forbidden("You cannot offer on your own request")
            mine, total = (await s.execute(select(
                func.count().filter(OfferRow.supplier_user_id == user, OfferRow.status == OfferStatus.ACTIVE.value,
                                    OfferRow.parent_offer_id.is_(None)),
                func.count()).where(OfferRow.request_id == r.id))).one()
            if mine >= MAX_ACTIVE_OFFERS_PER_SUPPLIER or total >= MAX_OFFERS_PER_REQUEST:
                raise Conflict("Too many offers on this request", code="offer_limit_reached",
                               details={"max_active_per_supplier": MAX_ACTIVE_OFFERS_PER_SUPPLIER})
            r.status = request_transition(RequestStatus(r.status), "receive_offer", r.id).value
            r.updated_at = now
            o = OfferRow(
                id=_id("off"), request_id=r.id, supplier_user_id=user, supplier_ref=supplier_id,
                supplier_name=body.supplier_name, price_amount=format(body.price.amount, "f"),
                price_currency=body.price.currency, moq=body.moq, lead_time_days=body.lead_time_days,
                incoterm=body.incoterm.value if body.incoterm else None, valid_until=body.valid_until,
                notes=body.notes, status=OfferStatus.ACTIVE.value, created_at=now, updated_at=now)
            s.add(o)
            if o.valid_until is not None:
                self._dirty = True
            return offer_dict(o, r.target_currency)

    async def list_offers(self, user: str, request_id: str, status: str | None, p: int, size: int,
                          supplier_id: str | None = None) -> dict[str, Any]:
        async with self._sessions() as s, s.begin():
            await self._sweep(s, self.clock())
            r = await self._request(s, request_id)
            if await self._invite_only(s, r, user, supplier_id):
                raise NotFound("Request not found")
            cond = [OfferRow.request_id == r.id]
            if r.owner_id != user:  # suppliers only see their own offers
                cond.append(OfferRow.supplier_user_id == user)
            if status:
                cond.append(OfferRow.status == status)
            total = (await s.execute(select(func.count()).select_from(OfferRow).where(*cond))).scalar_one()
            rows = (await s.execute(select(OfferRow).where(*cond).order_by(
                OfferRow.created_at.desc(), OfferRow.id).offset((p - 1) * size).limit(size))).scalars().all()
            return page([offer_dict(o, r.target_currency) for o in rows], total, p, size)

    async def counter_offer(self, user: str, offer_id: str, body: CounterOfferCreate) -> dict[str, Any]:
        """Buyer counter-offers an active seller offer.

        Creates a new ACTIVE offer on the same request (supplier identity inherited from the parent, so the
        supplier keeps seeing it) and declines the parent with the ``counter`` transition. 403 unless the caller
        is the request buyer; 409 unless the parent is an active seller offer (a counter cannot be countered;
        a request that is no longer live cannot be countered)."""
        now = self.clock()
        self._check_currency(body.price.currency)
        if body.valid_until is not None:
            due = body.valid_until if body.valid_until.tzinfo else body.valid_until.replace(tzinfo=UTC)
            if due <= now:
                raise ValidationFailed("valid_until must be in the future", code="invalid_valid_until")
        async with self._sessions() as s, s.begin():
            await self._sweep(s, now)
            parent = await self._offer(s, offer_id)
            r = await self._request(s, parent.request_id, lock=True)
            await s.refresh(parent)  # re-read after the request lock: a concurrent action may have won
            if r.owner_id != user:
                raise Forbidden("Only the buyer can counter offers")
            if parent.parent_offer_id is not None:
                raise Conflict("A counter offer cannot be countered", code="counter_not_supported")
            # The sweep is throttled and may not see rows written by other processes: check expiry explicitly.
            if parent.status == OfferStatus.ACTIVE.value:
                for due, entity in ((parent.valid_until, "offer"), (r.deadline, "request")):
                    if due is not None and (due if due.tzinfo else due.replace(tzinfo=UTC)) <= now:
                        raise InvalidTransition(entity, "expired", "counter",
                                                entity_id=parent.id if entity == "offer" else r.id)
            # Validate both machines before mutating anything.
            new_request = request_transition(RequestStatus(r.status), "counter", r.id)
            new_parent = offer_transition(OfferStatus(parent.status), "counter", parent.id)
            counter = OfferRow(
                id=_id("off"), request_id=r.id, supplier_user_id=parent.supplier_user_id,
                supplier_ref=parent.supplier_ref, supplier_name=parent.supplier_name,
                price_amount=format(body.price.amount, "f"), price_currency=body.price.currency,
                moq=body.moq, lead_time_days=body.lead_time_days,
                incoterm=body.incoterm.value if body.incoterm else None, valid_until=body.valid_until,
                notes=body.notes, parent_offer_id=parent.id,
                status=OfferStatus.ACTIVE.value, created_at=now, updated_at=now)
            s.add(counter)
            parent.status, parent.updated_at = new_parent.value, now
            r.status, r.updated_at = new_request.value, now
            if counter.valid_until is not None:
                self._dirty = True
            return offer_dict(counter, r.target_currency)

    async def _offer_action(self, user: str, offer_id: str, action: str) -> dict[str, Any]:
        now = self.clock()
        async with self._sessions() as s, s.begin():
            await self._sweep(s, now)
            o = await self._offer(s, offer_id)
            r = await self._request(s, o.request_id, lock=True)
            await s.refresh(o)
            # A counter offer is a buyer-created row that still belongs to the supplier (supplier_user_id), so the
            # allowed actor flips: the buyer withdraws it, the supplier accepts/rejects it.
            is_counter = o.parent_offer_id is not None
            if action == "withdraw" and (r.owner_id if is_counter else o.supplier_user_id) != user:
                raise Forbidden("Only the buyer can withdraw this counter offer" if is_counter
                                else "Only the offering supplier can withdraw this offer")
            if action == "reject" and (o.supplier_user_id if is_counter else r.owner_id) != user:
                raise Forbidden("Only the supplier can reject this counter offer" if is_counter
                                else "Only the buyer can reject offers")
            o.status = offer_transition(OfferStatus(o.status), action, o.id).value
            o.updated_at = now
            await s.flush()
            if await self._active_count(s, r.id) == 0 and r.status == RequestStatus.NEGOTIATING.value:
                r.status = request_transition(RequestStatus(r.status), "release", r.id).value
                r.updated_at = now
            return offer_dict(o, r.target_currency)

    async def withdraw_offer(self, user: str, offer_id: str) -> dict[str, Any]:
        return await self._offer_action(user, offer_id, "withdraw")

    async def reject_offer(self, user: str, offer_id: str) -> dict[str, Any]:
        return await self._offer_action(user, offer_id, "reject")

    async def accept_offer(self, user: str, offer_id: str) -> dict[str, Any]:
        now = self.clock()
        try:
            return await self._accept_offer(user, offer_id, now)
        except IntegrityError as e:  # concurrent accept on the same request/offer (unique deals.request_id/offer_id)
            raise Conflict("This request was already awarded", code="already_awarded") from e

    async def _accept_offer(self, user: str, offer_id: str, now: datetime) -> dict[str, Any]:
        async with self._sessions() as s, s.begin():
            await self._sweep(s, now)
            o = await self._offer(s, offer_id)
            r = await self._request(s, o.request_id, lock=True)
            await s.refresh(o)  # re-read after the request lock: a concurrent accept/withdraw may have won
            # The buyer accepts a seller offer; the supplier accepts a counter offer (the buyer created it).
            if (o.supplier_user_id if o.parent_offer_id is not None else r.owner_id) != user:
                raise Forbidden("Only the supplier can accept this counter offer" if o.parent_offer_id is not None
                                else "Only the buyer can accept offers")
            # The sweep is throttled and may not see rows written by other processes: check expiry explicitly.
            if o.status == OfferStatus.ACTIVE.value:
                for due, entity in ((o.valid_until, "offer"), (r.deadline, "request")):
                    if due is not None and (due if due.tzinfo else due.replace(tzinfo=UTC)) <= now:
                        raise InvalidTransition(entity, "expired", "accept", entity_id=o.id if entity == "offer" else r.id)
            # Validate both machines before mutating anything.
            new_request = request_transition(RequestStatus(r.status), "award", r.id)
            new_offer = offer_transition(OfferStatus(o.status), "accept", o.id)
            kind = ListingKind(r.kind)
            with localcontext() as ctx:  # qty (18 digits) x price (18 digits) overflows the default 28-digit context
                ctx.prec = 80
                qty, unit_price = Decimal(r.quantity), Decimal(o.price_amount)
                subtotal = quantize_money(qty * unit_price, o.price_currency)
                if subtotal <= 0:  # e.g. 0.0001 kg x 0.0001 USD rounds to nothing: never create a free deal
                    raise ValidationFailed("Deal total rounds to zero", code="amount_too_small")
                fee = compute_commission(subtotal, o.price_currency, kind, rates=self.rates,
                                         min_fee_usd=self.settings.min_commission_usd)
            if max(len(format(subtotal, "f")), len(format(fee.amount, "f"))) > 32:  # deals.subtotal is String(32)
                raise ValidationFailed("Deal total is too large", code="amount_too_large")
            others = (await s.execute(select(OfferRow).where(
                OfferRow.request_id == r.id, OfferRow.id != o.id,
                OfferRow.status == OfferStatus.ACTIVE.value))).scalars()
            for other in others:
                other.status = offer_transition(OfferStatus(other.status), "reject", other.id).value
                other.updated_at = now
            o.status, o.updated_at = new_offer.value, now
            r.status, r.updated_at = new_request.value, now
            deal = DealRow(
                id=_id("deal"), request_id=r.id, offer_id=o.id, buyer_id=r.owner_id,
                supplier_user_id=o.supplier_user_id, kind=r.kind, quantity=r.quantity,
                unit_price=o.price_amount, currency=o.price_currency, subtotal=format(subtotal, "f"),
                commission_rate=format(fee.rate, "f"), commission_amount=format(fee.amount, "f"),
                min_fee_applied=fee.min_fee_applied, status=DealStatus.PENDING_PAYMENT.value,
                created_at=now, updated_at=now)
            s.add(deal)
            return deal_dict(deal)

    async def get_deal(self, user: str, deal_id: str) -> dict[str, Any]:
        async with self._sessions() as s, s.begin():
            d = await s.get(DealRow, deal_id)
            if d is None or user not in (d.buyer_id, d.supplier_user_id):
                raise NotFound("Deal not found")
            return deal_dict(d)
