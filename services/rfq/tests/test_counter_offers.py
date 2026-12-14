"""Counter offers: the buyer answers an active seller offer with a new linked offer.

Covered: creation + linkage + inheritance, the seller's view, accept -> Deal, reject/withdraw,
the 403/404/409/422 rules, expiry, and the state machine.
"""

from datetime import timedelta

import pytest
from conftest import BUYER, SUP_A, SUP_B, new_offer, new_request

STRANGER = {"X-User-Id": "stranger"}


def _counter(client, offer_id, headers=BUYER, **over):
    """Counter with a valid body; ``price`` can be overridden via ``over``."""
    body = {"price": {"amount": "11.00", "currency": "USD"}, **over}
    return client.post(f"/v1/offers/{offer_id}/counter", json=body, headers=headers)


def test_counter_creates_linked_active_offer_and_declines_parent(client):
    req = new_request(client)
    parent = new_offer(client, req["id"], SUP_A, "12.50")
    r = _counter(client, parent["id"], moq=200, lead_time_days=15, incoterm="CIF", notes="can you do 11?")
    assert r.status_code == 201, r.text
    c = r.json()
    assert c["parent_offer_id"] == parent["id"]
    assert c["status"] == "active" and c["supplier_user_id"] == SUP_A["X-User-Id"]
    assert c["supplier_name"] == parent["supplier_name"]
    assert c["price"] == {"amount": "11.00", "currency": "USD"}
    assert c["moq"] == 200 and c["lead_time_days"] == 15 and c["incoterm"] == "CIF"
    assert c["notes"] == "can you do 11?" and c["request_id"] == req["id"]

    # The original seller offer is declined; the request keeps negotiating (the counter is active).
    offers = {o["id"]: o for o in client.get(f"/v1/requests/{req['id']}/offers", headers=BUYER).json()["items"]}
    assert offers[parent["id"]]["status"] == "rejected"
    assert offers[parent["id"]]["parent_offer_id"] is None
    assert offers[c["id"]]["status"] == "active"
    assert client.get(f"/v1/requests/{req['id']}", headers=BUYER).json()["status"] == "negotiating"


def test_counter_inherits_verified_supplier_identity_and_comparability(client):
    req = new_request(client, target_price={"amount": "11", "currency": "USD"})
    parent = new_offer(client, req["id"], headers={**SUP_A, "X-Supplier-Id": "sup_verified"}, amount="12.5")
    c = _counter(client, parent["id"]).json()
    assert c["supplier_ref"] == "sup_verified" and c["supplier_verified"] is True
    assert c["comparable"] is True  # same currency as the request target

    other = new_offer(client, req["id"], SUP_B, "80", currency="CNY")
    cny = _counter(client, other["id"], price={"amount": "75", "currency": "CNY"}).json()
    assert cny["supplier_user_id"] == SUP_B["X-User-Id"]
    assert cny["comparable"] is False  # never converted implicitly


def test_seller_sees_the_counter_and_accepts_it_into_a_deal(client):
    req = new_request(client)
    parent = new_offer(client, req["id"], SUP_A, "12.50")
    counter = _counter(client, parent["id"]).json()

    # The supplier sees both rows on their own offers list (the counter belongs to them).
    mine = {o["id"]: o for o in client.get(f"/v1/requests/{req['id']}/offers", headers=SUP_A).json()["items"]}
    assert mine[parent["id"]]["status"] == "rejected" and mine[parent["id"]]["parent_offer_id"] is None
    assert mine[counter["id"]]["status"] == "active" and mine[counter["id"]]["parent_offer_id"] == parent["id"]
    assert client.get(f"/v1/requests/{req['id']}/offers", headers=SUP_B).json()["total"] == 0

    accepted = client.post(f"/v1/offers/{counter['id']}/accept", headers=SUP_A)
    assert accepted.status_code == 200, accepted.text
    d = accepted.json()
    assert d["offer_id"] == counter["id"] and d["supplier_user_id"] == SUP_A["X-User-Id"]
    assert d["buyer_id"] == BUYER["X-User-Id"]
    assert d["unit_price"] == {"amount": "11.00", "currency": "USD"}
    assert d["subtotal"] == {"amount": "11000.00", "currency": "USD"}  # 1000 x 11
    assert client.get(f"/v1/requests/{req['id']}", headers=BUYER).json()["status"] == "awarded"
    statuses = {o["id"]: o["status"] for o in client.get(f"/v1/requests/{req['id']}/offers", headers=BUYER).json()["items"]}
    assert statuses[counter["id"]] == "accepted"


def test_buyer_cannot_accept_or_reject_own_counter_and_cannot_withdraw_the_parent(client):
    req = new_request(client)
    parent = new_offer(client, req["id"], SUP_A, "12.50")
    counter = _counter(client, parent["id"]).json()
    assert client.post(f"/v1/offers/{counter['id']}/accept", headers=BUYER).status_code == 403
    assert client.post(f"/v1/offers/{counter['id']}/reject", headers=BUYER).status_code == 403
    # The parent already declined by the counter: it can no longer be withdrawn/accepted/rejected/countered.
    assert client.post(f"/v1/offers/{parent['id']}/withdraw", headers=SUP_A).status_code == 409
    assert client.post(f"/v1/offers/{parent['id']}/accept", headers=BUYER).status_code == 409
    assert _counter(client, parent["id"]).status_code == 409


def test_buyer_withdraws_the_counter_and_request_reopens(client):
    req = new_request(client)
    parent = new_offer(client, req["id"], SUP_A, "12.50")
    counter = _counter(client, parent["id"]).json()
    assert client.post(f"/v1/offers/{counter['id']}/withdraw", headers=SUP_A).status_code == 403  # supplier cannot
    withdrawn = client.post(f"/v1/offers/{counter['id']}/withdraw", headers=BUYER)
    assert withdrawn.status_code == 200 and withdrawn.json()["status"] == "withdrawn"
    assert client.get(f"/v1/requests/{req['id']}", headers=BUYER).json()["status"] == "open"
    # The seller is free to send a fresh offer afterwards.
    again = new_offer(client, req["id"], SUP_A, "12.00")
    assert again["status"] == "active"


def test_seller_rejects_the_counter_and_request_reopens(client):
    req = new_request(client)
    parent = new_offer(client, req["id"], SUP_A, "12.50")
    counter = _counter(client, parent["id"]).json()
    assert client.post(f"/v1/offers/{counter['id']}/reject", headers=BUYER).status_code == 403  # buyer cannot
    rejected = client.post(f"/v1/offers/{counter['id']}/reject", headers=SUP_A)
    assert rejected.status_code == 200 and rejected.json()["status"] == "rejected"
    assert client.get(f"/v1/requests/{req['id']}", headers=BUYER).json()["status"] == "open"


def test_only_the_buyer_can_counter(client):
    req = new_request(client)
    parent = new_offer(client, req["id"], SUP_A, "12.50")
    assert _counter(client, parent["id"], headers=SUP_A).status_code == 403  # the supplier
    assert _counter(client, parent["id"], headers=SUP_B).status_code == 403  # another supplier
    assert _counter(client, parent["id"], headers=STRANGER).status_code == 403
    assert _counter(client, "off_missing").status_code == 404


def test_counter_offer_cannot_be_countered(client):
    req = new_request(client)
    parent = new_offer(client, req["id"], SUP_A, "12.50")
    counter = _counter(client, parent["id"]).json()
    again = _counter(client, counter["id"])
    assert again.status_code == 409
    assert again.json()["error"]["code"] == "counter_not_supported"


def test_non_active_offers_cannot_be_countered(client, clock):
    req = new_request(client)
    parent = new_offer(client, req["id"], SUP_A, "12.50", valid_until=(clock.now + timedelta(days=1)).isoformat())
    clock.advance(days=2)  # the sweep expires the offer
    r = _counter(client, parent["id"])
    assert r.status_code == 409
    assert r.json()["error"]["code"] == "invalid_offer_transition"

    closed = new_request(client, title="Another request")
    o = new_offer(client, closed["id"], SUP_A, "3.00")
    client.post(f"/v1/requests/{closed['id']}/close", headers=BUYER)  # rejects the active offer
    assert _counter(client, o["id"]).status_code == 409


def test_counter_body_validation(client):
    req = new_request(client)
    parent = new_offer(client, req["id"], SUP_A, "12.50")
    bad_currency = _counter(client, parent["id"], price={"amount": "10", "currency": "ZZZ"})
    assert bad_currency.status_code == 422 and bad_currency.json()["error"]["code"] == "unsupported_currency"
    past = _counter(client, parent["id"], valid_until="2020-01-01T00:00:00Z")
    assert past.status_code == 422 and past.json()["error"]["code"] == "invalid_valid_until"
    extra = _counter(client, parent["id"], supplier_name="Spoofed")
    assert extra.status_code == 422  # additionalProperties: false
    negative = _counter(client, parent["id"], moq=-1)
    assert negative.status_code == 422


def test_counter_offer_state_machine_actions():
    from ff_rfq.domain.enums import OfferStatus as O
    from ff_rfq.domain.enums import RequestStatus as R
    from ff_rfq.domain.errors import InvalidTransition
    from ff_rfq.domain.state import offer_transition, request_transition

    assert offer_transition(O.ACTIVE, "counter") is O.REJECTED
    assert request_transition(R.OPEN, "counter") is R.NEGOTIATING
    assert request_transition(R.NEGOTIATING, "counter") is R.NEGOTIATING
    for status in (O.REJECTED, O.WITHDRAWN, O.ACCEPTED, O.EXPIRED):
        try:
            offer_transition(status, "counter")
        except InvalidTransition as e:
            assert e.code == "invalid_offer_transition"
        else:  # pragma: no cover
            raise AssertionError(f"{status} does not allow counter")


def test_contract_exposes_the_counter_endpoint(client):
    """The contract (not just the implementation) carries the additive counter surface."""
    import yaml

    from test_contract_nullable import CONTRACTS

    spec = yaml.safe_load((CONTRACTS / "openapi" / "rfq.yaml").read_text())
    post = spec["paths"]["/v1/offers/{id}/counter"]["post"]
    assert post["requestBody"]["content"]["application/json"]["schema"]["$ref"].endswith("/CounterOfferCreate")
    assert "201" in post["responses"]
    schemas = spec["components"]["schemas"]
    assert "CounterOfferCreate" in schemas
    assert schemas["CounterOfferCreate"]["required"] == ["price"]
    assert "parent_offer_id" in schemas["Offer"]["properties"]
    # Additive only: the existing offer surface still resolves to Offer.
    assert schemas["Offer"]["properties"]["parent_offer_id"]["type"] == ["string", "null"]


def test_counter_response_matches_contract_offer_schema(client):
    """A real counter response validates against the Offer (and CounterOfferCreate) schemas."""
    pytest.importorskip("jsonschema")
    pytest.importorskip("referencing")
    from test_contract_nullable import _validator

    req = new_request(client)
    parent = new_offer(client, req["id"], SUP_A, "12.50")
    # A full counter body ...
    full = _counter(client, parent["id"], moq=200, lead_time_days=15, incoterm="FOB", notes="ok")
    assert full.status_code == 201
    _validator("Offer").validate(full.json())
    _validator("CounterOfferCreate").validate({"price": {"amount": "11.00", "currency": "USD"},
                                               "moq": 200, "lead_time_days": 15,
                                               "incoterm": "FOB", "notes": "ok"})
    # ... and one that omits every optional field (the response carries nulls).
    spare = new_offer(client, req["id"], SUP_B, "13.00")
    bare = _counter(client, spare["id"])
    assert bare.status_code == 201
    body = bare.json()
    assert body["moq"] is None and body["lead_time_days"] is None and body["incoterm"] is None
    _validator("Offer").validate(body)
    _validator("CounterOfferCreate").validate({"price": {"amount": "11.00", "currency": "USD"}})

