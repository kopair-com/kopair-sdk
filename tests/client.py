import os
from concurrent.futures import ThreadPoolExecutor
from kopair import Kopair, KopairError

kp = Kopair(os.environ["TEST_KEY"], base_url=os.environ["TEST_URL"])
def local(visitor, **context):
    return kp.get_variant("checkout", visitor, path="/pay", context=context)

assert kp.ready(timeout=5)
for _ in range(100):
    d = local("user_123", country="DE")
    assert d["variant"] == "B" and "de65f47a-0c5c-974f-d0e1-70029a2cfced" in d["decision_id"]
assert local("a", language="ru", viewport="mobile")["variant"] == "A"
assert local("a")["variant"] is None
assert local("c", country="DE")["variant"] is None
assert local("a", country="DE")["variant"] == "A"
kp.identify("a", "user_123")
assert local("a", country="DE")["variant"] == "A"
assert local("a")["variant"] is None
kp.refresh_local()
for status in [503, 403]:
    try:
        kp.refresh_local()
        raise AssertionError("expected refresh error")
    except KopairError as error:
        assert error.status == status
    assert local("a", country="DE")["variant"] == ("A" if status == 503 else None)
kp.stop_local()
kp = Kopair(os.environ["TEST_KEY"], base_url=os.environ["TEST_URL"], refresh_interval=0)
assert kp.ready(timeout=5)
with ThreadPoolExecutor(max_workers=8) as pool:
    results = list(pool.map(lambda _: local("a", country="DE"), range(20)))
assert all(d["variant"] == "A" for d in results)
assert len({d["decision_id"] for d in results}) == 20
assert local("a", country="DE")["variant"] == "A"
kp.stop_local()
web = kp.get_variant_remote("checkout", "visitor", path="/checkout")
assert web["variant"] == "A" and web["visual_changes"] is True
d = kp.get_variant_remote("signup", "visitor", path="/start", variant="B", context={"language": "en"})
assert d["variant"] == "B"
assert kp.exposure(d["decision_id"])["accepted"] == 2
assert kp.track("visitor", "purchase", "signup")["accepted"] == 1
assert kp.get_variant_remote("signup", "other", path="/start")["variant"] is None
assert kp.identify("visitor", "anon")["accepted"] == 1
assert kp.track("visitor", "signup", session_id="s1", event_id="e1", anonymous_id="anon")["conversions"] == 0
try:
    kp.identify("other", "anon")
except KopairError as error:
    assert error.status == 409
else:
    raise AssertionError("missing API error")
assert kp.track("user_123", "purchase")["accepted"] == 1
