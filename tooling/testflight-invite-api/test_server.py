import importlib.util
import pathlib
import unittest

_SERVER_PATH = pathlib.Path(__file__).with_name("server.py")
_SPEC = importlib.util.spec_from_file_location("workspace_pilot_tf_server", _SERVER_PATH)
assert _SPEC and _SPEC.loader
mod = importlib.util.module_from_spec(_SPEC)
_SPEC.loader.exec_module(mod)


class FakeASC:
    def __init__(self, responses):
        self.responses = list(responses)
        self.calls = []

    def request(self, method, path, body=None):
        self.calls.append((method, path, body))
        if not self.responses:
            raise AssertionError(f"Unexpected call: {method} {path}")
        return self.responses.pop(0)


class FakeClock:
    def __init__(self, start=1000.0):
        self.now = start

    def __call__(self):
        return self.now


class TestFlightInviteServerTests(unittest.TestCase):
    def test_validate_email(self):
        self.assertEqual(mod.validate_email("  Alice.Chan@Company.com "), "alice.chan@company.com")
        self.assertIsNone(mod.validate_email(""))
        self.assertIsNone(mod.validate_email("not-an-email"))
        self.assertIsNone(mod.validate_email("bad@domain"))
        self.assertIsNone(mod.validate_email("bad@domain.a"))
        self.assertIsNone(mod.validate_email("bad..dots@example.com"))
        self.assertIsNone(mod.validate_email("a" * 250 + "@example.com"))

    def test_split_name_and_mask_email(self):
        self.assertEqual(mod.split_name("  Chan   Tai Man "), ("Chan", "Tai Man"))
        self.assertEqual(mod.split_name("Randy"), ("Randy", None))
        self.assertEqual(mod.split_name(""), (None, None))
        self.assertEqual(mod.mask_email("alice@example.com"), "a***e@example.com")
        self.assertEqual(mod.mask_email("ab@example.com"), "a*@example.com")
        self.assertEqual(mod.mask_email("a@example.com"), "*@example.com")

    def test_honeypot_silently_accepts(self):
        asc = FakeASC([])
        svc = mod.InviteService(asc, "app1", "grp1", logger=lambda _: None)
        code, resp = svc.invite("1.2.3.4", {"email": "bot@example.com", "website": "https://spam.example"})
        self.assertEqual(code, 200)
        self.assertTrue(resp["ok"])
        self.assertEqual(asc.calls, [])

    def test_rate_limiter_enforces_ip_and_email_windows(self):
        clock = FakeClock()
        limiter = mod.SlidingWindowLimiter(time_fn=clock)
        for i in range(6):
            ok, _ = limiter.allow("10.0.0.1", f"u{i}@example.com")
            self.assertTrue(ok)
        ok, _ = limiter.allow("10.0.0.1", "u99@example.com")
        self.assertFalse(ok)

        # Advance 11 minutes: IP window clears, email window (60 min) still active.
        clock.now += 660
        ok, _ = limiter.allow("10.0.0.1", "repeat@example.com")
        self.assertTrue(ok)
        ok, _ = limiter.allow("10.0.0.2", "repeat@example.com")
        self.assertTrue(ok)
        ok, _ = limiter.allow("10.0.0.3", "repeat@example.com")
        self.assertTrue(ok)
        ok, _ = limiter.allow("10.0.0.4", "repeat@example.com")
        self.assertFalse(ok)

    def test_fresh_invite_when_in_beta_testing(self):
        asc = FakeASC([
            (200, {"data": {"attributes": {"publicLinkEnabled": True, "publicLink": "https://testflight.apple.com/join/ABC"}}}),
            (200, {
                "data": [{"id": "b46", "attributes": {"version": "46"}, "relationships": {
                    "preReleaseVersion": {"data": {"type": "preReleaseVersions", "id": "p1"}},
                    "buildBetaDetail": {"data": {"type": "buildBetaDetails", "id": "d1"}},
                }}],
                "included": [
                    {"type": "preReleaseVersions", "id": "p1", "attributes": {"version": "3.5.7"}},
                    {"type": "buildBetaDetails", "id": "d1", "attributes": {"externalBuildState": "IN_BETA_TESTING"}},
                ],
            }),
            (201, {"data": {"id": "tester-1"}}),
            (201, {"data": {"id": "inv-1"}}),
        ])
        svc = mod.InviteService(asc, "app1", "grp1", logger=lambda _: None)
        code, resp = svc.invite("1.2.3.4", {"email": "colleague@company.com", "name": "Amy Wong"})
        self.assertEqual(code, 200)
        self.assertEqual(resp["state"], "invited")
        self.assertEqual(resp["publicLink"], "https://testflight.apple.com/join/ABC")
        self.assertEqual(asc.calls[2][0], "POST")
        self.assertEqual(asc.calls[2][1], "/v1/betaTesters")
        self.assertEqual(asc.calls[3][1], "/v1/betaTesterInvitations")

    def test_existing_tester_409_reattaches_and_queues_when_pending_review(self):
        asc = FakeASC([
            (200, {"data": {"attributes": {"publicLinkEnabled": False, "publicLink": None}}}),
            (200, {
                "data": [{"id": "b46", "attributes": {"version": "46"}, "relationships": {
                    "buildBetaDetail": {"data": {"type": "buildBetaDetails", "id": "d1"}},
                }}],
                "included": [
                    {"type": "buildBetaDetails", "id": "d1", "attributes": {"externalBuildState": "READY_FOR_BETA_SUBMISSION"}},
                ],
            }),
            (409, {"errors": [{"detail": "Tester already exists"}]}),
            (200, {"data": [{"id": "tester-existing"}]}),
            (204, {}),
        ])
        svc = mod.InviteService(asc, "app1", "grp1", logger=lambda _: None)
        code, resp = svc.invite("1.2.3.4", {"email": "existing@company.com"})
        self.assertEqual(code, 200)
        self.assertEqual(resp["state"], "queued_pending_review")
        self.assertIsNone(resp["publicLink"])
        self.assertEqual(asc.calls[3][0], "GET")
        self.assertEqual(asc.calls[4][1], "/v1/betaGroups/grp1/relationships/betaTesters")

    def test_ready_stays_true_when_newer_build_pending_review_over_approved_build(self):
        asc = FakeASC([
            (200, {"data": {"attributes": {"publicLinkEnabled": True, "publicLink": "https://testflight.apple.com/join/ABC"}}}),
            (200, {
                "data": [
                    {"id": "b48", "attributes": {"version": "48", "expired": False}, "relationships": {
                        "preReleaseVersion": {"data": {"type": "preReleaseVersions", "id": "p48"}},
                        "buildBetaDetail": {"data": {"type": "buildBetaDetails", "id": "d48"}},
                    }},
                    {"id": "b46", "attributes": {"version": "46", "expired": False}, "relationships": {
                        "preReleaseVersion": {"data": {"type": "preReleaseVersions", "id": "p46"}},
                        "buildBetaDetail": {"data": {"type": "buildBetaDetails", "id": "d46"}},
                    }},
                ],
                "included": [
                    {"type": "preReleaseVersions", "id": "p48", "attributes": {"version": "3.5.9"}},
                    {"type": "buildBetaDetails", "id": "d48", "attributes": {"externalBuildState": "WAITING_FOR_BETA_REVIEW"}},
                    {"type": "preReleaseVersions", "id": "p46", "attributes": {"version": "3.5.7"}},
                    {"type": "buildBetaDetails", "id": "d46", "attributes": {"externalBuildState": "BETA_APPROVED"}},
                ],
            }),
        ])
        svc = mod.InviteService(asc, "app1", "grp1", logger=lambda _: None)
        status = svc.get_status(force_refresh=True)
        self.assertTrue(status["readyForImmediateEmail"])
        self.assertEqual(status["version"], "3.5.9")
        self.assertEqual(status["buildNumber"], "48")
        self.assertEqual(status["externalBuildState"], "WAITING_FOR_BETA_REVIEW")


if __name__ == "__main__":
    unittest.main()
