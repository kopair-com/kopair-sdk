"""Small synchronous kopair REST client for server applications."""
import http.client
import json
import math
import threading
import time
import uuid
import weakref
import re
from urllib.parse import urlsplit


def _hash32(text):
    # Murmur3 x86_32, seed 0, same ASCII input as the browser.
    mask = 0xffffffff
    h = 0
    raw = text.encode("ascii")
    for offset in range(0, len(raw), 4):
        block = raw[offset:offset + 4]
        k = int.from_bytes(block, "little") * 0xcc9e2d51 & mask
        k = ((k << 15) | (k >> 17)) * 0x1b873593 & mask
        h ^= k
        if len(block) == 4:
            h = (((h << 13) | (h >> 19)) * 5 + 0xe6546b64) & mask
    h ^= len(raw)
    h = (h ^ (h >> 16)) * 0x85ebca6b & mask
    h = (h ^ (h >> 13)) * 0xc2b2ae35 & mask
    return h ^ (h >> 16)


def _unit(client, visitor):
    if re.fullmatch(r"[a-fA-F0-9]{8}(?:-[a-fA-F0-9]{4}){3}-[a-fA-F0-9]{12}", visitor):
        return visitor.lower()
    parts = (_hash32(f"kp:unit:{i}|{client}|visitor|{visitor}") for i in range(4))
    return str(uuid.UUID(hex="".join(f"{part:08x}" for part in parts)))


def _matches(rule, context):
    if rule.get("op"):
        op = all if rule["op"] == "all" else any
        return op(_matches(child, context) for child in rule["conditions"])
    return context.get(rule["field"]) in rule["values"]


class KopairError(Exception):
    def __init__(self, status: int, message: str):
        super().__init__(message)
        self.status = status


class Kopair:
    def __init__(self, key: str, *, base_url: str = "https://kopair.com/api/v1",
                 timeout: float = 1.5, auto_refresh: bool = True, refresh_interval: int = 60):
        if not re.fullmatch(r"kp_secret_(test_)?[a-f0-9]{64}", key):
            raise ValueError("Invalid kopair server key")
        url = urlsplit(base_url)
        loopback = url.scheme == "http" and url.hostname == "127.0.0.1"
        if (not url.hostname or url.username or url.password or url.query or url.fragment
                or not (loopback or url.scheme == "https")):
            raise ValueError("Invalid API URL")
        if not math.isfinite(timeout) or timeout <= 0:
            raise ValueError("Invalid timeout")
        self._url = url
        self._timeout = timeout
        self._key = key
        self._lock = threading.Lock()
        if type(refresh_interval) is not int or not 0 <= refresh_interval <= 2147483:
            raise ValueError("Invalid refresh_interval in seconds")
        self._refresh_interval = refresh_interval
        self._snapshot = None
        self._stop = None
        self._loaded = threading.Event()
        if auto_refresh:
            self._start()

    def _post(self, action, payload):
        url = self._url
        connection = (http.client.HTTPSConnection if url.scheme == "https"
                      else http.client.HTTPConnection)
        client = connection(url.hostname, url.port, timeout=self._timeout)
        headers = {"Authorization": "Bearer " + self._key, "Content-Type": "application/json"}
        try:
            client.request("POST", url.path.rstrip("/") + "/" + action,
                           json.dumps(payload), headers)
            response = client.getresponse()
            raw = response.read(4 * 1024 * 1024 if action == "config" else 65536)
        except (OSError, http.client.HTTPException) as exc:
            raise KopairError(0, "kopair unavailable") from exc
        finally:
            client.close()
        try:
            data = json.loads(raw)
        except (ValueError, UnicodeError):
            data = None
        if action == "config" and response.status in (401, 403, 404):
            raise KopairError(response.status, "Authorization or endpoint unavailable")
        if not isinstance(data, dict):
            raise KopairError(response.status, "Unexpected kopair response")
        if not 200 <= response.status < 300:
            raise KopairError(response.status, data.get("error", "kopair request failed"))
        if action == "config":
            if (data.get("version") == 1 and data.get("client_id") and isinstance(data.get("issued_at"), int)
                    and isinstance(data.get("experiments"), dict)
                    and all(x.get("id") and x.get("salt") and x.get("grant") and 0 < x["ttl"] <= 900
                            and isinstance(x.get("paths"), list) and isinstance(x.get("rules"), list)
                            and isinstance(x.get("variants"), list) for x in data["experiments"].values())):
                return data
        elif action == "decide":
            if data.get("variant") is None and data.get("decision_id") is None and {"variant", "decision_id"} <= data.keys():
                return data
            if data.get("variant") in list("ABCDEFGH") and isinstance(data.get("decision_id"), str) and data["decision_id"]:
                return data
        elif isinstance(data.get("accepted"), int) and data.get("rejected") == 0:
            return data
        raise KopairError(response.status, "Unexpected kopair response")

    def _start(self):
        with self._lock:
            if self._stop is None:
                stop = self._stop = threading.Event()
                self._loaded = threading.Event()
                ref = weakref.ref(self, lambda _: stop.set())
                threading.Thread(target=Kopair._poll, args=(ref, stop, self._refresh_interval), daemon=True).start()

    def start_local(self):
        """Resume automatic refresh after stop_local()."""
        self._start()
        return self.ready()

    def ready(self, timeout=None):
        """Wait for initial loading only. Return False on timeout or unavailability."""
        if self._stop and not self._snapshot:
            self._loaded.wait(timeout)
        snapshot = self._snapshot
        return snapshot is not None and 0 <= time.monotonic() - snapshot[0] < 900

    @staticmethod
    def _poll(ref, stop, interval):
        while not stop.is_set():
            client = ref()
            if client is None:
                break
            try:
                with client._lock:
                    if stop.is_set():
                        return
                    try:
                        client._refresh()
                    finally:
                        client._loaded.set()
            except (KopairError, ValueError, KeyError, TypeError, AttributeError):
                pass  # A transient failure never renews the old snapshot.
            finally:
                del client
            if not interval or stop.wait(interval):
                break

    def stop_local(self):
        with self._lock:
            if self._stop:
                self._stop.set()
                self._loaded.set()
            self._stop = self._snapshot = None

    def refresh_local(self):
        with self._lock:
            self._refresh()

    def _refresh(self):
        try:
            loaded = time.monotonic()
            cfg = self._post("config", {})
            self._snapshot = (loaded, cfg)
        except KopairError as exc:
            if exc.status in (401, 403, 404):
                self._snapshot = None
            raise

    def get_variant(self, experiment: str, visitor_id: str, *, path="/", variant=None, context=None):
        empty = {"variant": None, "decision_id": None}
        snapshot = self._snapshot
        if not snapshot:
            return empty
        loaded, cfg = snapshot
        age = math.floor(time.monotonic() - loaded)
        x = cfg["experiments"].get(experiment)
        if not x or not 0 <= age < x["ttl"] or not path.startswith(tuple(x["paths"])):
            return empty
        if (not re.fullmatch(r"[a-zA-Z0-9_.:-]{1,128}", visitor_id) or len(path.encode()) > 500
                or re.search(r"^//|[\s\\*{}:?#%\x00-\x1f]", path) or x["external"] != (variant is not None)):
            raise ValueError("Invalid local decision input")
        fields = ("language", "country", "viewport", "referrer", "utm_source", "utm_medium", "utm_campaign")
        c = {k: v for k, v in (context or {}).items() if k in fields}
        if not all(_matches(rule, c) for rule in x["rules"]):
            return empty
        uid = _unit(cfg["client_id"], visitor_id)
        bucket = _hash32("kp:v2|" + uid + "|" + x["salt"]) % 10000
        for v in x["variants"]:
            if (v["label"] != variant if x["external"] else bucket >= v["until"]):
                continue
            display = dict(e=x["id"], u=uid, v=v["label"], p=path, n=str(uuid.uuid4()),
                           g=x["grant"], t=cfg["issued_at"], age=age, c=c)
            return dict(variant=v["label"], decision_id="l1." + json.dumps(display, ensure_ascii=False),
                        visual_changes=v["visual"])
        return empty

    def get_variant_remote(self, experiment: str, visitor_id: str, *, path="/", variant=None, context=None):
        payload = dict(experiment=experiment, visitor_id=visitor_id, path=path)
        if variant is not None:
            payload["variant"] = variant
        if context is not None:
            payload["context"] = context
        return self._post("decide", payload)

    def exposure(self, decision_id: str):
        return self._post("exposure", {"decision_id": decision_id})

    def identify(self, visitor_id: str, anonymous_id: str):
        return self._post("identify", dict(visitor_id=visitor_id, anonymous_id=anonymous_id))

    def track(self, visitor_id: str, event: str, experiment=None, *,
              session_id=None, event_id=None, anonymous_id=None):
        payload = dict(visitor_id=visitor_id, event=event)
        if experiment is not None:
            payload["experiment"] = experiment
        for key, value in (("session_id", session_id), ("event_id", event_id),
                           ("anonymous_id", anonymous_id)):
            if value is not None:
                payload[key] = value
        return self._post("track", payload)
