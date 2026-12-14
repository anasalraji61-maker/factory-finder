from conftest import H

BODY = {"reference": "CSQU3054383", "reference_type": "container"}


def test_health(client):
    assert client.get("/health").json() == {"status": "ok", "service": "tracking", "version": "0.1.0"}


def test_validate_endpoint(client):
    ok = client.get("/v1/validate/container/MSCU6639870").json()
    assert "valid" in ok
    good = client.get("/v1/validate/awb/176-12345675").json()
    assert good["valid"] and good["carrier"]["code"] == "emirates" and good["mode"] == "air"
    bad = client.get("/v1/validate/vessel_imo/9074728").json()
    assert not bad["valid"] and bad["reason"] == "check_digit"
    assert client.get("/v1/validate/nope/x").status_code == 422


def test_requires_user(client):
    r = client.get("/v1/shipments")
    assert r.status_code == 401 and r.json()["error"]["code"] == "unauthenticated"


def test_create_get_list_delete(client):
    r = client.post("/v1/shipments", json={**BODY, "label": "Order 7"}, headers=H)
    assert r.status_code == 201
    sh = r.json()
    assert sh["id"].startswith("shp_") and sh["mode"] == "sea" and sh["events"]
    assert sh["carrier"] is None or sh["carrier"]["name"]
    assert 0 < sh["progress_percent"] <= 100
    assert client.get(f"/v1/shipments/{sh['id']}", headers=H).json()["id"] == sh["id"]
    page = client.get("/v1/shipments?page_size=5", headers=H).json()
    assert page["total"] == 1 and page["items"][0]["id"] == sh["id"]
    assert client.get(f"/v1/shipments?status={sh['status']}", headers=H).json()["total"] == 1
    assert client.delete(f"/v1/shipments/{sh['id']}", headers=H).status_code == 204
    assert client.get(f"/v1/shipments/{sh['id']}", headers=H).status_code == 404


def test_carrier_detected_from_container_prefix(client):
    from ff_tracking.domain.validators import container_check_digit

    ref = "MSCU639870"
    r = client.post("/v1/shipments", json={"reference": ref + str(container_check_digit(ref)),
                                           "reference_type": "container"}, headers=H)
    assert r.json()["carrier"]["code"] == "msc"


def test_invalid_duplicate_and_ownership(client):
    bad = client.post("/v1/shipments", json={**BODY, "reference": "CSQU3054384"}, headers=H)
    assert bad.status_code == 422 and bad.json()["error"]["code"] == "invalid_reference"
    sid = client.post("/v1/shipments", json=BODY, headers=H).json()["id"]
    dup = client.post("/v1/shipments", json=BODY, headers=H)
    assert dup.status_code == 409 and dup.json()["error"]["code"] == "duplicate_shipment"
    other = {"X-User-Id": "usr_b"}
    assert client.get(f"/v1/shipments/{sid}", headers=other).status_code == 404
    assert client.post(f"/v1/shipments/{sid}/refresh", headers=other).status_code == 404
    assert client.get("/v1/shipments", headers=other).json()["total"] == 0
    assert client.post("/v1/shipments", json=BODY, headers=other).status_code == 201


def test_refresh_throttling_and_progress(client, clock):
    sid = client.post("/v1/shipments", json=BODY, headers=H).json()["id"]
    r = client.post(f"/v1/shipments/{sid}/refresh", headers=H)
    assert r.status_code == 429 and r.json()["error"]["code"] == "refresh_throttled"
    assert int(r.headers["Retry-After"]) > 0
    clock.advance(seconds=61)
    first = client.post(f"/v1/shipments/{sid}/refresh", headers=H)
    assert first.status_code == 200
    assert client.post(f"/v1/shipments/{sid}/refresh", headers=H).status_code == 429
    clock.advance(days=120)
    done = client.post(f"/v1/shipments/{sid}/refresh", headers=H).json()
    assert done["status"] == "delivered" and done["progress_percent"] == 100
    assert len(done["events"]) > len(first.json()["events"])


def test_air_and_imo_shipments(client):
    air = client.post("/v1/shipments", json={"reference": "176-12345675", "reference_type": "awb"}, headers=H).json()
    assert air["mode"] == "air" and air["carrier"]["code"] == "emirates"
    imo = client.post("/v1/shipments", json={"reference": "IMO9074729", "reference_type": "vessel_imo"}, headers=H).json()
    assert imo["reference"] == "9074729"


def test_qa_input_bounds():
    from starlette.testclient import TestClient

    from ff_tracking.config import Settings
    from ff_tracking.main import create_app

    app = create_app(Settings(database_url="sqlite+aiosqlite:///:memory:"))
    with TestClient(app, raise_server_exceptions=False) as c:
        h = {"X-User-Id": "u1"}
        assert c.get("/v1/shipments?page=99999999999999999999", headers=h).status_code == 422
        assert c.get("/v1/shipments", headers={"X-User-Id": "u" * 129}).status_code == 401
        assert c.get("/v1/shipments/" + "a" * 65, headers=h).status_code == 422


DEAL = "deal_a8011169d3ad4111b7b26b0f3e1782c2"


def test_deal_id_is_persisted_returned_and_filterable(client):
    r = client.post("/v1/shipments", json={**BODY, "deal_id": DEAL}, headers=H)
    assert r.status_code == 201
    sh = r.json()
    assert sh["deal_id"] == DEAL
    got = client.get(f"/v1/shipments/{sh['id']}", headers=H).json()
    assert got["deal_id"] == DEAL
    page = client.get(f"/v1/shipments?deal_id={DEAL}", headers=H).json()
    assert page["total"] == 1 and page["items"][0]["id"] == sh["id"]
    assert client.get(f"/v1/shipments?deal_id={DEAL}", headers=H).json()["items"][0]["deal_id"] == DEAL
    assert client.get("/v1/shipments?deal_id=deal_other", headers=H).json()["total"] == 0
    # without a link the field is simply null (additive contract)
    plain = client.post("/v1/shipments", json={"reference": "MSCU6639870", "reference_type": "container"},
                        headers=H).json()
    assert plain["deal_id"] is None
    assert client.get("/v1/shipments?status=booked", headers=H).status_code == 200  # filter still works


def test_deal_id_is_unique_per_owner(client):
    sid = client.post("/v1/shipments", json={**BODY, "deal_id": DEAL}, headers=H).json()["id"]
    # same deal, a different reference -> 409 with the existing shipment id for the client to reuse
    r = client.post("/v1/shipments", json={"reference": "176-12345675", "reference_type": "awb", "deal_id": DEAL},
                    headers=H)
    assert r.status_code == 409
    err = r.json()["error"]
    assert err["code"] == "duplicate_deal_shipment" and err["details"]["shipment_id"] == sid
    # identical reference keeps the existing duplicate rule
    dup = client.post("/v1/shipments", json={**BODY, "deal_id": DEAL}, headers=H)
    assert dup.status_code == 409 and dup.json()["error"]["code"] == "duplicate_shipment"


def test_deal_id_ownership_is_scoped(client):
    other = {"X-User-Id": "usr_b"}
    sid = client.post("/v1/shipments", json={**BODY, "deal_id": DEAL}, headers=H).json()["id"]
    # the other user can never read this shipment, not even through the deal filter
    assert client.get(f"/v1/shipments/{sid}", headers=other).status_code == 404
    assert client.get(f"/v1/shipments?deal_id={DEAL}", headers=other).json()["total"] == 0
    # the same deal may be tracked independently by the other party: ownership stays per user
    other_id = client.post("/v1/shipments", json={**BODY, "deal_id": DEAL}, headers=other).json()["id"]
    assert client.get(f"/v1/shipments?deal_id={DEAL}", headers=H).json()["items"][0]["id"] == sid
    assert client.get(f"/v1/shipments?deal_id={DEAL}", headers=other).json()["items"][0]["id"] == other_id


def test_deal_id_input_validation(client):
    too_long = {"X-User-Id": "usr_c"}
    assert client.post("/v1/shipments", json={**BODY, "deal_id": "d" * 65}, headers=too_long).status_code == 422
    assert client.post("/v1/shipments", json={**BODY, "deal_id": "bad deal id"}, headers=too_long).status_code == 422
    assert client.get("/v1/shipments?deal_id=" + "d" * 65, headers=too_long).status_code == 422
    assert client.get("/v1/shipments?deal_id=bad%20deal", headers=too_long).status_code == 422
    # 64 chars is the accepted maximum
    r = client.post("/v1/shipments", json={**BODY, "deal_id": "d" * 64}, headers=too_long)
    assert r.status_code == 201 and r.json()["deal_id"] == "d" * 64

